#import "MSImporter.h"
#import "MSID3Writer.h"
#import "MSTagEditorViewController.h"
#import "MSToast.h"
#import <AVFoundation/AVFoundation.h>
#import <CoreMedia/CMMetadata.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <objc/message.h>
#import <dlfcn.h>

static NSError *MSError(NSString *msg) {
    return [NSError errorWithDomain:@"MusicStuff" code:1 userInfo:@{NSLocalizedDescriptionKey: msg}];
}

// StoreServices objects must stay alive until itunesstored picks up the download.
static NSMutableArray *gLiveQueues;

@implementation MSImporter

+ (NSArray<NSString *> *)supportedExtensions {
    return @[@"mp3", @"m4a", @"aac", @"wav", @"aif", @"aiff"];
}

+ (void)loadStoreServices {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        dlopen("/System/Library/PrivateFrameworks/StoreServices.framework/StoreServices", RTLD_NOW);
        gLiveQueues = [NSMutableArray array];
    });
}

+ (BOOL)backendAvailable {
    [self loadStoreServices];
    return NSClassFromString(@"SSDownloadMetadata") && NSClassFromString(@"SSDownload") && NSClassFromString(@"SSDownloadQueue");
}

#pragma mark - Reading tags

+ (void)readMetadataFromURL:(NSURL *)url completion:(void (^)(NSMutableDictionary *, UIImage *))completion {
    AVURLAsset *asset = [AVURLAsset URLAssetWithURL:url options:nil];
    [asset loadValuesAsynchronouslyForKeys:@[@"commonMetadata", @"duration", @"metadata"] completionHandler:^{
        NSMutableDictionary *m = [NSMutableDictionary dictionary];
        UIImage *art = nil;
        for (AVMetadataItem *item in asset.commonMetadata) {
            NSString *key = item.commonKey;
            if ([key isEqualToString:AVMetadataCommonKeyTitle] && item.stringValue) m[@"title"] = item.stringValue;
            else if ([key isEqualToString:AVMetadataCommonKeyArtist] && item.stringValue) m[@"artist"] = item.stringValue;
            else if ([key isEqualToString:AVMetadataCommonKeyAlbumName] && item.stringValue) m[@"album"] = item.stringValue;
            else if ([key isEqualToString:AVMetadataCommonKeyType] && item.stringValue) m[@"genre"] = item.stringValue;
            else if ([key isEqualToString:AVMetadataCommonKeyCreationDate] && item.stringValue) {
                NSInteger y = [[item.stringValue substringToIndex:MIN((NSUInteger)4, item.stringValue.length)] integerValue];
                if (y > 0) m[@"year"] = @(y);
            } else if ([key isEqualToString:AVMetadataCommonKeyArtwork] && item.dataValue && !art) {
                art = [UIImage imageWithData:item.dataValue];
            }
        }
        // ID3 genre and track number are not always exposed through commonMetadata.
        for (AVMetadataItem *item in asset.metadata) {
            NSString *ident = item.identifier;
            if (!m[@"genre"] && ([ident isEqualToString:AVMetadataIdentifierID3MetadataContentType] ||
                                 [ident isEqualToString:AVMetadataIdentifieriTunesMetadataUserGenre]) && item.stringValue) {
                m[@"genre"] = item.stringValue;
            }
            if (!m[@"track"] && [ident isEqualToString:AVMetadataIdentifierID3MetadataTrackNumber] && item.stringValue) {
                NSInteger t = item.stringValue.integerValue;
                if (t > 0) m[@"track"] = @(t);
            }
            if (!m[@"albumArtist"] && ([ident isEqualToString:AVMetadataIdentifierID3MetadataBand] ||
                                       [ident isEqualToString:AVMetadataIdentifieriTunesMetadataAlbumArtist]) && item.stringValue) {
                m[@"albumArtist"] = item.stringValue;
            }
        }
        if (!m[@"title"]) m[@"title"] = url.lastPathComponent.stringByDeletingPathExtension;
        CMTime d = asset.duration;
        if (CMTIME_IS_NUMERIC(d)) m[@"durationMs"] = @((long long)(CMTimeGetSeconds(d) * 1000));
        dispatch_async(dispatch_get_main_queue(), ^{ completion(m, art); });
    }];
}

