// MusicStuffSB — lock screen Now Playing widget (SpringBoard).
//
// Instead of waiting for one exact class to appear, this scans the lock screen while the phone is
// locked and recognizes the player by pattern (MediaRemoteUI "MRU…", older "MPU…"/"MediaControls…",
// or anything named "…NowPlaying…"), which also covers lock screen replacements such as
// LockscreenRestore. Everything it finds is written to a report that Settings → MusicStuff →
// Lock Screen can show, so problems can be diagnosed without guessing.

#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <notify.h>
#import <dlfcn.h>
#import <CoreImage/CoreImage.h>
#import "MSPrefs.h"
#import "MSCommon.h"
#import "MSLockShare.h"
#import "../NextUp/NUPrefs.h"
#import "MSDiscord.h"
#import "MSReach.h"

static NSString *const kReportPath = @"/var/mobile/Library/MusicStuff/lockscreen-report.txt";

static const void *kOverlayKey = &kOverlayKey;
static const void *kLSHiddenKey = &kLSHiddenKey;

static BOOL MSLSHas(NSString *s, NSArray<NSString *> *needles) {
    for (NSString *n in needles) if ([s rangeOfString:n].location != NSNotFound) return YES;
    return NO;
}

#pragma mark - Now playing info (MediaRemote)

typedef void (*MRGetInfoFn)(dispatch_queue_t, void (^)(CFDictionaryRef));
typedef void (*MRRegisterFn)(dispatch_queue_t);
static MRGetInfoFn MRGetInfo;
typedef void (*MRGetAppIDFn)(dispatch_queue_t, void (^)(CFStringRef));
static MRGetAppIDFn MRGetAppID;
typedef Boolean (*MRSendCommandFn)(int, CFDictionaryRef);
static MRSendCommandFn MRSendCommand;
static UIImage *gLSArtwork;
static BOOL gLSPlaying, gLSHasInfo;
static NSString *gLSArtKey;
static NSUInteger gLSArtVersion;   // bumps whenever the picture itself changes
static NSData *gLSArtData;
static NSDictionary *gLSInfo;
static void MSLSScanSoon(void);
static void MSLSMaskCard(UIView *host);
static NSString *MSLSCrashSummary(NSString *proc);
NSString *MSLSSpringBoardCrashSummary(void);
static NSString *MSLSCardStatus(void);
static void MSLSLyricsTick(void);

// For Music: MediaRemote inside Music often leaves out Music's own song, so hand it over.
static void MSLSShareNowPlaying(NSDictionary *info) {
    static NSString *lastSig;
    NSString *title = info[@"kMRMediaRemoteNowPlayingInfoTitle"];
    if (![title isKindOfClass:NSString.class] || !title.length) return;
    double rate = [info[@"kMRMediaRemoteNowPlayingInfoPlaybackRate"] doubleValue];
    double elapsed = [info[@"kMRMediaRemoteNowPlayingInfoElapsedTime"] doubleValue];
    id ts = info[@"kMRMediaRemoteNowPlayingInfoTimestamp"];
    double at = [ts isKindOfClass:NSDate.class] ? [(NSDate *)ts timeIntervalSince1970] : NSDate.date.timeIntervalSince1970;
    NSString *sig = [NSString stringWithFormat:@"%@|%@|%.1f|%.2f|%.1f", title, info[@"kMRMediaRemoteNowPlayingInfoArtist"], elapsed, rate, at];
    if ([sig isEqualToString:lastSig]) return;
    lastSig = sig;
    NSMutableDictionary *d = [NSMutableDictionary dictionary];
    d[@"title"] = title;
    for (NSArray *kv in @[@[@"artist", @"Artist"], @[@"album", @"Album"]]) {
        id v = info[[@"kMRMediaRemoteNowPlayingInfo" stringByAppendingString:kv[1]]];
        if ([v isKindOfClass:NSString.class]) d[kv[0]] = v;
    }
    d[@"duration"] = @([info[@"kMRMediaRemoteNowPlayingInfoDuration"] doubleValue]);
    d[@"elapsed"] = @(elapsed);
    d[@"rate"] = @(rate);
    d[@"at"] = @(at);
    NSString *path = MSJBPath(@"/var/mobile/Library/MusicStuff/nowplaying.plist");
    [NSFileManager.defaultManager createDirectoryAtPath:path.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
    [d writeToFile:path atomically:YES];
    notify_post("com.musicstuff/np-now");
}

static void MSLSFetchInfo(void) {
    if (!MRGetInfo) return;
    MRGetInfo(dispatch_get_main_queue(), ^(CFDictionaryRef ref) {
        NSDictionary *info = (__bridge NSDictionary *)ref;
        gLSInfo = info ? [info copy] : nil;
        MSLSShareNowPlaying(info);
        MSReachNowPlaying(info);
        if (MRGetAppID) MRGetAppID(dispatch_get_main_queue(), ^(CFStringRef app) { [MSDiscord.shared nowPlaying:info app:(__bridge NSString *)app]; });
        else [MSDiscord.shared nowPlaying:info app:nil];
        gLSHasInfo = info.count > 0;
        gLSPlaying = info && [info[@"kMRMediaRemoteNowPlayingInfoPlaybackRate"] doubleValue] > 0;
        NSString *key = [NSString stringWithFormat:@"%@|%@", info[@"kMRMediaRemoteNowPlayingInfoTitle"], info[@"kMRMediaRemoteNowPlayingInfoAlbum"]];
        NSData *art = info[@"kMRMediaRemoteNowPlayingInfoArtworkData"];
        // The picture is compared, not just the song name: when the song changes in the background,
        // MediaRemote often sends the new name with the old cover first and the right one later.
        BOOL newSong = ![key isEqualToString:gLSArtKey];
        if ([art isKindOfClass:NSData.class] && art.length) {
            if (newSong || !gLSArtwork || ![art isEqualToData:gLSArtData]) {
                gLSArtwork = [UIImage imageWithData:art]; gLSArtData = art; gLSArtKey = key; gLSArtVersion++;
            }
        } else if (newSong) {
            gLSArtwork = nil; gLSArtData = nil; gLSArtKey = key; gLSArtVersion++;
        }
        if (newSong) {   // the cover often lands a moment after the song: ask again
            MSAfter(1.0, ^{ MSLSFetchInfo(); });
            MSAfter(3.0, ^{ MSLSFetchInfo(); });
        }
        MSLSScanSoon();
        MSLSLyricsTick();
    });
}

static void MSLSSetupMediaRemote(void) {
    void *h = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_NOW);
    if (!h) return;
    MRGetInfo = (MRGetInfoFn)dlsym(h, "MRMediaRemoteGetNowPlayingInfo");
    MRSendCommand = (MRSendCommandFn)dlsym(h, "MRMediaRemoteSendCommand");
    MRGetAppID = (MRGetAppIDFn)dlsym(h, "MRMediaRemoteGetNowPlayingApplicationDisplayID");
    MRRegisterFn reg = (MRRegisterFn)dlsym(h, "MRMediaRemoteRegisterForNowPlayingNotifications");
    if (reg) reg(dispatch_get_main_queue());
    for (NSString *n in @[@"kMRMediaRemoteNowPlayingInfoDidChangeNotification",
                          @"kMRMediaRemoteNowPlayingApplicationIsPlayingDidChangeNotification",
                          @"kMRMediaRemoteNowPlayingApplicationDidChangeNotification"]) {
        [NSNotificationCenter.defaultCenter addObserverForName:n object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *x) { MSLSFetchInfo(); }];
    }
    MSLSFetchInfo();
    MSReachFetchInfo = MSLSFetchInfo;
}

#pragma mark - Artwork background view

// Real Gaussian blur with an adjustable radius (the old system "material" blur was far too strong:
// it turned a cover into a few smeared colors). The image is scaled to ~400 px first so the
// radius behaves the same for any artwork size and it stays fast.
static UIImage *MSLSBlurred(UIImage *img, double radius) {
    if (!img || radius < 0.5) return img;
    static CIContext *ctx;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ ctx = [CIContext contextWithOptions:nil]; });
    CGFloat side = 400;
    CGFloat scale = side / MAX(img.size.width, img.size.height);
    CGSize size = CGSizeMake(round(img.size.width * scale), round(img.size.height * scale));
    UIGraphicsImageRendererFormat *fmt = [UIGraphicsImageRendererFormat preferredFormat];
    fmt.scale = 1;
    UIImage *small = [[[UIGraphicsImageRenderer alloc] initWithSize:size format:fmt] imageWithActions:^(UIGraphicsImageRendererContext *c) {
        [img drawInRect:CGRectMake(0, 0, size.width, size.height)];
    }];
    CIImage *ci = [CIImage imageWithCGImage:small.CGImage];
    if (!ci) return img;
    CIFilter *f = [CIFilter filterWithName:@"CIGaussianBlur"];
    [f setValue:[ci imageByClampingToExtent] forKey:kCIInputImageKey];
    [f setValue:@(radius) forKey:kCIInputRadiusKey];
    CIImage *out = [f.outputImage imageByCroppingToRect:ci.extent];
    CGImageRef cg = out ? [ctx createCGImage:out fromRect:ci.extent] : NULL;
    if (!cg) return img;
    UIImage *result = [UIImage imageWithCGImage:cg];
    CGImageRelease(cg);
    return result;
}

@interface MSLSArtworkView : UIView
@property (nonatomic, strong) UIImageView *back;    // fills the screen (sharp or blurred)
@property (nonatomic, strong) UIImageView *cover;   // sharp square cover ("Cover on blur" style)
@property (nonatomic, strong) UIView *dim;
@property (nonatomic, copy) NSString *renderedKey;
@property (nonatomic, copy) NSArray<NSValue *> *avoidRects;   // date, player, notifications, quick buttons (own coordinates)
@property (nonatomic, copy) NSString *coverPlacement;         // for the report
- (void)refresh;
@end

@implementation MSLSArtworkView
- (instancetype)initWithFrame:(CGRect)f {
    if ((self = [super initWithFrame:f])) {
        self.userInteractionEnabled = NO;
        self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        self.clipsToBounds = YES;
        self.alpha = 0;
        _back = [[UIImageView alloc] initWithFrame:self.bounds];
        _back.contentMode = UIViewContentModeScaleAspectFill;
        _back.autoresizingMask = self.autoresizingMask;
        [self addSubview:_back];
        _dim = [[UIView alloc] initWithFrame:self.bounds];
        _dim.autoresizingMask = self.autoresizingMask;
        [self addSubview:_dim];
        _dim.backgroundColor = UIColor.blackColor;
        _cover = [UIImageView new];
        _cover.contentMode = UIViewContentModeScaleAspectFill;
        _cover.clipsToBounds = YES;
        _cover.layer.cornerRadius = 14;
        _cover.layer.cornerCurve = kCACornerCurveContinuous;
        [self addSubview:_cover];
    }
    return self;
}

// Put the sharp cover in the tallest empty band of the lock screen, so it never sits behind the
// clock, the player or notifications (LockscreenRestore puts the player right under the date).
- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat H = self.bounds.size.height, W = self.bounds.size.width;
    CGFloat top = self.safeAreaInsets.top + 20, bottom = H - MAX(self.safeAreaInsets.bottom, 20) - 20;
    CGFloat margin = 24;   // breathing room from the player, notifications and the flashlight/camera buttons

    // Blocked vertical ranges, merged.
    NSMutableArray<NSValue *> *ranges = [NSMutableArray array];
    for (NSValue *v in self.avoidRects) {
        CGRect r = v.CGRectValue;
        if (r.size.height < 1 || r.size.width < 40) continue;
        [ranges addObject:[NSValue valueWithCGPoint:CGPointMake(CGRectGetMinY(r) - margin, CGRectGetMaxY(r) + margin)]];
    }
    [ranges sortUsingComparator:^NSComparisonResult(NSValue *a, NSValue *b) { return a.CGPointValue.x < b.CGPointValue.x ? NSOrderedAscending : NSOrderedDescending; }];

    CGFloat bestStart = top, bestLen = 0, cursor = top;
    for (NSValue *v in ranges) {
        CGPoint r = v.CGPointValue;   // x = start, y = end
        if (r.x > cursor && MIN(r.x, bottom) - cursor > bestLen) { bestStart = cursor; bestLen = MIN(r.x, bottom) - cursor; }
        cursor = MAX(cursor, r.y);
    }
    if (bottom - cursor > bestLen) { bestStart = cursor; bestLen = bottom - cursor; }

    CGFloat side = MIN(MIN(W * 0.62, 260), bestLen);
    if (side < 110) {
        self.cover.frame = CGRectZero;   // no room: blurred background only
        self.coverPlacement = [NSString stringWithFormat:@"hidden (largest free gap %.0f pt)", bestLen];
        return;
    }
    self.cover.frame = CGRectMake((W - side) / 2, bestStart + (bestLen - side) / 2, side, side);
    self.coverPlacement = [NSString stringWithFormat:@"%.0f pt square at y=%.0f (free gap %.0f–%.0f)", side, CGRectGetMinY(self.cover.frame), bestStart, bestStart + bestLen];
}

