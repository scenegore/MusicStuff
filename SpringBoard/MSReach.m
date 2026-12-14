// Reachability player (SpringBoard). See MSReach.h.
//
// How it works:
//  • When Reachability opens, SBReachabilityBackgroundViewController appears. Its view holds
//    _topWallpaperEffectView, the area shown at the top. The player is pinned to that view's edges
//    with Auto Layout, and its content is centered in it with constraints, so it follows whatever
//    size iOS gives that area.
//  • Touches up there (above the moved-down app, y <= 0 in SBReachabilityWindow) are passed to the
//    player, and Reachability's own tap / pan-to-close are kept off it.
//  • Optional: Reachability height (SBReachabilitySettings yOffsetFactor) and how long it stays open.

#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dlfcn.h>
#import "MSReach.h"
#import "MSPrefs.h"
#import "MSCommon.h"

typedef Boolean (*MSRSendFn)(int, CFDictionaryRef);
static MSRSendFn MSRSend;
static NSDictionary *gRInfo;
static UIImage *gRArt;
static NSString *gRArtKey;
static NSUInteger gRHooks, gRShown;
static NSString *gRLastArea = @"not opened yet";
static BOOL gRForce;

static BOOL MSReachOn(void) { return gRForce || (MSP.enabled && [MSP boolForKey:@"reachPlayer"]); }
void MSReachForce(BOOL on) { gRForce = on; }

static id MSReachManager(void) {
    Class mc = NSClassFromString(@"SBReachabilityManager");
    return [mc respondsToSelector:@selector(sharedInstance)] ? ((id (*)(id, SEL))objc_msgSend)(mc, @selector(sharedInstance)) : nil;
}

static BOOL gROpen;   // between Reachability's background appearing and disappearing
static BOOL MSReachActive(void) {
    if (gROpen) return YES;
    id mgr = MSReachManager();
    SEL s = NSSelectorFromString(@"reachabilityModeActive");
    return [mgr respondsToSelector:s] && ((BOOL (*)(id, SEL))objc_msgSend)(mgr, s);
}

static NSString *MSReachLayoutName(void) { return [[MSP stringForKey:@"reachLayout"] isEqualToString:@"center"] ? @"center" : @"side"; }

static void MSPin(UIView *v, UIView *to) {
    v.translatesAutoresizingMaskIntoConstraints = NO;
    [NSLayoutConstraint activateConstraints:@[[v.topAnchor constraintEqualToAnchor:to.topAnchor], [v.bottomAnchor constraintEqualToAnchor:to.bottomAnchor],
                                              [v.leadingAnchor constraintEqualToAnchor:to.leadingAnchor], [v.trailingAnchor constraintEqualToAnchor:to.trailingAnchor]]];
}

#pragma mark - The player

// Looks like ReachPlayer: blurred artwork filling the area, the cover with corners of 1/16 of its
// size, a bold song name (20), the artist (bold 14, 60%), the album (14, 20%) and three small white
// buttons under them. Side layout: cover left, text and buttons right. Centered: all stacked.
// Laid out by hand with frames every time (no Auto Layout), so size settings always apply.
@interface MSReachView : UIView
@property (nonatomic, strong) UIImageView *backdrop, *art;
@property (nonatomic, strong) UIView *blur, *dim, *group;
@property (nonatomic, strong) UILabel *title, *artist, *album;
@property (nonatomic, strong) UIButton *prev, *play, *next;
@property (nonatomic) CGFloat gap, lastViewTop;
@property (nonatomic) BOOL shownPlaying;          // what the play / pause button shows
@property (nonatomic) CFAbsoluteTime skippedAt;   // last next / previous press
- (CGFloat)realTop:(CGFloat)appTop;
@property (nonatomic, strong) NSTimer *timer;
@property (nonatomic, copy) NSString *builtLayout;
- (instancetype)initWithLayout:(NSString *)layout;
- (void)refresh;
- (void)applySettings;
@end

static __weak MSReachView *gRView;
static NSString *gRError;
static void MSReachNoteTouch(NSString *s);
static NSUInteger gRPresses, gRButtonHits;
static inline CGFloat MSFinite(CGFloat v, CGFloat fallback) { return isfinite(v) ? v : fallback; }

// How tall the gap will be once Reachability has opened (screen points from the top).
static CGFloat MSReachGapHeight(void) {
    CGFloat H = UIScreen.mainScreen.bounds.size.height;
    double pct = [MSP doubleForKey:@"reachHeight"];
    if (pct >= 20 && pct <= 75) return H * pct / 100.0;
    id mgr = MSReachManager(), settings = nil;
    @try { settings = [mgr valueForKey:@"settings"]; } @catch (__unused NSException *e) {}
    SEL f = NSSelectorFromString(@"yOffsetFactor");
    double factor = [settings respondsToSelector:f] ? ((double (*)(id, SEL))objc_msgSend)(settings, f) : 0;
    return H * (factor > 0.1 && factor < 0.9 ? factor : 0.4);
}