#pragma mark - Writing tags

+ (void)writeM4ATags:(NSDictionary *)meta artwork:(UIImage *)art from:(NSURL *)src to:(NSURL *)dst
          completion:(void (^)(NSError *))completion {
    AVURLAsset *asset = [AVURLAsset URLAssetWithURL:src options:nil];
    AVAssetExportSession *ex = [AVAssetExportSession exportSessionWithAsset:asset presetName:AVAssetExportPresetPassthrough];
    if (!ex) { completion(MSError(@"Couldn't open this file for tagging.")); return; }

    NSMutableArray *items = [NSMutableArray array];
    void (^add)(AVMetadataIdentifier, id) = ^(AVMetadataIdentifier ident, id value) {
        if (!value || ([value isKindOfClass:NSString.class] && ![value length])) return;
        AVMutableMetadataItem *i = [AVMutableMetadataItem metadataItem];
        i.identifier = ident;
        i.value = value;
        [items addObject:i];
    };
    add(AVMetadataCommonIdentifierTitle, meta[@"title"]);
    add(AVMetadataCommonIdentifierArtist, meta[@"artist"]);
    add(AVMetadataCommonIdentifierAlbumName, meta[@"album"]);
    add(AVMetadataIdentifieriTunesMetadataAlbumArtist, meta[@"albumArtist"]);
    add(AVMetadataIdentifieriTunesMetadataUserGenre, meta[@"genre"]);
    add(AVMetadataIdentifieriTunesMetadataReleaseDate, [meta[@"year"] description]);
    NSData *jpeg = art ? UIImageJPEGRepresentation(art, 0.9) : nil;
    if (jpeg) {
        AVMutableMetadataItem *i = [AVMutableMetadataItem metadataItem];
        i.identifier = AVMetadataCommonIdentifierArtwork;
        i.value = jpeg;
        i.dataType = (__bridge NSString *)kCMMetadataBaseDataType_JPEG;
        [items addObject:i];
    }
    ex.metadata = items;
    ex.outputURL = dst;
    ex.outputFileType = AVFileTypeAppleM4A;
    [ex exportAsynchronouslyWithCompletionHandler:^{
        completion(ex.status == AVAssetExportSessionStatusCompleted ? nil : (ex.error ?: MSError(@"Tagging failed.")));
    }];
}

#pragma mark - Import

+ (void)importFileAtURL:(NSURL *)url metadata:(NSDictionary *)meta artwork:(UIImage *)artwork
             completion:(void (^)(NSError *))completion {
    void (^finish)(NSError *) = ^(NSError *e) { dispatch_async(dispatch_get_main_queue(), ^{ completion(e); }); };

    NSString *ext = url.pathExtension.lowercaseString;
    if (![[self supportedExtensions] containsObject:ext]) {
        finish(MSError([NSString stringWithFormat:@"%@ files can't be added to the Music library. Convert to MP3 or M4A first.", ext.uppercaseString]));
        return;
    }
    if (![self backendAvailable]) {
        finish(MSError(@"The system import service (StoreServices) isn't available on this iOS build."));
        return;
    }

    // Work on a private copy: the import service deletes the file once it has been imported.
    NSString *dir = [NSTemporaryDirectory() stringByAppendingPathComponent:@"MusicStuffImport"];
    [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *base = NSUUID.UUID.UUIDString;
    NSString *staged = [dir stringByAppendingPathComponent:[base stringByAppendingPathExtension:ext]];

    BOOL scoped = [url startAccessingSecurityScopedResource];
    NSError *copyErr = nil;
    [NSFileManager.defaultManager copyItemAtPath:url.path toPath:staged error:&copyErr];
    if (scoped) [url stopAccessingSecurityScopedResource];
    if (copyErr) { finish(copyErr); return; }

    void (^submit)(NSString *) = ^(NSString *path) {
        NSError *e = nil;
        [self submitPath:path metadata:meta error:&e];
        finish(e);
    };

    if ([ext isEqualToString:@"mp3"]) {
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSString *tagged = [dir stringByAppendingPathComponent:[base stringByAppendingString:@"-t.mp3"]];
            NSError *e = nil;
            if ([MSID3Writer writeTags:meta artwork:artwork toMP3:staged output:tagged error:&e]) {
                [NSFileManager.defaultManager removeItemAtPath:staged error:nil];
                submit(tagged);
            } else {
                submit(staged);   // still import, just with the original tags
            }
        });
    } else if ([ext isEqualToString:@"m4a"]) {
        NSURL *tagged = [NSURL fileURLWithPath:[dir stringByAppendingPathComponent:[base stringByAppendingString:@"-t.m4a"]]];
        [self writeM4ATags:meta artwork:artwork from:[NSURL fileURLWithPath:staged] to:tagged completion:^(NSError *e) {
            if (!e) {
                [NSFileManager.defaultManager removeItemAtPath:staged error:nil];
                submit(tagged.path);
            } else {
                submit(staged);
            }
        }];
    } else {
        submit(staged);
    }
}

