#import "MSLyrics.h"
#import "MSPrefs.h"
#import "MSTheme.h"
#import "MSNowPlaying.h"
#import "MSBackdrop.h"
#import "MSMediaRemote.h"
#import "MSLyricsOnline.h"
#import "MSFeatureCheck.h"
#import <AVFoundation/AVFoundation.h>
#import <notify.h>

@implementation MSLyricLine
@end

@implementation MSLyrics

#pragma mark - Parsing

// [mm:ss], [mm:ss.xx], [mm:ss:xx], several tags per line, plus [offset:±ms]. Other [tag:…] lines are skipped.
+ (NSArray<MSLyricLine *> *)parseLRC:(NSString *)text synced:(BOOL *)synced {
    NSRegularExpression *tagRE = [NSRegularExpression regularExpressionWithPattern:@"\\[(\\d{1,3}):(\\d{1,2})(?:[.:](\\d{1,3}))?\\]" options:0 error:nil];
    NSRegularExpression *offRE = [NSRegularExpression regularExpressionWithPattern:@"^\\[offset:\\s*([+-]?\\d+)\\]" options:NSRegularExpressionCaseInsensitive error:nil];
    NSRegularExpression *metaRE = [NSRegularExpression regularExpressionWithPattern:@"^\\[[a-zA-Z]+:.*\\]\\s*$" options:0 error:nil];
    double offset = 0;
    NSMutableArray<MSLyricLine *> *timed = [NSMutableArray array];
    NSMutableArray<MSLyricLine *> *plain = [NSMutableArray array];

    NSString *normalized = [[text stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"] stringByReplacingOccurrencesOfString:@"\r" withString:@"\n"];
    for (NSString *raw in [normalized componentsSeparatedByString:@"\n"]) {
        NSString *line = [raw stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        NSRange all = NSMakeRange(0, line.length);
        NSTextCheckingResult *off = [offRE firstMatchInString:line options:0 range:all];
        if (off) { offset = [[line substringWithRange:[off rangeAtIndex:1]] doubleValue] / 1000.0; continue; }

        NSArray<NSTextCheckingResult *> *tags = [tagRE matchesInString:line options:0 range:all];
        if (tags.count && tags.firstObject.range.location == 0) {
            NSTextCheckingResult *last = tags.lastObject;
            NSString *body = [[line substringFromIndex:NSMaxRange(last.range)] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
            for (NSTextCheckingResult *t in tags) {
                double m = [[line substringWithRange:[t rangeAtIndex:1]] doubleValue];
                double s = [[line substringWithRange:[t rangeAtIndex:2]] doubleValue];
                double frac = 0;
                if ([t rangeAtIndex:3].location != NSNotFound) {
                    NSString *f = [line substringWithRange:[t rangeAtIndex:3]];
                    frac = f.doubleValue / pow(10, f.length);
                }
                MSLyricLine *l = [MSLyricLine new];
                l.time = m * 60 + s + frac;
                l.text = body;
                [timed addObject:l];
            }
            continue;
        }
        if ([metaRE firstMatchInString:line options:0 range:all]) continue;
        MSLyricLine *l = [MSLyricLine new];
        l.time = -1;
        l.text = line;
        [plain addObject:l];
    }

    if (timed.count >= 3) {
        if (synced) *synced = YES;
        for (MSLyricLine *l in timed) l.time = MAX(0, l.time - offset);
        return [timed sortedArrayUsingComparator:^NSComparisonResult(MSLyricLine *a, MSLyricLine *b) {
            return a.time < b.time ? NSOrderedAscending : a.time > b.time ? NSOrderedDescending : NSOrderedSame;
        }];
    }
    if (synced) *synced = NO;
    // trim leading/trailing blank lines
    while (plain.count && !plain.firstObject.text.length) [plain removeObjectAtIndex:0];
    while (plain.count && !plain.lastObject.text.length) [plain removeLastObject];
    return plain;
}

// ID3v2 SYLT: encoding(1) language(3) timestampFormat(1) contentType(1) descriptor\0 { text\0 time(4, big-endian) }*
+ (NSArray<MSLyricLine *> *)parseSYLT:(NSData *)data {
    const uint8_t *b = data.bytes;
    NSUInteger n = data.length;
    if (n < 7) return nil;
    uint8_t enc = b[0];
    uint8_t format = b[4];   // 2 = milliseconds, 1 = MPEG frames (rare; treated as ms)
    BOOL wide = (enc == 1 || enc == 2);
    __block NSUInteger i = 6;

    NSString *(^readString)(void) = ^NSString *{
        NSUInteger start = i;
        if (wide) {
            while (i + 1 < n && !(b[i] == 0 && b[i + 1] == 0)) i += 2;
            NSData *d = [NSData dataWithBytes:b + start length:i - start];
            i += 2;
            NSStringEncoding e = enc == 1 ? NSUTF16StringEncoding : NSUTF16BigEndianStringEncoding;
            if (enc == 1 && d.length >= 2 && !((b[start] == 0xFF && b[start + 1] == 0xFE) || (b[start] == 0xFE && b[start + 1] == 0xFF))) e = NSUTF16LittleEndianStringEncoding;
            return [[NSString alloc] initWithData:d encoding:e] ?: @"";
        }
        while (i < n && b[i] != 0) i++;
        NSData *d = [NSData dataWithBytes:b + start length:i - start];
        i += 1;
        return [[NSString alloc] initWithData:d encoding:enc == 3 ? NSUTF8StringEncoding : NSISOLatin1StringEncoding] ?: @"";
    };

    (void)readString();   // content descriptor
    NSMutableArray<MSLyricLine *> *out = [NSMutableArray array];
    while (i < n) {
        NSString *t = readString();
        if (i + 4 > n) break;
        uint32_t ts = ((uint32_t)b[i] << 24) | ((uint32_t)b[i + 1] << 16) | ((uint32_t)b[i + 2] << 8) | b[i + 3];
        i += 4;
        MSLyricLine *l = [MSLyricLine new];
        l.time = ts / 1000.0;
        l.text = [t stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        [out addObject:l];
    }
    (void)format;
    return out.count >= 3 ? out : nil;
}

#pragma mark - Loading

+ (void)loadForItem:(MPMediaItem *)item completion:(void (^)(NSArray<MSLyricLine *> *, BOOL, NSString *))completion {
    void (^finish)(NSArray *, BOOL, NSString *) = ^(NSArray *l, BOOL s, NSString *src) {
        dispatch_async(dispatch_get_main_queue(), ^{ completion(l.count ? l : nil, s, src); });
    };
    if (!item) { finish(nil, NO, nil); return; }
    NSString *libraryLyrics = item.lyrics;
    NSURL *url = item.assetURL;

    void (^fromLibrary)(void) = ^{
        if (libraryLyrics.length) {
            BOOL synced = NO;
            NSArray *lines = [self parseLRC:libraryLyrics synced:&synced];
            finish(lines, synced, @"library");
        } else {
            finish(nil, NO, nil);
        }
    };
    if (!url) { fromLibrary(); return; }

    AVURLAsset *asset = [AVURLAsset URLAssetWithURL:url options:nil];
    [asset loadValuesAsynchronouslyForKeys:@[@"metadata", @"availableMetadataFormats", @"lyrics"] completionHandler:^{
        NSMutableArray<AVMetadataItem *> *items = [NSMutableArray arrayWithArray:asset.metadata ?: @[]];
        for (AVMetadataFormat f in asset.availableMetadataFormats) [items addObjectsFromArray:[asset metadataForFormat:f] ?: @[]];

        // 1. SYLT
        for (AVMetadataItem *m in items) {
            NSString *ident = m.identifier;
            BOOL sylt = [ident isEqualToString:AVMetadataIdentifierID3MetadataSynchronizedLyric] ||
                        [[m.key description] isEqualToString:@"SYLT"];
            if (sylt && m.dataValue) {
                NSArray *lines = [self parseSYLT:m.dataValue];
                if (lines) { finish(lines, YES, @"file"); return; }
            }
        }
        // 2. USLT / ©lyr / AVAsset.lyrics
        NSString *text = asset.lyrics;
        if (!text.length) {
            for (AVMetadataItem *m in items) {
                NSString *ident = m.identifier;
                if (([ident isEqualToString:AVMetadataIdentifierID3MetadataUnsynchronizedLyric] ||
                     [ident isEqualToString:AVMetadataIdentifieriTunesMetadataLyrics] ||
                     [[m.key description] isEqualToString:@"USLT"]) && m.stringValue.length) {
                    text = m.stringValue;
                    break;
                }
            }
        }
        if (text.length) {
            BOOL synced = NO;
            NSArray *lines = [self parseLRC:text synced:&synced];
            // Prefer the library copy if it's synced and the file's isn't.
            if (!synced && libraryLyrics.length) {
                BOOL libSynced = NO;
                NSArray *lib = [self parseLRC:libraryLyrics synced:&libSynced];
                if (libSynced) { finish(lib, YES, @"library"); return; }
            }
            finish(lines, synced, @"file");
            return;
        }
        // 3. Library lyrics field
        fromLibrary();
    }];
}

@end

#pragma mark - Store (one lookup per song)

NSString *const MSLyricsStoreChanged = @"MSLyricsStoreChanged";

@interface MSLyricsStore ()
@property (nonatomic, readwrite, copy) NSString *trackKey;
@property (nonatomic, readwrite) MSLyricsState state;
@property (nonatomic, readwrite, copy) NSArray<MSLyricLine *> *lines;
@property (nonatomic, readwrite) BOOL synced;
@property (nonatomic, readwrite, copy) NSString *source;
@property (nonatomic) NSUInteger generation;      // bumped on every song change: late answers are dropped
@property (nonatomic) BOOL triedItem, onlineInFlight;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSDictionary *> *cache;
@property (nonatomic, strong) NSMutableArray<NSString *> *cacheOrder;
@property (nonatomic, copy) NSString *title, *artist;
@end

static NSString *MSSongKey(NSString *title, NSString *artist) {
    if (!title.length) return nil;
    return [NSString stringWithFormat:@"%@|%@", title.lowercaseString, (artist ?: @"").lowercaseString];
}

void MSForgetSpringBoardSong(void);

@implementation MSLyricsStore

+ (instancetype)shared {
    static MSLyricsStore *s;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [MSLyricsStore new]; s.cache = [NSMutableDictionary dictionary]; s.cacheOrder = [NSMutableArray array]; });
    return s;
}

+ (void)start {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        MSLyricsStore *st = [self shared];
        NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
        [nc addObserver:st selector:@selector(songChanged) name:MS_TRACK_CHANGED object:nil];
        [nc addObserver:st selector:@selector(songChangedQuiet) name:MSNowPlayingChanged object:nil];   // fires often: no screen search
        // Never MPMusicPlayerController.systemMusicPlayer here: inside Music it deadlocks the main thread.
        int token;
        notify_register_dispatch("com.musicstuff/np-now", &token, dispatch_get_main_queue(), ^(int t) { MSForgetSpringBoardSong(); [st songChangedLookingAtScreen:NO]; });
        // Safety net: some song changes reach none of the above.
        [NSTimer scheduledTimerWithTimeInterval:2.5 repeats:YES block:^(NSTimer *t) { [st songChangedLookingAtScreen:NO]; }];
        [st songChanged];
    });
}

- (void)post { [NSNotificationCenter.defaultCenter postNotificationName:MSLyricsStoreChanged object:self]; }

// Called often (several notifications + a timer): does nothing unless the song really changed.
- (void)songChanged { [self songChangedLookingAtScreen:YES]; }
- (void)songChangedQuiet { [self songChangedLookingAtScreen:NO]; }
- (void)songChangedLookingAtScreen:(BOOL)screen {
    NSDictionary *song = [MSNowPlaying currentSongLookingAtScreen:screen];
    NSString *key = MSSongKey(song[@"title"], song[@"artist"]);
    if (!key.length) return;   // can't tell what's playing right now: keep what we have
    if (![key isEqualToString:self.trackKey ?: @""]) {
        [self resetForKey:key title:song[@"title"] artist:song[@"artist"]];
        MSFeatureReport(@"Lyrics: song detected", YES, [NSString stringWithFormat:@"%@ — %@ (via %@)", song[@"title"], song[@"artist"] ?: @"?", song[@"via"] ?: @"?"]);
        if (self.state != MSLyricsIdle || !MSP.lyricsEnabled) return;
        // Give the library lookup a moment so stored lyrics win over a network request.
        NSUInteger gen = self.generation;
        MSAfter(0.6, ^{ if (gen == self.generation && self.state == MSLyricsIdle) [self loadNowWithTitle:nil artist:nil]; });
        return;
    }
    // Same song, library item just found: stored lyrics beat online ones.
    MPMediaItem *item = [MSNowPlaying currentLibraryItem];
    if (item && !self.triedItem && self.state != MSLyricsIdle && ![self.source isEqualToString:@"file"] && ![self.source isEqualToString:@"library"]
        && [MSSongKey(item.title, item.artist) isEqualToString:key]) {
        self.triedItem = YES;
        NSUInteger gen = self.generation;
        [MSLyrics loadForItem:item completion:^(NSArray<MSLyricLine *> *lines, BOOL synced, NSString *source) {
            if (gen != self.generation || !lines.count) return;
            if (self.synced && !synced) return;   // keep synced online lyrics over plain stored text
            [self finish:lines synced:synced source:source];
        }];
    }
}

- (void)resetForKey:(NSString *)key title:(NSString *)title artist:(NSString *)artist {
    self.generation++;
    self.trackKey = key;
    self.title = title; self.artist = artist;
    self.lines = nil; self.synced = NO; self.source = nil;
    self.triedItem = NO; self.onlineInFlight = NO;
    NSDictionary *c = self.cache[key];
    if (c) {
        self.lines = c[@"lines"]; self.synced = [c[@"synced"] boolValue]; self.source = c[@"source"];
        self.state = self.lines.count ? MSLyricsReady : MSLyricsNone;
    } else {
        self.state = MSLyricsIdle;
    }
    [self post];
    [self share];
}

- (void)loadNowWithTitle:(NSString *)hintTitle artist:(NSString *)hintArtist {
    NSDictionary *song = [MSNowPlaying currentSong];
    NSString *title = [song[@"title"] length] ? song[@"title"] : hintTitle;
    NSString *artist = [song[@"artist"] length] ? song[@"artist"] : hintArtist;
    NSString *key = MSSongKey(title, artist);
    if (!key) {
        MSFeatureReport(@"Lyrics: song detected", NO, @"No song title from MediaRemote, the music player or the screen");
        [self finish:nil synced:NO source:nil];   // not cached: no key
        return;
    }
    if (![key isEqualToString:self.trackKey ?: @""]) [self resetForKey:key title:title artist:artist];
    if (self.state != MSLyricsIdle) return;
    self.state = MSLyricsLoading;
    [self post];
    NSUInteger gen = self.generation;
    MPMediaItem *item = [MSNowPlaying currentLibraryItem];
    if (item && ![MSSongKey(item.title, item.artist) isEqualToString:key]) item = nil;   // still the previous song's
    self.triedItem = item != nil;
    NSString *album = song[@"album"];
    double duration = [song[@"duration"] doubleValue];
    [MSLyrics loadForItem:item completion:^(NSArray<MSLyricLine *> *lines, BOOL synced, NSString *source) {
        if (gen != self.generation) return;
        // A song without stored lyrics isn't a problem (online lyrics take over): the lookup worked either way.
        MSFeatureReport(@"Stored lyrics", YES,
                        lines.count ? [NSString stringWithFormat:@"%@ lyrics from the %@", synced ? @"Synced" : @"Plain", source]
                                    : (item ? @"No lyrics stored in this song's file or library entry" : @"Song not in the library (or not found yet)"));
        if (lines.count) { [self finish:lines synced:synced source:source]; return; }
        if (!MSP.lyricsOnline) { [self finish:nil synced:NO source:nil]; return; }
        self.onlineInFlight = YES;
        MSFeatureReport(@"Online lyrics (LRCLIB)", YES, [NSString stringWithFormat:@"Searching: %@ — %@", title, artist ?: @"?"]);
        [MSLyricsOnline fetchForTitle:title artist:artist album:album durationSec:duration completion:^(NSArray<MSLyricLine *> *online, BOOL onlineSynced) {
            if (gen != self.generation) return;
            self.onlineInFlight = NO;
            if (self.state == MSLyricsReady && ([self.source isEqualToString:@"file"] || [self.source isEqualToString:@"library"])) return;
            if (!online.count) MSFeatureReport(@"Online lyrics (LRCLIB)", YES, [NSString stringWithFormat:@"Nothing on LRCLIB for %@ — %@", title, artist ?: @"?"]);
            [self finish:online synced:onlineSynced source:online.count ? @"LRCLIB" : nil];
        }];
    }];
}

- (void)finish:(NSArray<MSLyricLine *> *)lines synced:(BOOL)synced source:(NSString *)source {
    self.lines = lines.count ? lines : nil;
    self.synced = lines.count && synced;
    self.source = source;
    self.state = lines.count ? MSLyricsReady : MSLyricsNone;
    if (self.trackKey && lines.count) {
        self.cache[self.trackKey] = @{@"lines": self.lines ?: @[], @"synced": @(self.synced), @"source": source ?: @""};
        [self.cacheOrder removeObject:self.trackKey];
        [self.cacheOrder addObject:self.trackKey];
        while (self.cacheOrder.count > 60) { [self.cache removeObjectForKey:self.cacheOrder.firstObject]; [self.cacheOrder removeObjectAtIndex:0]; }
    }
    [self post];
    [self share];
}

// Synced lines for SpringBoard (lock screen line). It reads Music's container; Music can't write elsewhere.
- (void)share {
    NSMutableDictionary *d = [NSMutableDictionary dictionary];
    d[@"key"] = self.trackKey ?: @"";
    d[@"title"] = self.title ?: @"";
    d[@"artist"] = self.artist ?: @"";
    if (self.synced && self.lines.count) {
        NSMutableArray *times = [NSMutableArray array], *texts = [NSMutableArray array];
        for (MSLyricLine *l in self.lines) { [times addObject:@(l.time)]; [texts addObject:l.text ?: @""]; }
        d[@"times"] = times;
        d[@"texts"] = texts;
    }
    NSURL *u = [MSPrefs dataFileURL:@"lyrics-now.plist"];
    [d writeToURL:u atomically:YES];
    notify_post("com.musicstuff/lyrics-now");
}

@end

#pragma mark - Viewer

@interface MSLyricsViewController () <UITableViewDataSource, UITableViewDelegate>
@property (nonatomic, strong) NSArray<MSLyricLine *> *lines;
@property (nonatomic) BOOL synced;
@property (nonatomic, copy) NSString *songTitle, *songArtist;
@property (nonatomic, strong) UITableView *table;
@property (nonatomic, strong) NSTimer *timer;
@property (nonatomic) NSInteger current;
@property (nonatomic) BOOL userScrolling;
@property (nonatomic) CFAbsoluteTime lastUserScroll;
@end

@implementation MSLyricsViewController

- (instancetype)initWithLines:(NSArray<MSLyricLine *> *)lines synced:(BOOL)synced title:(NSString *)title artist:(NSString *)artist {
    if ((self = [super init])) {
        _lines = lines; _synced = synced; _songTitle = title; _songArtist = artist; _current = -1;
        self.modalPresentationStyle = UIModalPresentationOverFullScreen;
        self.modalTransitionStyle = UIModalTransitionStyleCrossDissolve;
    }
    return self;
}

- (CGFloat)fontSize {
    NSString *s = MSP.lyricsSize;
    return [s isEqualToString:@"small"] ? 22 : [s isEqualToString:@"large"] ? 34 : 28;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.blackColor;
    self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    MSInstallBackdrop(self.view, @"artwork");

    UILabel *title = [UILabel new];
    title.text = self.songTitle;
    title.font = [UIFont systemFontOfSize:17 weight:UIFontWeightBold];
    title.textColor = UIColor.whiteColor;
    UILabel *artist = [UILabel new];
    artist.text = [NSString stringWithFormat:@"%@%@", self.songArtist ?: @"", self.synced ? @"" : @"  ·  not synced"];
    artist.font = [UIFont systemFontOfSize:15 weight:UIFontWeightMedium];
    artist.textColor = [UIColor colorWithWhite:1 alpha:0.6];
    UIStackView *head = [[UIStackView alloc] initWithArrangedSubviews:@[title, artist]];
    head.axis = UILayoutConstraintAxisVertical;
    head.spacing = 2;
    head.translatesAutoresizingMaskIntoConstraints = NO;

    UIButton *close = [UIButton systemButtonWithImage:[UIImage systemImageNamed:@"xmark.circle.fill"
        withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:28]] target:self action:@selector(close)];
    close.tintColor = [UIColor colorWithWhite:1 alpha:0.7];
    close.translatesAutoresizingMaskIntoConstraints = NO;
    close.accessibilityLabel = @"Close Lyrics";

    self.table = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStylePlain];
    self.table.translatesAutoresizingMaskIntoConstraints = NO;
    self.table.backgroundColor = UIColor.clearColor;
    self.table.separatorStyle = UITableViewCellSeparatorStyleNone;
    self.table.dataSource = self;
    self.table.delegate = self;
    self.table.showsVerticalScrollIndicator = NO;
    self.table.contentInset = UIEdgeInsetsMake(40, 0, 300, 0);
    [self.view addSubview:self.table];
    [self.view addSubview:head];
    [self.view addSubview:close];

    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [head.topAnchor constraintEqualToAnchor:safe.topAnchor constant:12],
        [head.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:24],
        [head.trailingAnchor constraintLessThanOrEqualToAnchor:close.leadingAnchor constant:-12],
        [close.centerYAnchor constraintEqualToAnchor:head.centerYAnchor],
        [close.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-16],
        [self.table.topAnchor constraintEqualToAnchor:head.bottomAnchor constant:8],
        [self.table.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.table.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [self.table.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
    ]];

    UISwipeGestureRecognizer *down = [[UISwipeGestureRecognizer alloc] initWithTarget:self action:@selector(close)];
    down.direction = UISwipeGestureRecognizerDirectionDown;
    [head addGestureRecognizer:down];
    head.userInteractionEnabled = YES;
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    if (MSP.lyricsKeepAwake) UIApplication.sharedApplication.idleTimerDisabled = YES;
    if (self.synced) {
        __weak typeof(self) weakSelf = self;
        self.timer = [NSTimer scheduledTimerWithTimeInterval:0.2 repeats:YES block:^(NSTimer *t) { [weakSelf tick]; }];
        [self tick];
    }
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [self.timer invalidate];
    UIApplication.sharedApplication.idleTimerDisabled = NO;
}

