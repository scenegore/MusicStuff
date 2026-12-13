#import "MSMediaRemote.h"

NSString *const MSNowPlayingChanged = @"MSNowPlayingChanged";

typedef void (*MRGetInfoFn)(dispatch_queue_t, void (^)(CFDictionaryRef));
typedef void (*MRRegisterFn)(dispatch_queue_t);
typedef Boolean (*MRSendCommandFn)(int, CFDictionaryRef);
typedef void (*MRSetElapsedFn)(double);
typedef void (*MRSetIntFn)(int);

static MRGetInfoFn MRGetInfo;
static MRRegisterFn MRRegister;
static MRSendCommandFn MRSendCommand;
static MRSetElapsedFn MRSetElapsed;
static MRSetIntFn MRSetShuffle, MRSetRepeat;

static void MRLoad(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        void *h = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_NOW);
        if (!h) return;
        MRGetInfo = (MRGetInfoFn)dlsym(h, "MRMediaRemoteGetNowPlayingInfo");
        MRRegister = (MRRegisterFn)dlsym(h, "MRMediaRemoteRegisterForNowPlayingNotifications");
        MRSendCommand = (MRSendCommandFn)dlsym(h, "MRMediaRemoteSendCommand");
        MRSetElapsed = (MRSetElapsedFn)dlsym(h, "MRMediaRemoteSetElapsedTime");
        MRSetShuffle = (MRSetIntFn)dlsym(h, "MRMediaRemoteSetShuffleMode");
        MRSetRepeat = (MRSetIntFn)dlsym(h, "MRMediaRemoteSetRepeatMode");
    });
}

void MSMRSend(MSMRCommand cmd) {
    MRLoad();
    // One command per 0.6 s per kind: a gesture and Music's own handling can't double-skip.
    static CFAbsoluteTime last[8];
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (cmd >= 0 && cmd < 8) {
        if ((cmd == MSMRNextTrack || cmd == MSMRPreviousTrack) && now - last[cmd] < 0.6) return;
        last[cmd] = now;
    }
    if (MRSendCommand) MRSendCommand(cmd, NULL);
}
void MSMRSeek(double t) { MRLoad(); if (MRSetElapsed) MRSetElapsed(MAX(t, 0)); }
void MSMRSetShuffle(int m) { MRLoad(); if (MRSetShuffle) MRSetShuffle(m); }
void MSMRSetRepeat(int m) { MRLoad(); if (MRSetRepeat) MRSetRepeat(m); }

@interface MSNowPlayingInfo ()
@property (nonatomic, readwrite, copy) NSDictionary *raw;
@property (nonatomic, readwrite, strong) UIImage *artwork;
@property (nonatomic, readwrite, copy) NSString *artworkKey;
@end

@implementation MSNowPlayingInfo

+ (instancetype)shared {
    static MSNowPlayingInfo *s;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [MSNowPlayingInfo new]; });
    return s;
}

+ (void)start {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        MRLoad();
        if (MRRegister) MRRegister(dispatch_get_main_queue());
        for (NSString *n in @[@"kMRMediaRemoteNowPlayingInfoDidChangeNotification",
                              @"kMRMediaRemoteNowPlayingApplicationIsPlayingDidChangeNotification",
                              @"kMRMediaRemoteNowPlayingApplicationDidChangeNotification"]) {
            [NSNotificationCenter.defaultCenter addObserverForName:n object:nil queue:NSOperationQueue.mainQueue
                                                        usingBlock:^(NSNotification *x) { [[self shared] refresh]; }];
        }
        [[self shared] refresh];
    });
}

- (void)refresh {
    MRLoad();
    if (!MRGetInfo) return;
    MRGetInfo(dispatch_get_main_queue(), ^(CFDictionaryRef ref) {
        NSDictionary *info = ref ? [(__bridge NSDictionary *)ref copy] : @{};
        self.raw = info;
        NSData *art = info[@"kMRMediaRemoteNowPlayingInfoArtworkData"];
        NSString *artKey = [art isKindOfClass:NSData.class] ? [NSString stringWithFormat:@"%@|%lu", self.trackKey, (unsigned long)art.length] : nil;
        if (![artKey ?: @"" isEqualToString:self.artworkKey ?: @""]) {
            self.artworkKey = artKey;
            self.artwork = artKey ? [UIImage imageWithData:art] : nil;
        }
        [NSNotificationCenter.defaultCenter postNotificationName:MSNowPlayingChanged object:self];
    });
}

- (NSString *)str:(NSString *)k { id v = self.raw[[@"kMRMediaRemoteNowPlayingInfo" stringByAppendingString:k]]; return [v isKindOfClass:NSString.class] ? v : nil; }
- (double)num:(NSString *)k { id v = self.raw[[@"kMRMediaRemoteNowPlayingInfo" stringByAppendingString:k]]; return [v respondsToSelector:@selector(doubleValue)] ? [v doubleValue] : 0; }

- (NSString *)title { return [self str:@"Title"]; }
- (NSString *)artist { return [self str:@"Artist"]; }
- (NSString *)album { return [self str:@"Album"]; }
- (double)duration { return [self num:@"Duration"]; }
- (BOOL)playing { return [self num:@"PlaybackRate"] > 0; }
- (double)elapsed {
    double e = [self num:@"ElapsedTime"], rate = [self num:@"PlaybackRate"];
    id ts = self.raw[@"kMRMediaRemoteNowPlayingInfoTimestamp"];
    if (rate > 0 && [ts isKindOfClass:NSDate.class]) e += -[(NSDate *)ts timeIntervalSinceNow] * rate;
    double d = self.duration;
    return d > 0 ? MIN(MAX(e, 0), d) : MAX(e, 0);
}
- (NSString *)trackKey {
    if (!self.title) return nil;
    return [NSString stringWithFormat:@"%@|%@|%@", self.title, self.artist ?: @"", self.album ?: @""];
}

@end
