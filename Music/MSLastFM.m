#import "MSLastFM.h"
#import "MSPrefs.h"
#import "MSToast.h"
#import "MSFeatureCheck.h"
#import <SafariServices/SafariServices.h>
#import <CommonCrypto/CommonDigest.h>

static NSString *const kAPI = @"https://ws.audioscrobbler.com/2.0/";

@interface MSLastFM () <SFSafariViewControllerDelegate>
@property (nonatomic, strong) NSMutableArray<NSDictionary *> *queue;   // pending scrobbles
@property (nonatomic) BOOL sending;
// current play
@property (nonatomic, copy) NSString *curKey, *curTitle, *curArtist, *curAlbum;
@property (nonatomic) double curDuration, curSecs;
@property (nonatomic) BOOL curPlaying, curSubmitted;
@property (nonatomic) CFAbsoluteTime lastTick;
@property (nonatomic) NSTimeInterval curStart;
// sign-in
@property (nonatomic, copy) NSString *pendingToken;
@property (nonatomic, copy) void (^connectDone)(void);
@property (nonatomic, copy) NSString *lastError;
@end

@implementation MSLastFM

+ (instancetype)shared {
    static MSLastFM *s;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [MSLastFM new]; });
    return s;
}

- (instancetype)init {
    if ((self = [super init])) {
        NSData *d = [NSData dataWithContentsOfFile:[self queuePath]];
        NSArray *a = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
        _queue = [a isKindOfClass:NSArray.class] ? [a mutableCopy] : [NSMutableArray array];
        [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidBecomeActiveNotification object:nil
                                                         queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) { [self flush]; }];
    }
    return self;
}

- (NSString *)queuePath {
    NSString *dir = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/MusicStuff"];
    [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    return [dir stringByAppendingPathComponent:@"scrobbles.json"];
}

- (void)saveQueue {
    NSData *d = [NSJSONSerialization dataWithJSONObject:self.queue options:0 error:nil];
    [d writeToFile:[self queuePath] atomically:YES];
}

- (BOOL)connected { return MSP.lastfmSession.length > 0 && MSP.lastfmApiKey.length && MSP.lastfmSecret.length; }

- (NSString *)statusText {
    if (!MSP.lastfmApiKey.length || !MSP.lastfmSecret.length) return @"Add your API key and shared secret above first";
    if ([self connected]) {
        NSString *s = [NSString stringWithFormat:@"Connected as %@", MSP.lastfmUser.length ? MSP.lastfmUser : @"your account"];
        if (self.queue.count) s = [s stringByAppendingFormat:@" · %lu waiting to send", (unsigned long)self.queue.count];
        if (self.lastError) s = [s stringByAppendingFormat:@" · last error: %@", self.lastError];
        return s;
    }
    return @"Not connected";
}

#pragma mark - Signing

static NSString *MSMD5(NSString *s) {
    NSData *d = [s dataUsingEncoding:NSUTF8StringEncoding];
    unsigned char out[CC_MD5_DIGEST_LENGTH];
    CC_MD5(d.bytes, (CC_LONG)d.length, out);
    NSMutableString *hex = [NSMutableString stringWithCapacity:32];
    for (int i = 0; i < CC_MD5_DIGEST_LENGTH; i++) [hex appendFormat:@"%02x", out[i]];
    return hex;
}

static NSString *MSFormEncode(NSString *s) {
    NSMutableCharacterSet *ok = [NSMutableCharacterSet alphanumericCharacterSet];
    [ok addCharactersInString:@"-._~"];
    return [s stringByAddingPercentEncodingWithAllowedCharacters:ok] ?: @"";
}

// api_sig = md5(concatenated sorted key+value pairs + secret); "format" is not signed.
- (NSDictionary *)signed:(NSDictionary *)params {
    NSMutableDictionary *p = [params mutableCopy];
    p[@"api_key"] = MSP.lastfmApiKey;
    NSMutableString *base = [NSMutableString string];
    for (NSString *k in [p.allKeys sortedArrayUsingSelector:@selector(compare:)]) [base appendFormat:@"%@%@", k, p[k]];
    [base appendString:MSP.lastfmSecret];
    p[@"api_sig"] = MSMD5(base);
    p[@"format"] = @"json";
    return p;
}

- (void)call:(NSDictionary *)params post:(BOOL)post completion:(void (^)(NSDictionary *json, NSError *err))completion {
    NSDictionary *p = [self signed:params];
    NSMutableArray *pairs = [NSMutableArray array];
    for (NSString *k in p) [pairs addObject:[NSString stringWithFormat:@"%@=%@", MSFormEncode(k), MSFormEncode([p[k] description])]];
    NSString *body = [pairs componentsJoinedByString:@"&"];
    NSMutableURLRequest *req;
    if (post) {
        req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:kAPI]];
        req.HTTPMethod = @"POST";
        [req setValue:@"application/x-www-form-urlencoded" forHTTPHeaderField:@"Content-Type"];
        req.HTTPBody = [body dataUsingEncoding:NSUTF8StringEncoding];
    } else {
        req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:[kAPI stringByAppendingFormat:@"?%@", body]]];
    }
    [req setValue:@"MusicStuff/1.4 (iOS tweak)" forHTTPHeaderField:@"User-Agent"];
    req.timeoutInterval = 20;
    [[NSURLSession.sharedSession dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *r, NSError *e) {
        NSDictionary *json = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!e && [json isKindOfClass:NSDictionary.class] && json[@"error"]) {
                NSError *apiErr = [NSError errorWithDomain:@"LastFM" code:[json[@"error"] integerValue]
                                                  userInfo:@{NSLocalizedDescriptionKey: [json[@"message"] description] ?: @"Last.fm error"}];
                completion(json, apiErr);
            } else {
                completion([json isKindOfClass:NSDictionary.class] ? json : nil, e);
            }
        });
    }] resume];
}