- (void)close {
    void (^d)(void) = self.onDismiss;
    [self dismissViewControllerAnimated:YES completion:^{ if (d) d(); }];
}

// Shown in a dedicated window so it always appears over Music, no matter what Music is presenting.
static UIWindow *gLyricsWindow;
+ (void)showLines:(NSArray<MSLyricLine *> *)lines synced:(BOOL)synced title:(NSString *)title artist:(NSString *)artist {
    if (!lines.count) return;
    UIWindowScene *scene = nil;
    for (UIScene *s in UIApplication.sharedApplication.connectedScenes)
        if ([s isKindOfClass:UIWindowScene.class] && s.activationState == UISceneActivationStateForegroundActive) { scene = (UIWindowScene *)s; break; }
    UIWindow *w = scene ? [[UIWindow alloc] initWithWindowScene:scene] : [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
    w.windowLevel = UIWindowLevelAlert + 1;
    w.backgroundColor = UIColor.clearColor;
    UIViewController *root = [UIViewController new];
    root.view.backgroundColor = UIColor.clearColor;
    w.rootViewController = root;
    w.hidden = NO;
    gLyricsWindow = w;   // keep alive

    MSLyricsViewController *vc = [[MSLyricsViewController alloc] initWithLines:lines synced:synced title:title artist:artist];
    vc.onDismiss = ^{ gLyricsWindow.hidden = YES; gLyricsWindow = nil; };
    [root presentViewController:vc animated:YES completion:nil];
}

- (void)tick {
    double t = [MSNowPlaying currentElapsed] + 0.15;   // small lead so lines don't feel late
    NSInteger idx = -1;
    for (NSInteger i = 0; i < (NSInteger)self.lines.count; i++) {
        if (self.lines[i].time <= t) idx = i; else break;
    }
    if (idx == self.current) return;
    NSInteger old = self.current;
    self.current = idx;
    NSMutableArray *reload = [NSMutableArray array];
    if (old >= 0) [reload addObject:[NSIndexPath indexPathForRow:old inSection:0]];
    if (idx >= 0) [reload addObject:[NSIndexPath indexPathForRow:idx inSection:0]];
    [UIView performWithoutAnimation:^{ [self.table reloadRowsAtIndexPaths:reload withRowAnimation:UITableViewRowAnimationNone]; }];
    // Follow along unless the user scrolled in the last 3 seconds.
    if (idx >= 0 && CFAbsoluteTimeGetCurrent() - self.lastUserScroll > 3) {
        [self.table scrollToRowAtIndexPath:[NSIndexPath indexPathForRow:idx inSection:0] atScrollPosition:UITableViewScrollPositionMiddle animated:YES];
    }
}

- (void)scrollViewWillBeginDragging:(UIScrollView *)s { self.lastUserScroll = CFAbsoluteTimeGetCurrent(); }
- (void)scrollViewDidEndDragging:(UIScrollView *)s willDecelerate:(BOOL)d { self.lastUserScroll = CFAbsoluteTimeGetCurrent(); }

- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s { return self.lines.count; }

- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
    UITableViewCell *c = [tv dequeueReusableCellWithIdentifier:@"l"] ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"l"];
    c.backgroundColor = UIColor.clearColor;
    c.selectionStyle = UITableViewCellSelectionStyleNone;
    c.textLabel.numberOfLines = 0;
    MSLyricLine *l = self.lines[ip.row];
    c.textLabel.text = l.text.length ? l.text : @"♪";
    // Same look as the in-player panel (and Music's own lyrics).
    BOOL now = !self.synced || ip.row == self.current;
    CGFloat size = self.fontSize;
    c.textLabel.font = [UIFont systemFontOfSize:size weight:UIFontWeightBold];
    c.textLabel.textColor = [UIColor colorWithWhite:1 alpha:now ? 1 : 0.32];
    c.indentationLevel = 0;
    c.layoutMargins = UIEdgeInsetsMake(8, 24, 8, 24);
    return c;
}