// The app's top edge on screen: where Reachability moved it to.
static CGFloat MSReachAppTop(void) {
    id mgr = MSReachManager();
    SEL eff = NSSelectorFromString(@"effectiveReachabilityYOffset");
    double off = [mgr respondsToSelector:eff] ? ((double (*)(id, SEL))objc_msgSend)(mgr, eff) : 0;
    return off > 60 && off < UIScreen.mainScreen.bounds.size.height - 60 ? off : MSReachGapHeight();
}

// ReachPlayer's backdrop (a _UIBackdropView, dark), or a plain dark blur if that class is missing.
static UIView *MSReachBlurView(void) {
    Class bv = NSClassFromString(@"_UIBackdropView"), bs = NSClassFromString(@"_UIBackdropViewSettings");
    SEL forStyle = NSSelectorFromString(@"settingsForStyle:"), init = NSSelectorFromString(@"initWithSettings:");
    if (bv && bs && [bs respondsToSelector:forStyle] && [bv instancesRespondToSelector:init]) {
        @try {
            id settings = ((id (*)(id, SEL, long long))objc_msgSend)(bs, forStyle, 4005);
            UIView *v = ((id (*)(id, SEL, id))objc_msgSend)([bv alloc], init, settings);
            if ([v isKindOfClass:UIView.class]) return v;
        } @catch (__unused NSException *e) {}
    }
    return [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleDark]];
}

@implementation MSReachView

- (UILabel *)labelAlpha:(CGFloat)a {
    UILabel *l = [UILabel new];
    l.textColor = [UIColor colorWithWhite:1 alpha:a];
    l.lineBreakMode = NSLineBreakByTruncatingTail;
    [self.group addSubview:l];
    return l;
}

- (UIButton *)button:(SEL)action {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
    b.tintColor = UIColor.whiteColor;
    b.adjustsImageWhenHighlighted = YES;
    // Pressed through a tap recognizer on the button: SpringBoard's gestures in this window held back
    // the button's own touch handling (the touch reached it, nothing happened). Recognizers still see it.
    // Pressed from SpringBoard's event stream (see hook_app_sendEvent): neither the button's own touch
    // handling nor a tap recognizer on it ever fired up here, though the touch reached it.
    b.userInteractionEnabled = YES;
    [self.group addSubview:b];
    return b;
}

- (void)setSymbol:(NSString *)name on:(UIButton *)b size:(CGFloat)size {
    UIImage *i = [[UIImage systemImageNamed:name withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:size weight:UIImageSymbolWeightBold]]
                  imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
    [b setImage:i forState:UIControlStateNormal];
}

- (instancetype)initWithLayout:(NSString *)layout {
    if ((self = [super initWithFrame:CGRectZero])) {
        _builtLayout = layout;
        self.clipsToBounds = YES;
        _backdrop = [UIImageView new];
        _backdrop.contentMode = UIViewContentModeScaleAspectFill;
        _backdrop.clipsToBounds = YES;
        [self addSubview:_backdrop];
        _blur = MSReachBlurView();
        [self addSubview:_blur];
        _dim = [UIView new];
        _dim.backgroundColor = [UIColor colorWithWhite:0 alpha:0.2];
        [self addSubview:_dim];

        _group = [UIView new];
        [self addSubview:_group];
        _art = [UIImageView new];
        _art.contentMode = UIViewContentModeScaleAspectFill;
        _art.clipsToBounds = YES;
        _art.backgroundColor = [UIColor colorWithWhite:1 alpha:0.1];
        [_group addSubview:_art];
        _title = [self labelAlpha:1];
        _artist = [self labelAlpha:0.6];
        _album = [self labelAlpha:0.2];
        _prev = [self button:@selector(tapPrev)];
        _play = [self button:@selector(tapPlay)];
        _next = [self button:@selector(tapNext)];
        [self applySettings];
    }
    return self;
}

// Where this view's top really is on screen. Reachability moves the whole window down by the app's
// offset in a way UIKit's coordinates don't see: they keep saying the view ends at ~78 pt. Measured
// on iOS 16: real position = reported position + the app's offset (when the report hasn't moved).
- (CGFloat)realTop:(CGFloat)appTop {
    if (!self.window) return 0;
    CGRect r = [self convertRect:self.bounds toCoordinateSpace:(self.window.screen ?: UIScreen.mainScreen).coordinateSpace];
    BOOL unmoved = CGRectGetMaxY(r) < appTop - 100;
    return r.origin.y + (unmoved ? appTop : 0);
}

