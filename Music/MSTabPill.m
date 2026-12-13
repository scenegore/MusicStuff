#import "MSTabPill.h"
#import "MSMediaRemote.h"
#import "MSFeatureCheck.h"

static const void *kMainTabBarKey = &kMainTabBarKey;
static const void *kPillKey = &kPillKey;
static const void *kHighlightKey = &kHighlightKey;
static const void *kLastSelectedKey = &kLastSelectedKey;

static NSHashTable<UITabBar *> *gTabBars;
static const void *kSuspendMaskKey = &kSuspendMaskKey;
static void (*orig_TabBar_setHidden)(UITabBar *, SEL, BOOL);
static void hook_TabBar_setHidden(UITabBar *self, SEL _cmd, BOOL hidden);
static CFAbsoluteTime gSuspendedAt;   // when the pill was hidden for Now Playing (0 = not hidden)
static char kAppliedKeyGlobal;

static BOOL MSPillOn(void) { return MSP.pillTabBar && !MSP.hideTabBar; }

#pragma mark - Pill

@interface MSTabHighlight : UIView
@end
@implementation MSTabHighlight
- (instancetype)init {
    if ((self = [super initWithFrame:CGRectZero])) {
        self.userInteractionEnabled = NO;
        self.layer.cornerCurve = kCACornerCurveCircular;
    }
    return self;
}
- (void)layoutSubviews { [super layoutSubviews]; self.layer.cornerRadius = self.bounds.size.height / 2; }
- (void)traitCollectionDidChange:(UITraitCollection *)p {
    [super traitCollectionDidChange:p];
    BOOL dark = self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark;
    self.backgroundColor = [UIColor colorWithWhite:dark ? 1 : 0 alpha:dark ? 0.13 : 0.07];
}
@end

BOOL (*MSTabPillHiddenIndex)(UITabBar *bar, NSUInteger index);

// The bar's item buttons in item order; buttons of hidden tabs are hidden and left out.
static NSArray<UIView *> *MSTabButtons(UITabBar *bar) {
    NSMutableArray *out = [NSMutableArray array];
    NSArray<UITabBarItem *> *items = bar.items;
    BOOL viaItems = YES;
    for (NSUInteger i = 0; i < items.count; i++) {
        UIView *b = [items[i] respondsToSelector:@selector(view)] ? [items[i] valueForKey:@"view"] : nil;
        if (![b isKindOfClass:UIView.class] || b.superview != bar) { viaItems = NO; break; }
        BOOL hide = MSTabPillHiddenIndex && MSTabPillHiddenIndex(bar, i);
        if (hide != MSIsForceHidden(b)) MSForceHide(b, hide);
        if (!hide) [out addObject:b];
    }
    if (viaItems && out.count) return out;
    // Fallback: by position.
    [out removeAllObjects];
    static Class buttonClass;
    if (!buttonClass) buttonClass = NSClassFromString(@"UITabBarButton");
    for (UIView *v in bar.subviews) if (buttonClass && [v isKindOfClass:buttonClass] && !v.hidden && v.alpha > 0.01) [out addObject:v];
    [out sortUsingComparator:^NSComparisonResult(UIView *a, UIView *b) {
        return a.frame.origin.x < b.frame.origin.x ? NSOrderedAscending : NSOrderedDescending;
    }];
    return out;
}

// Without the pill: spread the remaining buttons evenly so a hidden tab leaves no gap.
static void MSLayoutPlainBar(UITabBar *bar) {
    if (!MSTabPillHiddenIndex) return;
    NSArray<UIView *> *buttons = MSTabButtons(bar);
    if (buttons.count == bar.items.count || !buttons.count) return;
    CGFloat w = bar.bounds.size.width / buttons.count;
    for (NSUInteger i = 0; i < buttons.count; i++) {
        CGRect f = buttons[i].frame;
        f.origin.x = round(w * i);
        f.size.width = round(w);
        if (!CGRectEqualToRect(f, buttons[i].frame)) buttons[i].frame = f;
    }
}

static void MSMakeBarTransparent(UITabBar *bar) {
        UIColor *accent = [[MSTheme current] effectiveAccent];
    NSString *stamp = [NSString stringWithFormat:@"%@", accent];
    if ([objc_getAssociatedObject(bar, &kAppliedKeyGlobal) isEqualToString:stamp]) return;
    objc_setAssociatedObject(bar, &kAppliedKeyGlobal, stamp, OBJC_ASSOCIATION_COPY_NONATOMIC);
    UITabBarAppearance *a = [UITabBarAppearance new];
    [a configureWithTransparentBackground];
    a.shadowColor = UIColor.clearColor;
    a.shadowImage = [UIImage new];
    a.backgroundImage = [UIImage new];
    for (UITabBarItemAppearance *ia in @[a.stackedLayoutAppearance, a.inlineLayoutAppearance, a.compactInlineLayoutAppearance]) {
        ia.normal.iconColor = UIColor.secondaryLabelColor;
        ia.normal.titleTextAttributes = @{NSForegroundColorAttributeName: UIColor.secondaryLabelColor,
                                          NSFontAttributeName: [UIFont systemFontOfSize:10 weight:UIFontWeightSemibold]};
        if (accent) {
            ia.selected.iconColor = accent;
            ia.selected.titleTextAttributes = @{NSForegroundColorAttributeName: accent,
                                                NSFontAttributeName: [UIFont systemFontOfSize:10 weight:UIFontWeightBold]};
        } else {
            ia.selected.titleTextAttributes = @{NSFontAttributeName: [UIFont systemFontOfSize:10 weight:UIFontWeightBold]};
        }
    }
    bar.standardAppearance = a;
    bar.scrollEdgeAppearance = a;
}

#pragma mark - Glass mini player (Music's own, restyled as a floating card above the pill)

static NSHashTable<UIView *> *gMiniPlayers;
static CGFloat gPillTopInWindow = 0;   // window y of the pill's top edge, 0 = unknown
static BOOL MSMiniGlassOn(void) { return MSPillOn() && [MSP.miniPlayerStyle isEqualToString:@"card"]; }
static BOOL MSOrbOn(void) { return MSPillOn() && [MSP.miniPlayerStyle isEqualToString:@"circle"]; }
static CGRect gOrbRectInWindow = {{0, 0}, {0, 0}};   // where the circle is drawn (empty = hidden)
static BOOL MSInOrb(UIView *v, CGPoint p) {
    if (CGRectIsEmpty(gOrbRectInWindow) || !v.window) return NO;
    return CGRectContainsPoint(gOrbRectInWindow, [v convertPoint:p toView:nil]);
}