// Tap a synced line to jump to it.
- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip {
    if (!self.synced) return;
    [MSNowPlaying seekTo:self.lines[ip.row].time];
    self.lastUserScroll = 0;
}

@end

#pragma mark - In-player panel (looks like Music's own lyrics view)

@interface MSLyricsPanel () <UITableViewDataSource, UITableViewDelegate>
@property (nonatomic, strong) NSArray<MSLyricLine *> *lines;
@property (nonatomic) BOOL synced;
@property (nonatomic, strong) UITableView *table;
@property (nonatomic, strong) NSTimer *timer;
@property (nonatomic) NSInteger current;
@property (nonatomic) CFAbsoluteTime lastUserScroll;
@property (nonatomic, strong) NSArray<UIView *> *dimmed;   // Music's cover + title, faded out while we show
@property (nonatomic, copy) NSString *trackKey;
@property (nonatomic) CGSize coverSize;                    // the cover's size when we opened
@property (nonatomic) BOOL closing;
@end

static __weak MSLyricsPanel *gPanel;
static NSString *gReopenKey;   // lyrics were open when the song changed: reopen once the new ones arrive

@implementation MSLyricsPanel

+ (BOOL)isShowing { return gPanel.superview != nil && !gPanel.closing; }
+ (void)dismiss { gReopenKey = nil; [gPanel close]; }
+ (NSString *)pendingReopenKey { return gReopenKey; }
+ (void)clearPendingReopen { gReopenKey = nil; }

