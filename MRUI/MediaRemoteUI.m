// MusicStuffMRUI — runs inside com.apple.MediaRemoteUI, the process that draws the lock screen
// player (SpringBoard only shows it as a hosted "activity" scene).
//
// MediaRemoteUI is sandboxed, so its settings come from SpringBoard through Darwin notification
// state (Shared/MSLockShare.h) and it reports back the same way.
//
//  • Drag-to-skip visuals: SpringBoard recognizes the drag (sideways swipes never reach this
//    process: the lock screen pages catch them first) and streams the finger position here, and
//    this moves the song name with it.
//  • Optionally stop a tap on the artwork from opening the big artwork view.
//  • Hide the AirPlay/route button and volume slider.

#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <notify.h>
#import <dlfcn.h>
#import "MSLockShare.h"
#import "MSCommon.h"
#import "MSGlass.h"

static const void *kHiddenKey = &kHiddenKey;
static const void *kArtBlockKey = &kArtBlockKey;

static BOOL MSRHas(NSString *s, NSArray<NSString *> *needles) {
    for (NSString *n in needles) if ([s rangeOfString:n].location != NSNotFound) return YES;
    return NO;
}

#pragma mark - Settings from SpringBoard

static struct { BOOL received, enabled, glass, hideAirPlay, hideVolume, swipe, noBigArt; } gCfg;

static void MSRLoadSettings(void) {
    uint64_t flags = MSLSGetState(MSLS_FLAGS);
    gCfg.received = flags != 0;
    gCfg.enabled = (flags & MSLSFlagEnabled) != 0;
    gCfg.glass = (flags & MSLSFlagGlass) != 0;
    gCfg.hideAirPlay = (flags & MSLSFlagHideAirPlay) != 0;
    gCfg.hideVolume = (flags & MSLSFlagHideVolume) != 0;
    gCfg.swipe = (flags & MSLSFlagSwipe) != 0;
    gCfg.noBigArt = (flags & MSLSFlagNoBigArt) != 0;
}

#pragma mark - Now playing title (to find the song name label)

typedef void (*MRGetInfoFn)(dispatch_queue_t, void (^)(CFDictionaryRef));
typedef void (*MRRegisterFn)(dispatch_queue_t);
static MRGetInfoFn MRGetInfo;
static NSString *gTitle, *gArtist;
static NSArray<UIColor *> *gPalette;
static NSUInteger gArtLength;
static void MSRGlassRefreshColors(void);
static void MSRScanSoon(void);
static void MSRTrackChanged(void);

static void MSRFetch(void) {
    if (!MRGetInfo) return;
    MRGetInfo(dispatch_get_main_queue(), ^(CFDictionaryRef ref) {
        NSDictionary *info = (__bridge NSDictionary *)ref;
        NSString *t = info[@"kMRMediaRemoteNowPlayingInfoTitle"], *a = info[@"kMRMediaRemoteNowPlayingInfoArtist"];
        if (![t isKindOfClass:NSString.class]) t = nil;
        if (![a isKindOfClass:NSString.class]) a = nil;
        BOOL changed = ![t ?: @"" isEqualToString:gTitle ?: @""];
        gTitle = t; gArtist = a;
        NSData *art = info[@"kMRMediaRemoteNowPlayingInfoArtworkData"];
        if ([art isKindOfClass:NSData.class] && art.length != gArtLength) {
            gArtLength = art.length;
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
                NSArray *pal = [MSArtColors paletteForImage:[UIImage imageWithData:art]];
                dispatch_async(dispatch_get_main_queue(), ^{ gPalette = pal; MSRGlassRefreshColors(); });
            });
        }
        if (changed) MSRTrackChanged();
        MSRScanSoon();
    });
}

static void MSRSetupMediaRemote(void) {
    void *h = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_NOW);
    if (!h) return;
    MRGetInfo = (MRGetInfoFn)dlsym(h, "MRMediaRemoteGetNowPlayingInfo");
    MRRegisterFn reg = (MRRegisterFn)dlsym(h, "MRMediaRemoteRegisterForNowPlayingNotifications");
    if (reg) reg(dispatch_get_main_queue());
    [NSNotificationCenter.defaultCenter addObserverForName:@"kMRMediaRemoteNowPlayingInfoDidChangeNotification" object:nil
                                                     queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) { MSRFetch(); }];
    MSRFetch();
}

#pragma mark - Song name + artwork movement (driven by SpringBoard)

static __weak UIView *gNameBlock;
static __weak UIView *gArtView;          // the small cover next to the name: moves with it
static CFAbsoluteTime gLastDragEvent;   // for ignoring the tap that ends a drag
static int gPendingDirection;           // after a skip, until the new song arrives
static __weak UILabel *gTitleLabel, *gArtistLabel;
// The title swipe is NextUp 3's carousel, line for line (NUNextUpRowView -panned: / -commitDir: /
// -cancelSwipe…): a clipped "track" with the same edge fade holds the current card (a picture of the
// artwork + song name) and the incoming card (the next or previous song, from NextUp's data).
static UIView *gTrack;                   // clipped region, same as NextUp's `track`
static UIView *gCurrentItem;             // picture of the real artwork + name (real ones hidden meanwhile)
static UIView *gIncoming;                // the neighbour that slides in
static CGFloat gIncomingSign;            // +1 incoming from the right, -1 from the left, 0 none
static CGRect gTrackRect;                // window coordinates
static CFAbsoluteTime gCommitAt;         // when the commit slide started (it runs 0.32 s)