static const void *kMiniGlassKey = &kMiniGlassKey;
static const void *kMiniContainerKey = &kMiniContainerKey;
static const void *kSavedEffectKey = &kSavedEffectKey;

static UIVisualEffectView *MSPaletteEffect(UIView *palette) {
    for (UIView *s in palette.subviews) if ([s isKindOfClass:UIVisualEffectView.class]) return (UIVisualEffectView *)s;
    return nil;
}

// The strip that holds the song (artwork, title, buttons) and Music's own tap-to-open.
static UIView *MSMiniContainer(UIView *palette) {
    UIView *c = objc_getAssociatedObject(palette, kMiniContainerKey);
    if (c && [c isDescendantOfView:palette]) return c;
    __block UIView *found = nil;
    MSWalk(palette, 60, ^BOOL(UIView *v) {
        if (found) return NO;
        if (v != palette && v.bounds.size.height >= 40 && v.bounds.size.height <= 100)
            for (UIGestureRecognizer *g in v.gestureRecognizers) if ([g isKindOfClass:UITapGestureRecognizer.class]) { found = v; return NO; }
        return YES;
    });
    if (found) objc_setAssociatedObject(palette, kMiniContainerKey, found, OBJC_ASSOCIATION_ASSIGN);
    return found;
}


#pragma mark - Now Playing circle

// Only a picture: the touch itself goes to Music's real mini player underneath (see the pointInside hooks),
// so tapping opens Now Playing exactly as Music does, and dragging up works too.
@interface MSNowPlayingOrb : UIView
@property (nonatomic, strong) MSGlassView *glass;
@property (nonatomic, strong) UIImageView *art;
@property (nonatomic, strong) CAShapeLayer *track, *ring;
@property (nonatomic, copy) NSString *artKey;
@property (nonatomic, strong) NSTimer *timer;
- (void)bounce;
- (void)showCover:(UIImage *)img;
@end

@implementation MSNowPlayingOrb
- (instancetype)init {
    if ((self = [super initWithFrame:CGRectMake(0, 0, 60, 60)])) {
        self.userInteractionEnabled = NO;
        _glass = [[MSGlassView alloc] initWithStyle:UIBlurEffectStyleSystemUltraThinMaterial];
        _glass.capsule = YES;
        _glass.userInteractionEnabled = NO;
        [self addSubview:_glass];
        _art = [UIImageView new];
        _art.contentMode = UIViewContentModeScaleAspectFill;
        _art.clipsToBounds = YES;
        _art.backgroundColor = [UIColor colorWithWhite:0.5 alpha:0.25];
        _art.tintColor = UIColor.secondaryLabelColor;
        _art.image = [UIImage systemImageNamed:@"music.note"];
        _art.contentMode = UIViewContentModeCenter;
        [self addSubview:_art];
        _track = [CAShapeLayer layer];
        _track.fillColor = UIColor.clearColor.CGColor;
        _track.lineWidth = 2.5;
        [self.layer addSublayer:_track];
        _ring = [CAShapeLayer layer];
        _ring.fillColor = UIColor.clearColor.CGColor;
        _ring.lineWidth = 2.5;
        _ring.lineCap = kCALineCapRound;
        _ring.strokeEnd = 0;
        [self.layer addSublayer:_ring];
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(update) name:MSNowPlayingChanged object:nil];
    }
    return self;
}
- (void)didMoveToWindow {
    [super didMoveToWindow];
    [self.timer invalidate];
    self.timer = nil;
    if (self.window) {
        __weak typeof(self) weakSelf = self;
        self.timer = [NSTimer scheduledTimerWithTimeInterval:0.5 repeats:YES block:^(NSTimer *t) { [weakSelf tickProgress]; }];
        [self update];
    }
}
- (void)layoutSubviews {
    [super layoutSubviews];
    CGRect b = self.bounds;
    self.glass.frame = b;
    self.art.frame = CGRectInset(b, 6, 6);
    self.art.layer.cornerRadius = self.art.bounds.size.width / 2;
    UIBezierPath *p = [UIBezierPath bezierPathWithArcCenter:CGPointMake(CGRectGetMidX(b), CGRectGetMidY(b)) radius:b.size.width / 2 - 3
                                                 startAngle:-M_PI_2 endAngle:M_PI * 1.5 clockwise:YES];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.track.frame = self.ring.frame = b;
    self.track.path = self.ring.path = p.CGPath;
    [CATransaction commit];
}
- (void)showCover:(UIImage *)img {
    if (!img || img == self.art.image) return;
    self.artKey = @"mini";
    [UIView transitionWithView:self.art duration:0.3 options:UIViewAnimationOptionTransitionCrossDissolve animations:^{
        self.art.image = img;
        self.art.contentMode = UIViewContentModeScaleAspectFill;
    } completion:nil];
}
- (void)update {
    MSNowPlayingInfo *np = [MSNowPlayingInfo shared];
    UIColor *accent = [[MSTheme current] effectiveAccent] ?: self.tintColor;
    self.ring.strokeColor = accent.CGColor;
    self.track.strokeColor = [accent colorWithAlphaComponent:0.18].CGColor;
    if (np.artwork && (![np.artworkKey ?: @"" isEqualToString:self.artKey ?: @""] || !self.art.image)) {
        self.artKey = np.artworkKey;
        UIImage *img = np.artwork;
        BOOL real = YES;
        [UIView transitionWithView:self.art duration:0.35 options:UIViewAnimationOptionTransitionCrossDissolve animations:^{
            self.art.image = img;
            self.art.contentMode = real ? UIViewContentModeScaleAspectFill : UIViewContentModeCenter;
        } completion:nil];
    }
    [self tickProgress];
}
- (void)tickProgress {
    MSNowPlayingInfo *np = [MSNowPlayingInfo shared];
    double f = np.duration > 0 ? MIN(1, MAX(0, np.elapsed / np.duration)) : 0;
    if (fabs(self.ring.strokeEnd - f) > 0.001) self.ring.strokeEnd = f;
    self.ring.opacity = np.playing ? 1 : 0.45;
}
- (void)bounce {
    MSHaptic(UIImpactFeedbackStyleLight);
    [UIView animateWithDuration:0.1 animations:^{ self.transform = CGAffineTransformMakeScale(0.88, 0.88); } completion:^(BOOL d) {
        [UIView animateWithDuration:0.45 delay:0 usingSpringWithDamping:0.45 initialSpringVelocity:0 options:0
                         animations:^{ self.transform = CGAffineTransformIdentity; } completion:nil];
    }];
}
@end