static CGFloat MSPanelFont(void) {
    NSString *s = MSP.lyricsSize;
    return [s isEqualToString:@"small"] ? 24 : [s isEqualToString:@"large"] ? 34 : 29;
}

// `root`: Now Playing's controls view. The panel covers the cover + title area, down to the progress bar.
+ (void)showLines:(NSArray<MSLyricLine *> *)lines synced:(BOOL)synced inRoot:(UIView *)root {
    [gPanel close];
    gReopenKey = nil;
    if (!lines.count || !root || !root.window) return;
    if (lines != [MSLyricsStore shared].lines) return;   // only ever the current song's lyrics
    __block UIView *time = nil, *cover = nil, *header = nil;
    MSWalk(root, 800, ^BOOL(UIView *v) {
        NSString *n = MSClassName(v);
        if (!time && [n containsString:@"playertimecontrol"]) time = v;
        if ([n containsString:@"nowplayingcontentview"] && !v.hidden && (!cover || v.bounds.size.width > cover.bounds.size.width)) cover = v;
        if (!header && [v isKindOfClass:NSClassFromString(@"MPUMarqueeView")]) {
            UIView *h = v;
            for (UIView *p = v.superview; p && p != root && p.bounds.size.height < 120; p = p.superview) h = p;
            header = h;
        }
        return YES;
    });
    CGFloat top = root.safeAreaInsets.top + 24;
    CGFloat bottom = time ? [time convertRect:time.bounds toView:root].origin.y - 8 : root.bounds.size.height * 0.62;
    if (bottom - top < 150) bottom = root.bounds.size.height * 0.62;

    MSLyricsPanel *p = [[MSLyricsPanel alloc] initWithFrame:CGRectMake(0, top, root.bounds.size.width, bottom - top)];
    p.lines = lines;
    p.synced = synced;
    p.current = -1;
    p.trackKey = [MSLyricsStore shared].trackKey;
    p.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    [p build];
    [root addSubview:p];
    gPanel = p;

    NSMutableArray *dim = [NSMutableArray array];
    for (UIView *v in @[cover ?: (id)NSNull.null, header ?: (id)NSNull.null]) if ([v isKindOfClass:UIView.class]) [dim addObject:v];
    p.dimmed = dim;
    p.coverSize = cover ? [cover convertRect:cover.bounds toView:root].size : CGSizeZero;
    p.alpha = 0;
    p.transform = CGAffineTransformMakeTranslation(0, 24);
    [UIView animateWithDuration:0.4 delay:0 usingSpringWithDamping:0.9 initialSpringVelocity:0 options:0 animations:^{
        p.alpha = 1;
        p.transform = CGAffineTransformIdentity;
        for (UIView *v in dim) v.alpha = 0;
    } completion:nil];
    if (MSP.lyricsKeepAwake) UIApplication.sharedApplication.idleTimerDisabled = YES;
}