- (void)applySettings {
    @try { [self setNeedsLayout]; [self layoutIfNeeded]; }
    @catch (NSException *ex) { gRError = [NSString stringWithFormat:@"%@: %@", ex.name, ex.reason]; }
}

- (void)layoutSubviews {
    [super layoutSubviews];
    @try { [self layoutPlayer]; }
    @catch (NSException *ex) { gRError = [NSString stringWithFormat:@"%@: %@", ex.name, ex.reason]; }
}

- (void)layoutPlayer {
    CGFloat W = self.bounds.size.width;
    if (W < 10) return;
    CGFloat status = MAX(self.window.safeAreaInsets.top, UIApplication.sharedApplication.windows.firstObject.safeAreaInsets.top);
    if (status < 20) status = 47;
    CGFloat appTop = MSFinite(MSReachAppTop(), 300);
    self.gap = appTop;
    CGFloat realTop = MSFinite([self realTop:appTop], 0);
    // The on-screen part of this view (in its own coordinates): from the screen's top to the app.
    CGFloat visTop = -realTop, visH = appTop;
    self.backdrop.frame = self.blur.frame = self.dim.frame = CGRectMake(0, visTop - 40, W, visH + 160);   // past the app's rounded top corners

    double fs = [MSP doubleForKey:@"reachFontScale"];
    if (fs < 50 || fs > 200) fs = 100;
    fs /= 100.0;
    UIFont *tf = [UIFont boldSystemFontOfSize:round(20 * fs)], *af = [UIFont boldSystemFontOfSize:round(14 * fs)], *lf = [UIFont systemFontOfSize:round(14 * fs)];
    if (![self.title.font isEqual:tf]) { self.title.font = tf; self.artist.font = af; self.album.font = lf; }
    BOOL showAlbum = ![MSP boolForKey:@"reachHideAlbum"] && self.album.text.length;
    self.album.hidden = !showAlbum;
    [self setSymbol:@"backward.fill" on:self.prev size:round(17 * fs)];
    [self setSymbol:@"forward.fill" on:self.next size:round(17 * fs)];
    [self setSymbol:(self.shownPlaying ? @"pause.fill" : @"play.fill") on:self.play size:round(24 * fs)];

    // Artwork size in points (ReachPlayer's slider), kept inside the visible area.
    CGFloat usable = MAX(60, appTop - status - 12);
    double size = [MSP doubleForKey:@"reachArtSize"];
    if (size < 20 || size > 400) size = 120;
    BOOL center = [self.builtLayout isEqualToString:@"center"];
    CGFloat lineT = ceil(tf.lineHeight), lineA = ceil(af.lineHeight), lineL = showAlbum ? ceil(lf.lineHeight) : 0;
    CGFloat textH = lineT + 2 + lineA + (showAlbum ? 2 + lineL : 0);
    CGFloat ctrlH = MAX(36, round(34 * fs)), ctrlGap = 12;
    CGFloat colH = textH + ctrlGap + ctrlH;
    CGFloat art = center ? MIN(size, usable - colH - 12) : MIN(size, usable);
    art = MAX(0, art);
    self.art.hidden = art < 30;
    if (self.art.hidden) art = 0;
    self.art.layer.cornerRadius = art / 16.0;

    CGFloat colW = center ? MIN(W - 40, 260) : MIN(W - 40 - (art > 0 ? art + 15 : 0), MAX(150, round(150 * fs)));
    CGFloat gW, gH;
    if (center) {
        gW = MAX(art, colW); gH = (art > 0 ? art + 12 : 0) + colH;
        self.art.frame = CGRectMake((gW - art) / 2, 0, art, art);
    } else {
        gW = (art > 0 ? art + 15 : 0) + colW; gH = MAX(art, colH);
        self.art.frame = CGRectMake(0, (gH - art) / 2, art, art);
    }
    CGFloat cx = center ? (gW - colW) / 2 : (art > 0 ? art + 15 : 0);
    CGFloat cy = center ? (art > 0 ? art + 12 : 0) : (gH - colH) / 2;
    NSTextAlignment al = center ? NSTextAlignmentCenter : NSTextAlignmentLeft;
    self.title.textAlignment = self.artist.textAlignment = self.album.textAlignment = al;
    self.title.frame = CGRectMake(cx, cy, colW, lineT);
    self.artist.frame = CGRectMake(cx, cy + lineT + 2, colW, lineA);
    self.album.frame = CGRectMake(cx, cy + lineT + 2 + lineA + 2, colW, lineL);
    // Buttons: ReachPlayer's row is 144 wide (scaled with the text), under the text.
    CGFloat rowW = MIN(colW, round(144 * fs)), bw = rowW / 3;
    CGFloat rx = center ? cx + (colW - rowW) / 2 : cx - (bw - 24 * fs) / 2;   // side: the first glyph lines up with the text
    CGFloat ry = cy + textH + ctrlGap;
    self.prev.frame = CGRectMake(rx, ry, bw, ctrlH);
    self.play.frame = CGRectMake(rx + bw, ry, bw, ctrlH);
    self.next.frame = CGRectMake(rx + 2 * bw, ry, bw, ctrlH);

    // The whole group centered between the status bar and the app's top edge.
    CGFloat midY = visTop + status + usable / 2;
    self.group.frame = CGRectMake(round((W - gW) / 2), round(midY - gH / 2), gW, gH);

    gRLastArea = [NSString stringWithFormat:@"area %.0fx%.0f, real top %.0f, app top %.0f, artwork %.0f (asked %.0f), text %.0f%%, player %.0fx%.0f at screen y %.0f",
                  W, self.bounds.size.height, realTop, appTop, art, size, fs * 100, gW, gH, self.group.frame.origin.y + realTop];
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    [self.timer invalidate];
    self.timer = nil;
    if (!self.window) return;
    __weak MSReachView *weak = self;
    self.timer = [NSTimer scheduledTimerWithTimeInterval:0.1 repeats:YES block:^(NSTimer *t) { [weak tick]; }];
    [self refresh];
}