- (void)refresh {
    MSPrefs *p = MSP;
    BOOL show = p.enabled && p.lsArtworkBackground && gLSPlaying && gLSArtwork;
    NSString *style = p.lsArtworkStyle;                       // blur, sharp, cover
    BOOL coverStyle = NO;   // the centered cover was removed in 1.5.0
    double radius = [style isEqualToString:@"sharp"] ? 0 : p.lsArtworkBlurAmount;
    self.dim.alpha = p.lsArtworkDim / 100.0;
    self.cover.hidden = !coverStyle;

    NSString *key = [NSString stringWithFormat:@"%@|%lu|%@|%.0f", gLSArtKey, (unsigned long)gLSArtVersion, style, radius];
    UIImage *art = gLSArtwork;
    if (art && ![key isEqualToString:self.renderedKey]) {
        self.renderedKey = key;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            UIImage *bg = MSLSBlurred(art, radius);
            dispatch_async(dispatch_get_main_queue(), ^{
                if (![key isEqualToString:self.renderedKey]) return;   // a newer song arrived meanwhile
                [UIView transitionWithView:self duration:0.5 options:UIViewAnimationOptionTransitionCrossDissolve animations:^{
                    self.back.image = bg;
                    self.cover.image = art;
                } completion:nil];
            });
        });
    }
    CGFloat target = show ? 1 : 0;
    if (fabs(self.alpha - target) > 0.01) [UIView animateWithDuration:0.4 animations:^{ self.alpha = target; }];
}
@end

#pragma mark - Helpers