static __weak MSNowPlayingOrb *gOrb;

// Watches taps on the mini player (alongside Music's own recognizer) just to animate the circle.
@interface MSOrbTapWatcher : NSObject <UIGestureRecognizerDelegate>
@end
@implementation MSOrbTapWatcher
+ (instancetype)shared { static MSOrbTapWatcher *w; static dispatch_once_t o; dispatch_once(&o, ^{ w = [self new]; }); return w; }
- (void)tapped:(UITapGestureRecognizer *)t { if (MSOrbOn()) [gOrb bounce]; }
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)a shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)b { return YES; }
@end

static const void *kWatcherKey = &kWatcherKey;
static BOOL (*orig_box_pointInside)(UIView *, SEL, CGPoint, UIEvent *);
static BOOL hook_box_pointInside(UIView *self, SEL _cmd, CGPoint p, UIEvent *e) {
    if (MSOrbOn() && objc_getAssociatedObject(self, kWatcherKey)) return MSInOrb(self, p);
    return orig_box_pointInside(self, _cmd, p, e);
}

static UIView *(*orig_box_hitTest)(UIView *, SEL, CGPoint, UIEvent *);
static UIView *hook_box_hitTest(UIView *self, SEL _cmd, CGPoint p, UIEvent *e) {
    if (MSOrbOn() && objc_getAssociatedObject(self, kWatcherKey))
        return (self.userInteractionEnabled && !self.hidden && MSInOrb(self, p)) ? self : nil;   // a tap = open, never a hidden skip button
    return orig_box_hitTest(self, _cmd, p, e);
}