- (void)dealloc { [_timer invalidate]; }

- (BOOL)playing { return [gRInfo[@"kMRMediaRemoteNowPlayingInfoPlaybackRate"] doubleValue] > 0; }

- (void)refresh {
    @try { [self refreshUnsafe]; }
    @catch (NSException *ex) { gRError = [NSString stringWithFormat:@"%@: %@", ex.name, ex.reason]; }
}

- (void)refreshUnsafe {
    NSDictionary *i = gRInfo;
    NSString *t = i[@"kMRMediaRemoteNowPlayingInfoTitle"];
    BOOL has = [t isKindOfClass:NSString.class] && t.length;
    self.hidden = NO;
    NSString *(^str)(NSString *) = ^NSString *(NSString *k) { id v = i[k]; return [v isKindOfClass:NSString.class] ? v : @""; };
    self.title.text = has ? t : @"Not Playing";
    self.artist.text = has ? str(@"kMRMediaRemoteNowPlayingInfoArtist") : @"Tap play to resume";
    self.album.text = has ? str(@"kMRMediaRemoteNowPlayingInfoAlbum") : @"";
    UIImage *img = has ? gRArt : nil;
    if (self.art.image != img) {
        [UIView transitionWithView:self duration:0.3 options:UIViewAnimationOptionTransitionCrossDissolve | UIViewAnimationOptionAllowUserInteraction
                        animations:^{ self.art.image = img; self.backdrop.image = img; } completion:nil];
    }
    // Play / pause: switching songs reports "paused" for a moment, so pause is only shown once it
    // has lasted 0.8 s (and not at all right after a skip); playing shows right away.
    if (self.playing) {
        self.shownPlaying = YES;
    } else if (self.shownPlaying) {
        __weak MSReachView *weak = self;
        CFAbsoluteTime wait = MAX(0.8, 1.5 - (CFAbsoluteTimeGetCurrent() - self.skippedAt));
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(wait * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            MSReachView *v = weak;
            if (v && !v.playing && v.shownPlaying) { v.shownPlaying = NO; [v setNeedsLayout]; }
        });
    }
    // Blurred artwork behind, or Reachability's own wallpaper.
    BOOL useArt = ![[MSP stringForKey:@"reachBackground"] isEqualToString:@"wallpaper"] && img;
    self.backdrop.hidden = self.blur.hidden = self.dim.hidden = !useArt;
    [self setNeedsLayout];
}

- (void)tick {
    if (!self.window) return;
    CGFloat viewTop = [self convertRect:self.bounds toCoordinateSpace:(self.window.screen ?: UIScreen.mainScreen).coordinateSpace].origin.y;
    CGFloat appTop = MSReachAppTop();
    if (fabs(viewTop - self.lastViewTop) > 0.5 || fabs(appTop - self.gap) > 0.5) { self.lastViewTop = viewTop; [self setNeedsLayout]; }
}