static NSArray<UIView *> *MSRMoving(void) {
    NSMutableArray *a = [NSMutableArray array];
    if (gNameBlock) [a addObject:gNameBlock];
    if (gArtView && ![gArtView isDescendantOfView:gNameBlock]) [a addObject:gArtView];
    return a;
}

static void MSRShowAll(BOOL animated) {
    void (^show)(void) = ^{ for (UIView *v in MSRMoving()) { v.transform = CGAffineTransformIdentity; v.alpha = 1; } };
    if (animated) [UIView animateWithDuration:0.45 delay:0 usingSpringWithDamping:0.75 initialSpringVelocity:0 options:UIViewAnimationOptionBeginFromCurrentState animations:show completion:nil];
    else { for (UIView *v in MSRMoving()) [v.layer removeAllAnimations]; show(); }
}

static void MSRSlideIn(void) {
    int dir = gPendingDirection;
    gPendingDirection = 0;
    NSArray *views = MSRMoving();
    if (!views.count) return;
    // Like Up Next: the new song comes in from the far side, fading in, and eases to a stop.
    CGFloat from = (dir > 0 ? 1 : -1) * MAX(160, gNameBlock.superview.bounds.size.width * 0.55);
    [UIView performWithoutAnimation:^{ for (UIView *v in views) { v.transform = CGAffineTransformMakeTranslation(from, 0); v.alpha = 0; } }];
    [UIView animateWithDuration:0.38 delay:0 options:UIViewAnimationOptionCurveEaseOut animations:^{
        for (UIView *v in views) { v.transform = CGAffineTransformIdentity; v.alpha = 1; }
    } completion:nil];
}

#pragma mark - Title carousel (NextUp 3's, exactly)

static const CGFloat kNUFadeLeading  = 10.0;   // NextUp: narrow fade under the artwork inset
static const CGFloat kNUFadeTrailing = 22.0;   // NextUp: wide fade next to the pinned button (here: the visualizer)
static const CGFloat kNUSwipeBackDamping = 0.82;
static const CGFloat kNUSpringVelocityMax = 10.0;
static BOOL NUReduceMotionMS(void) { return UIAccessibilityIsReduceMotionEnabled(); }

// The built-in NextUp 3 knows the next song and the one before; it runs in this process too.
static id MSRNextUp(void) {
    Class c = NSClassFromString(@"NUNextUpManager");
    return [c respondsToSelector:NSSelectorFromString(@"sharedManager")] ? [c valueForKey:@"sharedManager"] : nil;
}

static CGFloat MSRCornerRadius(UIView *v) {
    CGFloat r = v.layer.cornerRadius;
    for (UIView *s in v.subviews) { r = MAX(r, s.layer.cornerRadius); for (UIView *t in s.subviews) r = MAX(r, t.layer.cornerRadius); }
    return r;
}

static UILabel *MSRLabelLike(UILabel *src, NSString *text, UIView *track) {
    if (!src || !text.length) return nil;
    UILabel *l = [[UILabel alloc] initWithFrame:[src convertRect:src.bounds toView:track]];
    l.font = src.font; l.textColor = src.textColor; l.textAlignment = src.textAlignment;
    l.lineBreakMode = NSLineBreakByTruncatingTail;
    l.text = text;
    return l;
}

// Track = the row from the player's leading edge to the visualizer (like NextUp's, up to its X button).
static CGRect MSRComputeTrackRect(UIWindow *w, UIView *nameBlock, UIView *art, CGRect viz) {
    CGRect u = [nameBlock convertRect:nameBlock.bounds toView:w];
    if (art) u = CGRectUnion(u, [art convertRect:art.bounds toView:w]);
    u = CGRectInset(u, 0, -4);
    CGFloat right = w.bounds.size.width;
    if (viz.size.width > 0 && CGRectGetMinX(viz) > CGRectGetMidX(u) && CGRectGetMaxY(viz) > CGRectGetMinY(u) && CGRectGetMinY(viz) < CGRectGetMaxY(u))
        right = CGRectGetMinX(viz);
    return CGRectMake(0, CGRectGetMinY(u), right, u.size.height);
}

