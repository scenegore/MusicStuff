#import "MSNPGlass.h"
#import "MSFeatureCheck.h"

static const void *kAuroraKey = &kAuroraKey;
static const void *kShadowKey = &kShadowKey;

#pragma mark - Aurora

@interface MSNPAuroraView ()
@property (nonatomic, strong) NSArray<CAGradientLayer *> *blobs;
@property (nonatomic, strong) CAGradientLayer *base;
@property (nonatomic, strong) UIView *scrim;
@end

@implementation MSNPAuroraView

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.userInteractionEnabled = NO;
        self.clipsToBounds = YES;
        self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        self.backgroundColor = UIColor.blackColor;

        _base = [CAGradientLayer layer];
        _base.startPoint = CGPointMake(0, 0);
        _base.endPoint = CGPointMake(1, 1);
        [self.layer addSublayer:_base];

        NSMutableArray *blobs = [NSMutableArray array];
        for (int i = 0; i < 4; i++) {
            CAGradientLayer *g = [CAGradientLayer layer];
            g.type = kCAGradientLayerRadial;
            g.startPoint = CGPointMake(0.5, 0.5);
            g.endPoint = CGPointMake(1, 1);
            g.opacity = 0.85;
            [self.layer addSublayer:g];
            [blobs addObject:g];
        }
        _blobs = blobs;

        // Keeps white text readable on bright covers.
        _scrim = [UIView new];
        _scrim.backgroundColor = [UIColor colorWithWhite:0 alpha:0.28];
        [self addSubview:_scrim];
        [self setColors:@[[UIColor colorWithWhite:0.25 alpha:1], [UIColor colorWithWhite:0.15 alpha:1], [UIColor colorWithWhite:0.08 alpha:1]]];
    }
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGRect b = self.bounds;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.base.frame = b;
    CGFloat side = MAX(b.size.width, b.size.height) * 0.95;
    CGPoint anchors[4] = {{0.2, 0.15}, {0.85, 0.35}, {0.3, 0.75}, {0.8, 0.9}};
    for (NSUInteger i = 0; i < self.blobs.count; i++) {
        CAGradientLayer *g = self.blobs[i];
        g.bounds = CGRectMake(0, 0, side, side);
        g.position = CGPointMake(b.size.width * anchors[i].x, b.size.height * anchors[i].y);
    }
    [CATransaction commit];
    self.scrim.frame = b;
    [self startDrifting];
}

- (void)startDrifting {
    if (!MSP.npAnimatedBackground) {
        for (CALayer *l in self.blobs) [l removeAllAnimations];
        return;
    }
    for (NSUInteger i = 0; i < self.blobs.count; i++) {
        CAGradientLayer *g = self.blobs[i];
        if ([g animationForKey:@"drift"]) continue;
        CGFloat w = self.bounds.size.width, h = self.bounds.size.height;
        CABasicAnimation *a = [CABasicAnimation animationWithKeyPath:@"position"];
        a.fromValue = [NSValue valueWithCGPoint:g.position];
        a.toValue = [NSValue valueWithCGPoint:CGPointMake(g.position.x + (i % 2 ? -1 : 1) * w * 0.25, g.position.y + (i < 2 ? 1 : -1) * h * 0.12)];
        a.duration = 9 + i * 3;
        a.autoreverses = YES;
        a.repeatCount = HUGE_VALF;
        a.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
        [g addAnimation:a forKey:@"drift"];
        CABasicAnimation *s = [CABasicAnimation animationWithKeyPath:@"transform.scale"];
        s.fromValue = @0.85; s.toValue = @1.15;
        s.duration = 7 + i * 2;
        s.autoreverses = YES;
        s.repeatCount = HUGE_VALF;
        [g addAnimation:s forKey:@"breathe"];
    }
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (self.window) { for (CALayer *l in self.blobs) [l removeAllAnimations]; [self setNeedsLayout]; }
}