- (void)send:(int)cmd {
    gRPresses++;
    MSReachNoteTouch([NSString stringWithFormat:@"pressed %@%@", cmd == 2 ? @"play/pause" : cmd == 4 ? @"next" : @"previous", MSRSend ? @"" : @" (MediaRemote missing)"]);
    if (MSRSend) MSRSend(cmd, NULL);
    if ([MSP boolForKey:@"haptics"]) [[[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight] impactOccurred];
    // Using the player counts as using Reachability, so it doesn't close under your finger.
    id mgr = MSReachManager();
    SEL ping = NSSelectorFromString(@"_pingKeepAliveWithDuration:interactedBeforePing:initialKeepAliveTime:");
    double keep = [MSP doubleForKey:@"reachKeepOpen"];
    if ([mgr respondsToSelector:ping]) ((void (*)(id, SEL, double, BOOL, double))objc_msgSend)(mgr, ping, keep > 0 ? keep : 8, YES, 0);
}
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)g shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)o { return YES; }
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)g shouldBeRequiredToFailByGestureRecognizer:(UIGestureRecognizer *)o { return YES; }   // ours first
- (void)tapPrev { self.skippedAt = CFAbsoluteTimeGetCurrent(); [self send:5]; }
- (void)tapPlay { self.shownPlaying = !self.shownPlaying; [self setNeedsLayout]; [self send:2]; }
- (void)tapNext { self.skippedAt = CFAbsoluteTimeGetCurrent(); [self send:4]; }
@end

// The arrow above the app: Reachability's background view sets its alpha; with the option on it's 0.
static void (*orig_set_chevron)(id, SEL, double);
static void hook_set_chevron(id self, SEL _cmd, double a) {
    if (MSReachOn() && [MSP boolForKey:@"reachHideArrow"]) a = 0;
    orig_set_chevron(self, _cmd, a);
}
static NSString *gRArrowInfo = @"arrow hook not in";


#pragma mark - Hooks

static UIView *MSReachTopView(UIView *root) {
    Ivar iv = root ? class_getInstanceVariable(object_getClass(root), "_topWallpaperEffectView") : NULL;
    id v = iv ? object_getIvar(root, iv) : nil;
    return [v isKindOfClass:UIView.class] ? v : nil;
}

// Reachability opens: put the player in its top area.
static void (*orig_rbvc_willAppear)(UIViewController *, SEL, BOOL);
static void MSReachAttach(UIViewController *self);
static void (*orig_rbvc_didDisappear)(UIViewController *, SEL, BOOL);
static void hook_rbvc_didDisappear(UIViewController *self, SEL _cmd, BOOL animated) {
    gROpen = NO;
    orig_rbvc_didDisappear(self, _cmd, animated);
}
static void hook_rbvc_willAppear(UIViewController *self, SEL _cmd, BOOL animated) {
    gROpen = YES;
    orig_rbvc_willAppear(self, _cmd, animated);
    @try { MSReachAttach(self); }
    @catch (NSException *ex) { gRError = [NSString stringWithFormat:@"%@: %@", ex.name, ex.reason]; }
}
void (*MSReachFetchInfo)(void);
static void MSReachAttach(UIViewController *self) {
    if (MSReachFetchInfo) MSReachFetchInfo();   // ask for the song again: SpringBoard's copy can be stale
    id mgr = MSReachManager();
    SEL notify = NSSelectorFromString(@"_notifyObserversReachabilityYOffsetDidChange");
    if ([mgr respondsToSelector:notify]) ((void (*)(id, SEL))objc_msgSend)(mgr, notify);
    UIView *top = MSReachTopView(self.view);
    MSReachView *old = gRView;
    if (!MSReachOn() || !top) { [old removeFromSuperview]; if (!top) gRLastArea = @"Reachability's top area wasn't found"; return; }
    if (old.superview != top || ![old.builtLayout isEqualToString:MSReachLayoutName()]) {
        [old removeFromSuperview];
        MSReachView *v = [[MSReachView alloc] initWithLayout:MSReachLayoutName()];
        [top addSubview:v];
        MSPin(v, top);
        gRView = v;
    } else {
        gRView.gap = 0;
        [old applySettings];
    }
    gRShown++;
    [gRView refresh];
}