#pragma mark - Sign-in (Last.fm web auth)

- (void)connectFrom:(UIViewController *)vc completion:(void (^)(void))completion {
    if (!MSP.lastfmApiKey.length || !MSP.lastfmSecret.length) {
        [MSToast show:@"Add your Last.fm API key and shared secret first" symbol:@"key.fill"];
        return;
    }
    self.connectDone = completion;
    [self call:@{@"method": @"auth.getToken"} post:NO completion:^(NSDictionary *json, NSError *err) {
        NSString *token = json[@"token"];
        if (err || ![token isKindOfClass:NSString.class]) {
            [MSToast show:[NSString stringWithFormat:@"Last.fm: %@", err.localizedDescription ?: @"couldn't start sign-in"] symbol:@"exclamationmark.triangle.fill"];
            return;
        }
        self.pendingToken = token;
        NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:@"https://www.last.fm/api/auth/?api_key=%@&token=%@",
                                           MSFormEncode(MSP.lastfmApiKey), MSFormEncode(token)]];
        SFSafariViewController *safari = [[SFSafariViewController alloc] initWithURL:url];
        safari.delegate = self;
        [vc presentViewController:safari animated:YES completion:nil];
        [MSToast show:@"Sign in and tap \"Yes, allow access\", then tap Done" symbol:@"person.badge.key.fill"];
    }];
}

// After the user closes the Safari window, trade the approved token for a session key.
- (void)safariViewControllerDidFinish:(SFSafariViewController *)controller {
    NSString *token = self.pendingToken;
    self.pendingToken = nil;
    if (!token) return;
    [self call:@{@"method": @"auth.getSession", @"token": token} post:NO completion:^(NSDictionary *json, NSError *err) {
        NSDictionary *session = json[@"session"];
        NSString *key = [session isKindOfClass:NSDictionary.class] ? session[@"key"] : nil;
        if (err || ![key isKindOfClass:NSString.class]) {
            [MSToast show:@"Last.fm: access wasn't approved. Tap Connect to try again." symbol:@"exclamationmark.triangle.fill"];
        } else {
            [MSP setObject:key forKey:@"lastfmSession"];
            [MSP setObject:[session[@"name"] description] ?: @"" forKey:@"lastfmUser"];
            [MSP setObject:@YES forKey:@"lastfmEnabled"];
            self.lastError = nil;
            [MSToast show:[NSString stringWithFormat:@"Connected to Last.fm as %@", session[@"name"]] symbol:@"checkmark.circle.fill"];
            MSFeatureReport(@"Last.fm", YES, @"Connected");
            [self flush];
        }
        if (self.connectDone) self.connectDone();
        self.connectDone = nil;
    }];
}

- (void)disconnect {
    [MSP setObject:@"" forKey:@"lastfmSession"];
    [MSP setObject:@"" forKey:@"lastfmUser"];
    [MSToast show:@"Disconnected from Last.fm" symbol:@"xmark.circle"];
}