- (void)build {
    self.clipsToBounds = YES;
    self.table = [[UITableView alloc] initWithFrame:self.bounds style:UITableViewStylePlain];
    self.table.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.table.backgroundColor = UIColor.clearColor;
    self.table.separatorStyle = UITableViewCellSeparatorStyleNone;
    self.table.showsVerticalScrollIndicator = NO;
    self.table.dataSource = self;
    self.table.delegate = self;
    self.table.contentInset = UIEdgeInsetsMake(self.bounds.size.height * 0.3, 0, self.bounds.size.height * 0.6, 0);
    [self addSubview:self.table];
    // Soft fade at the top and bottom edges, like Music.
    CAGradientLayer *mask = [CAGradientLayer layer];
    mask.frame = self.bounds;
    mask.colors = @[(id)UIColor.clearColor.CGColor, (id)UIColor.blackColor.CGColor, (id)UIColor.blackColor.CGColor, (id)UIColor.clearColor.CGColor];
    mask.locations = @[@0, @0.12, @0.85, @1];
    self.layer.mask = mask;
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(storeChanged) name:MSLyricsStoreChanged object:nil];
    __weak typeof(self) weakSelf = self;
    self.timer = [NSTimer scheduledTimerWithTimeInterval:0.2 repeats:YES block:^(NSTimer *t) { [weakSelf tick]; }];
    [self applyInsets];
    [self tick];
}