- (void)setColors:(NSArray<UIColor *> *)palette {
    UIColor *a = palette[0], *b = palette.count > 1 ? palette[1] : a, *c = palette.count > 2 ? palette[2] : b;
    UIColor *deep = [MSArtColors blend:c with:UIColor.blackColor amount:0.55];
    self.base.colors = @[(id)[MSArtColors blend:a with:UIColor.blackColor amount:0.45].CGColor, (id)deep.CGColor];
    NSArray<UIColor *> *blobColors = @[a, b, c, [MSArtColors blend:a with:b amount:0.5]];
    for (NSUInteger i = 0; i < self.blobs.count; i++) {
        UIColor *col = blobColors[i];
        self.blobs[i].colors = @[(id)[col colorWithAlphaComponent:0.9].CGColor, (id)[col colorWithAlphaComponent:0].CGColor];
    }
}

- (void)setArtwork:(UIImage *)image animated:(BOOL)animated {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSArray *palette = image ? [MSArtColors paletteForImage:image] : nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!palette.count) return;
            if (!animated) { [self setColors:palette]; return; }
            [CATransaction begin];
            [CATransaction setAnimationDuration:1.2];
            [self setColors:palette];
            [CATransaction commit];
        });
    });
}

@end

#pragma mark - Background

static BOOL MSHasContentView(UIView *v, int depth) {
    if ([v isKindOfClass:UIControl.class] || [v isKindOfClass:UILabel.class] || [v isKindOfClass:UISlider.class]) return YES;
    if (depth > 5) return NO;
    for (UIView *s in v.subviews) if (MSHasContentView(s, depth + 1)) return YES;
    return NO;
}

// Backgrounds: (nearly) full-size layers with no buttons or text, recognized by kind (see below).
// Containers are walked into, three levels deep.
static NSHashTable<UIView *> *gHiddenBackgrounds;

// Only real backgrounds: blur/background/backdrop/gradient views, or empty colored layers. Never a
// container, which may just not be filled yet (hiding one blanked Now Playing in 2.0.7).
static BOOL MSIsBackgroundView(UIView *v) {
    if ([v isKindOfClass:UIVisualEffectView.class]) return YES;
    NSString *n = MSClassName(v);
    if (MSHas(n, @[@"background", @"backdrop", @"gradient", @"blur", @"mtkview"])) return YES;
    CGFloat alpha = 0;
    if (!v.subviews.count && v.backgroundColor && [v.backgroundColor getWhite:NULL alpha:&alpha] && alpha > 0.01) return YES;
    return NO;
}

static NSUInteger MSHideStockBackground(UIView *root, MSNPAuroraView *aurora) {
    CGFloat area = root.bounds.size.width * root.bounds.size.height;
    if (area < 1) return 0;
    if (!gHiddenBackgrounds) gHiddenBackgrounds = [NSHashTable weakObjectsHashTable];
    // Undo any earlier mistake: a hidden view that now holds real content comes back.
    for (UIView *v in gHiddenBackgrounds.allObjects) {
        if ([v isDescendantOfView:root] && !MSIsBackgroundView(v) && MSHasContentView(v, 0)) { MSForceHide(v, NO); [gHiddenBackgrounds removeObject:v]; }
    }
    NSUInteger hidden = 0;
    NSMutableArray *level = [root.subviews mutableCopy];
    for (int depth = 0; depth < 3; depth++) {
        NSMutableArray *next = [NSMutableArray array];
        for (UIView *v in level) {
            if (v == aurora || [v isKindOfClass:MSGlassView.class]) continue;
            BOOL big = v.bounds.size.width * v.bounds.size.height >= area * 0.85;
            if (!big) continue;
            if (MSIsBackgroundView(v) && !MSHasContentView(v, 0)) {
                if (!MSIsForceHidden(v)) { MSForceHide(v, YES); [gHiddenBackgrounds addObject:v]; }
                hidden++;
            } else {
                [next addObjectsFromArray:v.subviews];
            }
        }
        level = next;
    }
    return hidden;
}