#pragma mark - Scrobbling

// Last.fm rules: track longer than 30 s, played for half its length or 4 minutes, whichever comes first.
- (void)tick {
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (self.curKey && self.curPlaying && self.lastTick > 0) self.curSecs += MIN(now - self.lastTick, 3600);
    self.lastTick = now;
    if (self.curKey && !self.curSubmitted && self.curDuration > 30 && self.curSecs >= MIN(self.curDuration / 2, 240)) {
        self.curSubmitted = YES;
        NSMutableDictionary *s = [@{@"artist": self.curArtist ?: @"", @"track": self.curTitle ?: @"",
                                    @"timestamp": @((long long)self.curStart), @"duration": @((long long)self.curDuration)} mutableCopy];
        if (self.curAlbum.length) s[@"album"] = self.curAlbum;
        [self.queue addObject:s];
        if (self.queue.count > 5000) [self.queue removeObjectsInRange:NSMakeRange(0, self.queue.count - 5000)];
        [self saveQueue];
        [self flush];
    }
}

- (void)updateTitle:(NSString *)title artist:(NSString *)artist album:(NSString *)album
           duration:(double)duration playing:(BOOL)playing {
    if (!MSP.lastfmEnabled) return;
    [self tick];
    NSString *key = title.length ? [NSString stringWithFormat:@"%@|%@|%@", title, artist ?: @"", album ?: @""] : nil;
    if (![key ?: @"" isEqualToString:self.curKey ?: @""]) {
        self.curKey = key;
        self.curTitle = title; self.curArtist = artist; self.curAlbum = album;
        self.curDuration = duration;
        self.curSecs = 0;
        self.curSubmitted = NO;
        self.curStart = [NSDate date].timeIntervalSince1970;
        if (key && playing && artist.length && MSP.lastfmNowPlaying && [self connected]) {
            NSMutableDictionary *p = [@{@"method": @"track.updateNowPlaying", @"artist": artist, @"track": title, @"sk": MSP.lastfmSession} mutableCopy];
            if (album.length) p[@"album"] = album;
            if (duration > 0) p[@"duration"] = @((long long)duration);
            [self call:p post:YES completion:^(NSDictionary *json, NSError *err) {}];
        }
    }
    if (key && duration > 0) self.curDuration = duration;
    self.curPlaying = playing;
    // While playing, check again later so a long song gets scrobbled even if nothing else changes.
    if (playing && key && !self.curSubmitted) {
        NSString *expect = key;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(30 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if ([self.curKey isEqualToString:expect]) [self tick];
        });
    }
}

- (void)flush {
    if (self.sending || !self.queue.count || ![self connected] || !MSP.lastfmEnabled) return;
    NSArray *batch = [self.queue subarrayWithRange:NSMakeRange(0, MIN((NSUInteger)50, self.queue.count))];
    NSMutableDictionary *p = [@{@"method": @"track.scrobble", @"sk": MSP.lastfmSession} mutableCopy];
    [batch enumerateObjectsUsingBlock:^(NSDictionary *s, NSUInteger i, BOOL *stop) {
        for (NSString *k in s) p[[NSString stringWithFormat:@"%@[%lu]", k, (unsigned long)i]] = s[k];
    }];
    self.sending = YES;
    [self call:p post:YES completion:^(NSDictionary *json, NSError *err) {
        self.sending = NO;
        if (!err && json[@"scrobbles"]) {
            [self.queue removeObjectsInRange:NSMakeRange(0, batch.count)];
            [self saveQueue];
            self.lastError = nil;
            MSFeatureReport(@"Last.fm", YES, [NSString stringWithFormat:@"Sent %lu scrobble%@", (unsigned long)batch.count, batch.count == 1 ? @"" : @"s"]);
            if (self.queue.count) [self flush];
            return;
        }
        self.lastError = err.localizedDescription ?: @"no response";
        MSFeatureReport(@"Last.fm", NO, self.lastError);
        if ([err.domain isEqualToString:@"LastFM"] && (err.code == 9 || err.code == 4 || err.code == 14)) {
            // invalid session / authentication: needs a new Connect; keep the queue
            [MSP setObject:@"" forKey:@"lastfmSession"];
            [MSToast show:@"Last.fm sign-in expired. Reconnect in MusicStuff Settings." symbol:@"exclamationmark.triangle.fill"];
        }
        // network errors: keep the queue, retry on the next play or when Music becomes active
    }];
}

@end