// Touches above the moved-down app (y <= 0 in the Reachability window) reach the player's buttons.
// Any SpringBoard window can get the touch (the player sits behind the app in a window that's
// moved down), so every window asks the player first while it shows. Only its buttons take touches.
static NSString *gRTouchInfo = @"none yet";
static NSMutableArray<NSString *> *gRTouches;   // the last few touches while the player showed
static void MSReachNoteTouch(NSString *s) {
    if (!gRTouches) gRTouches = [NSMutableArray array];
    if ([gRTouches.lastObject isEqualToString:s]) return;   // hitTest runs more than once per touch
    [gRTouches addObject:s];
    while (gRTouches.count > 6) [gRTouches removeObjectAtIndex:0];
    gRTouchInfo = [gRTouches componentsJoinedByString:@" | "];
}
static UIControl *MSReachControlAt(UIWindow *w, CGPoint p, UIEvent *e) {
    MSReachView *v = gRView;
    if (!v || v.hidden || !v.window || v.window.hidden || !MSReachOn() || !MSReachActive() || ![w isKindOfClass:UIWindow.class]) return nil;
    CGPoint q;
    if (v.window == w) {
        q = [v convertPoint:p fromView:w];
    } else {
        id<UICoordinateSpace> screen = (w.screen ?: UIScreen.mainScreen).coordinateSpace;
        CGPoint sp = [w convertPoint:p toCoordinateSpace:screen];
        q = [v convertPoint:sp fromCoordinateSpace:screen];
        CGFloat appTop = v.gap > 0 ? v.gap : 0;
        q.y -= [v realTop:appTop] - [v convertRect:v.bounds toCoordinateSpace:screen].origin.y;   // the hidden move
    }
    for (UIControl *c in @[v.prev, v.play, v.next]) {
        if (c.hidden || c.alpha < 0.05 || !c.window) continue;
        CGRect r = CGRectInset([c convertRect:c.bounds toView:v], -8, -8);
        if (CGRectContainsPoint(r, q)) return c;
    }
    return nil;
}
// A tap that another window gets: a tap recognizer on that window presses the button. (Handing a
// window a view from a different window as the touched view crashes SpringBoard.)
@interface MSReachTapper : NSObject <UIGestureRecognizerDelegate>
@end
@implementation MSReachTapper
+ (instancetype)shared { static MSReachTapper *t; static dispatch_once_t o; dispatch_once(&o, ^{ t = [MSReachTapper new]; }); return t; }
- (UIControl *)controlFor:(UIGestureRecognizer *)g {
    UIWindow *w = (UIWindow *)g.view;
    if (![w isKindOfClass:UIWindow.class] || gRView.window == w) return nil;
    return MSReachControlAt(w, [g locationInView:w], nil);
}
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)g shouldReceiveTouch:(UITouch *)t {
    UIWindow *w = (UIWindow *)g.view;
    return [w isKindOfClass:UIWindow.class] && gRView.window != w && MSReachControlAt(w, [t locationInView:w], nil) != nil;
}
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)g shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)o { return YES; }
- (void)tapped:(UITapGestureRecognizer *)g {
    UIControl *c = nil;
    @try { c = [self controlFor:g]; } @catch (__unused NSException *ex) {}
    if (!c) return;
    MSReachNoteTouch([NSString stringWithFormat:@"tap in %@ pressed a button", NSStringFromClass(g.view.class)]);
    MSReachView *v = gRView;
    if (c == v.prev) [v tapPrev]; else if (c == v.play) [v tapPlay]; else if (c == v.next) [v tapNext];
}
@end
static const void *kTapperKey = &kTapperKey;