// Hiding remembers the alpha the system wants (it keeps asking for changes while hidden: see the
// setAlpha hook), so showing again restores exactly that. Before, it forced alpha 1, which made views
// the system keeps invisible (like the volume slider on the lock screen) pop up over the buttons.
static void MSLSSetHidden(UIView *v, BOOL hide) {
    NSArray *saved = objc_getAssociatedObject(v, kLSHiddenKey);
    if (hide) {
        if (saved) return;
        objc_setAssociatedObject(v, kLSHiddenKey, @[@(v.alpha), @(v.userInteractionEnabled)], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        v.alpha = 0;
        v.userInteractionEnabled = NO;
    } else if (saved) {
        objc_setAssociatedObject(v, kLSHiddenKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        v.alpha = [saved[0] doubleValue];
        v.userInteractionEnabled = [saved[1] boolValue];
    }
}


static BOOL MSLSIsLocked(void) {
    Class mgr = NSClassFromString(@"SBLockScreenManager");
    if ([mgr respondsToSelector:@selector(sharedInstance)]) {
        id m = [mgr performSelector:@selector(sharedInstance)];
        SEL sel = NSSelectorFromString(@"isUILocked");
        if ([m respondsToSelector:sel]) return ((BOOL (*)(id, SEL))objc_msgSend)(m, sel);
    }
    return NO;
}

static BOOL MSLSScreenOn(void) {
    Class bl = NSClassFromString(@"SBBacklightController");
    if ([bl respondsToSelector:@selector(sharedInstance)]) {
        id c = [bl performSelector:@selector(sharedInstance)];
        SEL sel = NSSelectorFromString(@"screenIsOn");
        if ([c respondsToSelector:sel]) return ((BOOL (*)(id, SEL))objc_msgSend)(c, sel);
    }
    return YES;   // unknown: assume on
}

static NSArray<UIWindow *> *MSLSAllWindows(void) {
    NSMutableOrderedSet *set = [NSMutableOrderedSet orderedSet];
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if ([scene isKindOfClass:UIWindowScene.class]) [set addObjectsFromArray:((UIWindowScene *)scene).windows];
    }
    [set addObjectsFromArray:UIApplication.sharedApplication.windows];
    return set.array;
}

static BOOL MSLSIsLockWindowName(NSString *n) { return MSLSHas(n, @[@"coversheet", @"lockscreen", @"dashboard"]); }
static BOOL MSLSIsControlCenterName(NSString *n) { return MSLSHas(n, @[@"ccui", @"controlcenter", @"moduleview", @"banner"]); }

// "is this view part of a now playing player?" by class name
static BOOL MSLSIsPlayerName(NSString *n) {
    return MSLSHas(n, @[@"nowplaying", @"mediacontrols", @"mrplatter", @"csmedia", @"mpumedia", @"mpunowplaying", @"mediaplayerview"]);
}

#pragma mark - Player card

// The rounded card around the player: the nearest ancestor named like a platter, else the
// outermost player view's superview.
static UIView *MSLSPlatterFor(UIView *root) {
    for (UIView *v = root; v && ![v isKindOfClass:UIWindow.class]; v = v.superview) {
        NSString *n = NSStringFromClass(v.class).lowercaseString;
        if (MSLSHas(n, @[@"platter", @"adjunctitem", @"materialview"]) && v != root) return v;
        if (v != root && v.layer.cornerRadius >= 12 && v.bounds.size.height < 400 && v.bounds.size.height > 80) return v;
    }
    return root;
}

#pragma mark - Synced lyrics on the lock screen

// Music (MSLyricsStore) writes the playing song's synced lyrics into its container and posts
// com.musicstuff/lyrics-now. While locked, the current line sits just above the time, inside the
// clock's own view so it moves and fades with it.
static NSString *gLyrKey, *gLyrTitle, *gLyrArtist;
static NSArray<NSNumber *> *gLyrTimes;
static NSArray<NSString *> *gLyrTexts;
static __weak UIView *gLyrClock;
static NSString *gLyrHideReason = @"";
static UILabel *gLyrLabel;
static NSInteger gLyrIndex = -2;
static CFAbsoluteTime gLyrLastFind;
static NSString *gLyrClockClass;

static NSDate *gLyrFileDate;
static NSString *gLyrFileStatus = @"not read yet";
static void MSLSLoadLyrics(void) {
    NSURL *u = [MSPrefs musicFileURL:@"lyrics-now.plist"];
    gLyrFileDate = u ? [NSFileManager.defaultManager attributesOfItemAtPath:u.path error:nil].fileModificationDate : nil;
    gLyrFileStatus = !u ? @"Music's folder not found" : gLyrFileDate ? [NSString stringWithFormat:@"read %@", u.path] : [NSString stringWithFormat:@"missing: %@", u.path];
    NSDictionary *d = u ? [NSDictionary dictionaryWithContentsOfURL:u] : nil;
    NSArray *times = d[@"times"], *texts = d[@"texts"];
    BOOL ok = [times isKindOfClass:NSArray.class] && [texts isKindOfClass:NSArray.class] && times.count == texts.count && times.count;
    gLyrKey = [d[@"key"] isKindOfClass:NSString.class] ? d[@"key"] : nil;
    gLyrTitle = [d[@"title"] isKindOfClass:NSString.class] ? d[@"title"] : nil;
    gLyrArtist = [d[@"artist"] isKindOfClass:NSString.class] ? d[@"artist"] : nil;
    gLyrTimes = ok ? times : nil;
    gLyrTexts = ok ? texts : nil;
    gLyrIndex = -2;
    MSLSLyricsTick();
}

// Do the lyrics Music sent belong to what's playing? Same title, and same artist when both are known.
static BOOL MSLSLyricsMatch(void) {
    NSString *t = gLSInfo[@"kMRMediaRemoteNowPlayingInfoTitle"], *a = gLSInfo[@"kMRMediaRemoteNowPlayingInfoArtist"];
    if (![t isKindOfClass:NSString.class] || !gLyrTitle.length) return NO;
    if ([t caseInsensitiveCompare:gLyrTitle] != NSOrderedSame) return NO;
    if ([a isKindOfClass:NSString.class] && a.length && gLyrArtist.length && [a caseInsensitiveCompare:gLyrArtist] != NSOrderedSame) return NO;
    return YES;
}

static double MSLSElapsed(void) {
    double e = [gLSInfo[@"kMRMediaRemoteNowPlayingInfoElapsedTime"] doubleValue];
    double rate = [gLSInfo[@"kMRMediaRemoteNowPlayingInfoPlaybackRate"] doubleValue];
    id ts = gLSInfo[@"kMRMediaRemoteNowPlayingInfoTimestamp"];
    if (rate > 0 && [ts isKindOfClass:NSDate.class]) e += -[(NSDate *)ts timeIntervalSinceNow] * rate;
    return e;
}

static BOOL MSLSShown(UIView *v) {
    for (UIView *x = v; x; x = x.superview) if (x.hidden || x.alpha < 0.01) return NO;
    return v.window != nil;
}

// The lock screen clock: iOS 15-style SBFLockScreenDateView (what LockscreenRestore brings back),
// or iOS 16's own time view. Returns the clock and, inside it, the time itself.
// Music's notification may not get through: also notice when the file changes.
static void MSLSCheckLyricsFile(void) {
    NSURL *u = [MSPrefs musicFileURL:@"lyrics-now.plist"];
    NSDate *d = u ? [NSFileManager.defaultManager attributesOfItemAtPath:u.path error:nil].fileModificationDate : nil;
    if ((d || gLyrFileDate) && ![d isEqualToDate:gLyrFileDate]) MSLSLoadLyrics();
}

static void MSLSHideLyric(void) {
    if (gLyrLabel && gLyrLabel.alpha > 0) [UIView animateWithDuration:0.25 animations:^{ gLyrLabel.alpha = 0; }];
    gLyrIndex = -2;
}

// The lock screen's main view (moves with it when you swipe to unlock).
static UIView *MSLSLockHost(void) {
    for (UIWindow *w in MSLSAllWindows()) {
        if (w.hidden || !MSLSIsLockWindowName(NSStringFromClass(w.class).lowercaseString)) continue;
        NSMutableArray *stack = [NSMutableArray arrayWithObject:w];
        NSUInteger n = 0;
        while (stack.count && n++ < 1500) {
            UIView *v = stack.lastObject; [stack removeLastObject];
            if ([NSStringFromClass(v.class).lowercaseString isEqualToString:@"cscoversheetview"] && MSLSShown(v)) return v;
            [stack addObjectsFromArray:v.subviews];
        }
    }
    for (UIWindow *w in MSLSAllWindows())
        if (!w.hidden && MSLSIsLockWindowName(NSStringFromClass(w.class).lowercaseString)) return w.rootViewController.view ?: w;
    return nil;
}

// The lyric belongs to the lock screen player: when that's gone (Music closed, player dismissed),
// so is the lyric, even if the last song's info is still cached.
static __weak UIView *gLSPlayerHostRef;
static BOOL MSLSPlayerOnScreen(void) {
    UIView *host = gLSPlayerHostRef;
    if (host) return MSLSShown(host) && host.bounds.size.height > 40;
    return [gLSInfo[@"kMRMediaRemoteNowPlayingInfoPlaybackRate"] doubleValue] > 0;   // player not found: only while playing
}

// Something covers the lock screen: the camera (opened from the lock screen), or the lock screen
// slid aside (today view / camera pages), so the player isn't where you can see it.
static BOOL MSLSCovered(void) {
    UIApplication *app = UIApplication.sharedApplication;
    if ([app respondsToSelector:@selector(_accessibilityFrontMostApplication)]) {
        id front = ((id (*)(id, SEL))objc_msgSend)(app, @selector(_accessibilityFrontMostApplication));
        // Only the camera: the app you locked the phone from (Music) still counts as "in front".
        NSString *bid = [front respondsToSelector:@selector(bundleIdentifier)] ? [front bundleIdentifier] : nil;
        if ([bid.lowercaseString containsString:@"camera"]) return YES;
    }
    UIView *host = gLSPlayerHostRef;
    if (host.window) {
        CGRect r = [host convertRect:host.bounds toCoordinateSpace:host.window.screen.coordinateSpace];
        CGRect sb = host.window.screen.bounds;
        if (CGRectGetMidX(r) < 0 || CGRectGetMidX(r) > sb.size.width) return YES;   // paged off screen
    }
    return NO;
}

static void MSLSLyricsTick(void) {
    NSString *why = !MSP.enabled ? @"tweak off" : !MSP.lsLyrics ? @"setting off" : !gLyrTimes.count ? @"no synced lyrics from Music for this song" :
                    !gLSHasInfo ? @"nothing playing" : !MSLSLyricsMatch() ? @"lyrics are for a different song" :
                    !MSLSIsLocked() ? @"not locked" : !MSLSScreenOn() ? @"screen off" :
                    !MSLSPlayerOnScreen() ? @"no player on the lock screen" : MSLSCovered() ? @"camera or another page is open" : nil;
    if (why) { gLyrHideReason = why; MSLSHideLyric(); return; }
    gLyrHideReason = @"showing";

    UIView *host = gLyrClock;
    if ((!host || !MSLSShown(host)) && CFAbsoluteTimeGetCurrent() - gLyrLastFind > 1.5) {
        gLyrLastFind = CFAbsoluteTimeGetCurrent();
        host = MSLSLockHost();
        gLyrClock = host;
        gLyrClockClass = host ? NSStringFromClass(host.class) : @"lock screen view not found";
    }
    if (!host) { MSLSHideLyric(); return; }

    if (!gLyrLabel) {
        gLyrLabel = [UILabel new];
        gLyrLabel.textAlignment = NSTextAlignmentCenter;
        gLyrLabel.numberOfLines = 2;
        gLyrLabel.lineBreakMode = NSLineBreakByWordWrapping;
        gLyrLabel.adjustsFontSizeToFitWidth = YES;
        gLyrLabel.minimumScaleFactor = 0.7;
        gLyrLabel.textColor = UIColor.whiteColor;
        gLyrLabel.layer.shadowColor = UIColor.blackColor.CGColor;
        gLyrLabel.layer.shadowOpacity = 0.45;
        gLyrLabel.layer.shadowRadius = 8;
        gLyrLabel.layer.shadowOffset = CGSizeZero;
        gLyrLabel.userInteractionEnabled = NO;
        gLyrLabel.alpha = 0;
    }
    if (gLyrLabel.superview != host) { [host addSubview:gLyrLabel]; gLyrIndex = -2; }
    else if (host.subviews.lastObject != gLyrLabel) [host bringSubviewToFront:gLyrLabel];

    // Bottom of the lock screen, clear of the flashlight / camera buttons and the line under them.
    CGRect b = host.bounds;
    CGFloat safeBottom = host.window.safeAreaInsets.bottom;
    CGFloat size = MSP.lsLyricsSize >= 10 ? MSP.lsLyricsSize : 20;
    if (gLyrLabel.font.pointSize != size) gLyrLabel.font = [UIFont systemFontOfSize:size weight:UIFontWeightSemibold];
    CGFloat width = MIN(b.size.width - 72, 340), h = ceil(size * 1.25 * 2 + 4);
    CGFloat low = b.size.height - safeBottom - 66;          // just above the flashlight / camera buttons
    CGFloat high = b.size.height * 0.5 + h / 2;             // middle of the screen
    CGFloat pos = MAX(0, MIN(100, MSP.lsLyricsPosition)) / 100.0;
    CGFloat bottom = low + (high - low) * pos;
    // Anchored by its bottom edge: one line sits as low as two would.
    CGFloat fit = gLyrLabel.text.length ? MIN(h, ceil([gLyrLabel sizeThatFits:CGSizeMake(width, h)].height)) : h;
    CGRect f = CGRectMake(CGRectGetMidX(b) - width / 2, bottom - fit, width, fit);
    // Compare bounds + centre, not frame: the frame includes the rise animation's transform.
    CGPoint c = CGPointMake(CGRectGetMidX(f), CGRectGetMidY(f));
    if (!CGSizeEqualToSize(gLyrLabel.bounds.size, f.size) || fabs(gLyrLabel.center.x - c.x) > 0.5 || fabs(gLyrLabel.center.y - c.y) > 0.5) {
        gLyrLabel.bounds = CGRectMake(0, 0, f.size.width, f.size.height);
        gLyrLabel.center = c;
    }

    double t = MSLSElapsed() + 0.15;
    NSInteger idx = -1;
    for (NSInteger i = 0; i < (NSInteger)gLyrTimes.count; i++) { if (gLyrTimes[i].doubleValue <= t) idx = i; else break; }
    if (idx == gLyrIndex) return;
    BOOL first = gLyrIndex < 0;
    gLyrIndex = idx;
    NSString *text = idx >= 0 ? gLyrTexts[idx] : nil;
    if (idx >= 0 && !text.length) text = @"♪";
    if (!text) { [UIView animateWithDuration:0.25 animations:^{ gLyrLabel.alpha = 0; }]; return; }
    gLyrLabel.text = text;
    CGFloat fit2 = MIN(h, ceil([gLyrLabel sizeThatFits:CGSizeMake(width, h)].height));
    gLyrLabel.transform = CGAffineTransformIdentity;
    gLyrLabel.frame = CGRectMake(CGRectGetMidX(b) - width / 2, bottom - fit2, width, fit2);
    if (!first) {   // new line rises gently into place
        gLyrLabel.transform = CGAffineTransformMakeTranslation(0, 12);
        gLyrLabel.layer.opacity = 0.3;
        [UIView animateWithDuration:0.4 delay:0 usingSpringWithDamping:0.85 initialSpringVelocity:0 options:0 animations:^{
            gLyrLabel.transform = CGAffineTransformIdentity;
            gLyrLabel.layer.opacity = 1;
        } completion:nil];
    }
    if (gLyrLabel.alpha < 0.99) [UIView animateWithDuration:0.25 animations:^{ gLyrLabel.alpha = 1; }];
}

#pragma mark - Scan

static NSString *gLastReport;
static CFAbsoluteTime gLastReportWrite;

static void MSLSWriteReport(NSString *text) {
    // Compare without the date line (it changes every time), and never write more than every 10 s:
    // this runs on SpringBoard's main thread.
    NSRange firstLines = [text rangeOfString:@"\n\n"];
    NSString *body = firstLines.location != NSNotFound ? [text substringFromIndex:firstLines.location] : text;
    CFAbsoluteTime since = CFAbsoluteTimeGetCurrent() - gLastReportWrite;
    if (since < 10 || ([body isEqualToString:gLastReport] && since < 60)) return;
    gLastReport = body;
    gLastReportWrite = CFAbsoluteTimeGetCurrent();
    [NSFileManager.defaultManager createDirectoryAtPath:kReportPath.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
    [text writeToFile:kReportPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
    NSURL *copy = [MSPrefs musicFileURL:@"lockscreen-report.txt"];   // so a report shared from Music has it too
    if (copy) {
        [NSFileManager.defaultManager createDirectoryAtURL:copy.URLByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
        [text writeToURL:copy atomically:YES encoding:NSUTF8StringEncoding error:nil];
    }
}

#pragma mark - Settings for MediaRemoteUI (it can't read our files)

static uint32_t MSLSRGB(UIColor *c) {
    CGFloat r = 0, g = 0, b = 0, a = 0;
    if (!c || ![c getRed:&r green:&g blue:&b alpha:&a]) return 0;
    return ((uint32_t)lround(r * 255) << 16) | ((uint32_t)lround(g * 255) << 8) | (uint32_t)lround(b * 255);
}

// Built-in NextUp 3 reads its switches from a notify-state word (see NextUp/NUPrefs.h);
// publish MusicStuff's Up Next settings into it, like NextUp's own Settings pane did.
static void MSPublishNextUp(void) {
    MSPrefs *p = MSP;
    uint64_t m = kNUStateValidBit;
    if (p.enabled && p.nuEnabled) m |= kNUStateMaster;
    if (p.nuMusic) m |= kNUStateAppMusic;
    if (p.nuPodcasts) m |= kNUStateAppPodcasts;
    if (p.nuYouTubeMusic) m |= kNUStateAppYouTubeMusic;
    if (p.nuYouTube) m |= kNUStateAppYouTube;
    if (p.nuSpotify) m |= kNUStateAppSpotify;
    if (p.nuSoundCloud) m |= kNUStateAppSoundCloud;
    if (p.nuLockScreen) m |= kNUStateLockScreen;
    if (p.nuDynamicIsland) m |= kNUStateDynamicIsland;
    if (p.nuControlCenter) m |= kNUStateControlCenter;
    m |= (kNUStateMaster | kNUStateAppMusic | kNUStateAppPodcasts | kNUStateAppYouTubeMusic | kNUStateAppYouTube |
          kNUStateAppSpotify | kNUStateAppSoundCloud | kNUStateLockScreen | kNUStateDynamicIsland | kNUStateControlCenter) << kNUStateKnownShift;
    MSLSSetState(kNUStateNotify, m);
    notify_post(kNUStateNotify);
}

static void MSLSPublishSettings(void) {
    MSPublishNextUp();
    MSPrefs *p = MSP;
    uint64_t flags = 0;
    if (p.enabled) flags |= MSLSFlagEnabled;
    if (p.lsGlassPlayer) flags |= MSLSFlagGlass;
    if (p.lsHideAirPlay) flags |= MSLSFlagHideAirPlay;
    if (p.lsHideVolume) flags |= MSLSFlagHideVolume;
    if (p.lsHideRouteLabel) flags |= MSLSFlagHideRoute;
    if (p.lsSwipeTitle) flags |= MSLSFlagSwipe;
    if (p.lsNoBigArt) flags |= MSLSFlagNoBigArt;
    NSString *layout = [p stringForKey:@"lsLayout"];
    if ([layout isEqualToString:@"compact"]) flags |= MSLSFlagCompact;
    if ([layout isEqualToString:@"big"]) flags |= MSLSFlagBig;
    if ([p boolForKey:@"lsTransparent"]) flags |= MSLSFlagTransparent;
    if ([p boolForKey:@"lsHideTimes"]) flags |= MSLSFlagHideTimes;
    if ([p boolForKey:@"lsHideProgress"]) flags |= MSLSFlagHideProgress;
    if ([p boolForKey:@"lsHideViz"]) flags |= MSLSFlagHideViz;
    if ([p boolForKey:@"lsHideHeadphones"]) flags |= MSLSFlagHideHeadphones;
    if ([p boolForKey:@"lsHidePrev"]) flags |= MSLSFlagHidePrev;
    if ([p boolForKey:@"lsHideNext"]) flags |= MSLSFlagHideNext;
    if ([p boolForKey:@"lsHideControls"]) flags |= MSLSFlagHideControls;
    MSLSSetState(MSLS_FLAGS, flags);
    notify_post(MSLS_CHANGED);
}

static NSString *MSLSMRUIStatusText(void) {
    uint64_t s = MSLSGetState(MSLS_STATUS);
    if (!(s & MSRStatusLoaded)) return @"MusicStuff in MediaRemoteUI: no status yet (not loaded, or the player hasn't been shown since installing).";
    NSTimeInterval at = (double)(s >> 32);
    NSString *when = at > 0 ? [NSString stringWithFormat:@"%.0f s ago", NSDate.date.timeIntervalSince1970 - at] : @"unknown";
    return [NSString stringWithFormat:@"MusicStuff in MediaRemoteUI: loaded (last check %@)\n  Settings received: %@\n  Player artwork found: %@%@\n  Song name found: %@   Drag-to-skip attached: %@\n  Labels: %llu   Route buttons: %llu   Volume controls: %llu   Windows: %llu",
            when, (s & MSRStatusGotSettings) ? @"yes" : @"no", (s & MSRStatusCardFound) ? @"yes" : @"no", (s & MSRStatusTinted) ? @"" : @"",
            (s & MSRStatusTitleFound) ? @"yes" : @"no", (s & MSRStatusSwipe) ? @"yes" : @"no",
            (s >> 8) & 0xFF, (s >> 16) & 0xF, (s >> 20) & 0xF, (s >> 24) & 0xF];
}

#pragma mark - Drag the song name to skip (recognized here, drawn in MediaRemoteUI)

typedef void (*MRSetElapsedFn)(double);
static void MSLSPreviousSong(void) {
    if (!MRSendCommand) return;
    double elapsed = [gLSInfo[@"kMRMediaRemoteNowPlayingInfoElapsedTime"] doubleValue];
    double rate = [gLSInfo[@"kMRMediaRemoteNowPlayingInfoPlaybackRate"] doubleValue];
    id ts = gLSInfo[@"kMRMediaRemoteNowPlayingInfoTimestamp"];
    if (rate > 0 && [ts isKindOfClass:NSDate.class]) elapsed += -[(NSDate *)ts timeIntervalSinceNow] * rate;
    if (elapsed <= 3) { MRSendCommand(5, NULL); return; }
    // More than 3 s in, "previous" only restarts the song: restart first, then go back.
    static MRSetElapsedFn setElapsed;
    if (!setElapsed) setElapsed = (MRSetElapsedFn)dlsym(RTLD_DEFAULT, "MRMediaRemoteSetElapsedTime");
    if (setElapsed) setElapsed(0);
    else MRSendCommand(5, NULL);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ MRSendCommand(5, NULL); });
}

static void MSLSSendDrag(int phase, CGFloat dx) {
    int64_t d = MAX(-30000, MIN(30000, (int64_t)lround(dx)));
    MSLSSetState(MSLS_DRAG, (uint64_t)phase | ((uint64_t)(d + 32768) << 8));
    notify_post(MSLS_DRAG_POST);
}

@interface MSLSDrag : NSObject <UIGestureRecognizerDelegate>
@property (nonatomic) BOOL committed;
@property (nonatomic, strong) UIView *snapshot;   // the card (picture of the artwork + song name), moved with the finger
@property (nonatomic, strong) UIView *clip;       // full-size layer the card moves in (with a hole under the visualizer)
@property (nonatomic) CFAbsoluteTime lastDragTime;
@property (nonatomic) CGFloat activeDir;           // finger direction once locked: -1 left (next), +1 right (previous)
@property (nonatomic) CGFloat lastAdj;             // NextUp's currentItem.transform.tx
@end

// Same feel as the built-in Up Next row (NextUp 3's carousel), so both swipes match:
static const CGFloat kMSSwipeLock = 8.0;           // pt before the direction locks
static const CGFloat kMSSwipeCommitFraction = 0.28;
static const CGFloat kMSSwipeCommitVelocity = 500.0;
static const CGFloat kMSSwipeBackDamping = 0.82;
static const CGFloat kMSSpringVelocityMax = 10.0;

// Where MediaRemoteUI says the song name is (player coordinates); falls back to the top row.
static CGRect MSLSNameRect(UIView *host) {
    uint64_t s = MSLSGetState(MSLS_NAMERECT);
    CGRect r = CGRectMake(s & 0xFFFF, (s >> 16) & 0xFFFF, (s >> 32) & 0xFFFF, (s >> 48) & 0xFFFF);
    if (r.size.width < 20 || r.size.height < 10 || CGRectGetMaxX(r) > host.bounds.size.width + 1 || CGRectGetMaxY(r) > host.bounds.size.height + 1) {
        CGFloat w = host.bounds.size.width, h = host.bounds.size.height;
        r = CGRectMake(w * 0.24, h * 0.05, w * 0.6, h * 0.28);
    }
    return r;
}

@implementation MSLSDrag
+ (instancetype)shared { static MSLSDrag *d; static dispatch_once_t o; dispatch_once(&o, ^{ d = [self new]; }); return d; }

// Start only for sideways drags in the top part of the card (artwork + song name row).
- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)g {
    if (!MSP.enabled || !MSP.lsSwipeTitle) return NO;
    if ([g isKindOfClass:UITapGestureRecognizer.class]) return CFAbsoluteTimeGetCurrent() - self.lastDragTime < 0.6;   // tap blocker
    UIPanGestureRecognizer *pan = (UIPanGestureRecognizer *)g;
    // Only on the song title row, never on the Up Next row or the controls.
    CGRect track = MSLSTrackRect(pan.view);
    if (CGRectIsEmpty(track) || !CGRectContainsPoint(track, [pan locationInView:pan.view])) return NO;
    // NextUp's rule: bail only when the drag is clearly vertical; 1.5:1 so diagonal flicks still count.
    CGPoint v = [pan velocityInView:pan.view];
    if (fabs(v.x) < 1.0 && fabs(v.y) < 1.0) return YES;
    return fabs(v.x) * 1.5 >= fabs(v.y);
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)g shouldReceiveTouch:(UITouch *)touch {
    [MSLSHaptics() prepare];   // NextUp primes the Taptic Engine at touch-down
    return YES;
}

// The lock screen's own sideways paging (camera / widgets) and taps wait for this drag to fail first.
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)g shouldBeRequiredToFailByGestureRecognizer:(UIGestureRecognizer *)other {
    if (other == g) return NO;
    return [other isKindOfClass:UIPanGestureRecognizer.class] || [other isKindOfClass:UITapGestureRecognizer.class];
}