// Music turns the frosted strip back on during the Now Playing animation: keep it off.
static const void *kPaletteFxKey = &kPaletteFxKey;
static void (*orig_fx_setEffect)(UIVisualEffectView *, SEL, UIVisualEffect *);
static void hook_fx_setEffect(UIVisualEffectView *self, SEL _cmd, UIVisualEffect *effect) {
    if (effect && objc_getAssociatedObject(self, kPaletteFxKey) && (MSOrbOn() || MSMiniGlassOn())) {
        objc_setAssociatedObject(self, kSavedEffectKey, effect, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        effect = nil;
    }
    orig_fx_setEffect(self, _cmd, effect);
}

static const void *kZeroMaskKey = &kZeroMaskKey;
static void (*orig_layer_setMask)(CALayer *, SEL, CALayer *);
static BOOL gNPOpening;   // Now Playing is opening out of the (hidden) mini player: don't hide what grows out of it
static void hook_layer_setMask(CALayer *self, SEL _cmd, CALayer *mask) {
    CALayer *forced = objc_getAssociatedObject(self, kZeroMaskKey);
    if (forced && MSOrbOn() && !gNPOpening) mask = forced;   // Music sets its own mask while opening/closing Now Playing
    orig_layer_setMask(self, _cmd, mask);
}

static void MSForceZeroMask(CALayer *layer, BOOL on) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{ MSHook(CALayer.class, @selector(setMask:), (IMP)hook_layer_setMask, (IMP *)&orig_layer_setMask); });
    CALayer *mask = objc_getAssociatedObject(layer, kZeroMaskKey);
    if (on) {
        if (!mask) {
            mask = [CALayer layer];
            mask.frame = CGRectZero;
            objc_setAssociatedObject(layer, kZeroMaskKey, mask, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        if (layer.mask != mask) layer.mask = mask;
    } else if (mask) {
        objc_setAssociatedObject(layer, kZeroMaskKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (layer.mask == mask) layer.mask = nil;
    }
}

// Circle mode: the strip is kept just above fully transparent (UIKit ignores touches below alpha 0.01),
// whatever alpha Music animates it to. A mask alone wasn't enough: Music drops it while Now Playing closes.
static const CGFloat kGhostAlpha = 0.015;
static const void *kMusicAlphaKey = &kMusicAlphaKey;
static void (*orig_palette_setAlpha)(UIView *, SEL, CGFloat);
static void hook_palette_setAlpha(UIView *self, SEL _cmd, CGFloat a) {
    if ([gMiniPlayers containsObject:self]) {
        objc_setAssociatedObject(self, kMusicAlphaKey, @(a), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (MSOrbOn() && !gNPOpening) a = a > 0.01 ? kGhostAlpha : a;
    }
    orig_palette_setAlpha(self, _cmd, a);
}
// The alpha Music wants (ours is fake in circle mode).
static CGFloat MSMusicAlpha(UIView *m) {
    NSNumber *a = objc_getAssociatedObject(m, kMusicAlphaKey);
    return a ? a.doubleValue : m.alpha;
}
static void MSGhostPalette(UIView *palette, BOOL ghost) {
    if (!orig_palette_setAlpha) return;
    if (!objc_getAssociatedObject(palette, kMusicAlphaKey))
        objc_setAssociatedObject(palette, kMusicAlphaKey, @(palette.alpha), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    CGFloat want = MSMusicAlpha(palette);
    if (ghost && want > 0.01) want = kGhostAlpha;
    if (fabs(palette.alpha - want) > 0.001) orig_palette_setAlpha(palette, @selector(setAlpha:), want);
}

static void MSStyleMiniPlayer(UIView *palette) {
    BOOL orb = MSOrbOn();
    if (orb && gNPOpening) return;   // MSTabPillNPOpening restyles it once Now Playing is up
    MSGhostPalette(palette, orb);
    BOOL on = MSMiniGlassOn() || orb;
    UIVisualEffectView *fx = MSPaletteEffect(palette);
    if (fx && !objc_getAssociatedObject(fx, kPaletteFxKey)) {
        objc_setAssociatedObject(fx, kPaletteFxKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        static dispatch_once_t once;
        dispatch_once(&once, ^{ MSHook(UIVisualEffectView.class, @selector(setEffect:), (IMP)hook_fx_setEffect, (IMP *)&orig_fx_setEffect); });
    }
    UIView *box = MSMiniContainer(palette);
    MSGlassView *glass = box ? objc_getAssociatedObject(box, kMiniGlassKey) : nil;

    if (box && !objc_getAssociatedObject(box, kWatcherKey)) {
        static BOOL hooked;
        if (!hooked) {
            hooked = YES;
            MSHook(box.class, @selector(pointInside:withEvent:), (IMP)hook_box_pointInside, (IMP *)&orig_box_pointInside);
            MSHook(box.class, @selector(hitTest:withEvent:), (IMP)hook_box_hitTest, (IMP *)&orig_box_hitTest);
        }
        UITapGestureRecognizer *t = [[UITapGestureRecognizer alloc] initWithTarget:[MSOrbTapWatcher shared] action:@selector(tapped:)];
        t.cancelsTouchesInView = NO;
        t.delaysTouchesEnded = NO;
        t.delegate = [MSOrbTapWatcher shared];
        [box addGestureRecognizer:t];
        objc_setAssociatedObject(box, kWatcherKey, t, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    // Circle mode: Music's mini player stays (for touches) but draws nothing. A mask hides it as a whole,
    // so it stays hidden however Music rebuilds or moves its subviews (e.g. the cover going to Now Playing).
    // It goes on the whole palette (strip background included), and Music can't swap it out mid-animation.
    if (box) {
        MSForceZeroMask(box.layer, orb);
        MSForceZeroMask(palette.layer, orb);
        // Undo 2.0.5's per-subview hiding.
        for (UIView *sub in box.subviews) if (MSIsForceHidden(sub)) MSForceHide(sub, NO);
    }
    if (orb) {
        if (glass) { [glass removeFromSuperview]; objc_setAssociatedObject(box, kMiniGlassKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC); }
        // Now Playing opens out of (and closes into) Music's mini player bar. Park that (invisible) bar just
        // below the screen, so Now Playing slides in from the bottom edge instead of growing out of a bar
        // above the pill (2.0.19) or out of the circle (2.0.8, which split the screen). Taps on the circle still
        // reach it: hit-testing goes by the circle's place on screen (hook_box_hitTest), not the bar's.
        if (box && box.superview && box.window) {
            // center ignores the view's own transform, so this is the unshifted top. (2.0.27 also subtracted
            // transform.ty, so every pass pushed the bar one more gap down until it was off screen again.)
            CGPoint c = [box.superview convertPoint:box.center toView:nil];
            CGFloat top = c.y - box.bounds.size.height / 2;
            // Inside the screen, flush with its bottom edge: parked off screen (2.0.20-2.0.26), Music skipped the
            // slide-up and Now Playing popped in at the end. It's masked, so it still draws nothing.
            CGFloat ty = round(box.window.bounds.size.height - top - box.bounds.size.height);
            if (ty < 0) ty = 0;
            if (fabs(box.transform.ty - ty) > 0.5 || box.transform.a != 1 || box.transform.d != 1)
                box.transform = CGAffineTransformMakeTranslation(0, ty);
        }
        if (fx && fx.effect) {
            if (!objc_getAssociatedObject(fx, kSavedEffectKey)) objc_setAssociatedObject(fx, kSavedEffectKey, fx.effect, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            fx.effect = nil;
        }
        // The circle shows the mini player's own cover (always the right song), else MediaRemote's.
        __block UIImage *cover = nil;
        if (box) MSWalk(box, 80, ^BOOL(UIView *v) {
            if ([v isKindOfClass:UIImageView.class] && ((UIImageView *)v).image && v.bounds.size.width >= 36 && !v.hidden) { cover = ((UIImageView *)v).image; return NO; }
            return !cover;
        });
        if (cover) [gOrb showCover:cover];
        return;
    }

    if (!on) {
        id saved = fx ? objc_getAssociatedObject(fx, kSavedEffectKey) : nil;
        if (saved) { fx.effect = [saved isKindOfClass:UIVisualEffect.class] ? saved : nil; objc_setAssociatedObject(fx, kSavedEffectKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC); }
        if (glass) { [glass removeFromSuperview]; objc_setAssociatedObject(box, kMiniGlassKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC); }
        if (box && !CGAffineTransformIsIdentity(box.transform)) box.transform = CGAffineTransformIdentity;
        return;
    }
    // No full-width frosted strip behind the mini player and tab bar.
    if (fx && fx.effect) {
        if (!objc_getAssociatedObject(fx, kSavedEffectKey)) objc_setAssociatedObject(fx, kSavedEffectKey, fx.effect, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        fx.effect = nil;
    }
    if (!box) return;
    if (!glass) {
        glass = [[MSGlassView alloc] initWithStyle:UIBlurEffectStyleSystemThinMaterial];
        glass.cornerRadius = 22;
        glass.userInteractionEnabled = NO;
        objc_setAssociatedObject(box, kMiniGlassKey, glass, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        MSFeatureReport(@"Glass mini player", YES, @"Music's mini player restyled");
    }
    if (glass.superview != box) [box insertSubview:glass atIndex:0];
    else if (box.subviews.firstObject != glass) [box sendSubviewToBack:glass];
    CGRect gf = CGRectInset(box.bounds, 12, 3);
    if (!CGRectEqualToRect(glass.frame, gf)) glass.frame = gf;

    // Float it 8pt above the tab pill.
    if (gPillTopInWindow > 0 && box.window) {
        CGRect r = [box convertRect:box.bounds toView:nil];
        CGFloat bottom = CGRectGetMaxY(r) - box.transform.ty - 3;    // card bottom without our shift
        CGFloat ty = MIN(0, MAX(-90, round(gPillTopInWindow - 8 - bottom)));
        if (fabs(box.transform.ty - ty) > 0.5) box.transform = CGAffineTransformMakeTranslation(0, ty);
    }
}

// The card is lifted partly outside the palette's bounds; let those touches through to it.
static BOOL (*orig_palette_pointInside)(UIView *, SEL, CGPoint, UIEvent *);
static BOOL hook_palette_pointInside(UIView *self, SEL _cmd, CGPoint p, UIEvent *e) {
    if (MSOrbOn() && [gMiniPlayers containsObject:self]) return MSInOrb(self, p);   // the rest of the strip lets touches through
    if (orig_palette_pointInside(self, _cmd, p, e)) return YES;
    if (![gMiniPlayers containsObject:self] || !MSMiniGlassOn()) return NO;
    UIView *box = objc_getAssociatedObject(self, kMiniContainerKey);
    return box && CGRectContainsPoint([self convertRect:box.bounds fromView:box], p);
}

static const void *kOrbKey = &kOrbKey;

static UIView *MSVisibleMiniPlayer(UITabBar *bar) {
    for (UIView *m in gMiniPlayers.allObjects) {
        if (!m.window || m.window != bar.window) continue;
        BOOL shown = !m.hidden && MSMusicAlpha(m) > 0.01;
        for (UIView *p = m.superview; p && shown; p = p.superview) if (p.hidden || p.alpha < 0.01) shown = NO;
        CGRect r = [m convertRect:m.bounds toView:nil];
        // The palette also backs the tab bar: only count it when it's taller than the bar (a song is loaded).
        CGFloat minH = [MSClassName(m) hasSuffix:@"palettecontainerview"] ? bar.bounds.size.height + 24 : 20;
        if (shown && CGRectIntersectsRect(r, m.window.bounds) && r.size.height > minH) return m;
    }
    return nil;
}

// Fallback: a full-width strip (50–90pt) with a picture and a title whose bottom sits on, or just
// above, the top of the tab bar, anywhere in the tab bar controller's view.
static BOOL MSHasArtAndText(UIView *root) {
    __block BOOL img = NO, text = NO;
    MSWalk(root, 120, ^BOOL(UIView *v) {
        if ([v isKindOfClass:UIImageView.class] && v.bounds.size.width >= 30) img = YES;
        if ([v isKindOfClass:UILabel.class] && ((UILabel *)v).text.length) text = YES;
        return !(img && text);
    });
    return img && text;
}

static void MSFindMiniPlayerNear(UITabBar *bar) {
    if (gMiniPlayers.count || !bar.window) return;
    // iOS 16 Music: the mini player sits in a PaletteContainerView next to the tab bar.
    for (UIView *v in bar.superview.subviews) {
        if ([MSClassName(v) hasSuffix:@"palettecontainerview"]) {
            MSTabPillAdoptMiniPlayer(v);
            MSFeatureReport(@"Mini player", YES, @"Found Music's palette (mini player) container");
            return;
        }
    }
    static CFAbsoluteTime lastTry;
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (now - lastTry < 1.0) return;
    lastTry = now;
    UIView *host = bar.superview;
    for (UIView *p = host; p && p != bar.window; p = p.superview) host = p;   // top-level view of the window
    CGRect barR = [bar convertRect:bar.bounds toView:nil];
    CGFloat W = bar.window.bounds.size.width;
    __block UIView *found = nil;
    MSWalk(host, 3000, ^BOOL(UIView *v) {
        if (found) return NO;
        if (v == bar || [v isKindOfClass:UITabBar.class] || [v isKindOfClass:UICollectionViewCell.class] ||
            [v isKindOfClass:UITableViewCell.class] || [v isKindOfClass:UIScrollView.class] || [v isKindOfClass:MSGlassView.class]) return NO;
        if (v.hidden || v.alpha < 0.01) return NO;
        CGRect r = [v convertRect:v.bounds toView:nil];
        BOOL strip = r.size.width >= W * 0.85 && r.size.height >= 48 && r.size.height <= 96 &&
                     CGRectGetMaxY(r) >= CGRectGetMinY(barR) - 6 && CGRectGetMaxY(r) <= CGRectGetMinY(barR) + 40 && CGRectGetMinY(r) < CGRectGetMinY(barR);
        if (strip && MSHasArtAndText(v)) { found = v; return NO; }
        return YES;
    });
    if (found) {
        MSTabPillAdoptMiniPlayer(found);
        MSFeatureReport(@"Mini player", YES, [NSString stringWithFormat:@"Found by position: %@", NSStringFromClass(found.class)]);
    } else {
        MSFeatureReport(@"Mini player", NO, @"Not found by name or position (send a debug report)");
    }
}

#pragma mark - Pill

static void MSLayoutPill(UITabBar *bar) {
    MSGlassView *pill = objc_getAssociatedObject(bar, kPillKey);
    MSTabHighlight *hl = objc_getAssociatedObject(bar, kHighlightKey);
    if (!MSPillOn()) {
        if (pill) {
            [pill removeFromSuperview];
            [hl removeFromSuperview];
            objc_setAssociatedObject(bar, kPillKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            objc_setAssociatedObject(bar, kHighlightKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            bar.standardAppearance = [UITabBarAppearance new];
            bar.scrollEdgeAppearance = nil;
            objc_setAssociatedObject(bar, &kAppliedKeyGlobal, nil, OBJC_ASSOCIATION_COPY_NONATOMIC);
        }
        gPillTopInWindow = 0;
        gOrbRectInWindow = CGRectZero;
        MSNowPlayingOrb *o = objc_getAssociatedObject(bar, kOrbKey);
        [o removeFromSuperview];
        objc_setAssociatedObject(bar, kOrbKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        for (UIView *m in gMiniPlayers.allObjects) MSStyleMiniPlayer(m);
        return;
    }
    NSArray<UIView *> *buttons = MSTabButtons(bar);
    if (!buttons.count) return;

    if (!pill) {
        pill = [[MSGlassView alloc] initWithStyle:UIBlurEffectStyleSystemUltraThinMaterial];
        pill.capsule = YES;
        pill.userInteractionEnabled = NO;
        objc_setAssociatedObject(bar, kPillKey, pill, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        hl = [MSTabHighlight new];
        objc_setAssociatedObject(bar, kHighlightKey, hl, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [hl traitCollectionDidChange:nil];
    }
    MSMakeBarTransparent(bar);
    if (pill.superview != bar) [bar insertSubview:pill atIndex:0];
    UIView *firstButton = buttons.firstObject;
    if ([bar.subviews indexOfObject:pill] > [bar.subviews indexOfObject:firstButton]) [bar insertSubview:pill belowSubview:firstButton];
    if (hl.superview != bar) [bar insertSubview:hl aboveSubview:pill];
    hl.hidden = !MSP.pillSelection;

    CGSize size = bar.bounds.size;
    CGFloat safeBottom = bar.safeAreaInsets.bottom;
    BOOL iconOnly = MSP.iconOnlyTabs;
    BOOL notch = safeBottom > 0;
    CGFloat h = iconOnly ? (notch ? 56 : 46) : (notch ? 62 : 50);
    CGFloat margin = 18, inner = 5;
    // Same gap below the pill as beside it, measured from the screen edge (not the bar, whose height varies).
    CGFloat y;
    // Measured in the tab bar controller's own view, not on screen: while Now Playing is open Music shrinks
    // that view (card stack), and screen coordinates then put the pill too low once it grows back.
    UIView *sv = bar.superview;
    if (sv && sv.bounds.size.height >= 400) {
        CGFloat barTop = bar.center.y - bar.bounds.size.height / 2;
        CGFloat side = MAX(margin, (bar.window ? bar.window.safeAreaInsets.left : 0) + margin);
        margin = side;
        y = sv.bounds.size.height - (notch ? margin : 6) - h - barTop;
    } else {
        y = size.height - safeBottom - h;
    }
    y = round(y);
    MSFindMiniPlayerNear(bar);
    MSNowPlayingOrb *orb = objc_getAssociatedObject(bar, kOrbKey);
    UIView *mini = MSOrbOn() ? MSVisibleMiniPlayer(bar) : nil;
    BOOL showOrb = mini != nil;
    if (showOrb && !orb) {
        orb = [MSNowPlayingOrb new];
        orb.alpha = 0;
        objc_setAssociatedObject(bar, kOrbKey, orb, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        gOrb = orb;
    }
    if (orb) {
        if (orb.superview != bar) [bar addSubview:orb];
        CGRect of = CGRectMake(size.width - margin - h, y, h, h);
        if (!CGRectEqualToRect(orb.frame, of) && CGAffineTransformIsIdentity(orb.transform)) orb.frame = of;
        BOOL wasShown = orb.alpha > 0.5;
        if (showOrb != wasShown) {
            if (showOrb) orb.transform = CGAffineTransformMakeScale(0.4, 0.4);
            [UIView animateWithDuration:0.45 delay:0 usingSpringWithDamping:0.7 initialSpringVelocity:0 options:0 animations:^{
                orb.alpha = showOrb ? 1 : 0;
                orb.transform = showOrb ? CGAffineTransformIdentity : CGAffineTransformMakeScale(0.4, 0.4);
            } completion:^(BOOL d) { if (!showOrb) orb.transform = CGAffineTransformIdentity; }];
        }
        [bar bringSubviewToFront:orb];
        CGRect nr = showOrb && bar.window ? [bar convertRect:of toView:nil] : CGRectZero;
        if (!CGRectEqualToRect(nr, gOrbRectInWindow)) {
            gOrbRectInWindow = nr;
            for (UIView *m in gMiniPlayers.allObjects) MSStyleMiniPlayer(m);
        }
    } else {
        gOrbRectInWindow = CGRectZero;
    }

    // Tab pill, aligned to the left; leaves room for the circle.
    CGFloat avail = size.width - margin * 2 - (MSOrbOn() ? h + 10 : 0) - inner * 2;
    CGFloat itemW = MIN(iconOnly ? 62 : 74, avail / buttons.count);
    CGFloat w = itemW * buttons.count + inner * 2;
    CGRect pillFrame = CGRectMake(margin, y, round(w), h);

    [UIView performWithoutAnimation:^{
        pill.frame = pillFrame;
        [pill layoutIfNeeded];
    }];
    if (bar.window) {
        CGFloat top = [bar convertPoint:pillFrame.origin toView:nil].y;
        if (fabs(top - gPillTopInWindow) > 0.5) {
            gPillTopInWindow = top;
            for (UIView *m in gMiniPlayers.allObjects) MSStyleMiniPlayer(m);
        }
    }
    for (NSUInteger i = 0; i < buttons.count; i++) {
        UIView *b = buttons[i];
        CGRect f = CGRectMake(pillFrame.origin.x + inner + itemW * i, pillFrame.origin.y + inner, itemW, h - inner * 2);
        if (!CGRectEqualToRect(b.frame, f)) b.frame = f;
    }

    UIView *selButton = nil;
    if (bar.selectedItem && [bar.selectedItem respondsToSelector:@selector(view)]) selButton = [bar.selectedItem valueForKey:@"view"];
    NSUInteger sel = selButton ? [buttons indexOfObject:selButton] : NSNotFound;
    if (sel == NSNotFound) sel = bar.selectedItem ? [bar.items indexOfObject:bar.selectedItem] : NSNotFound;
    if (sel == NSNotFound || sel >= buttons.count) { hl.alpha = 0; return; }
    CGRect target = CGRectInset(buttons[sel].frame, 1, 0);
    NSNumber *last = objc_getAssociatedObject(bar, kLastSelectedKey);
    BOOL animate = last && last.unsignedIntegerValue != sel && hl.alpha > 0 && bar.window;
    objc_setAssociatedObject(bar, kLastSelectedKey, @(sel), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (animate) {
        [UIView animateWithDuration:0.5 delay:0 usingSpringWithDamping:0.72 initialSpringVelocity:0.4
                            options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction animations:^{
            hl.frame = target;
            [hl layoutIfNeeded];
        } completion:nil];
        [UIView animateWithDuration:0.12 animations:^{ pill.transform = CGAffineTransformMakeScale(1.015, 0.97); }
                         completion:^(BOOL f) {
            [UIView animateWithDuration:0.4 delay:0 usingSpringWithDamping:0.5 initialSpringVelocity:0 options:0
                             animations:^{ pill.transform = CGAffineTransformIdentity; } completion:nil];
        }];
    } else if (!CGRectEqualToRect(hl.frame, target)) {
        [UIView performWithoutAnimation:^{ hl.frame = target; [hl layoutIfNeeded]; }];
    }
    hl.alpha = 1;
}

CGFloat MSTabPillExtraHeight(UITabBar *bar) {
    (void)bar;
    return 0;   // the pill is placed from the screen edge instead
}

#pragma mark - Mini player tracking

void MSTabPillMiniLayout(UIView *v) {
    if (![gMiniPlayers containsObject:v]) return;
    @try {
        MSStyleMiniPlayer(v);
        CGFloat hgt = v.bounds.size.height;
        NSNumber *was = objc_getAssociatedObject(v, kOrbKey);
        if (!was || fabs(was.doubleValue - hgt) > 1 || v.hidden) {
            objc_setAssociatedObject(v, kOrbKey, @(hgt), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            for (UITabBar *bar in gTabBars.allObjects) if (bar.window == v.window) [bar setNeedsLayout];
        }
    } @catch (__unused NSException *e) {}
}

void MSTabPillAdoptMiniPlayer(UIView *mini) {
    if (!mini || [gMiniPlayers containsObject:mini]) return;
    for (UIView *p = mini.superview; p; p = p.superview) if ([gMiniPlayers containsObject:p]) return;   // outermost only
    [gMiniPlayers addObject:mini];
    static NSMutableSet<Class> *hooked;
    if (!hooked) hooked = [NSMutableSet set];
    if (![hooked containsObject:mini.class] && [mini.class instanceMethodForSelector:@selector(pointInside:withEvent:)]) {
        [hooked addObject:mini.class];
        if (hooked.count == 1) {
            MSHook(mini.class, @selector(pointInside:withEvent:), (IMP)hook_palette_pointInside, (IMP *)&orig_palette_pointInside);
            MSHook(mini.class, @selector(setAlpha:), (IMP)hook_palette_setAlpha, (IMP *)&orig_palette_setAlpha);
        }
    }
    if (mini.userInteractionEnabled == NO) mini.userInteractionEnabled = YES;   // undo 2.0.3
    [mini setNeedsLayout];
    for (UITabBar *bar in gTabBars.allObjects) [bar setNeedsLayout];
    MSFeatureReport(@"Mini player", YES, NSStringFromClass(mini.class));
}

#pragma mark - Hooks

static void (*orig_TabBar_layout)(UITabBar *, SEL);
static void hook_TabBar_layout(UITabBar *self, SEL _cmd) {
    orig_TabBar_layout(self, _cmd);
    if (!objc_getAssociatedObject(self, kMainTabBarKey)) return;
    @try { if (MSPillOn()) MSLayoutPill(self); else { MSLayoutPill(self); MSLayoutPlainBar(self); } } @catch (__unused NSException *e) {}
}

static BOOL (*orig_TabBar_pointInside)(UITabBar *, SEL, CGPoint, UIEvent *);
static BOOL hook_TabBar_pointInside(UITabBar *self, SEL _cmd, CGPoint p, UIEvent *e) {
    if (MSOrbOn() && objc_getAssociatedObject(self, kMainTabBarKey) && MSInOrb(self, p)) return NO;   // Music's mini player is under the circle
    if (orig_TabBar_pointInside(self, _cmd, p, e)) return YES;
    if (!MSPillOn() || !objc_getAssociatedObject(self, kMainTabBarKey)) return NO;
    UIView *pill = objc_getAssociatedObject(self, kPillKey);
    return pill && CGRectContainsPoint(pill.frame, p);
}

static void (*orig_TabBar_setSelected)(UITabBar *, SEL, UITabBarItem *);
static void hook_TabBar_setSelected(UITabBar *self, SEL _cmd, UITabBarItem *item) {
    orig_TabBar_setSelected(self, _cmd, item);
    if (objc_getAssociatedObject(self, kMainTabBarKey)) [self setNeedsLayout];
}

void MSTabPillAdoptTabBar(UITabBar *bar) {
    if (objc_getAssociatedObject(bar, kMainTabBarKey)) return;
    objc_setAssociatedObject(bar, kMainTabBarKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [gTabBars addObject:bar];
    [bar setNeedsLayout];
    MSFeatureReport(@"Glass tab bar", YES, @"Main tab bar found");
}

// Opening/closing Now Playing, Music slides a snapshot of the tab bar strip (a _UIReplicantView in a
// bar-sized view) down/up over the screen. Our bar is see-through, so the snapshot is just a picture of
// the album covers behind it: covers sliding over covers. The pill fades on its own, so hide the snapshot.
static void MSHideBarSnapshot(UIView *rep) {
    UIView *strip = rep.superview;
    UIWindow *w = rep.window;
    if (!strip || !w || !MSPillOn()) return;
    CGRect r = [strip convertRect:strip.bounds toView:nil];
    BOOL barShaped = r.size.height > 30 && r.size.height < 130 && fabs(r.size.width - w.bounds.size.width) < 2 &&
                     CGRectGetMaxY(r) > w.bounds.size.height - 80;
    if (barShaped && strip.subviews.count == 1) strip.hidden = YES;
}
static void (*orig_rep_didMoveToWindow)(UIView *, SEL);
static void hook_rep_didMoveToWindow(UIView *self, SEL _cmd) {
    orig_rep_didMoveToWindow(self, _cmd);
    MSHideBarSnapshot(self);
}

void MSTabPillInstall(void) {
    gTabBars = [NSHashTable weakObjectsHashTable];
    gMiniPlayers = [NSHashTable weakObjectsHashTable];
    [MSNowPlayingInfo start];
    // Music shows/hides/rebuilds the mini player without telling the tab bar: re-check once a second.
    [NSTimer scheduledTimerWithTimeInterval:1.0 repeats:YES block:^(NSTimer *t) {
        if (UIApplication.sharedApplication.applicationState != UIApplicationStateActive) return;
        for (UITabBar *bar in gTabBars.allObjects) if (bar.window) [bar setNeedsLayout];
        // Never leave the pill hidden while the tab bar is up (e.g. Now Playing closed some other way).
        if (gSuspendedAt > 0 && CFAbsoluteTimeGetCurrent() - gSuspendedAt > 1.5) {
            BOOL barShown = NO;
            for (UITabBar *bar in gTabBars.allObjects) if (bar.window && !bar.hidden && bar.alpha > 0.01) barShown = YES;
            if (barShown) { gSuspendedAt = 0; MSTabPillSuspend(NO); }
        }
        for (UIView *m in gMiniPlayers.allObjects) if (m.window) MSTabPillMiniLayout(m);
    }];
    MSHook(UITabBar.class, @selector(layoutSubviews), (IMP)hook_TabBar_layout, (IMP *)&orig_TabBar_layout);
    MSHook(UITabBar.class, @selector(setHidden:), (IMP)hook_TabBar_setHidden, (IMP *)&orig_TabBar_setHidden);
    Class rep = NSClassFromString(@"_UIReplicantView");
    if (rep) MSHook(rep, @selector(didMoveToWindow), (IMP)hook_rep_didMoveToWindow, (IMP *)&orig_rep_didMoveToWindow);
    MSHook(UITabBar.class, @selector(pointInside:withEvent:), (IMP)hook_TabBar_pointInside, (IMP *)&orig_TabBar_pointInside);
    MSHook(UITabBar.class, @selector(setSelectedItem:), (IMP)hook_TabBar_setSelected, (IMP *)&orig_TabBar_setSelected);
}

void MSTabPillRefreshAll(void) {
    for (UITabBar *bar in gTabBars.allObjects) {
        objc_setAssociatedObject(bar, &kAppliedKeyGlobal, nil, OBJC_ASSOCIATION_COPY_NONATOMIC);
        [bar setNeedsLayout];
    }
    for (UIView *m in gMiniPlayers.allObjects) [m setNeedsLayout];
}

// While Now Playing closes, the screen behind it is still a shrunken card whose edge clips the pill.
// Hide the bar's contents (pill, buttons, circle) with a mask, then fade them back in once it's done.
void MSTabPillSuspend(BOOL suspend) {
    if (suspend) gSuspendedAt = CFAbsoluteTimeGetCurrent();
    for (UITabBar *bar in gTabBars.allObjects) {
        if (!bar.window) continue;
        CALayer *m = objc_getAssociatedObject(bar, kSuspendMaskKey);
        if (suspend) {
            if (!m) {
                m = [CALayer layer];
                m.backgroundColor = UIColor.blackColor.CGColor;
                objc_setAssociatedObject(bar, kSuspendMaskKey, m, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            BOOL already = bar.layer.mask == m;
            [CATransaction begin];
            [CATransaction setDisableActions:YES];
            m.frame = CGRectMake(-100, -400, bar.bounds.size.width + 200, bar.bounds.size.height + 600);   // circle and pill reach above the bar
            m.opacity = 0;
            bar.layer.mask = m;
            if (!already) {   // quick fade out, before the Now Playing sheet reaches the pill
                CABasicAnimation *a = [CABasicAnimation animationWithKeyPath:@"opacity"];
                a.fromValue = @1; a.toValue = @0; a.duration = 0.15;
                [m addAnimation:a forKey:@"fadeOut"];
            }
            [CATransaction commit];
        } else if (m && bar.layer.mask == m) {
            CABasicAnimation *a = [CABasicAnimation animationWithKeyPath:@"opacity"];
            a.fromValue = @0; a.toValue = @1; a.duration = 0.25;
            [CATransaction begin];
            [CATransaction setDisableActions:YES];
            m.opacity = 1;
            [CATransaction setCompletionBlock:^{
                if (bar.layer.mask == m) bar.layer.mask = nil;
                objc_setAssociatedObject(bar, kSuspendMaskKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                [bar setNeedsLayout];
            }];
            [m addAnimation:a forKey:@"fadeIn"];
            [CATransaction commit];
        }
    }
}

// Music keeps the tab bar hidden until Now Playing has closed: fading now would happen out of sight and the
// pill would just pop in. Fade it in when Music shows the bar again (or now, if it already shows).
static BOOL gFadeInOnShow;
void MSTabPillShowForClose(void) {
    gFadeInOnShow = YES;
    BOOL shown = NO;
    for (UITabBar *bar in gTabBars.allObjects) if (bar.window && !bar.hidden) shown = YES;
    if (shown) { gFadeInOnShow = NO; gSuspendedAt = 0; MSTabPillSuspend(NO); }
    MSFeatureReport(@"Pill fade-in", YES, shown ? @"Tab bar already showing when Now Playing began closing" : @"Waiting for Music to show the tab bar");
}

static void hook_TabBar_setHidden(UITabBar *self, SEL _cmd, BOOL hidden) {
    BOOL wasHidden = self.hidden;
    orig_TabBar_setHidden(self, _cmd, hidden);
    if (wasHidden && !hidden && gFadeInOnShow && [gTabBars containsObject:self]) {
        gFadeInOnShow = NO;
        gSuspendedAt = 0;
        // Drop any hiding mask at once, then fade the whole bar (pill, buttons, circle) in from clear.
        CALayer *m = objc_getAssociatedObject(self, kSuspendMaskKey);
        if (m && self.layer.mask == m) self.layer.mask = nil;
        objc_setAssociatedObject(self, kSuspendMaskKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        CABasicAnimation *a = [CABasicAnimation animationWithKeyPath:@"opacity"];
        a.fromValue = @0; a.toValue = @1; a.duration = 0.3;
        a.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
        [self.layer addAnimation:a forKey:@"msFadeIn"];
        MSFeatureReport(@"Pill fade-in", YES, @"Faded in when Music showed the tab bar after Now Playing");
    }
}

// Opening Now Playing: it grows out of Music's mini player, which circle mode keeps masked and nearly
// transparent, so the whole sheet stayed invisible until the animation ended and then popped in (2.0.25).
// Let the mini player draw while Now Playing opens (it's parked below the screen, so only Now Playing shows).
void MSTabPillNPOpening(BOOL opening) {
    opening = NO;   // 2.0.26's unmasking didn't fix the pop-in; kept off, see MSStyleMiniPlayer's parking
    if (gNPOpening == opening) return;
    gNPOpening = opening;
    if (!MSOrbOn()) return;
    for (UIView *palette in gMiniPlayers.allObjects) {
        UIView *box = MSMiniContainer(palette);
        if (opening) {
            for (CALayer *l in @[palette.layer, box.layer ?: palette.layer]) {
                CALayer *forced = objc_getAssociatedObject(l, kZeroMaskKey);
                if (forced && l.mask == forced) orig_layer_setMask(l, @selector(setMask:), nil);
            }
            CGFloat want = MSMusicAlpha(palette);
            if (orig_palette_setAlpha && fabs(palette.alpha - want) > 0.001) orig_palette_setAlpha(palette, @selector(setAlpha:), want);
        } else {
            MSStyleMiniPlayer(palette);
        }
    }
    if (opening) MSAfter(1.5, ^{ MSTabPillNPOpening(NO); });   // safety net if the transition never reports back
}

void MSTabPillFadeIn(void) {
    gFadeInOnShow = NO;
    gSuspendedAt = 0;
    for (UITabBar *bar in gTabBars.allObjects) {
        if (!bar.window) continue;
        CALayer *m = objc_getAssociatedObject(bar, kSuspendMaskKey);
        if (m && bar.layer.mask == m) bar.layer.mask = nil;
        objc_setAssociatedObject(bar, kSuspendMaskKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        CABasicAnimation *a = [CABasicAnimation animationWithKeyPath:@"opacity"];
        a.fromValue = @0; a.toValue = @1; a.duration = 0.22;
        a.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
        [bar.layer addAnimation:a forKey:@"msFadeIn"];
    }
    MSFeatureReport(@"Pill fade-in", YES, @"Faded in as Now Playing finished closing");
}
