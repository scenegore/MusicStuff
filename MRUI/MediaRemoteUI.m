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

static struct { BOOL received, enabled, glass, hideAirPlay, hideVolume, swipe, noBigArt, hideTimes, hideProgress, hideViz, hideHeadphones, hidePrev, hideNext, compact, hideControls, big, transparent; } gCfg;

static void MSRLoadSettings(void) {
    uint64_t flags = MSLSGetState(MSLS_FLAGS);
    gCfg.received = flags != 0;
    gCfg.enabled = (flags & MSLSFlagEnabled) != 0;
    gCfg.glass = (flags & MSLSFlagGlass) != 0;
    gCfg.hideAirPlay = (flags & MSLSFlagHideAirPlay) != 0;
    gCfg.hideVolume = (flags & MSLSFlagHideVolume) != 0;
    gCfg.swipe = (flags & MSLSFlagSwipe) != 0;
    gCfg.noBigArt = (flags & MSLSFlagNoBigArt) != 0;
    gCfg.hideTimes = (flags & MSLSFlagHideTimes) != 0;
    gCfg.hideProgress = (flags & MSLSFlagHideProgress) != 0;
    gCfg.hideViz = (flags & MSLSFlagHideViz) != 0;
    gCfg.hideHeadphones = (flags & MSLSFlagHideHeadphones) != 0;
    gCfg.hidePrev = (flags & MSLSFlagHidePrev) != 0;
    gCfg.hideNext = (flags & MSLSFlagHideNext) != 0;
    gCfg.compact = (flags & MSLSFlagCompact) != 0;
    gCfg.hideControls = (flags & MSLSFlagHideControls) != 0;
    gCfg.big = (flags & MSLSFlagBig) != 0;
    gCfg.transparent = (flags & MSLSFlagTransparent) != 0;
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
static CGFloat gNameRightLimit, gTrackBottomLimit;   // where the drag-to-skip area has to stop (0 = no limit)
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
    // Never picture Compact's buttons next to the name, or what Big has under the cover.
    if (gNameRightLimit > 0 && CGRectGetMaxX(gTrackRect) > gNameRightLimit + 4) gTrackRect.size.width = MAX(0, gNameRightLimit + 4 - gTrackRect.origin.x);
    if (gTrackBottomLimit > 0 && CGRectGetMaxY(gTrackRect) > gTrackBottomLimit) gTrackRect.size.height = MAX(0, gTrackBottomLimit - gTrackRect.origin.y);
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
@end
// Swipes on the artwork: the tap blocker gives up once the finger moves, and the artwork's own
// tap could still open the big cover when the finger lifts. Blocks those too, from touch down.
@interface MSRArtDragBlocker : UIPanGestureRecognizer
@end
@implementation MSRArtDragBlocker
- (BOOL)canBePreventedByGestureRecognizer:(UIGestureRecognizer *)g { return NO; }
- (BOOL)canPreventGestureRecognizer:(UIGestureRecognizer *)g { return [g isKindOfClass:UITapGestureRecognizer.class] || [g isKindOfClass:UILongPressGestureRecognizer.class]; }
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
    MSRArtDragBlocker *pan = [[MSRArtDragBlocker alloc] initWithTarget:[MSRArtBlocker shared] action:@selector(swallow:)];
    pan.delegate = [MSRArtBlocker shared];
    pan.cancelsTouchesInView = YES;
    [art addGestureRecognizer:pan];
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
static CGFloat gCardCut;   // how much shorter the card is (rows taken away)

static void MSRGlassRefreshColors(void) { [gGlassCard applyPalette:gPalette]; }

// The player's root: the outermost full-size view of the window that holds the song name.
static void MSRApplyGlass(UIWindow *w, UIView *nameBlock) {
    UIView *host = w.rootViewController.view ?: w;
    MSRGlassCard *card = nil;
    for (UIView *s in host.subviews) if ([s isKindOfClass:MSRGlassCard.class]) card = (MSRGlassCard *)s;
    BOOL want = gCfg.enabled && gCfg.glass && !gCfg.transparent && nameBlock && [nameBlock isDescendantOfView:host];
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
    CGRect cb = host.bounds;
    cb.size.height -= gCardCut;
    card.frame = cb;
    gGlassCard = card;
    gStatus |= MSRStatusTinted;
}

#pragma mark - Scan

// Hiding remembers the alpha the system wants (the setAlpha hook keeps it up to date while hidden),
// so showing again restores exactly that, not alpha 1: forcing 1 made views the system keeps
// invisible (the lock screen's volume slider) appear on top of the buttons.
static void MSRSetHidden(UIView *v, BOOL hide) {
    NSArray *saved = objc_getAssociatedObject(v, kHiddenKey);
    if (hide) {
        if (saved) return;
        objc_setAssociatedObject(v, kHiddenKey, @[@(v.alpha), @(v.userInteractionEnabled)], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        v.alpha = 0; v.userInteractionEnabled = NO;
    } else if (saved) {
        objc_setAssociatedObject(v, kHiddenKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        v.alpha = [saved[0] doubleValue]; v.userInteractionEnabled = [saved[1] boolValue];
    }
}

// For parts that are always visible normally (times, progress, buttons, visualizer): showing them
// again means fully visible, even if iOS faded them out while they were hidden.
static void MSRShowable(UIView *v, BOOL hide) {
    NSArray *saved = objc_getAssociatedObject(v, kHiddenKey);
    MSRSetHidden(v, hide);
    if (!hide && saved && [saved[0] doubleValue] < 0.01) v.alpha = 1;
}

static UIView *MSRCommonAncestor(UIView *a, UIView *b) {
    for (UIView *x = a.superview; x; x = x.superview) if ([b isDescendantOfView:x]) return x;
    return nil;
}


#pragma mark - Widget layout and hiding

// Whether a view holds the player's text, buttons, sliders or pictures somewhere inside.
static BOOL MSRHoldsContent(UIView *v, int depth) {
    if ([v isKindOfClass:UILabel.class] || [v isKindOfClass:UIControl.class] || [v isKindOfClass:UIImageView.class]) return YES;
    if (depth > 8) return NO;
    for (UIView *s in v.subviews) if (MSRHoldsContent(s, depth + 1)) return YES;
    return NO;
}
// Frames we set (Big: the artwork) and put back after each of iOS's layouts.
static NSMapTable<UIView *, NSValue *> *gPinned;      // view -> frame we want
static NSMapTable<UIView *, NSValue *> *gPinnedOrig;  // view -> iOS's frame, to put back
static void MSRPin(UIView *v, CGRect f) {
    if (!gPinned) { gPinned = [NSMapTable weakToStrongObjectsMapTable]; gPinnedOrig = [NSMapTable weakToStrongObjectsMapTable]; }
    if (![gPinnedOrig objectForKey:v]) [gPinnedOrig setObject:[NSValue valueWithCGRect:v.frame] forKey:v];
    [gPinned setObject:[NSValue valueWithCGRect:f] forKey:v];
    if (!CGRectEqualToRect(v.frame, f)) v.frame = f;
}
static void MSRUnpinAll(void) {
    for (UIView *v in gPinned.keyEnumerator.allObjects) {
        NSValue *o = [gPinnedOrig objectForKey:v];
        if (o) { v.frame = o.CGRectValue; [v.superview setNeedsLayout]; }
    }
    [gPinned removeAllObjects];
    [gPinnedOrig removeAllObjects];
}
static void MSRReapplyPins(UIView *parent) {
    for (UIView *v in gPinned.keyEnumerator.allObjects) {
        if (v.superview != parent) continue;
        CGRect f = [gPinned objectForKey:v].CGRectValue;
        if (!CGRectEqualToRect(v.frame, f)) { [gPinnedOrig setObject:[NSValue valueWithCGRect:v.frame] forKey:v]; v.frame = f; }
    }
}
static const void *kUnclipKey = &kUnclipKey;
static const void *kVibrantKey = &kVibrantKey;
static const void *kVibrantFiltersKey = &kVibrantFiltersKey;   // the artist line's vibrancy filter, while we draw it plain   // the artist line's own blend, while we draw it plain
static const void *kHeaderTouchKey = &kHeaderTouchKey;   // the header's own touch setting, while Compact turns it off   // containers whose clipping Big turned off
static NSHashTable<UIView *> *gForceShown;     // views kept visible though iOS fades them (Big: volume)
static const void *kBGColorKey = &kBGColorKey;
static void (*orig_view_setAlpha)(UIView *, SEL, CGFloat);
static NSHashTable<UIView *> *gMovedViews;   // views the widget layout moved, put back every scan

// Moving views: transforms didn't survive, because iOS lays these rows out by setting their frames,
// and a frame set on a transformed view cancels the move. So the center is moved instead, and put
// back on top of iOS's position after each of its layouts.
static const void *kMoveKey = &kMoveKey;      // @[offset, base center, applied center]
static void MSRMove(UIView *v, CGFloat dx, CGFloat dy) {
    NSArray *m = objc_getAssociatedObject(v, kMoveKey);
    CGPoint base = v.center;
    if (m && CGPointEqualToPoint([m[2] CGPointValue], v.center)) base = [m[1] CGPointValue];
    CGPoint to = CGPointMake(base.x + dx, base.y + dy);
    objc_setAssociatedObject(v, kMoveKey, @[[NSValue valueWithCGPoint:CGPointMake(dx, dy)], [NSValue valueWithCGPoint:base], [NSValue valueWithCGPoint:to]], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    v.center = to;
    [gMovedViews addObject:v];
}
static void MSRUnmove(UIView *v) {
    NSArray *m = objc_getAssociatedObject(v, kMoveKey);
    if (!m) return;
    if (CGPointEqualToPoint([m[2] CGPointValue], v.center)) v.center = [m[1] CGPointValue];
    objc_setAssociatedObject(v, kMoveKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
// After iOS lays out a view, its moved children go back to where we put them.
static void MSRReapplyMoves(UIView *parent) {
    for (UIView *v in gMovedViews.allObjects) {
        if (v.superview != parent) continue;
        NSArray *m = objc_getAssociatedObject(v, kMoveKey);
        if (!m || CGPointEqualToPoint([m[2] CGPointValue], v.center)) continue;
        CGPoint off = [m[0] CGPointValue];
        MSRMove(v, off.x, off.y);
    }
}
static void (*orig_mru_layout)(UIView *, SEL), (*orig_mru_layout2)(UIView *, SEL), (*orig_art_layout)(UIView *, SEL);
static void (*orig_header_layout)(UIView *, SEL);
static void hook_header_layout(UIView *self, SEL _cmd) {
    orig_header_layout(self, _cmd);
    if (gPinned.count) MSRReapplyPins(self);
    if (gMovedViews.count) MSRReapplyMoves(self);
}
static void hook_art_layout(UIView *self, SEL _cmd) {
    orig_art_layout(self, _cmd);
    if (gPinned.count) MSRReapplyPins(self);
}
static void hook_mru_layout2(UIView *self, SEL _cmd) {
    orig_mru_layout2(self, _cmd);
    if (gMovedViews.count) MSRReapplyMoves(self);
}
static void hook_mru_layout(UIView *self, SEL _cmd) {
    orig_mru_layout(self, _cmd);
    if (gPinned.count) MSRReapplyPins(self);
    if (gMovedViews.count) MSRReapplyMoves(self);
}
static NSString *gLayoutSummary;   // what the last scan found, for the report

static BOOL MSRIsTimeText(NSString *t) {
    static NSRegularExpression *re;
    if (!re) re = [NSRegularExpression regularExpressionWithPattern:@"^[-−–]?\\d{1,2}:\\d{2}(:\\d{2})?$" options:0 error:nil];
    // The remaining time starts with an invisible left-to-right mark (U+200E).
    t = [[t stringByReplacingOccurrencesOfString:@"\u200E" withString:@""] stringByReplacingOccurrencesOfString:@"\u200F" withString:@""];
    t = [t stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    return t.length && [re firstMatchInString:t options:0 range:NSMakeRange(0, t.length)] != nil;
}

static BOOL MSRUnder(UIView *v, NSArray<NSString *> *needles) {
    for (UIView *a = v; a; a = a.superview) if (MSRHas(NSStringFromClass(a.class).lowercaseString, needles)) return YES;
    return NO;
}

static BOOL MSRHasAncestorIn(UIView *v, NSArray<UIView *> *list) {
    for (UIView *a = v.superview; a; a = a.superview) if ([list containsObject:a]) return YES;
    return NO;
}

// How much shorter the card should be (the hidden time row), and the player's view controller sizing.
static CGFloat gCollapse, gAppliedCollapse;
static const void *kAskedSizeKey = &kAskedSizeKey;
static void (*orig_vc_setPreferred)(UIViewController *, SEL, CGSize);
static void hook_vc_setPreferred(UIViewController *self, SEL _cmd, CGSize size) {
    objc_setAssociatedObject(self, kAskedSizeKey, [NSValue valueWithCGSize:size], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (size.height > gCollapse + 40) size.height -= gCollapse;
    orig_vc_setPreferred(self, _cmd, size);
}
static NSString *gCardInfo = @"-";
static void MSRApplyCardHeight(UIView *inside) {
    UIViewController *vc = nil;
    for (UIResponder *r = inside; r; r = r.nextResponder) {
        if ([r isKindOfClass:UIViewController.class] && [NSStringFromClass(r.class) hasPrefix:@"MRU"]) vc = (UIViewController *)r;
    }
    if (!vc) { gCardInfo = @"no player view controller"; return; }
    static NSMutableSet *hooked;
    if (!hooked) hooked = [NSMutableSet set];
    // Hook every MRU… controller class up the chain: whichever one SpringBoard listens to.
    for (UIResponder *r = inside; r; r = r.nextResponder) {
        if (![r isKindOfClass:UIViewController.class] || ![NSStringFromClass(r.class) hasPrefix:@"MRU"]) continue;
        NSString *cn = NSStringFromClass(r.class);
        if ([hooked containsObject:cn]) continue;
        [hooked addObject:cn];
        IMP dummy;
        if (!orig_vc_setPreferred) MSHook(r.class, @selector(setPreferredContentSize:), (IMP)hook_vc_setPreferred, (IMP *)&orig_vc_setPreferred);
        else if (class_getMethodImplementation(r.class, @selector(setPreferredContentSize:)) != (IMP)hook_vc_setPreferred)
            MSHook(r.class, @selector(setPreferredContentSize:), (IMP)hook_vc_setPreferred, &dummy);
    }
    gCardInfo = [NSString stringWithFormat:@"%@ preferred %@, shorter by %.0f", NSStringFromClass(vc.class), NSStringFromCGSize(vc.preferredContentSize), gCollapse];
    if (fabs(gAppliedCollapse - gCollapse) < 0.5) return;
    gAppliedCollapse = gCollapse;
    for (UIResponder *r = inside; r; r = r.nextResponder) {
        if (![r isKindOfClass:UIViewController.class] || ![NSStringFromClass(r.class) hasPrefix:@"MRU"]) continue;
        UIViewController *c = (UIViewController *)r;
        NSValue *asked = objc_getAssociatedObject(c, kAskedSizeKey);
        CGSize base = asked ? asked.CGSizeValue : c.preferredContentSize;
        if (!asked) objc_setAssociatedObject(c, kAskedSizeKey, [NSValue valueWithCGSize:base], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (base.height > 0) c.preferredContentSize = base;   // goes through the hook: minus gCollapse
    }
}

// Cuts a view off at `width` (0 = not cut). Used to stop the song name before the compact buttons.
static const void *kClipKey = &kClipKey;
static void MSRPin(UIView *v, CGRect f);
// Makes a view narrower (its left edge stays): the song name then stops before our buttons and a
// long name scrolls within that width like it normally does. Kept through iOS's layouts.
static void MSRNarrow(UIView *v, CGFloat width) {
    if (!v || width < 40) return;
    CGRect f = v.frame;
    if (f.size.width <= width) return;
    f.size.width = width;
    MSRPin(v, f);
}
static void MSRClipWidth(UIView *v, CGFloat width) {
    // On the view inside it: iOS's name view sets its own mask (one line tall), which ate the artist.
    if (v.subviews.count == 1 && v.subviews.firstObject.bounds.size.height >= v.bounds.size.height - 1) v = v.subviews.firstObject;
    CALayer *m = objc_getAssociatedObject(v, kClipKey);
    if (width <= 0) { if (m) { if (v.layer.mask == m) v.layer.mask = nil; objc_setAssociatedObject(v, kClipKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC); } return; }
    if (!m) { m = [CALayer layer]; m.backgroundColor = UIColor.blackColor.CGColor; objc_setAssociatedObject(v, kClipKey, m, OBJC_ASSOCIATION_RETAIN_NONATOMIC); }
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    m.frame = CGRectMake(-60, -60, width + 60, v.bounds.size.height + 120);
    [CATransaction commit];
    v.layer.mask = m;
}

static void MSRCustomize(UIWindow *w, UIView *nameBlock, NSArray<UIView *> *routeViews) {
    if (!nameBlock) return;   // not the player's window
    if (!gMovedViews) gMovedViews = [NSHashTable weakObjectsHashTable];
    if (!gForceShown) gForceShown = [NSHashTable weakObjectsHashTable];
    for (UIView *v in gMovedViews.allObjects) MSRUnmove(v);
    [gMovedViews removeAllObjects];
    MSRUnpinAll();
    gNameRightLimit = gTrackBottomLimit = 0;
    if (!(gCfg.enabled && gCfg.compact)) {
        NSMutableArray *st = [NSMutableArray arrayWithObject:w];
        for (NSUInteger n = 0; st.count && n < 400; n++) {
            UIView *x = st.firstObject; [st removeObjectAtIndex:0];
            NSNumber *t = objc_getAssociatedObject(x, kHeaderTouchKey);
            if (t) { x.userInteractionEnabled = t.boolValue; objc_setAssociatedObject(x, kHeaderTouchKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC); break; }
            [st addObjectsFromArray:x.subviews];
        }
    }
    {   // masks from older versions (the name used to be cut off with one) go
        NSMutableArray *st = [NSMutableArray arrayWithObject:w];
        for (NSUInteger n = 0; st.count && n < 600; n++) {
            UIView *x = st.firstObject; [st removeObjectAtIndex:0];
            if ([NSStringFromClass(x.class) isEqualToString:@"MRUNowPlayingLabelView"]) {
                MSRClipWidth(x, 0);
                for (UIView *c in x.subviews) MSRClipWidth(c, 0);
                break;
            }
            [st addObjectsFromArray:x.subviews];
        }
    }

    BOOL on = gCfg.enabled;
    CGRect nameRect = [nameBlock convertRect:nameBlock.bounds toView:w];
    NSMutableArray<UIView *> *times = [NSMutableArray array], *bars = [NSMutableArray array], *viz = [NSMutableArray array], *controls = [NSMutableArray array];
    NSMutableArray *stack = [NSMutableArray arrayWithObject:w];
    NSUInteger visited = 0;
    while (stack.count && visited++ < 5000) {
        UIView *v = stack.lastObject; [stack removeLastObject];
        NSString *n = NSStringFromClass(v.class);
        if ([n hasPrefix:@"MSR"] || v == gTrack) continue;   // ours
        BOOL ours = objc_getAssociatedObject(v, kHiddenKey) != nil;
        if (v.hidden && !ours) continue;
        [stack addObjectsFromArray:v.subviews];
        n = n.lowercaseString;
        CGSize sz = v.bounds.size;
        if ([v isKindOfClass:UILabel.class]) {
            if (MSRIsTimeText(((UILabel *)v).text)) [times addObject:v];
            continue;
        }
        if (MSRHas(n, @[@"waveform", @"visualizer", @"audiolevel", @"levelmeter"])) { [viz addObject:v]; continue; }
        if (([v isKindOfClass:UISlider.class] || MSRHas(n, @[@"slider", @"scrubber", @"progress", @"timecontrol", @"elapsedtrack"])) &&
            sz.width > 60 && !MSRUnder(v, @[@"volume"])) { [bars addObject:v]; continue; }
        if ([v isKindOfClass:UIControl.class] && sz.width >= 20 && sz.width <= 120 && sz.height >= 20 && sz.height <= 120 &&
            ![v isDescendantOfView:nameBlock] && ![routeViews containsObject:v] && !MSRUnder(v, @[@"volume", @"slider", @"route", @"airplay"])) {
            CGRect r = [v convertRect:v.bounds toView:w];
            if (CGRectGetMidY(r) > CGRectGetMaxY(nameRect)) [controls addObject:v];
        }
    }
    NSArray *outerBars = [bars filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(UIView *v, id b) { return !MSRHasAncestorIn(v, bars); }]];
    NSArray *outerControls = [controls filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(UIView *v, id b) { return !MSRHasAncestorIn(v, controls); }]];

    // iOS 16 lock screen player (from the view tree in the report):
    //   MRUNowPlayingHeaderView: song labels, MRUTransportButton(s) = AirPlay / output, MRUWaveformView
    //   MRUNowPlayingTimeControlsView: MRUSlider + elapsed / remaining labels
    //   MRUNowPlayingTransportControlsView: 5 MRUTransportButtons: [unused] previous play next [output: headphones / AirPlay]
    //   MRUNowPlayingVolumeControlsView: kept invisible by iOS on this small card (it would sit on the buttons)
    Class tb = NSClassFromString(@"MRUTransportButton");
    UIView *(^findClass)(NSString *) = ^UIView *(NSString *name) {
        Class c = NSClassFromString(name);
        NSMutableArray *st = [NSMutableArray arrayWithObject:w];
        NSUInteger k = 0;
        while (c && st.count && k++ < 4000) { UIView *v = st.lastObject; [st removeLastObject]; if ([v isKindOfClass:c]) return v; [st addObjectsFromArray:v.subviews]; }
        return nil;
    };
    UIView *header = findClass(@"MRUNowPlayingHeaderView");
    UIView *row = findClass(@"MRUNowPlayingTransportControlsView");
    UIView *timeBox = findClass(@"MRUNowPlayingTimeControlsView");
    NSArray<UIView *> *(^buttonsIn)(UIView *) = ^NSArray<UIView *> *(UIView *box) {
        NSMutableArray *a = [NSMutableArray array];
        for (UIView *v in box.subviews) if (tb && [v isKindOfClass:tb]) [a addObject:v];
        return [a sortedArrayUsingComparator:^NSComparisonResult(UIView *x, UIView *y) { return [@(x.frame.origin.x) compare:@(y.frame.origin.x)]; }];
    };
    NSArray<UIView *> *rowButtons = buttonsIn(row);
    NSArray<UIView *> *headerButtons = buttonsIn(header);
    UIView *prev = nil, *play = nil, *next = nil, *output = nil;
    if (rowButtons.count >= 5) { prev = rowButtons[1]; play = rowButtons[2]; next = rowButtons[3]; output = rowButtons[4]; }
    else if (rowButtons.count >= 3) { prev = rowButtons[0]; play = rowButtons[1]; next = rowButtons[2]; }
    else {   // unknown player: the first row of 3+ buttons below the name
        NSMutableArray<NSMutableArray<UIView *> *> *rows = [NSMutableArray array];
        for (UIView *c in outerControls) {
            CGFloat my = CGRectGetMidY([c convertRect:c.bounds toView:w]);
            NSMutableArray *r0 = nil;
            for (NSMutableArray *r in rows) { UIView *f = r.firstObject; if (fabs(CGRectGetMidY([f convertRect:f.bounds toView:w]) - my) < 10) { r0 = r; break; } }
            if (!r0) { r0 = [NSMutableArray array]; [rows addObject:r0]; }
            [r0 addObject:c];
        }
        NSArray *best = nil; CGFloat bestY = CGFLOAT_MAX;
        for (NSArray *r in rows) { if (r.count != 3) continue; UIView *f = r.firstObject; CGFloat my = CGRectGetMidY([f convertRect:f.bounds toView:w]); if (my < bestY) { bestY = my; best = r; } }
        best = [best sortedArrayUsingComparator:^NSComparisonResult(UIView *x, UIView *y) {
            return [@(CGRectGetMidX([x convertRect:x.bounds toView:w])) compare:@(CGRectGetMidX([y convertRect:y.bounds toView:w]))]; }];
        if (best.count == 3) { prev = best[0]; play = best[1]; next = best[2]; }
    }
    NSMutableArray<UIView *> *transport = [NSMutableArray array];
    for (UIView *v in @[prev ?: NSNull.null, play ?: NSNull.null, next ?: NSNull.null]) if ([v isKindOfClass:UIView.class]) [transport addObject:v];

    NSMutableArray *headerOut = [headerButtons mutableCopy], *lower = [NSMutableArray array];
    for (UIView *r in routeViews) if (!MSRHasAncestorIn(r, routeViews) && ![headerOut containsObject:r]) [lower addObject:r];
    for (UIView *r in headerOut) MSRSetHidden(r, on && gCfg.hideAirPlay);
    for (UIView *r in lower) MSRSetHidden(r, on && gCfg.hideAirPlay);
    if (output) MSRSetHidden(output, on && (gCfg.hideHeadphones || gCfg.hideAirPlay));
    for (UIView *v in viz) MSRShowable(v, on && gCfg.hideViz);
    // Hiding the progress bar takes its whole row away (times included): everything below moves up
    // and the card gets that much shorter, so there's no empty space.
    BOOL collapse = on && (gCfg.hideProgress || gCfg.compact) && timeBox;
    if (timeBox) MSRShowable(timeBox, collapse);
    for (UIView *t in times) MSRShowable(t, on && !collapse && gCfg.hideTimes);
    for (UIView *b in outerBars) if (!timeBox) MSRShowable(b, on && (gCfg.hideProgress || gCfg.compact));
    BOOL compact = on && gCfg.compact;
    BOOL noControls = on && gCfg.hideControls && !compact;
    if (prev) MSRShowable(prev, on && (gCfg.hidePrev || compact || noControls));
    if (play) MSRShowable(play, noControls);
    if (next) MSRShowable(next, on && (gCfg.hideNext || noControls));
    // Compact: the button next to the song name and the visualizer make room for play / pause and next.
    if (compact || noControls) {
        for (UIView *r in headerOut) MSRSetHidden(r, YES);
        if (output) MSRSetHidden(output, YES);
    }
    if (compact) for (UIView *v in viz) MSRShowable(v, YES);

    // Rows taken away close up: everything under them moves up and the card gets that much shorter.
    // Rows top to bottom: time row, buttons row, Up Next row (when shown).
    UIView *upNext = findClass(@"NUNextUpRowView");
    if (upNext && (upNext.hidden || upNext.alpha < 0.01 || upNext.bounds.size.height < 5)) upNext = nil;
    NSMutableArray<NSArray *> *bands = [NSMutableArray array];   // [view, removed]
    if (timeBox) [bands addObject:@[timeBox, @(collapse)]];
    if (row) [bands addObject:@[row, @(compact || noControls)]];
    if (upNext) [bands addObject:@[upNext, @NO]];
    [bands sortUsingComparator:^NSComparisonResult(NSArray *a, NSArray *b) {
        return [@(CGRectGetMinY([a[0] convertRect:[a[0] bounds] toView:w])) compare:@(CGRectGetMinY([b[0] convertRect:[b[0] bounds] toView:w]))];
    }];
    // The card's own height without our growing it (the window may grow with the card).
    static CGFloat gNaturalH;
    static CGFloat gLastGrow;
    if (gLastGrow <= 0 || gNaturalH <= 0) gNaturalH = w.bounds.size.height;
    CGFloat H = gNaturalH;
    CGFloat shift = 0;
    for (NSUInteger k = 0; k < bands.count; k++) {
        UIView *v = bands[k][0];
        CGFloat top = CGRectGetMinY([v convertRect:v.bounds toView:w]);
        CGFloat nextTop = k + 1 < bands.count ? CGRectGetMinY([bands[k + 1][0] convertRect:[bands[k + 1][0] bounds] toView:w]) : MAX(CGRectGetMaxY([v convertRect:v.bounds toView:w]), H - 14);
        if ([bands[k][1] boolValue]) { shift += MAX(0, nextTop - top); continue; }
        if (shift > 0) MSRMove(v, 0, -shift);
    }

    // Compact: play / pause and next sit at the right end of the song name's row, and the name stops
    // before them.
    UIView *labelView = findClass(@"MRUNowPlayingLabelView");
    if (compact && play && next) {
        CGRect hr = header ? [header convertRect:header.bounds toView:w] : [nameBlock convertRect:nameBlock.bounds toView:w];
        UIView *artV = gArtView;
        CGFloat cy = artV ? CGRectGetMidY([artV convertRect:artV.bounds toView:w]) : CGRectGetMidY(hr);
        CGFloat right = CGRectGetMaxX(hr);
        CGPoint targets[2] = { CGPointMake(right - 22 - 44, cy), CGPointMake(right - 22, cy) };
        // The whole buttons row moves up to the song name's row (buttons outside their row would be
        // cut off), then play / pause and next slide to its right end.
        // The name's row goes in front of the moved buttons row (under it, the artist line wasn't
        // drawn); it then lets touches through to the buttons.
        if (header && row && header.superview == row.superview) {
            [header.superview bringSubviewToFront:header];
            if (!objc_getAssociatedObject(header, kHeaderTouchKey)) objc_setAssociatedObject(header, kHeaderTouchKey, @(header.userInteractionEnabled), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            header.userInteractionEnabled = NO;
        }
        CGFloat rowDY = 0;
        if (row) {
            CGRect rr = [row convertRect:row.bounds toView:w];
            rowDY = cy - CGRectGetMidY(rr);
            MSRMove(row, 0, rowDY);
        }
        NSArray *pair = @[play, next];
        for (NSUInteger k = 0; k < 2; k++) {
            UIView *m = pair[k];
            CGRect r = [m convertRect:m.bounds toView:w];   // already includes the row's move
            MSRMove(m, targets[k].x - CGRectGetMidX(r), row ? 0 : targets[k].y - CGRectGetMidY(r));
        }
        if (labelView) {
            CGRect lr = [labelView convertRect:labelView.bounds toView:w];
            MSRNarrow(labelView, targets[0].x - 26 - lr.origin.x);
            gNameRightLimit = targets[0].x - 26;
        }
    }

    // Tell SpringBoard how much shorter the card is (it sizes and clips the card).
    // Compact: the card is as tall as the artwork plus the same margin above and below it, so the
    // artwork, the name and the buttons all sit in its middle.
    if (compact && gArtView) {
        CGRect ar = [gArtView convertRect:gArtView.bounds toView:w];
        CGFloat want = CGRectGetMaxY(ar) + CGRectGetMinY(ar);
        if (want > 40 && H - want > shift) shift = H - want;
    }
    // Big: a large cover with the song name beside it, the time row and the buttons under the
    // cover, then the volume slider (which iOS keeps invisible on this card) in its own row; the
    // card grows to fit.
    CGFloat grow = 0;
    UIView *vol = findClass(@"MRUNowPlayingVolumeControlsView");
    UIView *labelV = findClass(@"MRUNowPlayingLabelView");
    BOOL big = on && gCfg.big && !compact;
    UIView *artBox = findClass(@"MRUArtworkView") ?: gArtView;   // the whole artwork view (image, shadow)
    if (big && artBox.superview) {
        CGRect af = artBox.frame;                           // in its parent
        CGRect aw = [artBox convertRect:artBox.bounds toView:w];
        CGFloat S = 104, grew = S - aw.size.width;
        MSRPin(artBox, CGRectMake(af.origin.x, af.origin.y, S, S));
        for (UIView *sub in artBox.subviews) MSRPin(sub, CGRectMake(0, 0, S, S));   // image, shadow, placeholder
        CGFloat artBottom = aw.origin.y + S;
        for (UIView *c = labelV.superview; c && c != w; c = c.superview) {
            if (c.clipsToBounds && !objc_getAssociatedObject(c, kUnclipKey)) { objc_setAssociatedObject(c, kUnclipKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC); c.clipsToBounds = NO; }
        }
        if (labelV) {
            CGRect lr = [labelV convertRect:labelV.bounds toView:w];
            CGFloat limit = CGRectGetMaxX(header ? [header convertRect:header.bounds toView:w] : lr);
            for (UIView *b in headerOut) if (b.alpha > 0.05 && !b.hidden) limit = MIN(limit, CGRectGetMinX([b convertRect:b.bounds toView:w]) - 6);
            for (UIView *z in viz) if (z.alpha > 0.05 && !z.hidden) limit = MIN(limit, CGRectGetMinX([z convertRect:z.bounds toView:w]) - 6);
            MSRNarrow(labelV, limit - (lr.origin.x + grew));   // narrower first (keeps its left edge), then moved
            lr = [labelV convertRect:labelV.bounds toView:w];
            MSRMove(labelV, grew, (aw.origin.y + S / 2) - CGRectGetMidY(lr));
            gNameRightLimit = limit;
        }
        gTrackBottomLimit = artBottom + 6;
        // Rows still shown move under the cover, in order.
        CGFloat y = artBottom + 10;
        for (NSArray *b in bands) {
            if ([b[1] boolValue]) continue;
            UIView *v = b[0];
            NSArray *m = objc_getAssociatedObject(v, kMoveKey);
            CGFloat curTop = CGRectGetMinY([v convertRect:v.bounds toView:w]);
            CGFloat curOff = m ? [m[0] CGPointValue].y : 0;
            MSRMove(v, 0, curOff + (y - curTop));
            y += v.bounds.size.height + 4;
        }
        CGFloat bottom = y;
        if (vol) {
            MSRSetHidden(vol, NO);
            [gForceShown addObject:vol];
            orig_view_setAlpha(vol, @selector(setAlpha:), 1);
            vol.userInteractionEnabled = YES;
            CGRect vr = [vol convertRect:vol.bounds toView:w];
            NSArray *m = objc_getAssociatedObject(vol, kMoveKey);
            CGFloat curOff = m ? [m[0] CGPointValue].y : 0;
            MSRMove(vol, 0, curOff + (y + 10 - vr.origin.y));   // clear of the buttons' touch areas
            bottom = y + 10 + vr.size.height;
        }
        grow = MAX(0, bottom + 16 - (H - shift));
    }
    if (!big) for (UIView *c = labelV.superview; c && c != w; c = c.superview)
        if (objc_getAssociatedObject(c, kUnclipKey)) { c.clipsToBounds = YES; objc_setAssociatedObject(c, kUnclipKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC); }
    if (!big && vol && [gForceShown containsObject:vol]) {
        [gForceShown removeObject:vol];
        orig_view_setAlpha(vol, @selector(setAlpha:), 0);
    }
    gLastGrow = grow;
    gCardCut = shift;
    MSRGlassCard *glass = gGlassCard;
    if (glass.superview) { CGRect gb = glass.superview.bounds; gb.size.height = H - shift + grow; glass.frame = gb; }
    CGFloat radius = glass ? glass.radius : 0;
    if (radius < 4) for (UIView *v = nameBlock; v && v != w; v = v.superview) radius = MAX(radius, v.layer.cornerRadius);
    if (radius < 4) radius = 24;
    uint64_t packed = ((uint64_t)lround(MIN(shift, 400.0)) & 0xFFFF) | (((uint64_t)lround(H) & 0xFFFF) << 16) | (((uint64_t)lround(radius * 10) & 0xFFFF) << 32) |
                      (((uint64_t)lround(MIN(grow, 400.0)) & 0xFFFF) << 48);
    static uint64_t lastPacked = UINT64_MAX;
    if (packed != lastPacked) { lastPacked = packed; MSLSSetState(MSLS_COLLAPSE, packed); notify_post(MSLS_COLLAPSE_POST); }
    // Transparent: the platter's own background goes too (the glass card is already off).
    NSUInteger bgHidden = 0;
    {
        NSMutableArray *st = [NSMutableArray arrayWithObject:w];
        CGFloat area = w.bounds.size.width * H;
        for (NSUInteger n = 0; st.count && n < 400; n++) {
            UIView *x = st.firstObject; [st removeObjectAtIndex:0];
            if (x == gArtView || [x isKindOfClass:MSRGlassCard.class]) continue;
            NSString *cn = NSStringFromClass(x.class).lowercaseString;
            BOOL bg = (MSRHas(cn, @[@"materialview", @"backdrop", @"visualeffect", @"platterview"]) || [x isKindOfClass:UIVisualEffectView.class]) &&
                      x.bounds.size.width * x.bounds.size.height >= area * 0.6 && !MSRHoldsContent(x, 0);   // text and buttons sit in effect views too
            if (bg) { MSRSetHidden(x, on && gCfg.transparent); if (on && gCfg.transparent) bgHidden++; continue; }
            if (x != w && x.bounds.size.width * x.bounds.size.height >= area * 0.6) {
                if (!objc_getAssociatedObject(x, kBGColorKey)) objc_setAssociatedObject(x, kBGColorKey, x.backgroundColor ?: (id)NSNull.null, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                id saved = objc_getAssociatedObject(x, kBGColorKey);
                x.backgroundColor = (on && gCfg.transparent) ? UIColor.clearColor : ([saved isKindOfClass:UIColor.class] ? saved : nil);
            }
            [st addObjectsFromArray:x.subviews];
        }
    }
    gCardInfo = [NSString stringWithFormat:@"window %.0f pt tall (card %.0f), %.0f pt shorter, %.0f pt taller%@", w.bounds.size.height, H, shift, grow,
                 gCfg.transparent ? [NSString stringWithFormat:@", transparent (%lu backgrounds hidden)", (unsigned long)bgHidden] : @""];
    gLayoutSummary = [NSString stringWithFormat:@"card: %@; drag area %@ (name stops at %.0f, below %.0f); times %lu, progress bars %lu, visualizers %lu, buttons in a row %lu, output buttons %lu next to the name + %lu lower", gCardInfo,
                      NSStringFromCGRect(CGRectIntegral(gTrackRect)), gNameRightLimit, gTrackBottomLimit,
                      (unsigned long)times.count, (unsigned long)outerBars.count, (unsigned long)viz.count, (unsigned long)transport.count,
                      (unsigned long)headerOut.count, (unsigned long)lower.count];
}

#pragma mark - View tree for the report

static int gSandy = -1;   // libSandy result (0 = ok)

static void MSRApplySandbox(void) {
    if (gSandy == 0) return;
    void *h = dlopen(MSJBPath(@"/usr/lib/libsandy.dylib").fileSystemRepresentation, RTLD_NOW);
    int (*apply)(const char *) = h ? (int (*)(const char *))dlsym(h, "libSandy_applyProfile") : NULL;
    gSandy = apply ? apply("com.musicstuff.mrui") : -2;
}

static void MSRDumpTree(UIWindow *w, UILabel *title) {
    if (!title) return;
    static CFAbsoluteTime last;
    static NSString *lastText;
    if (CFAbsoluteTimeGetCurrent() - last < 3) return;
    last = CFAbsoluteTimeGetCurrent();
    MSRApplySandbox();
    NSMutableString *o = [NSMutableString stringWithFormat:@"  Window %@ %@, libSandy %d\n  Found: %@\n", NSStringFromClass(w.class),
                          NSStringFromCGRect(w.bounds), gSandy, gLayoutSummary ?: @"-"];
    __block NSUInteger lines = 0;
    __block void (^walk)(UIView *, int);
    __block __weak void (^weakWalk)(UIView *, int);
    weakWalk = walk = ^(UIView *v, int depth) {
        if (lines++ > 1200 || depth > 40) return;
        CGRect r = [v convertRect:v.bounds toView:w];
        NSMutableString *line = [NSMutableString stringWithFormat:@"%@%@ (%.0f,%.0f %.0fx%.0f)", [@"" stringByPaddingToLength:depth + 2 withString:@" " startingAtIndex:0],
                                 NSStringFromClass(v.class), r.origin.x, r.origin.y, r.size.width, r.size.height];
        if (v.hidden) [line appendString:@" HIDDEN"];
        if (v.alpha < 0.99) [line appendFormat:@" a=%.2f", v.alpha];
        if (v.layer.opacity < 0.99) [line appendFormat:@" layerOpacity=%.2f", v.layer.opacity];
        if (v.layer.hidden && !v.hidden) [line appendString:@" layerHidden"];
        if (v.layer.compositingFilter) [line appendFormat:@" blend=%@", v.layer.compositingFilter];
        if (v.layer.filters.count) [line appendFormat:@" filters=%lu", (unsigned long)v.layer.filters.count];
        if (v.layer.mask) [line appendFormat:@" mask=%@", NSStringFromCGRect(v.layer.mask.frame)];
        if (v.maskView) [line appendString:@" maskView"];
        if (v.clipsToBounds) [line appendString:@" clips"];
        if ([v isKindOfClass:UILabel.class]) {
            CGFloat r = 0, g = 0, b = 0, al = 0;
            [((UILabel *)v).textColor getRed:&r green:&g blue:&b alpha:&al];
            [line appendFormat:@" color=%.2f,%.2f,%.2f,%.2f", r, g, b, al];
        }
        if (objc_getAssociatedObject(v, kHiddenKey)) [line appendString:@" [hidden by MusicStuff]"];
        if (!CGAffineTransformIsIdentity(v.transform)) [line appendString:@" moved"];
        if ([v isKindOfClass:UILabel.class]) [line appendFormat:@" \"%@\"", [((UILabel *)v).text ?: @"" substringToIndex:MIN((NSUInteger)30, ((UILabel *)v).text.length)]];
        else if (v.accessibilityLabel.length) [line appendFormat:@" ax=\"%@\"", v.accessibilityLabel];
        [o appendFormat:@"%@\n", line];
        for (UIView *s in v.subviews) weakWalk(s, depth + 1);
    };
    walk(w, 0);
    if ([o isEqualToString:lastText]) return;
    lastText = o;
    [o writeToFile:MSLS_TREE_PATH atomically:YES encoding:NSUTF8StringEncoding error:nil];
}

static void MSRScanWindow(UIWindow *w) {
    UILabel *titleLabel = nil, *artistLabel = nil;
    NSMutableArray<UIView *> *images = [NSMutableArray array];
    NSMutableArray<UIView *> *smalls = [NSMutableArray array];   // visualizer candidates
    uint64_t routes = 0, volumes = 0, labels = 0;
    NSMutableArray<UIView *> *routeViews = [NSMutableArray array];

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
        if (isRoute) { routes++; [routeViews addObject:v]; }
        if (isVolume) { volumes++; MSRSetHidden(v, gCfg.enabled && gCfg.hideVolume && !(gCfg.big && !gCfg.compact)); }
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
        // Dragging to skip only starts on the artwork and name: not on Compact's buttons next to the
        // name (they'd slide away with it), not below the cover in Big (buttons, volume).
        if (gTrackBottomLimit > 0 && CGRectGetMaxY(gTrackRect) > gTrackBottomLimit) gTrackRect.size.height = MAX(0, gTrackBottomLimit - gTrackRect.origin.y);
        if (gNameRightLimit > 0 && CGRectGetMaxX(gTrackRect) > gNameRightLimit + 4) gTrackRect.size.width = MAX(0, gNameRightLimit + 4 - gTrackRect.origin.x);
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

    MSRCustomize(w, nameBlock, routeViews);
    // The artist line is drawn "vibrant" (blended with the card's frosted background). With the
    // card moved or see-through that drew nothing: draw it as plain, slightly dimmed text instead.
    if (gArtistLabel) {
        BOOL plain = gCfg.enabled && (gCfg.compact || gCfg.big || gCfg.transparent);
        for (UIView *x = gArtistLabel; x && x != w; x = x.superview) {
            if ([NSStringFromClass(x.class) isEqualToString:@"MRUNowPlayingLabelView"]) break;
            if (plain && x.layer.filters.count) {
                if (!objc_getAssociatedObject(x, kVibrantFiltersKey)) objc_setAssociatedObject(x, kVibrantFiltersKey, x.layer.filters, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                x.layer.filters = nil;
            } else if (!plain && objc_getAssociatedObject(x, kVibrantFiltersKey)) {
                x.layer.filters = objc_getAssociatedObject(x, kVibrantFiltersKey);
                objc_setAssociatedObject(x, kVibrantFiltersKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            if (plain && x.layer.compositingFilter) {
                if (!objc_getAssociatedObject(x, kVibrantKey)) objc_setAssociatedObject(x, kVibrantKey, x.layer.compositingFilter, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                x.layer.compositingFilter = nil;
            } else if (!plain && objc_getAssociatedObject(x, kVibrantKey)) {
                x.layer.compositingFilter = objc_getAssociatedObject(x, kVibrantKey);
                objc_setAssociatedObject(x, kVibrantKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
        }
        if (plain && [gArtistLabel isKindOfClass:UILabel.class]) {
            UILabel *l = (UILabel *)gArtistLabel;
            CGFloat white = 0, alpha = 0;
            if (![l.textColor getWhite:&white alpha:&alpha] || alpha < 0.5 || white < 0.9) l.textColor = [UIColor colorWithWhite:1 alpha:0.62];
        }
    }
    MSRDumpTree(w, titleLabel);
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

static void hook_view_setAlpha(UIView *self, SEL _cmd, CGFloat alpha) {
    if (gForceShown.count && [gForceShown containsObject:self]) alpha = 1;
    NSArray *saved = objc_getAssociatedObject(self, kHiddenKey);
    if (saved) {
        objc_setAssociatedObject(self, kHiddenKey, @[@(alpha), saved[1]], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        alpha = 0;
    }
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
        MSHook(NSClassFromString(@"MRUArtworkView"), @selector(layoutSubviews), (IMP)hook_art_layout, (IMP *)&orig_art_layout);
        MSHook(NSClassFromString(@"MRUNowPlayingHeaderView"), @selector(layoutSubviews), (IMP)hook_header_layout, (IMP *)&orig_header_layout);
        for (NSString *cn in @[@"MRUNowPlayingView", @"MRUNowPlayingTransportControlsView"]) {
            Class c = NSClassFromString(cn);
            if (!c) continue;
            // Each class gets its own original: hook the one that defines layoutSubviews.
            if ([cn isEqualToString:@"MRUNowPlayingView"]) MSHook(c, @selector(layoutSubviews), (IMP)hook_mru_layout, (IMP *)&orig_mru_layout);
            else MSHook(c, @selector(layoutSubviews), (IMP)hook_mru_layout2, (IMP *)&orig_mru_layout2);
        }
        MSAfter(1, ^{
            MSRLoadSettings();
            MSRSetupMediaRemote();
            MSRScanSoon();
        });
    }
}