- (void)swallow:(UITapGestureRecognizer *)t {}

- (void)removeSnapshot {
    [self.clip removeFromSuperview];
    self.clip = nil;
    self.snapshot = nil;
}

// A full-size, non-interactive layer over the player that the card moves inside. A hole is cut
// where the visualizer is, so the real (animating) visualizer shows through: the card passes under it.
- (UIView *)makeClipIn:(UIView *)host {
    UIView *clip = [[UIView alloc] initWithFrame:host.bounds];
    clip.userInteractionEnabled = NO;
    clip.clipsToBounds = YES;
    CGRect viz = MSLSUnpackRect(MSLSGetState(MSLS_VIZRECT));
    if (viz.size.width >= 8 && viz.size.height >= 8 && CGRectContainsRect(CGRectInset(host.bounds, -2, -2), viz)) {
        CAShapeLayer *mask = [CAShapeLayer layer];
        UIBezierPath *path = [UIBezierPath bezierPathWithRect:host.bounds];
        [path appendPath:[UIBezierPath bezierPathWithRoundedRect:viz cornerRadius:8]];
        mask.path = path.CGPath;
        mask.fillRule = kCAFillRuleEvenOdd;
        clip.layer.mask = mask;
    }
    return clip;
}

// The artwork + song name, plain: no outline, shadow or rounded corners (like Up Next's swipe).
- (UIView *)makeCardWithSnapshot:(UIView *)snap frame:(CGRect)r {
    UIView *card = [[UIView alloc] initWithFrame:r];
    card.userInteractionEnabled = NO;
    snap.frame = card.bounds;
    [card addSubview:snap];
    return card;
}

// Just slides sideways with the finger.
static CGAffineTransform MSLSCardTransform(CGFloat dx) {
    return CGAffineTransformMakeTranslation(dx, 0);
}

// The title swipe is NextUp 3's row swipe, line for line (NUNextUpRowView -panned:): SpringBoard
// recognizes it (it gets the touches before the lock screen pages), MediaRemoteUI draws it.
static void MSLSSendDragV(int phase, CGFloat v) { MSLSSendDrag(phase, MAX(-30000, MIN(30000, v))); }

static UIImpactFeedbackGenerator *MSLSHaptics(void) {
    static UIImpactFeedbackGenerator *h;
    if (!h) h = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];   // NextUp's -nu_haptics
    return h;
}

// Where the title track is, in the player host's points (published by MediaRemoteUI).
static CGRect MSLSTrackRect(UIView *host) {
    CGRect r = MSLSUnpackRect(MSLSGetState(MSLS_TRACKRECT));
    if (r.size.width < 40 || r.size.height < 20) return CGRectZero;
    return CGRectIntersection(r, host.bounds);
}

// dir: physical finger direction, -1 = left (next song), +1 = right (previous song).
- (void)commitDir:(CGFloat)dir velocity:(CGFloat)vx {
    self.committed = YES;
    [MSLSHaptics() impactOccurred];
    MSLSSendDragV(dir < 0 ? MSLSDragCommitNext : MSLSDragCommitPrevious, vx);
    if (dir < 0) { if (MRSendCommand) MRSendCommand(4, NULL); }
    else MSLSPreviousSong();
}

- (void)cancelSwipeWithVelocity:(CGFloat)vx {
    self.committed = YES;
    MSLSSendDragV(MSLSDragRelease, vx);
}

- (void)panned:(UIPanGestureRecognizer *)g {
    UIView *host = g.view;
    CGFloat W = MSLSTrackRect(host).size.width;
    if (W <= 0) W = host.bounds.size.width;
    CGFloat tx = [g translationInView:host].x;
    self.lastDragTime = CFAbsoluteTimeGetCurrent();
    switch (g.state) {
        case UIGestureRecognizerStateBegan:
            self.committed = NO;
            self.activeDir = 0;
            self.lastAdj = 0;
            MSLSSendDrag(MSLSDragHide, 0);   // MediaRemoteUI pictures the title into its track
            break;
        case UIGestureRecognizerStateChanged: {
            if (self.committed) break;
            if (self.activeDir == 0) {
                if (fabs(tx) < kMSSwipeLock) break;   // not yet committed to a direction
                self.activeDir = (tx < 0) ? -1 : 1;
            }
            CGFloat eff = tx - self.activeDir * kMSSwipeLock;
            if (self.activeDir < 0) eff = MIN(eff, 0.0); else eff = MAX(eff, 0.0);
            self.lastAdj = eff;   // both directions are allowed for the title (no rubber band)
            MSLSSendDragV(MSLSDragMove, eff);
            break;
        }
        case UIGestureRecognizerStateEnded: {
            if (self.committed) break;
            CGFloat vx = [g velocityInView:host].x;
            CGFloat dir = self.activeDir;
            BOOL flick = fabs(vx) > kMSSwipeCommitVelocity && ((vx < 0 ? -1 : 1) == dir);
            BOOL past = fabs(tx) > W * kMSSwipeCommitFraction;
            if (dir != 0 && (flick || past)) [self commitDir:dir velocity:vx];
            else [self cancelSwipeWithVelocity:vx];
            break;
        }
        case UIGestureRecognizerStateCancelled: {
            if (self.committed) break;
            CGFloat dir = self.activeDir;
            if (dir != 0 && fabs(self.lastAdj) > W * kMSSwipeCommitFraction) [self commitDir:dir velocity:0];
            else [self cancelSwipeWithVelocity:0];
            break;
        }
        default:
            if (!self.committed) [self cancelSwipeWithVelocity:0];
            break;
    }
}
@end

static const void *kDragKey = &kDragKey;
static __weak UIView *gLSPlayerHost;