static UIView *MSRBuildCard(CGFloat fingerDir) {   // -1 (left) = next song, +1 (right) = previous
    id m = MSRNextUp();
    if (!m || !gTrack || !gTitleLabel) return nil;
    NSString *title = nil, *sub = nil; UIImage *art = nil;
    @try {
        NSString *p = fingerDir < 0 ? @"next" : @"back";
        title = [m valueForKey:[p stringByAppendingString:@"Title"]];
        sub = [m valueForKey:[p stringByAppendingString:@"Subtitle"]];
        art = [m valueForKey:[p stringByAppendingString:@"Artwork"]];
    } @catch (__unused NSException *e) { return nil; }
    if (![title isKindOfClass:NSString.class] || !title.length) return nil;
    UIView *card = [[UIView alloc] initWithFrame:gTrack.bounds];
    card.userInteractionEnabled = NO;
    if (gArtView) {
        UIImageView *iv = [[UIImageView alloc] initWithFrame:[gArtView convertRect:gArtView.bounds toView:gTrack]];
        iv.image = [art isKindOfClass:UIImage.class] ? art : nil;
        if (!iv.image) iv.backgroundColor = [UIColor colorWithWhite:0.5 alpha:0.3];
        iv.contentMode = UIViewContentModeScaleAspectFill;
        iv.clipsToBounds = YES;
        iv.layer.cornerRadius = MSRCornerRadius(gArtView);
        iv.layer.cornerCurve = kCACornerCurveContinuous;
        [card addSubview:iv];
    }
    UILabel *t = MSRLabelLike(gTitleLabel, title, gTrack);
    UILabel *a = MSRLabelLike(gArtistLabel, [sub isKindOfClass:NSString.class] ? sub : nil, gTrack);
    if (t) [card addSubview:t];
    if (a) [card addSubview:a];
    return card;
}

static void MSRTearDown(void) {
    [gTrack removeFromSuperview];
    gTrack = nil; gCurrentItem = nil; gIncoming = nil; gIncomingSign = 0;
}

// Touch down: picture the real artwork + name into the track, hide the real ones.
static void MSRSetUpTrack(void) {
    MSRTearDown();
    UIWindow *w = gNameBlock.window;
    if (!w || CGRectIsEmpty(gTrackRect)) return;
    UIView *track = [[UIView alloc] initWithFrame:gTrackRect];
    track.userInteractionEnabled = NO;
    track.clipsToBounds = YES;
    CAGradientLayer *mask = [CAGradientLayer layer];
    mask.startPoint = CGPointMake(0.0, 0.5);
    mask.endPoint = CGPointMake(1.0, 0.5);
    mask.colors = @[(id)UIColor.clearColor.CGColor, (id)UIColor.whiteColor.CGColor, (id)UIColor.whiteColor.CGColor, (id)UIColor.clearColor.CGColor];
    mask.frame = track.bounds;
    CGFloat contentW = MAX(track.bounds.size.width, 1);
    mask.locations = @[@0, @(kNUFadeLeading / contentW), @(1.0 - kNUFadeTrailing / contentW), @1];
    track.layer.mask = mask;
    UIView *snap = [w resizableSnapshotViewFromRect:gTrackRect afterScreenUpdates:NO withCapInsets:UIEdgeInsetsZero];
    UIView *current = [[UIView alloc] initWithFrame:track.bounds];
    if (snap) { snap.frame = current.bounds; [current addSubview:snap]; }
    [track addSubview:current];
    [w addSubview:track];
    gTrack = track;
    gCurrentItem = current;
    for (UIView *v in MSRMoving()) { [v.layer removeAllAnimations]; v.transform = CGAffineTransformIdentity; v.alpha = 0; }
}

// NextUp's -prepareIncomingForDirection:
static void MSRPrepareIncoming(CGFloat dir) {
    [gIncoming removeFromSuperview];
    gIncomingSign = (dir < 0) ? +1 : -1;
    gIncoming = MSRBuildCard(dir);
    if (gIncoming) { gIncoming.hidden = YES; gIncoming.alpha = 0; [gTrack addSubview:gIncoming]; }
}

// Back to the real views: the overlay goes away in the same frame.
static void MSRFinish(void) {
    gPendingDirection = 0;
    MSRShowAll(NO);
    MSRTearDown();
}

static void MSRTrackChanged(void) {
    if (!gPendingDirection) return;
    // NextUp promotes the incoming card and waits for the queue to settle; here the real name has
    // just changed to the same song, so swap back to it.
    double wait = MAX(0.12, 0.34 - (CFAbsoluteTimeGetCurrent() - gCommitAt));   // let the slide finish first
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(wait * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (!gPendingDirection) return;
        if (gTrack && gIncoming) MSRFinish();
        else { MSRTearDown(); MSRSlideIn(); }
    });
}

// Safety net: whatever happened (a missed message, an interrupted drag), never leave the name or
// artwork hidden for more than 2 s after the last drag message.
static void MSRScheduleRestore(void) {
    CFAbsoluteTime stamp = gLastDragEvent;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (gLastDragEvent != stamp) return;   // a newer drag message arrived; it schedules its own check
        BOOL hidden = NO;
        for (UIView *v in MSRMoving()) if (v.alpha < 0.95 || !CGAffineTransformIsIdentity(v.transform)) hidden = YES;
        if (hidden || gTrack) { gPendingDirection = 0; MSRTearDown(); MSRShowAll(YES); }
    });
}