static void MSSetKV(id obj, NSString *key, id value) {
    if (!obj || !value) return;
    @try { [obj setValue:value forKey:key]; } @catch (__unused NSException *e) {}
}

// StoreServices download-queue import: build SSDownloadMetadata with a local primaryAssetURL,
// wrap it in an SSDownload, and add it to an SSDownloadQueue. itunesstored moves it into the library.
+ (BOOL)submitPath:(NSString *)path metadata:(NSDictionary *)meta error:(NSError **)error {
    [self loadStoreServices];
    Class MetaC = NSClassFromString(@"SSDownloadMetadata");
    Class DlC = NSClassFromString(@"SSDownload");
    Class QueueC = NSClassFromString(@"SSDownloadQueue");

    id md = nil;
    SEL initKind = NSSelectorFromString(@"initWithKind:");
    SEL initDict = NSSelectorFromString(@"initWithDictionary:");
    if ([MetaC instancesRespondToSelector:initKind]) {
        md = ((id (*)(id, SEL, id))objc_msgSend)([MetaC alloc], initKind, @"song");
    } else if ([MetaC instancesRespondToSelector:initDict]) {
        md = ((id (*)(id, SEL, id))objc_msgSend)([MetaC alloc], initDict, @{});
        MSSetKV(md, @"kind", @"song");
    }
    if (!md) { if (error) *error = MSError(@"Couldn't create import metadata."); return NO; }

    SEL setURL = NSSelectorFromString(@"setPrimaryAssetURL:");
    if (![md respondsToSelector:setURL]) { if (error) *error = MSError(@"Import API changed on this iOS version."); return NO; }
    ((void (*)(id, SEL, id))objc_msgSend)(md, setURL, [NSURL fileURLWithPath:path]);

    MSSetKV(md, @"title", meta[@"title"]);
    MSSetKV(md, @"artistName", meta[@"artist"]);
    MSSetKV(md, @"collectionName", meta[@"album"]);
    MSSetKV(md, @"genre", meta[@"genre"]);
    MSSetKV(md, @"releaseYear", meta[@"year"]);
    MSSetKV(md, @"durationInMilliseconds", meta[@"durationMs"]);
    MSSetKV(md, @"purchaseDate", [NSDate date]);

    SEL initMeta = NSSelectorFromString(@"initWithDownloadMetadata:");
    if (![DlC instancesRespondToSelector:initMeta]) { if (error) *error = MSError(@"Import API changed on this iOS version."); return NO; }
    id dl = ((id (*)(id, SEL, id))objc_msgSend)([DlC alloc], initMeta, md);

    SEL kindsSel = NSSelectorFromString(@"mediaDownloadKinds");
    id kinds = [QueueC respondsToSelector:kindsSel] ? ((id (*)(id, SEL))objc_msgSend)(QueueC, kindsSel) : [NSSet setWithObject:@"song"];
    SEL initKinds = NSSelectorFromString(@"initWithDownloadKinds:");
    id queue = ((id (*)(id, SEL, id))objc_msgSend)([QueueC alloc], initKinds, kinds);

    SEL addSel = NSSelectorFromString(@"addDownload:");
    if (!queue || ![queue respondsToSelector:addSel]) { if (error) *error = MSError(@"Couldn't reach the import queue."); return NO; }
    BOOL ok = ((BOOL (*)(id, SEL, id))objc_msgSend)(queue, addSel, dl);

    @synchronized (gLiveQueues) {
        [gLiveQueues addObject:queue];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 60 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            @synchronized (gLiveQueues) { [gLiveQueues removeObject:queue]; }
        });
    }
    if (!ok && error) *error = MSError(@"The import queue rejected this file.");
    return ok;
}