// Lock screen paging (camera / widgets) is a system gesture under the player. Like NextUp does for its
// row, make it fail when a touch starts on the Up Next row or the song title, so those swipes stay ours.
static BOOL MSLSBlockPaging(UIGestureRecognizer *gr, NSSet<UITouch *> *touches) {
    UIView *host = gLSPlayerHost;
    if (!host.window || !MSLSIsLocked()) return NO;
    UIWindow *win = gr.view.window;
    if (!win || ![NSStringFromClass(win.class) containsString:@"CoverSheet"]) return NO;
    CGRect row = MSLSUnpackRect(MSLSGetState(MSLS_ROWRECT));
    CGRect track = (MSP.enabled && MSP.lsSwipeTitle) ? MSLSUnpackRect(MSLSGetState(MSLS_TRACKRECT)) : CGRectZero;
    for (UITouch *t in touches) {
        CGPoint p = [t locationInView:host];
        if (!CGRectContainsPoint(host.bounds, p)) continue;
        if (row.size.height > 10 && CGRectContainsPoint(CGRectInset(row, 0, -6), p)) return YES;
        if (track.size.height > 10 && CGRectContainsPoint(track, p)) return YES;
    }
    return NO;
}
static void (*orig_paging_began)(UIGestureRecognizer *, SEL, NSSet *, UIEvent *);
static void hook_paging_began(UIGestureRecognizer *self, SEL _cmd, NSSet *touches, UIEvent *event) {
    if (MSLSBlockPaging(self, touches)) { self.state = UIGestureRecognizerStateFailed; return; }
    orig_paging_began(self, _cmd, touches, event);
}
static void (*orig_scrollpan_began)(UIGestureRecognizer *, SEL, NSSet *, UIEvent *);
static void hook_scrollpan_began(UIGestureRecognizer *self, SEL _cmd, NSSet *touches, UIEvent *event) {
    if (MSLSBlockPaging(self, touches)) { self.state = UIGestureRecognizerStateFailed; return; }
    orig_scrollpan_began(self, _cmd, touches, event);
}

static void MSLSAttachDrag(UIView *playerHost) {
    gLSPlayerHost = playerHost;
    gLSPlayerHostRef = playerHost;
    if (objc_getAssociatedObject(playerHost, kDragKey)) return;
    MSLSDrag *d = [MSLSDrag shared];
    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:d action:@selector(panned:)];
    pan.delegate = d;
    pan.maximumNumberOfTouches = 1;
    pan.cancelsTouchesInView = YES;   // once it's a drag, the player's buttons don't also get it
    [playerHost addGestureRecognizer:pan];
    // Swallows a tap right after a drag, so letting go doesn't open Music.
    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:d action:@selector(swallow:)];
    tap.delegate = d;
    tap.cancelsTouchesInView = YES;
    [playerHost addGestureRecognizer:tap];
    objc_setAssociatedObject(playerHost, kDragKey, pan, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static void MSLSScan(void) {
    BOOL locked = MSLSIsLocked();
    NSMutableString *report = [NSMutableString string];
    [report appendFormat:@"MusicStuff lock screen report\n%@\niOS %@\n\n", [NSDate date], UIDevice.currentDevice.systemVersion];
    [report appendFormat:@"Enabled: %@   Glass player: %@   Artwork background: %@\n", MSP.enabled ? @"yes" : @"no",
     MSP.lsGlassPlayer ? @"on" : @"off", MSP.lsArtworkBackground ? @"on" : @"off"];
    [report appendFormat:@"%@\n%@\n\n", MSLSMRUIStatusText(), MSLSCardStatus()];
    {
        NSString *tree = [NSString stringWithContentsOfFile:MSLS_TREE_PATH encoding:NSUTF8StringEncoding error:nil];
        NSDate *at = [NSFileManager.defaultManager attributesOfItemAtPath:MSLS_TREE_PATH error:nil].fileModificationDate;
        [report appendFormat:@"Lock screen player views (from MediaRemoteUI, %@):\n%@\n\n", at ?: @"never written",
         tree.length ? tree : @"  none yet: look at the lock screen with music playing, then share the report again"];
    }
    [report appendFormat:@"Discord status: %@\nReachability player: %@\n\n", [MSDiscord.shared statusLine], MSReachStatusLine()];
    NSString *sbCrash = MSLSSpringBoardCrashSummary();
    if (sbCrash) [report appendFormat:@"Last SpringBoard crash (6 h):\n%@\n", sbCrash];
    [report appendFormat:@"Lock screen lyrics: %@   lyrics for: %@ (%lu synced lines, %@)\n  Lyrics file: %@\n  Shown in: %@\n  Last state: %@ (song now: %@)\n\n", MSP.lsLyrics ? @"on" : @"off",
     gLyrKey.length ? gLyrKey : @"none", (unsigned long)gLyrTimes.count, MSLSLyricsMatch() ? @"matches what's playing" : @"not the playing song",
     gLyrFileStatus, gLyrClockClass ?: @"not looked for yet", gLyrHideReason, gLSInfo[@"kMRMediaRemoteNowPlayingInfoTitle"] ?: @"?"];
    [report appendFormat:@"Phone locked: %@\nNow playing info: %@, %@, artwork %@\n\n", locked ? @"yes" : @"no",
     MRGetInfo ? (gLSHasInfo ? @"found" : @"nothing playing") : @"MediaRemote not loaded",
     gLSPlaying ? @"playing" : @"paused/stopped", gLSArtwork ? @"yes" : @"no"];

    NSMutableArray<UIWindow *> *lockWindows = [NSMutableArray array], *otherWindows = [NSMutableArray array];
    [report appendString:@"Visible windows:\n"];
    for (UIWindow *w in MSLSAllWindows()) {
        if (w.hidden || w.alpha < 0.01) continue;
        NSString *n = NSStringFromClass(w.class);
        BOOL lockish = MSLSIsLockWindowName(n.lowercaseString);
        [report appendFormat:@"  %@%@ level=%.0f\n", n, lockish ? @"  <- lock screen" : @"", w.windowLevel];
        if (lockish) [lockWindows addObject:w];
        else if (locked && !MSLSIsControlCenterName(n.lowercaseString) && ![n.lowercaseString containsString:@"homescreen"]) [otherWindows addObject:w];
    }
    // Lock screen replacements may use their own windows: if none is named like a lock screen, scan the rest.
    if (!lockWindows.count && locked) {
        [lockWindows addObjectsFromArray:otherWindows];
        [report appendString:@"(No window named like a lock screen: scanning all visible windows)\n"];
    }
    if (!locked && !lockWindows.count) {
        [report appendString:@"\nNot on the lock screen right now, nothing scanned.\n"];
        MSLSWriteReport(report);
        return;
    }

    NSMutableArray<UIView *> *players = [NSMutableArray array];
    NSMutableDictionary<NSString *, NSNumber *> *interesting = [NSMutableDictionary dictionary];
    NSUInteger routes = 0, volumes = 0, routeTexts = 0, visitedTotal = 0;
    UIView *coverSheetView = nil;
    MSPrefs *p = MSP;

    for (UIWindow *w in lockWindows) {
        NSMutableArray *stack = [NSMutableArray arrayWithObject:w];
        NSMutableArray *depthStack = [NSMutableArray arrayWithObject:@0];
        NSUInteger visited = 0;
        while (stack.count && visited++ < 8000) {
            UIView *v = stack.lastObject; [stack removeLastObject];
            [depthStack removeLastObject];
            for (UIView *s in v.subviews) { [stack addObject:s]; [depthStack addObject:@0]; }
            if ([v isKindOfClass:MSLSArtworkView.class]) continue;
            NSString *n = NSStringFromClass(v.class).lowercaseString;

            if ([n isEqualToString:@"cscoversheetview"] && !coverSheetView) coverSheetView = v;
            if (MSLSHas(n, @[@"nowplaying", @"media", @"mru", @"mpu", @"platter", @"coversheet", @"adjunct", @"route", @"volume", @"transport", @"artwork", @"lockscreen"])) {
                NSString *name = NSStringFromClass(v.class);
                interesting[name] = @(interesting[name].integerValue + 1);
            }

            BOOL inControlCenter = NO, inPlayer = NO;
            for (UIView *a = v.superview; a; a = a.superview) {
                NSString *an = NSStringFromClass(a.class).lowercaseString;
                if (MSLSIsControlCenterName(an)) { inControlCenter = YES; break; }
                if (MSLSIsPlayerName(an)) inPlayer = YES;
            }
            if (inControlCenter) continue;

            if (MSLSIsPlayerName(n) && !inPlayer && v.bounds.size.width > 150 && v.bounds.size.height > 60) [players addObject:v];

            if (inPlayer || MSLSIsPlayerName(n)) {
                NSString *label = [NSString stringWithFormat:@"%@ %@", v.accessibilityLabel ?: @"", v.accessibilityIdentifier ?: @""].lowercaseString;
                BOOL isRoute = MSLSHas(n, @[@"routingbutton", @"routepicker", @"routebutton", @"airplay"]) || ([v isKindOfClass:UIControl.class] && MSLSHas(label, @[@"airplay", @"route"]));
                BOOL isVolume = MSLSHas(n, @[@"volume"]) || ([v isKindOfClass:UISlider.class] && MSLSHas(label, @[@"volume"]));
                BOOL isRouteText = MSLSHas(n, @[@"routelabel", @"routinglabel", @"devicelabel"]);
                if (isRoute) { routes++; MSLSSetHidden(v, p.enabled && p.lsHideAirPlay); }
                if (isVolume) { volumes++; MSLSSetHidden(v, p.enabled && p.lsHideVolume); }
                if (isRouteText) { routeTexts++; MSLSSetHidden(v, p.enabled && p.lsHideRouteLabel); }
            }
        }
        visitedTotal += visited;
    }

    // Style each player we found

    // Artwork background: behind the cover sheet's content (or the lock window's root view)
    UIView *host = coverSheetView;
    if (!host) for (UIWindow *w in lockWindows) if (MSLSIsLockWindowName(NSStringFromClass(w.class).lowercaseString)) { host = w.rootViewController.view; break; }
    if (!host && locked) host = lockWindows.firstObject.rootViewController.view;
    MSLSArtworkView *art = nil;
    for (UIView *s in host.subviews) if ([s isKindOfClass:MSLSArtworkView.class]) art = (MSLSArtworkView *)s;
    if (host && p.enabled && p.lsArtworkBackground) {
        if (!art) { art = [[MSLSArtworkView alloc] initWithFrame:host.bounds]; [host insertSubview:art atIndex:0]; }
        else if (host.subviews.firstObject != art) [host sendSubviewToBack:art];
        art.frame = host.bounds;
    }

    // Things on the lock screen the cover must not sit behind, plus any views hosting another
    // process's content (the player can be drawn out of process and only shown here).
    NSMutableArray<NSValue *> *avoid = [NSMutableArray array];
    NSMutableArray<NSString *> *hosted = [NSMutableArray array];
    if (host) {
        NSArray *blockers = @[@"sbflockscreendateview", @"csprominentdisplayview", @"_uiscenelayerhostcontainerview",
                              @"ncnotificationlistsupplementaryhostingview", @"ncnotificationlistcell", @"plplatterview", @"jikanplatterview",
                              @"csquickactionsview", @"csfixedfooterview", @"csactivityitemcontentview"];
        NSArray *hosts = @[@"sbdeviceapplicationsceneview", @"_uiscenelayerhostcontainerview", @"_uiscenepresentationview", @"ncnotificationlistsupplementaryhostingview", @"_uiremoteview"];
        NSMutableArray *stack = [NSMutableArray arrayWithObject:host];
        NSUInteger visited = 0;
        while (stack.count && visited++ < 4000) {
            UIView *v = stack.lastObject; [stack removeLastObject];
            [stack addObjectsFromArray:v.subviews];
            if ([v isKindOfClass:MSLSArtworkView.class]) continue;
            NSString *n = NSStringFromClass(v.class).lowercaseString;
            BOOL visible = !v.hidden && v.alpha > 0.05 && v.window;
            if (!visible) continue;
            CGRect r = [v convertRect:v.bounds toView:art ?: host];
            if ([blockers containsObject:n] && r.size.height > 20 && r.size.height < host.bounds.size.height * 0.9) [avoid addObject:[NSValue valueWithCGRect:r]];
            if ([hosts containsObject:n]) {
                // LockscreenRestore's player card: MediaRemoteUI content shown through this hosting view.
                if ([n isEqualToString:@"ncnotificationlistsupplementaryhostingview"] && r.size.height > 40) { MSLSAttachDrag(v); MSLSMaskCard(v); }
                NSString *ident = nil, *process = nil;
                for (NSString *path in @[@"sceneHandle.application.bundleIdentifier", @"sceneHandle.sceneIdentifier", @"scene.identifier",
                                         @"_scene.identifier", @"presentedScene.identifier", @"sceneIdentifier"]) {
                    @try { id val = [v valueForKeyPath:path]; if ([val isKindOfClass:NSString.class] && [val length]) { ident = val; break; } }
                    @catch (__unused NSException *e) {}
                }
                // Which process draws it (needed to load MusicStuff into that process later).
                for (NSString *path in @[@"presentedScene.clientProcess.bundleIdentifier", @"presentedScene.clientProcess.name",
                                         @"presentedScene.clientHandle.bundleIdentifier", @"presentedScene.clientHandle.processHandle.name",
                                         @"scene.clientProcess.bundleIdentifier", @"scene.clientProcess.name",
                                         @"scene.clientHandle.bundleIdentifier", @"_scene.clientProcess.bundleIdentifier"]) {
                    @try { id val = [v valueForKeyPath:path]; if ([val isKindOfClass:NSString.class] && [val length]) { process = val; break; } }
                    @catch (__unused NSException *e) {}
                }
                [hosted addObject:[NSString stringWithFormat:@"  %@ %.0fx%.0f at y=%.0f  scene: %@  process: %@", NSStringFromClass(v.class),
                                   r.size.width, r.size.height, r.origin.y, ident ?: @"(unknown)", process ?: @"(unknown)"]];
            }
        }
    }
    if (art) { art.avoidRects = avoid; [art setNeedsLayout]; [art layoutIfNeeded]; }
    [art refresh];

    [report appendFormat:@"\nScanned %lu views in %lu window(s)\n", (unsigned long)visitedTotal, (unsigned long)lockWindows.count];
    [report appendFormat:@"Players found: %lu\n", (unsigned long)players.count];
    for (UIView *pl in players) {
        UIView *platter = MSLSPlatterFor(pl);
        [report appendFormat:@"  %@ %.0fx%.0f  card: %@\n", NSStringFromClass(pl.class), pl.bounds.size.width, pl.bounds.size.height, NSStringFromClass(platter.class)];
    }
    [report appendFormat:@"AirPlay buttons: %lu   Volume controls: %lu   Device lines: %lu\n", (unsigned long)routes, (unsigned long)volumes, (unsigned long)routeTexts];
    [report appendFormat:@"Artwork host: %@\n", host ? NSStringFromClass(host.class) : @"none found"];
    [report appendFormat:@"\nViews showing another process's content (%lu):\n", (unsigned long)hosted.count];
    for (NSString *h in hosted) [report appendFormat:@"%@\n", h];
    if (!players.count && hosted.count) [report appendString:@"  -> the player is probably drawn by one of these, outside SpringBoard\n"];
    [report appendString:@"\nRelated classes on screen:\n"];
    for (NSString *k in [interesting.allKeys sortedArrayUsingSelector:@selector(compare:)]) [report appendFormat:@"  %@ x%@\n", k, interesting[k]];

    // Every class under the lock screen view, so a player with an unexpected name still shows up.
    if (coverSheetView) {
        NSMutableDictionary<NSString *, NSNumber *> *all = [NSMutableDictionary dictionary];
        NSMutableArray *stack = [NSMutableArray arrayWithObject:coverSheetView];
        NSUInteger visited = 0;
        while (stack.count && visited++ < 4000) {
            UIView *v = stack.lastObject; [stack removeLastObject];
            [stack addObjectsFromArray:v.subviews];
            if ([v isKindOfClass:MSLSArtworkView.class] || [v.superview isKindOfClass:MSLSArtworkView.class]) continue;
            NSString *name = NSStringFromClass(v.class);
            all[name] = @(all[name].integerValue + 1);
        }
        NSArray *names = [all.allKeys sortedArrayUsingSelector:@selector(compare:)];
        [report appendFormat:@"\nAll classes under CSCoverSheetView (%lu):\n", (unsigned long)names.count];
        NSUInteger shown = 0;
        for (NSString *k in names) { if (shown++ >= 250) { [report appendString:@"  …\n"]; break; } [report appendFormat:@"  %@ x%@\n", k, all[k]]; }
    }

    // Don't let the scan taken during the unlock animation (player already gone) replace a
    // report from this lock that did find the player.
    static CFAbsoluteTime lastPlayerReport;
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (players.count) {
        lastPlayerReport = now;
        MSLSWriteReport(report);
    } else if (now - lastPlayerReport >= 120) {
        MSLSWriteReport(report);
    }
}

static BOOL gScanQueued;
static void MSLSScanSoon(void) {
    if (gScanQueued) return;
    static CFAbsoluteTime lastScan;
    if (CFAbsoluteTimeGetCurrent() - lastScan < 0.8) {   // layout storms: at most about once a second
        gScanQueued = YES;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            gScanQueued = NO; lastScan = CFAbsoluteTimeGetCurrent();
            @try { MSLSScan(); } @catch (NSException *e) {}
        });
        return;
    }
    lastScan = CFAbsoluteTimeGetCurrent();
    gScanQueued = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        gScanQueued = NO;
        @try { MSLSScan(); } @catch (NSException *e) { MSLSWriteReport([NSString stringWithFormat:@"Scan failed: %@", e]); }
    });
}