static void MSRDragUpdate(void) {
    NSArray<UIView *> *views = MSRMoving();
    if (!views.count) return;
    uint64_t s = MSLSGetState(MSLS_DRAG);
    int phase = (int)(s & 0xFF);
    CGFloat dx = (CGFloat)((int64_t)((s >> 8) & 0xFFFF) - 32768);
    gLastDragEvent = CFAbsoluteTimeGetCurrent();
    MSRScheduleRestore();
    CGFloat width = MAX(gNameBlock.bounds.size.width, 1);
    CGFloat W = gTrack ? gTrack.bounds.size.width : MAX(gTrackRect.size.width, 1);
    switch (phase) {
        case MSLSDragHide: {          // touch down on the title
            gPendingDirection = 0;
            MSRSetUpTrack();
            break;
        }
        case MSLSDragMove: {          // dx = NextUp's `adj` (dead zone removed), already clamped
            if (gPendingDirection || !gTrack) break;
            if (dx == 0) break;
            CGFloat dir = dx < 0 ? -1 : 1;
            if (!gIncomingSign || (dir < 0) != (gIncomingSign > 0)) MSRPrepareIncoming(dir);
            CGFloat prog = MIN(fabs(dx) / W, 1.0);
            gCurrentItem.transform = CGAffineTransformMakeTranslation(dx, 0);
            gCurrentItem.alpha = 1.0 - prog;                       // fade the context out
            if (gIncoming && gIncomingSign != 0) {
                gIncoming.hidden = NO;
                gIncoming.transform = CGAffineTransformMakeTranslation(dx + gIncomingSign * W, 0);
                gIncoming.alpha = prog;                            // and the new row in
            }
            break;
        }
        case MSLSDragCommitNext:
        case MSLSDragCommitPrevious: {   // NextUp's -commitDir:velocity:width: (dx = finger velocity)
            CGFloat dir = phase == MSLSDragCommitNext ? -1 : 1;   // physical finger direction
            CGFloat vx = dx;
            gPendingDirection = phase == MSLSDragCommitNext ? 1 : -1;
            gCommitAt = CFAbsoluteTimeGetCurrent();
            if (!gTrack) break;   // the real name slides in when the song changes
            if (!gIncoming) MSRPrepareIncoming(dir);
            UIView *current = gCurrentItem, *incoming = gIncoming;
            if (NUReduceMotionMS()) {
                current.transform = CGAffineTransformIdentity;
                incoming.transform = CGAffineTransformIdentity;
                incoming.hidden = NO;
                [UIView animateWithDuration:0.2 delay:0 options:UIViewAnimationOptionCurveLinear | UIViewAnimationOptionAllowUserInteraction animations:^{
                    current.alpha = 0.0;
                    incoming.alpha = 1.0;
                } completion:nil];
            } else {
                CGFloat currentTargetX = dir * W;
                CGFloat remaining = currentTargetX - current.transform.tx;
                CGFloat springVel = (fabs(remaining) > 0.5) ? fabs(vx / remaining) : 0.0;
                springVel = MIN(springVel, kNUSpringVelocityMax);
                if (incoming) { incoming.hidden = NO; if (!incoming.alpha) incoming.transform = CGAffineTransformMakeTranslation(current.transform.tx + gIncomingSign * W, 0); }
                [UIView animateWithDuration:0.32 delay:0 usingSpringWithDamping:1.0 initialSpringVelocity:springVel
                                    options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionAllowUserInteraction animations:^{
                    current.transform = CGAffineTransformMakeTranslation(currentTargetX, 0);
                    current.alpha = 0.0;
                    incoming.transform = CGAffineTransformIdentity;   // slide to centre
                    incoming.alpha = 1.0;
                } completion:nil];
            }
            // No new song (or no incoming card to show it): fall back to the real name.
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                if (!gPendingDirection) return;
                if (gIncoming) MSRFinish();
                else { MSRTearDown(); MSRSlideIn(); }
            });
            if (!incoming) { MSRTearDown(); }   // nothing to show: the real name slides in when the song changes
            break;
        }
        case MSLSDragRelease: {          // NextUp's -cancelSwipeWithVelocity:width: (dx = finger velocity)
            CGFloat vx = dx;
            UIView *current = gCurrentItem, *incoming = gIncoming;
            if (!gTrack) { MSRShowAll(YES); break; }
            CGFloat startTx = current.transform.tx;
            CGFloat springVel = (fabs(startTx) > 0.5) ? fabs(vx / startTx) : 0.0;
            springVel = MIN(springVel, kNUSpringVelocityMax);
            CGFloat sign = gIncomingSign;
            UIView *track = gTrack;
            void (^done)(BOOL) = ^(BOOL f) { if (gTrack == track) { MSRShowAll(NO); MSRTearDown(); } };
            if (NUReduceMotionMS()) {
                [UIView animateWithDuration:0.2 delay:0 options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionAllowUserInteraction animations:^{
                    current.transform = CGAffineTransformIdentity;
                    current.alpha = 1.0;
                    if (sign != 0) incoming.transform = CGAffineTransformMakeTranslation(sign * W, 0);
                    incoming.alpha = 0.0;
                } completion:done];
                break;
            }
            [UIView animateWithDuration:0.40 delay:0 usingSpringWithDamping:kNUSwipeBackDamping initialSpringVelocity:springVel
                                options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionAllowUserInteraction animations:^{
                current.transform = CGAffineTransformIdentity;
                current.alpha = 1.0;
                if (sign != 0) incoming.transform = CGAffineTransformMakeTranslation(sign * W, 0);
                incoming.alpha = 0.0;
            } completion:done];
            break;
        }
        case MSLSDragCancel: {           // safety: show the real views
            if (gTrack && !gPendingDirection) { MSRShowAll(NO); MSRTearDown(); }
            break;
        }
        default: break;
    }
}