static UIView *MSReachHit(UIWindow *self, CGPoint p, UIEvent *e, UIView *(^orig)(void)) {
    UIControl *c = nil;
    @try { c = MSReachControlAt(self, p, e); }
    @catch (NSException *ex) { gRError = [NSString stringWithFormat:@"%@: %@", ex.name, ex.reason]; c = nil; }
    if (c && c.window == self) { gRButtonHits++; MSReachNoteTouch([NSString stringWithFormat:@"%@ at %.0f,%.0f went to a button", NSStringFromClass(self.class), p.x, p.y]); return c; }
    if (NO && c && !objc_getAssociatedObject(self, kTapperKey)) {
        UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:MSReachTapper.shared action:@selector(tapped:)];
        tap.delegate = MSReachTapper.shared;
        tap.cancelsTouchesInView = YES;
        [self addGestureRecognizer:tap];
        objc_setAssociatedObject(self, kTapperKey, tap, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    UIView *hit = orig();
    if (gRView.window && !gRView.hidden && e.type == UIEventTypeTouches)
        MSReachNoteTouch([NSString stringWithFormat:@"%@ at %.0f,%.0f went to %@%@", NSStringFromClass(self.class), p.x, p.y, NSStringFromClass(hit.class), c ? @" (button found, other window)" : @""]);
    return hit;
}
static UIView *(*orig_rwin_hitTest)(UIWindow *, SEL, CGPoint, UIEvent *);
static UIView *hook_rwin_hitTest(UIWindow *self, SEL _cmd, CGPoint p, UIEvent *e) {
    return MSReachHit(self, p, e, ^UIView *{ return orig_rwin_hitTest(self, _cmd, p, e); });
}
static BOOL (*orig_rwin_pointInside)(UIWindow *, SEL, CGPoint, UIEvent *);
static BOOL hook_rwin_pointInside(UIWindow *self, SEL _cmd, CGPoint p, UIEvent *e) {
    BOOL r = orig_rwin_pointInside(self, _cmd, p, e);
    if (r) return YES;
    UIControl *c = nil;
    @try { c = MSReachControlAt(self, p, e); } @catch (__unused NSException *ex) {}
    if (c) MSReachNoteTouch([NSString stringWithFormat:@"Reachability window claimed %.0f,%.0f", p.x, p.y]);
    return c != nil;
}
// Every touch passes through here before any window or gesture: a touch landing on one of the
// player's buttons presses it.
static void (*orig_app_sendEvent)(UIApplication *, SEL, UIEvent *);
static void hook_app_sendEvent(UIApplication *self, SEL _cmd, UIEvent *e) {
    MSReachView *v = gRView;
    if (v && v.window && !v.hidden && e.type == UIEventTypeTouches) {
        @try {
            for (UITouch *t in e.allTouches) {
                if (t.phase != UITouchPhaseBegan || !t.window) continue;
                UIControl *c = MSReachControlAt(t.window, [t locationInView:t.window], e);
                if (!c) continue;
                c.alpha = 0.35;
                [UIView animateWithDuration:0.35 delay:0.05 options:UIViewAnimationOptionAllowUserInteraction animations:^{ c.alpha = 1; } completion:nil];
                if (c == v.prev) [v tapPrev]; else if (c == v.play) [v tapPlay]; else if (c == v.next) [v tapNext];
            }
        } @catch (NSException *ex) { gRError = [NSString stringWithFormat:@"%@: %@", ex.name, ex.reason]; }
    }
    orig_app_sendEvent(self, _cmd, e);
}
static UIView *(*orig_win_hitTest)(UIWindow *, SEL, CGPoint, UIEvent *);
static UIView *hook_win_hitTest(UIWindow *self, SEL _cmd, CGPoint p, UIEvent *e) {
    return MSReachHit(self, p, e, ^UIView *{ return orig_win_hitTest(self, _cmd, p, e); });
}

// With the player showing, a tap or drag in the top area doesn't close Reachability (swiping on the
// bottom edge, or tapping the app, still does).
static void (*orig_rm_tapOff)(id, SEL, id);
static void hook_rm_tapOff(id self, SEL _cmd, id g) {
    if (MSReachOn() && gRView.window && !gRView.hidden) return;
    orig_rm_tapOff(self, _cmd, g);
}

static void (*orig_rm_panOff)(id, SEL, id);
static void hook_rm_panOff(id self, SEL _cmd, id g) {
    Class edge = NSClassFromString(@"SBScreenEdgePanGestureRecognizer");
    if (MSReachOn() && edge && ![g isKindOfClass:edge]) return;
    orig_rm_panOff(self, _cmd, g);
}

static BOOL (*orig_rm_shouldBegin)(id, SEL, id);
static BOOL hook_rm_shouldBegin(id self, SEL _cmd, id g) {
    if (MSReachOn()) {
        Class edge = NSClassFromString(@"SBScreenEdgePanGestureRecognizer"), reach = NSClassFromString(@"SBReachabilityGestureRecognizer");
        if (!((edge && [g isKindOfClass:edge]) || (reach && [g isKindOfClass:reach]))) return NO;
    }
    return orig_rm_shouldBegin(self, _cmd, g);
}

// The home screen's pull-down search would also start from a drag up there.
static BOOL (*orig_search_shouldBegin)(id, SEL, id);
static BOOL hook_search_shouldBegin(id self, SEL _cmd, id g) {
    if (MSReachOn() && MSReachActive()) return NO;
    return orig_search_shouldBegin(self, _cmd, g);
}

static double (*orig_rs_yOffset)(id, SEL);
static double hook_rs_yOffset(id self, SEL _cmd) {
    double pct = [MSP doubleForKey:@"reachHeight"];
    if (MSReachOn() && pct >= 20 && pct <= 75) return pct / 100.0;
    return orig_rs_yOffset(self, _cmd);
}

static void (*orig_rm_ping)(id, SEL, double, BOOL, double);
static void hook_rm_ping(id self, SEL _cmd, double dur, BOOL interacted, double initial) {
    double keep = [MSP doubleForKey:@"reachKeepOpen"];
    if (MSReachOn() && keep > 0) dur = keep;
    orig_rm_ping(self, _cmd, dur, interacted, initial);
}

void MSReachInit(void) {
    void *h = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_NOW);
    if (h) MSRSend = (MSRSendFn)dlsym(h, "MRMediaRemoteSendCommand");
    Class mgr = NSClassFromString(@"SBReachabilityManager");
    gRHooks = 0;
    if (MSHook(NSClassFromString(@"SBReachabilityBackgroundViewController"), @selector(viewWillAppear:), (IMP)hook_rbvc_willAppear, (IMP *)&orig_rbvc_willAppear)) gRHooks |= 1;
    if (MSHook(NSClassFromString(@"SBReachabilityWindow"), @selector(hitTest:withEvent:), (IMP)hook_rwin_hitTest, (IMP *)&orig_rwin_hitTest)) gRHooks |= 2;
    MSHook(UIWindow.class, @selector(hitTest:withEvent:), (IMP)hook_win_hitTest, (IMP *)&orig_win_hitTest);
    MSHook(NSClassFromString(@"SpringBoard") ?: UIApplication.class, @selector(sendEvent:), (IMP)hook_app_sendEvent, (IMP *)&orig_app_sendEvent);
    MSHook(NSClassFromString(@"SBReachabilityWindow"), @selector(pointInside:withEvent:), (IMP)hook_rwin_pointInside, (IMP *)&orig_rwin_pointInside);
    if (MSHook(mgr, NSSelectorFromString(@"_tapToDeactivateReachability:"), (IMP)hook_rm_tapOff, (IMP *)&orig_rm_tapOff)) gRHooks |= 4;
    if (MSHook(NSClassFromString(@"SBReachabilitySettings"), NSSelectorFromString(@"yOffsetFactor"), (IMP)hook_rs_yOffset, (IMP *)&orig_rs_yOffset)) gRHooks |= 8;
    if (MSHook(mgr, NSSelectorFromString(@"_pingKeepAliveWithDuration:interactedBeforePing:initialKeepAliveTime:"), (IMP)hook_rm_ping, (IMP *)&orig_rm_ping)) gRHooks |= 16;
    MSHook(NSClassFromString(@"SBReachabilityBackgroundViewController"), @selector(viewDidDisappear:), (IMP)hook_rbvc_didDisappear, (IMP *)&orig_rbvc_didDisappear);
    gRArrowInfo = MSHook(NSClassFromString(@"SBReachabilityBackgroundView"), NSSelectorFromString(@"setChevronAlpha:"), (IMP)hook_set_chevron, (IMP *)&orig_set_chevron)
        ? @"arrow hook in" : @"arrow hook missing";
    MSHook(mgr, NSSelectorFromString(@"_panToDeactivateReachability:"), (IMP)hook_rm_panOff, (IMP *)&orig_rm_panOff);
    MSHook(mgr, @selector(gestureRecognizerShouldBegin:), (IMP)hook_rm_shouldBegin, (IMP *)&orig_rm_shouldBegin);
    MSHook(NSClassFromString(@"SBSearchScrollView"), @selector(gestureRecognizerShouldBegin:), (IMP)hook_search_shouldBegin, (IMP *)&orig_search_shouldBegin);
}