#pragma mark - Relaunching Music after "Restart Music"

// Music can't reopen itself, so MusicStuff (in Music or in Settings) posts a notification and
// SpringBoard opens Music again once the old process is gone.
static void MSLSLaunchMusic(BOOL inBackground, int attempt) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        UIApplication *sb = UIApplication.sharedApplication;
        SEL launch = NSSelectorFromString(@"launchApplicationWithIdentifier:suspended:");
        BOOL ok = NO;
        if ([sb respondsToSelector:launch]) {
            ok = ((BOOL (*)(id, SEL, id, BOOL))objc_msgSend)(sb, launch, @"com.apple.Music", inBackground);
        }
        if (!ok && !inBackground) {
            Class ws = NSClassFromString(@"LSApplicationWorkspace");
            id w = [ws respondsToSelector:@selector(defaultWorkspace)] ? [ws performSelector:@selector(defaultWorkspace)] : nil;
            SEL open = NSSelectorFromString(@"openApplicationWithBundleID:");
            if ([w respondsToSelector:open]) ok = ((BOOL (*)(id, SEL, id))objc_msgSend)(w, open, @"com.apple.Music");
        }
        if (!ok && attempt < 3) MSLSLaunchMusic(inBackground, attempt + 1);
    });
}

#pragma mark - Hooks