- (void)applyInsets {
    CGFloat h = self.bounds.size.height;
    self.table.contentInset = self.synced ? UIEdgeInsetsMake(h * 0.3, 0, h * 0.6, 0) : UIEdgeInsetsMake(20, 0, 60, 0);
}

- (void)layoutSubviews {
    [super layoutSubviews];
    self.layer.mask.frame = self.bounds;
}

// New song while open: show its lyrics right away if they're known, otherwise go back to the cover
// and come back once they arrive (never leave the old song's lyrics up).
- (void)storeChanged {
    MSLyricsStore *st = [MSLyricsStore shared];
    if (self.closing || [st.trackKey isEqualToString:self.trackKey ?: @""]) {
        if (!self.closing && st.state == MSLyricsReady && st.lines != self.lines) [self swapTo:st];   // better (stored) lyrics arrived
        return;
    }
    if (st.state == MSLyricsReady) { [self swapTo:st]; return; }
    NSString *key = st.trackKey;
    self.alpha = 0;   // hide the old song's lyrics at once, no fade
    [self close];
    if (st.state != MSLyricsNone) gReopenKey = key;
}

- (void)swapTo:(MSLyricsStore *)st {
    self.trackKey = st.trackKey;
    self.lines = st.lines;
    self.synced = st.synced;
    self.current = -1;
    self.lastUserScroll = 0;
    [self applyInsets];
    [UIView transitionWithView:self.table duration:0.3 options:UIViewAnimationOptionTransitionCrossDissolve animations:^{
        [self.table reloadData];
        [self.table setContentOffset:CGPointMake(0, -self.table.contentInset.top) animated:NO];
    } completion:nil];
    [self tick];
}