@end

#pragma mark - Coordinator

@interface MSImportCoordinator () <UIDocumentPickerDelegate>
@property (nonatomic, weak) UIViewController *presenter;
@property (nonatomic, strong) NSMutableArray<NSURL *> *pending;
@property (nonatomic) NSInteger imported, failed;
@property (nonatomic) BOOL skipEditor;
@end

@implementation MSImportCoordinator

+ (instancetype)shared {
    static MSImportCoordinator *c;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ c = [MSImportCoordinator new]; });
    return c;
}

- (void)presentPickerFromViewController:(UIViewController *)vc {
    NSMutableArray *types = [NSMutableArray arrayWithObject:UTTypeAudio];
    for (NSString *ext in [MSImporter supportedExtensions]) {
        UTType *t = [UTType typeWithFilenameExtension:ext];
        if (t) [types addObject:t];
    }
    UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:types asCopy:YES];
    picker.allowsMultipleSelection = YES;
    picker.delegate = self;
    self.presenter = vc;
    [vc presentViewController:picker animated:YES completion:nil];
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    UIViewController *vc = self.presenter ?: [MSToast topViewController];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self importURLs:urls fromViewController:vc];
    });
}

- (void)importURLs:(NSArray<NSURL *> *)urls fromViewController:(UIViewController *)vc {
    if (!urls.count) return;
    self.presenter = vc;
    self.pending = [urls mutableCopy];
    self.imported = self.failed = 0;
    self.skipEditor = NO;
    [self next];
}

- (void)next {
    if (!self.pending.count) {
        NSString *msg = self.failed
            ? [NSString stringWithFormat:@"Imported %ld, %ld failed", (long)self.imported, (long)self.failed]
            : [NSString stringWithFormat:@"Imported %ld song%@. It may take a few seconds to appear in Library.", (long)self.imported, self.imported == 1 ? @"" : @"s"];
        if (self.imported || self.failed) [MSToast show:msg symbol:self.failed ? @"exclamationmark.triangle.fill" : @"checkmark.circle.fill"];
        return;
    }
    NSURL *url = self.pending.firstObject;
    [self.pending removeObjectAtIndex:0];

    [MSImporter readMetadataFromURL:url completion:^(NSMutableDictionary *meta, UIImage *art) {
        if (self.skipEditor) { [self doImport:url meta:meta art:art]; return; }

        MSTagEditorViewController *ed = [[MSTagEditorViewController alloc] initWithURL:url metadata:meta artwork:art remaining:self.pending.count];
        __weak typeof(self) weakSelf = self;
        ed.onFinish = ^(MSTagEditorResult result, NSDictionary *m, UIImage *a) {
            switch (result) {
                case MSTagEditorResultImport: [weakSelf doImport:url meta:m art:a]; break;
                case MSTagEditorResultImportAll: weakSelf.skipEditor = YES; [weakSelf doImport:url meta:m art:a]; break;
                case MSTagEditorResultSkip: [weakSelf next]; break;
                case MSTagEditorResultCancel: [weakSelf.pending removeAllObjects]; [weakSelf next]; break;
            }
        };
        UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:ed];
        nav.modalPresentationStyle = UIModalPresentationFormSheet;
        UIViewController *host = self.presenter.view.window ? self.presenter : [MSToast topViewController];
        while (host.presentedViewController) host = host.presentedViewController;
        [host presentViewController:nav animated:YES completion:nil];
    }];
}

- (void)doImport:(NSURL *)url meta:(NSDictionary *)meta art:(UIImage *)art {
    [MSImporter importFileAtURL:url metadata:meta artwork:art completion:^(NSError *error) {
        if (error) {
            self.failed++;
            [MSToast show:[NSString stringWithFormat:@"%@: %@", meta[@"title"] ?: url.lastPathComponent, error.localizedDescription]
                   symbol:@"exclamationmark.triangle.fill"];
        } else {
            self.imported++;
        }
        [self next];
    }];
}

@end