#pragma mark - Blocking the big artwork tap

@interface MSRArtBlocker : NSObject <UIGestureRecognizerDelegate>
@end
@implementation MSRArtBlocker
+ (instancetype)shared { static MSRArtBlocker *b; static dispatch_once_t o; dispatch_once(&o, ^{ b = [self new]; }); return b; }
- (void)swallow:(UITapGestureRecognizer *)t {}
- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)g { return gCfg.enabled && gCfg.noBigArt; }
// Any other tap on (or around) the artwork waits for this one, which always wins: the tap does nothing.
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)g shouldBeRequiredToFailByGestureRecognizer:(UIGestureRecognizer *)other {
    return [other isKindOfClass:UITapGestureRecognizer.class] || [other isKindOfClass:UILongPressGestureRecognizer.class];
}
@end

// The tap that ends a drag shouldn't open Music: swallow taps on the name during and just after a drag.
@interface MSRNameTapBlocker : NSObject <UIGestureRecognizerDelegate>
@end
@implementation MSRNameTapBlocker
+ (instancetype)shared { static MSRNameTapBlocker *b; static dispatch_once_t o; dispatch_once(&o, ^{ b = [self new]; }); return b; }
- (void)swallow:(UITapGestureRecognizer *)t {}
- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)g { return CFAbsoluteTimeGetCurrent() - gLastDragEvent < 0.8 || (gNameBlock && gNameBlock.alpha < 0.05); }
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)g shouldBeRequiredToFailByGestureRecognizer:(UIGestureRecognizer *)other {
    return [other isKindOfClass:UITapGestureRecognizer.class] || [other isKindOfClass:UILongPressGestureRecognizer.class];
}
@end

static const void *kNameTapKey = &kNameTapKey;