- (void)close {
    if (self.closing) return;
    self.closing = YES;
    [self.timer invalidate];
    self.timer = nil;
    [NSNotificationCenter.defaultCenter removeObserver:self];
    UIApplication.sharedApplication.idleTimerDisabled = NO;
    NSArray *dim = self.dimmed;
    [UIView animateWithDuration:0.3 animations:^{
        self.alpha = 0;
        for (UIView *v in dim) v.alpha = 1;
    } completion:^(BOOL d) { [self removeFromSuperview]; }];
    if (gPanel == self) gPanel = nil;
}

- (void)tick {
    if (!self.window) return;
    // Something else took the cover's place (queue, Music's own lyrics, a resize): get out of the way.
    UIView *cover = self.dimmed.firstObject;
    if (cover && self.coverSize.width > 0) {
        CGSize now = [cover convertRect:cover.bounds toView:self.superview].size;
        if (!cover.window || now.width < self.coverSize.width * 0.5)   // queue: cover becomes a thumbnail (pausing only shrinks it a bit)
            { [MSLyricsPanel dismiss]; return; }
        for (UIView *v in self.dimmed) if (v.alpha > 0.01) v.alpha = 0;   // Music faded the cover back in
    }
    if (!self.synced) return;
    double t = [MSNowPlaying currentElapsed] + 0.15;
    NSInteger idx = -1;
    for (NSInteger i = 0; i < (NSInteger)self.lines.count; i++) { if (self.lines[i].time <= t) idx = i; else break; }
    if (idx == self.current) return;
    NSInteger old = self.current;
    self.current = idx;
    for (NSNumber *n in @[@(old), @(idx)]) {
        if (n.integerValue < 0) continue;
        UITableViewCell *c = [self.table cellForRowAtIndexPath:[NSIndexPath indexPathForRow:n.integerValue inSection:0]];
        if (c) [UIView transitionWithView:c.textLabel duration:0.3 options:UIViewAnimationOptionTransitionCrossDissolve
                               animations:^{ [self style:c row:n.integerValue]; } completion:nil];
    }
    if (idx >= 0 && CFAbsoluteTimeGetCurrent() - self.lastUserScroll > 3) {
        NSIndexPath *ip = [NSIndexPath indexPathForRow:idx inSection:0];
        CGRect r = [self.table rectForRowAtIndexPath:ip];
        CGFloat y = r.origin.y - self.bounds.size.height * 0.3;   // current line about a third down, like Music
        [UIView animateWithDuration:0.5 delay:0 usingSpringWithDamping:1 initialSpringVelocity:0 options:UIViewAnimationOptionAllowUserInteraction animations:^{
            self.table.contentOffset = CGPointMake(0, y);
        } completion:nil];
    }
}