void MSReachNowPlaying(NSDictionary *info) {
    gRInfo = info;
    NSString *key = [NSString stringWithFormat:@"%@|%@", info[@"kMRMediaRemoteNowPlayingInfoTitle"], info[@"kMRMediaRemoteNowPlayingInfoAlbum"]];
    NSData *data = info[@"kMRMediaRemoteNowPlayingInfoArtworkData"];
    // Compared by the picture too: the new song's cover can arrive after its name.
    static NSData *lastData;
    if ([data isKindOfClass:NSData.class] && data.length) {
        if (![key isEqualToString:gRArtKey] || !gRArt || ![data isEqualToData:lastData]) { gRArt = [UIImage imageWithData:data]; gRArtKey = key; lastData = data; }
    } else if (![key isEqualToString:gRArtKey]) { gRArt = nil; gRArtKey = key; lastData = nil; }
    [gRView refresh];
}

void MSReachPrefsChanged(void) {
    MSReachView *v = gRView;
    if (!v) return;
    if (!MSReachOn()) { [v removeFromSuperview]; return; }
    v.gap = 0;
    [v applySettings];
    [v refresh];
}

BOOL MSReachWorking(void) { return MSReachOn() && (gRHooks & 3) == 3; }

NSString *MSReachStatusLine(void) {
    if (!MSReachOn()) return @"off";
    NSMutableArray *missing = [NSMutableArray array];
    NSArray *names = @[@"top area", @"button taps", @"tap-to-close guard", @"height", @"stay open"];
    for (NSUInteger i = 0; i < names.count; i++) if (!(gRHooks & (1u << i))) [missing addObject:names[i]];
    return [NSString stringWithFormat:@"on, opened %lu times since respring, buttons touched %lu times, pressed %lu times, last touches: %@, %@, error: %@, %@%@", (unsigned long)gRShown, (unsigned long)gRButtonHits, (unsigned long)gRPresses, gRTouchInfo, gRArrowInfo, gRError ?: @"none", gRLastArea,
            missing.count ? [@", missing: " stringByAppendingString:[missing componentsJoinedByString:@", "]] : @", all hooks in"];
}

void MSReachToggle(void) {
    id mgr = MSReachManager();
    if ([mgr respondsToSelector:NSSelectorFromString(@"toggleReachability")]) ((void (*)(id, SEL))objc_msgSend)(mgr, NSSelectorFromString(@"toggleReachability"));
}
