#import "MSStats.h"
#import "MSPrefs.h"

static NSString *const kTitle = @"kMRMediaRemoteNowPlayingInfoTitle";
static NSString *const kArtist = @"kMRMediaRemoteNowPlayingInfoArtist";
static NSString *const kAlbum = @"kMRMediaRemoteNowPlayingInfoAlbum";
static NSString *const kDuration = @"kMRMediaRemoteNowPlayingInfoDuration";
static NSString *const kRate = @"kMRMediaRemoteNowPlayingInfoPlaybackRate";
static const NSUInteger kMaxPlays = 20000;

@interface MSStats ()
@property (nonatomic, strong) NSMutableArray<NSDictionary *> *plays;   // {ts, title, artist, album, secs}
@property (nonatomic, strong) dispatch_queue_t ioQueue;
// current play
@property (nonatomic, copy) NSString *curKey, *curTitle, *curArtist, *curAlbum;
@property (nonatomic) double curDuration, curSecs, lastRate;
@property (nonatomic) CFAbsoluteTime lastTick;
@property (nonatomic, strong) NSDate *curStart;
@end

@implementation MSStats

+ (instancetype)shared {
    static MSStats *s;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [MSStats new]; });
    return s;
}

- (instancetype)init {
    if ((self = [super init])) {
        _ioQueue = dispatch_queue_create("musicstuff.stats", DISPATCH_QUEUE_SERIAL);
        _plays = [NSMutableArray array];
        NSData *d = [NSData dataWithContentsOfFile:[self path]];
        NSArray *a = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
        if ([a isKindOfClass:NSArray.class]) [_plays addObjectsFromArray:a];
    }
    return self;
}

- (NSString *)path {
    NSString *dir = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/MusicStuff"];
    [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    return [dir stringByAppendingPathComponent:@"plays.json"];
}

- (void)save {
    NSArray *snapshot = [self.plays copy];
    NSString *path = [self path];
    dispatch_async(self.ioQueue, ^{
        NSData *d = [NSJSONSerialization dataWithJSONObject:snapshot options:0 error:nil];
        [d writeToFile:path atomically:YES];
    });
}

static NSString *MSS(NSDictionary *info, NSString *k) { id v = info[k]; return [v isKindOfClass:NSString.class] ? v : nil; }
static double MSD(NSDictionary *info, NSString *k) { id v = info[k]; return [v respondsToSelector:@selector(doubleValue)] ? [v doubleValue] : 0; }

- (void)tick {
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (self.curKey && self.lastRate > 0 && self.lastTick > 0) {
        self.curSecs += MIN(now - self.lastTick, 60 * 60);   // ignore absurd gaps
        if (self.curDuration > 0) self.curSecs = MIN(self.curSecs, self.curDuration * 1.05);
    }
    self.lastTick = now;
}

- (void)finishCurrent {
    if (!self.curKey) return;
    double need = self.curDuration > 0 && self.curDuration < 60 ? self.curDuration * 0.5 : 30;
    if (self.curSecs >= need && self.curTitle.length) {
        [self.plays addObject:@{
            @"ts": @(self.curStart.timeIntervalSince1970),
            @"title": self.curTitle ?: @"",
            @"artist": self.curArtist ?: @"",
            @"album": self.curAlbum ?: @"",
            @"secs": @((NSInteger)round(self.curSecs)),
        }];
        if (self.plays.count > kMaxPlays) [self.plays removeObjectsInRange:NSMakeRange(0, self.plays.count - kMaxPlays)];
        [self save];
    }
    self.curKey = nil;
    self.curSecs = 0;
}

- (void)nowPlayingInfoChanged:(NSDictionary *)info {
    if (!MSP.statsEnabled) return;
    [self tick];
    NSString *title = MSS(info, kTitle);
    NSString *key = title ? [NSString stringWithFormat:@"%@|%@|%@", title, MSS(info, kArtist) ?: @"", MSS(info, kAlbum) ?: @""] : nil;
    if (![key ?: @"" isEqualToString:self.curKey ?: @""]) {
        [self finishCurrent];
        if (key) {
            self.curKey = key;
            self.curTitle = title;
            self.curArtist = MSS(info, kArtist);
            self.curAlbum = MSS(info, kAlbum);
            self.curStart = [NSDate date];
            self.curSecs = 0;
        }
    }
    if (key) self.curDuration = MSD(info, kDuration);
    self.lastRate = info ? MSD(info, kRate) : 0;
}

- (void)flush {
    [self tick];
    [self finishCurrent];
}

- (NSArray<NSDictionary *> *)playsSince:(NSDate *)date {
    NSTimeInterval since = date ? date.timeIntervalSince1970 : 0;
    NSMutableArray *out = [NSMutableArray array];
    for (NSDictionary *p in self.plays) if ([p[@"ts"] doubleValue] >= since) [out addObject:p];
    return out;
}

- (void)clear {
    [self.plays removeAllObjects];
    [self save];
}

@end