- (void)style:(UITableViewCell *)c row:(NSInteger)row {
    BOOL now = !self.synced || row == self.current;
    c.textLabel.textColor = [UIColor colorWithWhite:1 alpha:now ? 1 : 0.32];
}

- (void)scrollViewWillBeginDragging:(UIScrollView *)s { self.lastUserScroll = CFAbsoluteTimeGetCurrent(); }
- (void)scrollViewDidEndDragging:(UIScrollView *)s willDecelerate:(BOOL)d { self.lastUserScroll = CFAbsoluteTimeGetCurrent(); }

- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s { return self.lines.count; }

- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
    UITableViewCell *c = [tv dequeueReusableCellWithIdentifier:@"l"] ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"l"];
    c.backgroundColor = UIColor.clearColor;
    c.selectionStyle = UITableViewCellSelectionStyleNone;
    c.textLabel.numberOfLines = 0;
    MSLyricLine *l = self.lines[ip.row];
    c.textLabel.text = l.text.length ? l.text : @"• • •";
    CGFloat size = MSPanelFont();   // same size for plain and synced lyrics
    c.textLabel.font = [UIFont systemFontOfSize:size weight:UIFontWeightBold];
    c.layoutMargins = UIEdgeInsetsMake(9, 32, 9, 32);
    c.preservesSuperviewLayoutMargins = NO;
    c.contentView.preservesSuperviewLayoutMargins = NO;
    c.contentView.layoutMargins = UIEdgeInsetsMake(9, 32, 9, 32);
    [self style:c row:ip.row];
    return c;
}

- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip {
    if (!self.synced) return;
    [MSNowPlaying seekTo:self.lines[ip.row].time];
    self.lastUserScroll = 0;
    MSHaptic(UIImpactFeedbackStyleLight);
}

@end