static void (*orig_view_setAlpha)(UIView *, SEL, CGFloat);
static void hook_view_setAlpha(UIView *self, SEL _cmd, CGFloat alpha) {
    NSArray *saved = objc_getAssociatedObject(self, kLSHiddenKey);
    if (saved) {   // hidden by us: remember what the system wants for later, stay invisible
        objc_setAssociatedObject(self, kLSHiddenKey, @[@(alpha), saved[1]], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        alpha = 0;
    }
    orig_view_setAlpha(self, _cmd, alpha);
}

static void (*orig_win_layout)(UIWindow *, SEL);
static void hook_win_layout(UIWindow *self, SEL _cmd) {
    orig_win_layout(self, _cmd);
    // Lock screen windows re-layout when the player appears or changes: rescan shortly after.
    static Class lastClass; static BOOL lastWasLock;
    if (self.class != lastClass) { lastClass = self.class; lastWasLock = MSLSIsLockWindowName(NSStringFromClass(self.class).lowercaseString); }
    if (lastWasLock) MSLSScanSoon();
}

// Settings → MusicStuff → "Restart Music": kill Music, then open it again in the background.
// Music can't read iOS's crash logs (sandbox), SpringBoard can: summarize Music's newest crash
// (last 6 hours) into Music's folder so Feature Check reports and the full test can include it.
static NSString *MSLSMusicCrashSummary(void) { return MSLSCrashSummary(@"Music"); }
NSString *MSLSSpringBoardCrashSummary(void) { return MSLSCrashSummary(@"SpringBoard"); }
static NSString *MSLSCrashSummary(NSString *proc) {
    NSString *dir = @"/var/mobile/Library/Logs/CrashReporter";
    NSString *best = nil; NSDate *bestDate = nil;
    NSString *dash = [proc stringByAppendingString:@"-"], *dot = [proc stringByAppendingString:@"."];
    for (NSString *f in [NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:nil]) {
        if (!([f hasPrefix:dash] || [f hasPrefix:dot]) || ![f hasSuffix:@".ips"]) continue;
        NSString *p = [dir stringByAppendingPathComponent:f];
        NSDate *d = [NSFileManager.defaultManager attributesOfItemAtPath:p error:nil].fileModificationDate;
        if (d && (!bestDate || [d compare:bestDate] == NSOrderedDescending)) { best = p; bestDate = d; }
    }
    if (!best || -[bestDate timeIntervalSinceNow] > 6 * 3600) return nil;
    NSString *raw = [NSString stringWithContentsOfFile:best encoding:NSUTF8StringEncoding error:nil];
    NSRange nl = [raw rangeOfString:@"\n"];
    if (nl.location == NSNotFound) return nil;
    NSDictionary *body = [NSJSONSerialization JSONObjectWithData:[[raw substringFromIndex:nl.location + 1] dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
    if (![body isKindOfClass:NSDictionary.class]) return [NSString stringWithFormat:@"%@ (couldn't read it)\n", best.lastPathComponent];
    NSMutableString *o = [NSMutableString stringWithFormat:@"Crash log: %@ (%@)\n", best.lastPathComponent, bestDate];
    NSDictionary *ex = body[@"exception"];
    if ([ex isKindOfClass:NSDictionary.class]) [o appendFormat:@"  Exception: %@ %@ %@\n", ex[@"type"] ?: @"", ex[@"signal"] ?: @"", ex[@"subtype"] ?: @""];
    NSDictionary *term = body[@"termination"];
    if ([term isKindOfClass:NSDictionary.class] && term[@"indicator"]) [o appendFormat:@"  Termination: %@\n", term[@"indicator"]];
    id asi = body[@"asi"];
    if ([asi isKindOfClass:NSDictionary.class]) for (id v in [asi allValues]) [o appendFormat:@"  Info: %@\n", [v isKindOfClass:NSArray.class] ? [v componentsJoinedByString:@" "] : v];
    NSArray *images = body[@"usedImages"];
    NSArray *threads = body[@"threads"];
    NSInteger ft = [body[@"faultingThread"] integerValue];
    NSDictionary *th = [threads isKindOfClass:NSArray.class] && ft < (NSInteger)threads.count ? threads[ft] : nil;
    NSArray *frames = [th isKindOfClass:NSDictionary.class] ? th[@"frames"] : nil;
    // Where an uncaught exception was thrown (the crashed thread then only shows the rethrow).
    NSArray *exFrames = body[@"lastExceptionBacktrace"];
    if ([exFrames isKindOfClass:NSArray.class] && exFrames.count) {
        [o appendString:@"  Exception thrown at:\n"];
        NSUInteger k = 0;
        for (NSDictionary *fr in exFrames) {
            if (k++ >= 30) break;
            NSInteger ii = [fr[@"imageIndex"] integerValue];
            NSDictionary *img = [body[@"usedImages"] isKindOfClass:NSArray.class] && ii < (NSInteger)[body[@"usedImages"] count] ? body[@"usedImages"][ii] : nil;
            NSString *name = [img isKindOfClass:NSDictionary.class] ? (img[@"name"] ?: [img[@"path"] lastPathComponent]) : @"?";
            [o appendFormat:@"    %2lu %@ +0x%llx %@\n", (unsigned long)k - 1, name, [fr[@"imageOffset"] unsignedLongLongValue], fr[@"symbol"] ?: @""];
        }
    }
    [o appendString:@"  Crashed thread:\n"];
    NSUInteger n = 0;
    for (NSDictionary *fr in frames) {
        if (n++ >= 25) break;
        NSInteger ii = [fr[@"imageIndex"] integerValue];
        NSDictionary *img = [images isKindOfClass:NSArray.class] && ii < (NSInteger)images.count ? images[ii] : nil;
        NSString *name = [img isKindOfClass:NSDictionary.class] ? (img[@"name"] ?: [img[@"path"] lastPathComponent]) : @"?";
        [o appendFormat:@"    %2lu %@ +0x%llx %@\n", (unsigned long)n - 1, name, [fr[@"imageOffset"] unsignedLongLongValue], fr[@"symbol"] ?: @""];
    }
    return o;
}

static void MSLSShareMusicCrash(void) {
    NSURL *u = [MSPrefs musicFileURL:@"crash-latest.txt"];
    if (!u) return;
    NSString *s = MSLSMusicCrashSummary();
    if (s) [s writeToURL:u atomically:YES encoding:NSUTF8StringEncoding error:nil];
    else [NSFileManager.defaultManager removeItemAtURL:u error:nil];
}

static void MSLSRestartMusicInFront(void) {
    Class ctl = NSClassFromString(@"SBApplicationController");
    @try {
        id shared = [ctl respondsToSelector:NSSelectorFromString(@"sharedInstance")] ? [ctl valueForKey:@"sharedInstance"] : nil;
        SEL find = NSSelectorFromString(@"applicationWithBundleIdentifier:");
        id app = [shared respondsToSelector:find] ? ((id (*)(id, SEL, id))objc_msgSend)(shared, find, MS_MUSIC_BUNDLE) : nil;
        pid_t pid = [[app valueForKeyPath:@"processState.pid"] intValue];
        if (pid > 0) kill(pid, SIGKILL);
    } @catch (__unused NSException *e) {}
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ MSLSLaunchMusic(NO, 0); });
}

static void MSLSRestartMusic(void) {
    Class ctl = NSClassFromString(@"SBApplicationController");
    id app = nil;
    @try {
        id shared = [ctl respondsToSelector:NSSelectorFromString(@"sharedInstance")] ? [ctl valueForKey:@"sharedInstance"] : nil;
        SEL find = NSSelectorFromString(@"applicationWithBundleIdentifier:");
        if ([shared respondsToSelector:find]) app = ((id (*)(id, SEL, id))objc_msgSend)(shared, find, MS_MUSIC_BUNDLE);
        pid_t pid = [[app valueForKeyPath:@"processState.pid"] intValue];
        BOOL wasRunning = pid > 0;
        if (wasRunning) kill(pid, SIGKILL);
        if (wasRunning) MSLSLaunchMusic(YES, 0);
    } @catch (__unused NSException *e) {}
}

#if MS_DEV_TOOLS
#import "MSShots.h"
// Testing-only screenshots (Shared/MSShots.h): the whole screen, as the screenshot buttons see it.
static BOOL gShotLockArmed;
typedef UIImage *(*MSScreenImageFn)(void) __attribute__((ns_returns_retained));
static void MSShotSave(NSString *name) {
    static MSScreenImageFn create;
    if (!create) create = (MSScreenImageFn)dlsym(RTLD_DEFAULT, "_UICreateScreenUIImage");
    UIImage *img = create ? create() : nil;
    NSData *png = img ? UIImagePNGRepresentation(img) : nil;
    NSURL *dir = [MSPrefs musicFileURL:@"shots"];
    if (!png || !dir) return;
    [NSFileManager.defaultManager createDirectoryAtURL:dir withIntermediateDirectories:YES attributes:nil error:nil];
    [png writeToURL:[dir URLByAppendingPathComponent:[name stringByAppendingPathExtension:@"png"]] atomically:YES];
}
static void MSShotHandle(uint64_t code) {
    if (code == MSShotPlay) { if (MRSendCommand) MRSendCommand(0, NULL); return; }
    if (code == MSShotArmLock) { gShotLockArmed = YES; return; }
    if (code == MSShotReach) {
        MSReachForce(YES);
        MSReachToggle();
        MSAfter(1.8, ^{
            MSShotSave(@"reachability");
            MSReachToggle();
            MSAfter(1.0, ^{ MSReachForce(NO); });
        });
        return;
    }
    MSShotSave(MSShotName(code));
}
static void MSShotLockCheck(void) {
    if (!gShotLockArmed || !MSLSIsLocked() || !MSLSScreenOn() || !gLSHasInfo || !MSLSPlayerOnScreen()) return;
    gShotLockArmed = NO;
    MSAfter(1.5, ^{ MSShotSave(@"lockscreen"); });
}
#endif

#pragma mark - Shorter card (rows hidden in MediaRemoteUI)

// MediaRemoteUI reports how much shorter the player card should be; the card's host here gets that
// height (for the notification list's layout too) and clips the rest with rounded corners.
static const void *kHostsPlayerKey = &kHostsPlayerKey;
static BOOL MSLSHostsPlayer(UIView *v) {
    NSNumber *cached = objc_getAssociatedObject(v, kHostsPlayerKey);
    if (cached) return cached.boolValue;
    BOOL found = NO;
    NSMutableArray *st = [NSMutableArray arrayWithArray:v.subviews];
    for (NSUInteger n = 0; st.count && n < 40 && !found; n++) {
        UIView *x = st.firstObject; [st removeObjectAtIndex:0];
        if ([NSStringFromClass(x.class) containsString:@"ScenePresentationView"] || [NSStringFromClass(x.class) containsString:@"SceneLayerHost"]) found = YES;
        [st addObjectsFromArray:x.subviews];
    }
    if (found) objc_setAssociatedObject(v, kHostsPlayerKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);   // "no" isn't kept: the player may attach later
    return found;
}
static CGFloat MSLSCardShorter(CGFloat *full) {
    uint64_t v = MSLSGetState(MSLS_COLLAPSE);
    if (full) *full = (v >> 16) & 0xFFFF;
    // Net: positive = shorter, negative = taller (Big layout).
    return MSP.enabled ? (CGFloat)(v & 0xFFFF) - (CGFloat)((v >> 48) & 0xFFFF) : 0;
}
static NSUInteger gCardSizeHits, gCardFrameHits;
static const void *kCardMaskKey = &kCardMaskKey;
// Cuts the card off at its new height with rounded corners. Works even if the list keeps the host's
// full height (then there's just more room under it).
static void MSLSApplyTransparent(UIView *host);
static void MSLSMaskCard(UIView *host) {
    if (!host) return;
    MSLSApplyTransparent(host);
    CGFloat full = 0, shorter = MSLSCardShorter(&full);
    CALayer *m = objc_getAssociatedObject(host, kCardMaskKey);
    if (shorter <= 0 || full <= shorter + 40) { if (m && host.layer.mask == m) host.layer.mask = nil; return; }
    if (!m) { m = [CALayer layer]; m.backgroundColor = UIColor.blackColor.CGColor; objc_setAssociatedObject(host, kCardMaskKey, m, OBJC_ASSOCIATION_RETAIN_NONATOMIC); }
    // Same corners as the card itself (MediaRemoteUI sends its radius), so the cut matches the top.
    CGFloat radius = ((MSLSGetState(MSLS_COLLAPSE) >> 32) & 0xFFFF) / 10.0;
    if (radius < 4) radius = 24;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    m.frame = CGRectMake(0, 0, host.bounds.size.width, MIN(host.bounds.size.height, full - shorter));
    m.cornerRadius = radius;
    [CATransaction commit];
    host.layer.mask = m;
}
// Transparent background: SpringBoard's frosted platter around the player fades out (the player
// itself is drawn by MediaRemoteUI, which clears its own backgrounds).
static const void *kPlatterAlphaKey = &kPlatterAlphaKey;
static NSUInteger gLSPlatterHidden;
static BOOL MSLSHoldsScene(UIView *v) {
    if ([NSStringFromClass(v.class) containsString:@"ScenePresentationView"]) return YES;
    for (UIView *s in v.subviews) if (MSLSHoldsScene(s)) return YES;
    return NO;
}
static void MSLSApplyTransparent(UIView *host) {
    if (!host) return;
    BOOL clear = MSP.enabled && [MSP boolForKey:@"lsTransparent"];
    NSUInteger n = 0;
    // Only the frosted layer (MTMaterialView and the like), never a view that holds the player: the
    // platter view holds both, and fading it took the player with it.
    NSMutableArray *st = [NSMutableArray arrayWithObject:host.superview ?: host];
    for (NSUInteger k = 0; st.count && k < 300; k++) {
        UIView *x = st.firstObject; [st removeObjectAtIndex:0];
        NSString *cn = NSStringFromClass(x.class);
        if ([cn containsString:@"ScenePresentation"] || [cn containsString:@"SceneLayerHost"]) continue;
        BOOL material = [x isKindOfClass:UIVisualEffectView.class] || [cn containsString:@"MaterialView"] || [cn containsString:@"Backdrop"];
        BOOL fade = clear && material && !MSLSHoldsScene(x);
        NSNumber *saved = objc_getAssociatedObject(x, kPlatterAlphaKey);
        if (fade) {
            if (!saved) objc_setAssociatedObject(x, kPlatterAlphaKey, @(x.alpha), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            x.alpha = 0; n++;
            continue;
        } else if (saved) {
            x.alpha = saved.doubleValue;   // faded earlier (or by an older version): back
            objc_setAssociatedObject(x, kPlatterAlphaKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        [st addObjectsFromArray:x.subviews];
    }
    gLSPlatterHidden = n;
}

// The player is drawn by MediaRemoteUI in a scene of its own; the card's host only shows it. To grow
// the player (Big), that scene's size changes too: FrontBoard scene settings, frame.
static NSString *gLSSceneInfo = @"not tried";
static UIView *MSLSScenePresentation(UIView *host) {
    NSMutableArray *st = [NSMutableArray arrayWithArray:host.subviews];
    for (NSUInteger k = 0; st.count && k < 60; k++) {
        UIView *x = st.firstObject; [st removeObjectAtIndex:0];
        if ([NSStringFromClass(x.class) containsString:@"ScenePresentationView"]) return x;
        [st addObjectsFromArray:x.subviews];
    }
    return nil;
}
static void MSLSResizeScene(UIView *host, CGFloat height) {
    UIView *pv = MSLSScenePresentation(host);
    if (!pv) { gLSSceneInfo = @"no scene view in the card"; return; }
    @try {
        id scene = nil;
        NSMutableArray *tried = [NSMutableArray array];
        for (NSString *k in @[@"presentedScene", @"scene", @"presenter.scene", @"_presenter.scene", @"_scene"]) {
            @try { scene = [pv valueForKeyPath:k]; } @catch (__unused NSException *e) { scene = nil; }
            [tried addObject:k];
            if (scene && [scene respondsToSelector:@selector(settings)]) break;
            scene = nil;
        }
        if (!scene) { gLSSceneInfo = [NSString stringWithFormat:@"%@ has no scene (tried %@)", NSStringFromClass(pv.class), [tried componentsJoinedByString:@", "]]; }
        // The SpringBoard views between the card and the player keep the player's height: grow them.
        for (UIView *v = pv; v && v != host; v = v.superview) {
            CGRect f = v.frame;
            if (fabs(f.size.height - height) > 0.5 && f.size.height >= 100) { f.size.height = height; v.frame = f; }
        }
        if (!scene) return;
        id settings = [scene respondsToSelector:@selector(settings)] ? ((id (*)(id, SEL))objc_msgSend)(scene, @selector(settings)) : nil;
        CGRect cur = CGRectZero;
        if ([settings respondsToSelector:@selector(frame)]) cur = ((CGRect (*)(id, SEL))objc_msgSend)(settings, @selector(frame));
        if (cur.size.width < 50) { gLSSceneInfo = [NSString stringWithFormat:@"%@: scene size unknown", NSStringFromClass([scene class])]; return; }
        if (fabs(cur.size.height - height) < 0.5) { gLSSceneInfo = [NSString stringWithFormat:@"scene %.0f pt tall (as wanted)", height]; return; }
        CGRect want = CGRectMake(cur.origin.x, cur.origin.y, cur.size.width, height);
        SEL upd = NSSelectorFromString(@"updateSettingsWithBlock:");
        if ([scene respondsToSelector:upd]) {
            ((void (*)(id, SEL, id))objc_msgSend)(scene, upd, ^(id m) {
                if ([m respondsToSelector:@selector(setFrame:)]) ((void (*)(id, SEL, CGRect))objc_msgSend)(m, @selector(setFrame:), want);
            });
            gLSSceneInfo = [NSString stringWithFormat:@"scene %.0f -> %.0f pt (settings block)", cur.size.height, height];
        } else if ([scene respondsToSelector:NSSelectorFromString(@"updateSettings:withTransitionContext:")]) {
            id m = [settings mutableCopy];
            if ([m respondsToSelector:@selector(setFrame:)]) ((void (*)(id, SEL, CGRect))objc_msgSend)(m, @selector(setFrame:), want);
            ((void (*)(id, SEL, id, id))objc_msgSend)(scene, NSSelectorFromString(@"updateSettings:withTransitionContext:"), m, nil);
            gLSSceneInfo = [NSString stringWithFormat:@"scene %.0f -> %.0f pt (settings copy)", cur.size.height, height];
        } else {
            gLSSceneInfo = [NSString stringWithFormat:@"%@ can't be resized", NSStringFromClass([scene class])];
        }
    } @catch (NSException *ex) {
        gLSSceneInfo = [NSString stringWithFormat:@"resize failed: %@", ex.reason];
    }
}
static void MSLSHostTreeWalk(UIView *v, int d, NSMutableString *o) {
    [o appendFormat:@"\n    %@%@ %@%@", [@"" stringByPaddingToLength:d * 2 withString:@" " startingAtIndex:0], NSStringFromClass(v.class), NSStringFromCGRect(v.frame),
     v.alpha < 0.99 ? [NSString stringWithFormat:@" a=%.2f", v.alpha] : @""];
    if (d < 4) for (UIView *s in v.subviews) MSLSHostTreeWalk(s, d + 1, o);
}
static NSString *MSLSHostTree(UIView *host) {
    NSMutableString *o = [NSMutableString string];
    MSLSHostTreeWalk(host.superview ?: host, 0, o);
    return o;
}

static NSString *MSLSCardStatus(void) {
    CGFloat full = 0, shorter = MSLSCardShorter(&full);
    UIView *host = gLSPlayerHostRef;
    return [NSString stringWithFormat:@"Card %@; card views:%@\nCard (transparent: %lu backgrounds faded): %.0f pt, %.0f shorter wanted (negative = taller); host %@ (list asked its size %lu times, set its frame %lu times)",
            gLSSceneInfo, host ? MSLSHostTree(host) : @"", (unsigned long)gLSPlatterHidden, full, shorter, host ? NSStringFromCGRect(host.frame) : @"not found", (unsigned long)gCardSizeHits, (unsigned long)gCardFrameHits];
}

static CGSize (*orig_supp_sizeThatFits)(UIView *, SEL, CGSize);
static CGSize hook_supp_sizeThatFits(UIView *self, SEL _cmd, CGSize size) {
    CGSize r = orig_supp_sizeThatFits(self, _cmd, size);
    CGFloat full = 0, shorter = MSLSCardShorter(&full);
    if (MSLSHostsPlayer(self)) gCardSizeHits++;
    if (shorter != 0 && full > shorter + 40 && MSLSHostsPlayer(self)) r.height = full - shorter;
    return r;
}
static void (*orig_supp_setFrame)(UIView *, SEL, CGRect);
static void hook_supp_setFrame(UIView *self, SEL _cmd, CGRect f) {
    CGFloat full = 0, shorter = MSLSCardShorter(&full);
    BOOL player = full > 0 && MSLSHostsPlayer(self);
    if (player && shorter != 0 && full > shorter + 40 && fabs(f.size.height - full) < 3) f.size.height = full - shorter;
    orig_supp_setFrame(self, _cmd, f);
    if (player) {
        gCardFrameHits++;
        MSLSMaskCard(self);
        CGFloat sceneH = shorter < 0 ? full - shorter : full;   // only grown; shrinking is a mask
        if (full > 0) MSLSResizeScene(self, sceneH);
    }
}
// The player's holder views inside the card (CSActivityItemContentView, the scene view): when iOS
// lays them out at the player's normal height, Big's taller height is kept.
static void (*orig_holder_setFrame)(UIView *, SEL, CGRect);
static void hook_holder_setFrame(UIView *self, SEL _cmd, CGRect f) {
    UIView *host = gLSPlayerHostRef;
    if (host && [self isDescendantOfView:host]) {
        CGFloat full = 0, shorter = MSLSCardShorter(&full);
        if (shorter < 0 && full > 0 && fabs(f.size.height - full) < 3) f.size.height = full - shorter;
    }
    orig_holder_setFrame(self, _cmd, f);
}
static void (*orig_scenepv_setFrame)(UIView *, SEL, CGRect);
static void hook_scenepv_setFrame(UIView *self, SEL _cmd, CGRect f) {
    UIView *host = gLSPlayerHostRef;
    if (host && [self isDescendantOfView:host]) {
        CGFloat full = 0, shorter = MSLSCardShorter(&full);
        if (shorter < 0 && full > 0 && fabs(f.size.height - full) < 3) f.size.height = full - shorter;
    }
    orig_scenepv_setFrame(self, _cmd, f);
}

static void MSLSApplyCardHeight(void) {
    UIView *host = gLSPlayerHostRef;
    if (!host) return;
    CGFloat full = 0, shorter = MSLSCardShorter(&full);
    if (full <= 0) return;
    MSLSMaskCard(host);
    CGRect f = host.frame;
    f.size.height = full;   // goes through the hook, which takes the hidden rows off
    host.frame = f;
    [host invalidateIntrinsicContentSize];
    for (UIView *v = host.superview; v; v = v.superview) {
        [v setNeedsLayout];
        if ([NSStringFromClass(v.class) hasPrefix:@"NCNotificationList"] && [v isKindOfClass:UIScrollView.class]) break;
    }
}

__attribute__((constructor)) static void MSSpringBoardInit(void) {
    @autoreleasepool {
        if (!MSIsProcess(@"com.apple.springboard")) return;
        [MSP reload];
        int token;
        notify_register_dispatch(MS_PREFS_CHANGED, &token, dispatch_get_main_queue(), ^(int t) {
            [MSP reload];
            MSLSPublishSettings();
            MSLSScanSoon();
            MSLSMaskCard(gLSPlayerHostRef);
            [MSDiscord.shared prefsChanged];
            MSReachPrefsChanged();
            MSLSFetchInfo();   // so a new Discord login shows the current song right away
        });
        int relaunchToken, relaunchBgToken, scanToken, restartToken;
        notify_register_dispatch("com.musicstuff/relaunch-music", &relaunchToken, dispatch_get_main_queue(), ^(int t) { MSLSLaunchMusic(NO, 0); });
        notify_register_dispatch("com.musicstuff/relaunch-music-bg", &relaunchBgToken, dispatch_get_main_queue(), ^(int t) { MSLSLaunchMusic(YES, 0); });
        notify_register_dispatch(MS_RESTART_MUSIC, &restartToken, dispatch_get_main_queue(), ^(int t) { MSLSRestartMusic(); });
        // Full test (Feature Check → Test Everything): restart Music in front, and answer its ping.
        int fgToken, pingToken;
        notify_register_dispatch("com.musicstuff/restart-music-fg", &fgToken, dispatch_get_main_queue(), ^(int t) { MSLSRestartMusicInFront(); });
        notify_register_dispatch("com.musicstuff/selftest-ping", &pingToken, dispatch_get_main_queue(), ^(int t) {
            uint64_t v = 1;
            if (NSClassFromString(@"NUNextUpManager")) v |= 2;
            if (gLSHasInfo) v |= 4;
            if ([MSDiscord.shared isConnected]) v |= 8;
            if (gLyrTimes.count) v |= 16;
            if ([NSFileManager.defaultManager fileExistsAtPath:MSJBPath(@"/usr/lib/libsandy.dylib")]) v |= 32;
            if (MSReachWorking()) v |= 64;
            MSLSShareMusicCrash();
            static int pong;
            if (!pong) notify_register_check("com.musicstuff/selftest-pong", &pong);
            notify_set_state(pong, v);
            notify_post("com.musicstuff/selftest-pong");
        });
        int lyricsToken;
        notify_register_dispatch("com.musicstuff/lyrics-now", &lyricsToken, dispatch_get_main_queue(), ^(int t) { MSLSLoadLyrics(); });
        notify_register_dispatch("com.musicstuff/lockscreen-scan", &scanToken, dispatch_get_main_queue(), ^(int t) { gLastReport = nil; MSLSScanSoon(); MSLSShareMusicCrash(); });
#if MS_DEV_TOOLS
        int shotToken;
        notify_register_dispatch(MS_SHOT_NOTIFY, &shotToken, dispatch_get_main_queue(), ^(int t) {
            uint64_t code = 0;
            notify_get_state(t, &code);
            MSShotHandle(code);
        });
        [NSTimer scheduledTimerWithTimeInterval:1.0 repeats:YES block:^(NSTimer *x) { MSShotLockCheck(); }];
#endif
        int collapseToken;
        notify_register_dispatch(MSLS_COLLAPSE_POST, &collapseToken, dispatch_get_main_queue(), ^(int t) { MSLSApplyCardHeight(); });
        Class supp = NSClassFromString(@"NCNotificationListSupplementaryHostingView");
        MSHook(supp, @selector(sizeThatFits:), (IMP)hook_supp_sizeThatFits, (IMP *)&orig_supp_sizeThatFits);
        MSHook(supp, @selector(setFrame:), (IMP)hook_supp_setFrame, (IMP *)&orig_supp_setFrame);
        MSHook(NSClassFromString(@"CSActivityItemContentView"), @selector(setFrame:), (IMP)hook_holder_setFrame, (IMP *)&orig_holder_setFrame);
        MSHook(NSClassFromString(@"_UIScenePresentationView"), @selector(setFrame:), (IMP)hook_scenepv_setFrame, (IMP *)&orig_scenepv_setFrame);
        int crashToken;
        notify_register_dispatch("com.musicstuff/share-crash", &crashToken, dispatch_get_main_queue(), ^(int t) { MSLSShareMusicCrash(); });
        MSReachInit();
        MSHook(UIView.class, @selector(setAlpha:), (IMP)hook_view_setAlpha, (IMP *)&orig_view_setAlpha);
        MSHook(UIWindow.class, @selector(layoutSubviews), (IMP)hook_win_layout, (IMP *)&orig_win_layout);
        MSHook(NSClassFromString(@"UIScrollViewPagingSwipeGestureRecognizer"), @selector(touchesBegan:withEvent:), (IMP)hook_paging_began, (IMP *)&orig_paging_began);
        MSHook(NSClassFromString(@"UIScrollViewPanGestureRecognizer"), @selector(touchesBegan:withEvent:), (IMP)hook_scrollpan_began, (IMP *)&orig_scrollpan_began);
        MSAfter(2, ^{
            MSLSSetupMediaRemote();
            MSLSPublishSettings();
            // While locked, rescan every 2 seconds (the player is built lazily and may be replaced).
            [NSTimer scheduledTimerWithTimeInterval:2.0 repeats:YES block:^(NSTimer *t) { if (MSLSIsLocked() && MSLSScreenOn()) MSLSScanSoon(); }];
            MSLSLoadLyrics();
            [NSTimer scheduledTimerWithTimeInterval:0.25 repeats:YES block:^(NSTimer *t) { if (gLyrTimes.count || gLyrLabel.alpha > 0) MSLSLyricsTick(); }];
            [NSTimer scheduledTimerWithTimeInterval:2.0 repeats:YES block:^(NSTimer *t) { if (MSP.lsLyrics) MSLSCheckLyricsFile(); }];
        });
    }
}