static void MSRBlockNameTaps(UIView *name) {
    if (!name || objc_getAssociatedObject(name, kNameTapKey)) return;
    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:[MSRNameTapBlocker shared] action:@selector(swallow:)];
    tap.delegate = [MSRNameTapBlocker shared];
    tap.cancelsTouchesInView = YES;
    name.userInteractionEnabled = YES;
    [name addGestureRecognizer:tap];
    objc_setAssociatedObject(name, kNameTapKey, tap, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static void MSRBlockArtTaps(UIView *art) {
    if (!art || objc_getAssociatedObject(art, kArtBlockKey)) return;
    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:[MSRArtBlocker shared] action:@selector(swallow:)];
    tap.delegate = [MSRArtBlocker shared];
    tap.cancelsTouchesInView = YES;
    art.userInteractionEnabled = YES;
    [art addGestureRecognizer:tap];
    objc_setAssociatedObject(art, kArtBlockKey, tap, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

#pragma mark - Glass player card (2.0)

static uint64_t gStatus;

// Drawn behind the player's own content in this process, over SpringBoard's frosted platter:
// an artwork-colored wash, a top sheen and a bright specular rim, so the card reads as tinted glass.
@interface MSRGlassCard : UIView
@property (nonatomic, strong) CAGradientLayer *wash, *sheen, *rim;
@property (nonatomic, strong) CAShapeLayer *rimMask;
@property (nonatomic) CGFloat radius;
@end

@implementation MSRGlassCard
- (instancetype)initWithFrame:(CGRect)f {
    if ((self = [super initWithFrame:f])) {
        self.userInteractionEnabled = NO;
        self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        self.layer.cornerCurve = kCACornerCurveContinuous;
        self.clipsToBounds = YES;
        _wash = [CAGradientLayer layer];
        _wash.startPoint = CGPointMake(0, 0);
        _wash.endPoint = CGPointMake(1, 1);
        [self.layer addSublayer:_wash];
        _sheen = [CAGradientLayer layer];
        _sheen.colors = @[(id)[UIColor colorWithWhite:1 alpha:0.16].CGColor, (id)[UIColor colorWithWhite:1 alpha:0].CGColor];
        _sheen.locations = @[@0, @0.5];
        [self.layer addSublayer:_sheen];
        _rim = [CAGradientLayer layer];
        _rim.startPoint = CGPointMake(0.2, 0);
        _rim.endPoint = CGPointMake(0.8, 1);
        _rim.colors = @[(id)[UIColor colorWithWhite:1 alpha:0.55].CGColor, (id)[UIColor colorWithWhite:1 alpha:0.08].CGColor,
                        (id)[UIColor colorWithWhite:1 alpha:0.03].CGColor, (id)[UIColor colorWithWhite:1 alpha:0.25].CGColor];
        _rim.locations = @[@0, @0.35, @0.7, @1];
        _rimMask = [CAShapeLayer layer];
        _rimMask.fillColor = UIColor.clearColor.CGColor;
        _rimMask.strokeColor = UIColor.blackColor.CGColor;
        _rimMask.lineWidth = 1.5;
        _rim.mask = _rimMask;
        [self.layer addSublayer:_rim];
        _radius = 24;
    }
    return self;
}
- (void)layoutSubviews {
    [super layoutSubviews];
    CGRect b = self.bounds;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.layer.cornerRadius = self.radius;
    self.wash.frame = self.sheen.frame = self.rim.frame = self.rimMask.frame = b;
    self.rimMask.path = [UIBezierPath bezierPathWithRoundedRect:CGRectInset(b, 0.75, 0.75) cornerRadius:MAX(self.radius - 0.75, 0)].CGPath;
    [CATransaction commit];
}
- (void)applyPalette:(NSArray<UIColor *> *)p {
    UIColor *a = p.count ? p[0] : [UIColor colorWithWhite:0.3 alpha:1];
    UIColor *b = p.count > 1 ? p[1] : a;
    [CATransaction begin];
    [CATransaction setAnimationDuration:0.8];
    self.wash.colors = @[(id)[a colorWithAlphaComponent:0.50].CGColor, (id)[[MSArtColors blend:b with:UIColor.blackColor amount:0.35] colorWithAlphaComponent:0.42].CGColor];
    [CATransaction commit];
}
@end

static __weak MSRGlassCard *gGlassCard;

static void MSRGlassRefreshColors(void) { [gGlassCard applyPalette:gPalette]; }

// The player's root: the outermost full-size view of the window that holds the song name.
static void MSRApplyGlass(UIWindow *w, UIView *nameBlock) {
    UIView *host = w.rootViewController.view ?: w;
    MSRGlassCard *card = nil;
    for (UIView *s in host.subviews) if ([s isKindOfClass:MSRGlassCard.class]) card = (MSRGlassCard *)s;
    BOOL want = gCfg.enabled && gCfg.glass && nameBlock && [nameBlock isDescendantOfView:host];
    if (!want) { [card removeFromSuperview]; return; }
    if (!card) {
        card = [[MSRGlassCard alloc] initWithFrame:host.bounds];
        [host insertSubview:card atIndex:0];
        gGlassCard = card;
        [card applyPalette:gPalette];
    } else if (host.subviews.firstObject != card) {
        [host sendSubviewToBack:card];
    }
    // Match the platter's corners if this process knows them.
    CGFloat r = 0;
    for (UIView *v = nameBlock; v && v != w; v = v.superview) if (v.layer.cornerRadius > r && v.bounds.size.width > host.bounds.size.width * 0.8) r = v.layer.cornerRadius;
    if (w.layer.cornerRadius > r) r = w.layer.cornerRadius;
    card.radius = r > 4 ? r : 24;
    card.frame = host.bounds;
    gGlassCard = card;
    gStatus |= MSRStatusTinted;
}

#pragma mark - Scan

static void MSRSetHidden(UIView *v, BOOL hide) {
    if (hide) { objc_setAssociatedObject(v, kHiddenKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC); v.alpha = 0; v.userInteractionEnabled = NO; }
    else if (objc_getAssociatedObject(v, kHiddenKey)) { objc_setAssociatedObject(v, kHiddenKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC); v.alpha = 1; v.userInteractionEnabled = YES; }
}

static UIView *MSRCommonAncestor(UIView *a, UIView *b) {
    for (UIView *x = a.superview; x; x = x.superview) if ([b isDescendantOfView:x]) return x;
    return nil;
}


static void MSRScanWindow(UIWindow *w) {
    UILabel *titleLabel = nil, *artistLabel = nil;
    NSMutableArray<UIView *> *images = [NSMutableArray array];
    NSMutableArray<UIView *> *smalls = [NSMutableArray array];   // visualizer candidates
    uint64_t routes = 0, volumes = 0, labels = 0;

    NSMutableArray *stack = [NSMutableArray arrayWithObject:w];
    NSUInteger visited = 0;
    while (stack.count && visited++ < 5000) {
        UIView *v = stack.lastObject; [stack removeLastObject];
        [stack addObjectsFromArray:v.subviews];
        NSString *n = NSStringFromClass(v.class).lowercaseString;
        NSString *label = [NSString stringWithFormat:@"%@ %@", v.accessibilityLabel ?: @"", v.accessibilityIdentifier ?: @""].lowercaseString;
        BOOL isRoute = MSRHas(n, @[@"routingbutton", @"routepicker", @"routebutton", @"airplay"]) ||
                       ([v isKindOfClass:UIControl.class] && MSRHas(label, @[@"airplay", @"route", @"headphones", @"airpods", @"speaker", @"output"]));
        BOOL isVolume = MSRHas(n, @[@"volume"]) || ([v isKindOfClass:UISlider.class] && MSRHas(label, @[@"volume"]));
        if (isRoute) { routes++; MSRSetHidden(v, gCfg.enabled && gCfg.hideAirPlay); }
        if (isVolume) { volumes++; MSRSetHidden(v, gCfg.enabled && gCfg.hideVolume); }
        if ([v isKindOfClass:UILabel.class]) {
            UILabel *l = (UILabel *)v;
            labels++;
            if (gTitle.length && [l.text isEqualToString:gTitle] && !titleLabel) titleLabel = l;
            else if (gArtist.length && [l.text isEqualToString:gArtist] && !artistLabel) artistLabel = l;
        }
        // visualizer candidates: small views that aren't text
        {
            CGSize sz = v.bounds.size;
            if (![v isKindOfClass:UILabel.class] && sz.width >= 12 && sz.width <= 70 && sz.height >= 12 && sz.height <= 70 && !v.hidden && v.alpha > 0.05) [smalls addObject:v];
        }
        // artwork candidates: image views or views named like artwork, roughly square, 40–160 pt
        CGSize s = v.bounds.size;
        if (([v isKindOfClass:UIImageView.class] || MSRHas(n, @[@"artwork"])) && s.width >= 40 && s.width <= 160 && fabs(s.width - s.height) < 8) [images addObject:v];
    }

    // The song name block (title + artist) moves with the drag.
    UIView *nameBlock = (titleLabel && artistLabel) ? MSRCommonAncestor(titleLabel, artistLabel) : titleLabel.superview;
    if (nameBlock && nameBlock.bounds.size.height > w.bounds.size.height * 0.6) nameBlock = titleLabel;
    if (nameBlock && nameBlock != gNameBlock) {
        UIView *old = gNameBlock;
        old.transform = CGAffineTransformIdentity; old.alpha = 1;
        gNameBlock = nameBlock;
    }
    if (nameBlock) MSRBlockNameTaps(nameBlock);
    if (titleLabel) gTitleLabel = titleLabel;
    if (artistLabel) gArtistLabel = artistLabel;

    // The player's artwork: the candidate closest to the left of the title.
    UIView *art = nil;
    CGFloat best = CGFLOAT_MAX;
    if (titleLabel) {
        CGPoint tc = [titleLabel convertPoint:CGPointMake(0, titleLabel.bounds.size.height / 2) toView:w];
        for (UIView *im in images) {
            CGPoint ic = [im convertPoint:CGPointMake(im.bounds.size.width / 2, im.bounds.size.height / 2) toView:w];
            if (ic.x > tc.x) continue;
            CGFloat d = hypot(tc.x - ic.x, tc.y - ic.y);
            if (d < best) { best = d; art = im; }
        }
    }
    if (art && gCfg.noBigArt) MSRBlockArtTaps(art);
    if (art && art != gArtView) {
        UIView *old = gArtView;
        old.transform = CGAffineTransformIdentity; old.alpha = 1;
        gArtView = art;
    }

    // Tell SpringBoard where the name and artwork are (one rectangle around both), so it can
    // picture and drag exactly that area: the cover moves along with the song name.
    if (nameBlock) {
        CGRect r = [nameBlock convertRect:nameBlock.bounds toView:w];
        if (art) r = CGRectUnion(r, [art convertRect:art.bounds toView:w]);
        r = CGRectIntegral(CGRectInset(r, -2, -2));
        uint64_t packed = ((uint64_t)MAX(0, r.origin.x) & 0xFFFF) | (((uint64_t)MAX(0, r.origin.y) & 0xFFFF) << 16) |
                          (((uint64_t)r.size.width & 0xFFFF) << 32) | (((uint64_t)r.size.height & 0xFFFF) << 48);
        MSLSSetState(MSLS_NAMERECT, packed);
        gTrackRect = MSRComputeTrackRect(w, nameBlock, art, MSLSUnpackRect(MSLSGetState(MSLS_VIZRECT)));
        // Where the Up Next row is, so SpringBoard can keep the camera / widgets swipe off it.
        {
            // Cached; the tree is only searched again if the row went away (at most every 2 s).
            static __weak UIView *cachedRow;
            static CFAbsoluteTime lastSearch;
            UIView *row = cachedRow.window == w ? cachedRow : nil;
            Class rowClass = (!row && CFAbsoluteTimeGetCurrent() - lastSearch > 2) ? NSClassFromString(@"NUNextUpRowView") : nil;
            if (rowClass) lastSearch = CFAbsoluteTimeGetCurrent();
            NSMutableArray *st = [NSMutableArray arrayWithObject:w];
            NSUInteger n = 0;
            while (rowClass && st.count && n++ < 4000 && !row) {
                UIView *v = st.lastObject; [st removeLastObject];
                if ([v isKindOfClass:rowClass] && !v.hidden && v.alpha > 0.01 && v.bounds.size.height > 10) { row = v; break; }
                [st addObjectsFromArray:v.subviews];
            }
            if (row) cachedRow = row;
            BOOL rowShown = row && !row.hidden && row.alpha > 0.01;
            uint64_t packed = rowShown ? MSLSPackRect(CGRectIntegral([row convertRect:row.bounds toView:w])) : 0;
            static uint64_t lastPacked = 1;
            if (packed != lastPacked) { lastPacked = packed; MSLSSetState(MSLS_ROWRECT, packed); }
        }
        MSLSSetState(MSLS_TRACKRECT, MSLSPackRect(CGRectIntegral(gTrackRect)));

        // The visualizer: right of the name, in the same row. Prefer names that sound like it.
        CGRect nameRect = [nameBlock convertRect:nameBlock.bounds toView:w];
        UIView *viz = nil; int vizScore = -1; CGFloat vizX = -1;
        for (UIView *s in smalls) {
            if (s == art || [s isDescendantOfView:nameBlock] || (art && [s isDescendantOfView:art])) continue;
            CGRect sr = [s convertRect:s.bounds toView:w];
            if (CGRectGetMinX(sr) < CGRectGetMaxX(nameRect) - 4) continue;
            if (CGRectGetMidY(sr) < CGRectGetMinY(r) || CGRectGetMidY(sr) > CGRectGetMaxY(r)) continue;
            NSString *sn = NSStringFromClass(s.class).lowercaseString;
            int score = MSRHas(sn, @[@"wave", @"visual", @"level", @"meter", @"bars", @"glyph", @"audio"]) ? 1 : 0;
            if (score > vizScore || (score == vizScore && CGRectGetMaxX(sr) > vizX)) { viz = s; vizScore = score; vizX = CGRectGetMaxX(sr); }
        }
        MSLSSetState(MSLS_VIZRECT, viz ? MSLSPackRect(CGRectIntegral(CGRectInset([viz convertRect:viz.bounds toView:w], -4, -4))) : 0);
    }

    MSRApplyGlass(w, nameBlock);
    if (titleLabel) gStatus |= MSRStatusTitleFound;
    if (nameBlock) gStatus |= MSRStatusSwipe;
    if (art) gStatus |= MSRStatusCardFound;   // reused bit: "artwork found"
    gStatus = (gStatus & ~((uint64_t)0x00FFFF00)) | (MIN(labels, 255) << 8) | (MIN(routes, 15) << 16) | (MIN(volumes, 15) << 20);
}

static BOOL gScanQueued;

static void MSRScan(void) {
    gStatus = MSRStatusLoaded | (gCfg.received ? MSRStatusGotSettings : 0);
    NSMutableOrderedSet *windows = [NSMutableOrderedSet orderedSet];
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if ([scene isKindOfClass:UIWindowScene.class]) [windows addObjectsFromArray:((UIWindowScene *)scene).windows];
    }
    [windows addObjectsFromArray:UIApplication.sharedApplication.windows];
    uint64_t count = 0;
    for (UIWindow *w in windows) {
        if (w.hidden || w.bounds.size.width < 100) continue;
        count++;
        MSRScanWindow(w);
    }
    gStatus = (gStatus & ~((uint64_t)0xF << 24)) | (MIN(count, 15) << 24);
    gStatus = (gStatus & 0xFFFFFFFF) | ((uint64_t)NSDate.date.timeIntervalSince1970 << 32);
    MSLSSetState(MSLS_STATUS, gStatus);
}

static void MSRScanSoon(void) {
    if (gScanQueued) return;
    gScanQueued = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        gScanQueued = NO;
        @try { MSRScan(); } @catch (__unused NSException *e) {}
    });
}