void MSNPGlassInstallBackground(UIViewController *vc, UIImage *artwork) {
    UIView *root = vc.viewIfLoaded;
    if (!root || !MSP.npGlass) return;
    MSNPAuroraView *aurora = objc_getAssociatedObject(vc, kAuroraKey);
    if (!aurora) {
        aurora = [[MSNPAuroraView alloc] initWithFrame:root.bounds];
        objc_setAssociatedObject(vc, kAuroraKey, aurora, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [aurora setArtwork:artwork animated:NO];
    }
    if (aurora.superview != root) [root insertSubview:aurora atIndex:0];
    else if (root.subviews.firstObject != aurora) [root sendSubviewToBack:aurora];
    aurora.frame = root.bounds;
    NSUInteger n = MSHideStockBackground(root, aurora);
    if (n) MSFeatureReport(@"Glass Now Playing background", YES, [NSString stringWithFormat:@"Replaced %lu background layer(s)", (unsigned long)n]);
}

void MSNPGlassUpdateArtwork(UIViewController *vc, UIImage *artwork) {
    MSNPAuroraView *aurora = objc_getAssociatedObject(vc, kAuroraKey);
    [aurora setArtwork:artwork animated:YES];
}

void MSNPGlassRemoveBackground(UIViewController *vc) {
    MSNPAuroraView *aurora = objc_getAssociatedObject(vc, kAuroraKey);
    [aurora removeFromSuperview];
    objc_setAssociatedObject(vc, kAuroraKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    MSWalk(vc.viewIfLoaded, 400, ^BOOL(UIView *v) { MSForceHide(v, NO); return YES; });
}

#pragma mark - Glass bar

MSGlassView *MSNPGlassBar(UIView *host, NSArray<UIView *> *items) {
    MSGlassView *bar = [[MSGlassView alloc] initWithStyle:UIBlurEffectStyleSystemUltraThinMaterialDark];
    bar.capsule = YES;
    bar.translatesAutoresizingMaskIntoConstraints = NO;
    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:items];
    row.axis = UILayoutConstraintAxisHorizontal;
    row.alignment = UIStackViewAlignmentCenter;
    row.spacing = 6;
    row.translatesAutoresizingMaskIntoConstraints = NO;
    [bar.contentView addSubview:row];
    [host addSubview:bar];
    [NSLayoutConstraint activateConstraints:@[
        [row.leadingAnchor constraintEqualToAnchor:bar.leadingAnchor constant:8],
        [row.trailingAnchor constraintEqualToAnchor:bar.trailingAnchor constant:-8],
        [row.topAnchor constraintEqualToAnchor:bar.topAnchor constant:3],
        [row.bottomAnchor constraintEqualToAnchor:bar.bottomAnchor constant:-3],
        [bar.heightAnchor constraintEqualToConstant:40],
        [bar.centerXAnchor constraintEqualToAnchor:host.centerXAnchor],
        [bar.topAnchor constraintEqualToAnchor:host.safeAreaLayoutGuide.topAnchor constant:14],
        [bar.widthAnchor constraintLessThanOrEqualToAnchor:host.widthAnchor constant:-40],
    ]];
    for (UIView *v in items) {
        if ([v isKindOfClass:UIButton.class]) [v.heightAnchor constraintEqualToConstant:34].active = YES;
    }
    return bar;
}

#pragma mark - Cover

void MSNPGlassStyleCover(UIView *cover, NSString *shape) {
    if (!cover.superview) return;
    CGFloat side = MIN(cover.bounds.size.width, cover.bounds.size.height);
    if (side < 80) return;
    CGFloat r = [shape isEqualToString:@"circle"] ? side / 2 : [shape isEqualToString:@"square"] ? 0 : side * 0.06;
    cover.layer.cornerRadius = r;
    cover.layer.cornerCurve = [shape isEqualToString:@"circle"] ? kCACornerCurveCircular : kCACornerCurveContinuous;
    cover.layer.masksToBounds = YES;

    // Music already draws a cover shadow; an extra one showed as a grey box under the art.
    UIView *shadow = objc_getAssociatedObject(cover, kShadowKey);
    if (shadow) { [shadow removeFromSuperview]; objc_setAssociatedObject(cover, kShadowKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC); }
}