#pragma mark - Hooks

static void (*orig_view_setAlpha)(UIView *, SEL, CGFloat);
static void hook_view_setAlpha(UIView *self, SEL _cmd, CGFloat alpha) {
    if (alpha > 0 && objc_getAssociatedObject(self, kHiddenKey)) alpha = 0;
    orig_view_setAlpha(self, _cmd, alpha);
}

static void (*orig_win_layout)(UIWindow *, SEL);
static void hook_win_layout(UIWindow *self, SEL _cmd) {
    orig_win_layout(self, _cmd);
    MSRScanSoon();
}

__attribute__((constructor)) static void MSMediaRemoteUIInit(void) {
    @autoreleasepool {
        MSRLoadSettings();
        int changedToken, scanToken, dragToken;
        notify_register_dispatch(MSLS_CHANGED, &changedToken, dispatch_get_main_queue(), ^(int t) { MSRLoadSettings(); MSRScanSoon(); });
        notify_register_dispatch("com.musicstuff/lockscreen-scan", &scanToken, dispatch_get_main_queue(), ^(int t) { MSRScanSoon(); });
        notify_register_dispatch(MSLS_DRAG_POST, &dragToken, dispatch_get_main_queue(), ^(int t) { MSRDragUpdate(); });
        MSHook(UIView.class, @selector(setAlpha:), (IMP)hook_view_setAlpha, (IMP *)&orig_view_setAlpha);
        MSHook(UIWindow.class, @selector(layoutSubviews), (IMP)hook_win_layout, (IMP *)&orig_win_layout);
        MSAfter(1, ^{
            MSRLoadSettings();
            MSRSetupMediaRemote();
            MSRScanSoon();
        });
    }
}
