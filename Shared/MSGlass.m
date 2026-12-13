#import "MSGlass.h"

#pragma mark - Glass view

@interface MSGlassView ()
@property (nonatomic, readwrite, strong) UIVisualEffectView *blurView;
@property (nonatomic, readwrite, strong) UIView *contentView;
@property (nonatomic, strong) UIView *tintView;
@property (nonatomic, strong) CAGradientLayer *rim;
@property (nonatomic, strong) CAShapeLayer *rimMask;
@property (nonatomic, strong) CAGradientLayer *sheen;
@end

static NSString *gLook = @"liquid";
static UIColor *gFill;
static BOOL gTinted;
static NSHashTable<MSGlassView *> *gAllGlass;

@implementation MSGlassView

+ (void)setGlobalLook:(NSString *)look fill:(UIColor *)fill tinted:(BOOL)tinted {
    gLook = look.length ? [look copy] : @"liquid";
    gFill = fill;
    gTinted = tinted;
    for (MSGlassView *g in gAllGlass.allObjects) [g setNeedsLayout];
}

- (instancetype)initWithFrame:(CGRect)frame { return [self initWithStyle:UIBlurEffectStyleSystemUltraThinMaterial]; }

- (instancetype)initWithStyle:(UIBlurEffectStyle)style {
    if ((self = [super initWithFrame:CGRectZero])) {
        _rimStrength = 1;
        _shadowEnabled = YES;
        _cornerRadius = 22;
        self.backgroundColor = UIColor.clearColor;

        _blurView = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:style]];
        _blurView.clipsToBounds = YES;
        _blurView.userInteractionEnabled = NO;
        [self addSubview:_blurView];

        _tintView = [UIView new];
        _tintView.userInteractionEnabled = NO;
        [self addSubview:_tintView];

        // Soft light falling from the top edge: what makes it read as glass rather than frost.
        _sheen = [CAGradientLayer layer];
        _sheen.colors = @[(id)[UIColor colorWithWhite:1 alpha:0.10].CGColor, (id)[UIColor colorWithWhite:1 alpha:0].CGColor];
        _sheen.locations = @[@0, @0.55];
        [_tintView.layer addSublayer:_sheen];

        _contentView = [UIView new];
        _contentView.backgroundColor = UIColor.clearColor;
        [self addSubview:_contentView];

        // Specular rim: a 1 pt stroke, bright on top and lower-left, nearly gone at the bottom.
        _rim = [CAGradientLayer layer];
        _rim.startPoint = CGPointMake(0.2, 0);
        _rim.endPoint = CGPointMake(0.8, 1);
        _rimMask = [CAShapeLayer layer];
        _rimMask.fillColor = UIColor.clearColor.CGColor;
        _rimMask.strokeColor = UIColor.blackColor.CGColor;
        _rimMask.lineWidth = 1.2;
        _rim.mask = _rimMask;
        [self.layer addSublayer:_rim];

        self.layer.shadowColor = UIColor.blackColor.CGColor;
        if (!gAllGlass) gAllGlass = [NSHashTable weakObjectsHashTable];
        [gAllGlass addObject:self];
        [self updateColors];
    }
    return self;
}

- (void)setTintOverlay:(UIColor *)c { _tintOverlay = c; [self updateColors]; }
- (void)setRimStrength:(CGFloat)s { _rimStrength = s; [self updateColors]; }
- (void)setShadowEnabled:(BOOL)e { _shadowEnabled = e; [self setNeedsLayout]; }
- (void)setCapsule:(BOOL)c { _capsule = c; [self setNeedsLayout]; }
- (void)setCornerRadius:(CGFloat)r { _cornerRadius = r; [self setNeedsLayout]; }

- (void)traitCollectionDidChange:(UITraitCollection *)previous {
    [super traitCollectionDidChange:previous];
    [self updateColors];
}

- (void)updateColors {
    BOOL dark = self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark;
    BOOL solid = [gLook isEqualToString:@"solid"], liquid = [gLook isEqualToString:@"liquid"];
    CGFloat k = liquid ? self.rimStrength : 0;
    self.blurView.hidden = solid;
    self.sheen.hidden = !liquid;
    UIColor *fill = gFill ?: (dark ? [UIColor colorWithWhite:0.14 alpha:1] : [UIColor colorWithWhite:0.96 alpha:1]);
    if (solid) self.tintView.backgroundColor = fill;
    else if (self.tintOverlay) self.tintView.backgroundColor = [self.tintOverlay colorWithAlphaComponent:dark ? 0.22 : 0.16];
    else if (gTinted && gFill) self.tintView.backgroundColor = [gFill colorWithAlphaComponent:0.55];
    else self.tintView.backgroundColor = [UIColor colorWithWhite:1 alpha:dark ? 0.04 : 0.18];
    self.rim.colors = @[(id)[UIColor colorWithWhite:1 alpha:(dark ? 0.42 : 0.85) * k].CGColor,
                        (id)[UIColor colorWithWhite:1 alpha:(dark ? 0.10 : 0.30) * k].CGColor,
                        (id)[UIColor colorWithWhite:1 alpha:(dark ? 0.03 : 0.12) * k].CGColor,
                        (id)[UIColor colorWithWhite:1 alpha:(dark ? 0.18 : 0.45) * k].CGColor];
    self.rim.locations = @[@0, @0.35, @0.7, @1];
    self.layer.shadowOpacity = self.shadowEnabled ? (liquid ? (dark ? 0.35 : 0.14) : (dark ? 0.25 : 0.08)) : 0;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGRect b = self.bounds;
    CGFloat r = self.capsule ? b.size.height / 2 : MIN(self.cornerRadius, b.size.height / 2);
    for (UIView *v in @[self.blurView, self.tintView, self.contentView]) {
        v.frame = b;
        v.layer.cornerRadius = r;
        v.layer.cornerCurve = self.capsule ? kCACornerCurveCircular : kCACornerCurveContinuous;
    }
    self.tintView.clipsToBounds = YES;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.sheen.frame = b;
    self.rim.frame = b;
    self.rimMask.frame = b;
    self.rimMask.path = [UIBezierPath bezierPathWithRoundedRect:CGRectInset(b, 0.6, 0.6) cornerRadius:MAX(r - 0.6, 0)].CGPath;
    if (self.shadowEnabled) {
        self.layer.shadowPath = [UIBezierPath bezierPathWithRoundedRect:b cornerRadius:r].CGPath;
        self.layer.shadowRadius = 18;
        self.layer.shadowOffset = CGSizeMake(0, 8);
    }
    [CATransaction commit];
    [self updateColors];
}

@end

#pragma mark - Glass button

@implementation MSGlassButton

+ (instancetype)buttonWithSymbol:(NSString *)symbol title:(NSString *)title {
    MSGlassButton *b = [self buttonWithType:UIButtonTypeSystem];
    UIButtonConfiguration *c = [UIButtonConfiguration plainButtonConfiguration];
    if (symbol) c.image = [UIImage systemImageNamed:symbol withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:15 weight:UIImageSymbolWeightSemibold]];
    if (title) {
        c.attributedTitle = [[NSAttributedString alloc] initWithString:title attributes:@{
            NSFontAttributeName: [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold]}];
    }
    c.imagePadding = 5;
    c.contentInsets = NSDirectionalEdgeInsetsMake(6, 10, 6, 10);
    c.baseForegroundColor = UIColor.labelColor;
    b.configuration = c;
    b.pointerInteractionEnabled = YES;
    return b;
}

- (void)setHighlighted:(BOOL)h {
    [super setHighlighted:h];
    [UIView animateWithDuration:h ? 0.08 : 0.35 delay:0 usingSpringWithDamping:0.6 initialSpringVelocity:0
                        options:UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState animations:^{
        self.transform = h ? CGAffineTransformMakeScale(0.9, 0.9) : CGAffineTransformIdentity;
    } completion:nil];
}

@end

#pragma mark - Artwork colors

@implementation MSArtColors

+ (UIColor *)colorFromHex:(NSString *)hex {
    NSString *h = [[hex stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet] uppercaseString];
    if ([h hasPrefix:@"#"]) h = [h substringFromIndex:1];
    if (h.length == 3) {
        h = [NSString stringWithFormat:@"%C%C%C%C%C%C", [h characterAtIndex:0], [h characterAtIndex:0],
             [h characterAtIndex:1], [h characterAtIndex:1], [h characterAtIndex:2], [h characterAtIndex:2]];
    }
    if (h.length != 6 && h.length != 8) return nil;
    unsigned int v = 0;
    if (![[NSScanner scannerWithString:h] scanHexInt:&v]) return nil;
    CGFloat a = 1;
    if (h.length == 8) { a = (v & 0xFF) / 255.0; v >>= 8; }
    return [UIColor colorWithRed:((v >> 16) & 0xFF) / 255.0 green:((v >> 8) & 0xFF) / 255.0 blue:(v & 0xFF) / 255.0 alpha:a];
}

+ (UIColor *)blend:(UIColor *)a with:(UIColor *)b amount:(CGFloat)t {
    CGFloat r1 = 0, g1 = 0, b1 = 0, a1 = 0, r2 = 0, g2 = 0, b2 = 0, a2 = 0;
    [a getRed:&r1 green:&g1 blue:&b1 alpha:&a1];
    [b getRed:&r2 green:&g2 blue:&b2 alpha:&a2];
    return [UIColor colorWithRed:r1 + (r2 - r1) * t green:g1 + (g2 - g1) * t blue:b1 + (b2 - b1) * t alpha:1];
}

+ (BOOL)isLight:(UIColor *)c {
    CGFloat r = 0, g = 0, b = 0, a = 0;
    [c getRed:&r green:&g blue:&b alpha:&a];
    return (0.299 * r + 0.587 * g + 0.114 * b) > 0.6;
}

// Hue buckets weighted by saturation × brightness: picks vivid clusters, not a muddy average.
+ (NSArray<UIColor *> *)paletteForImage:(UIImage *)image {
    CGImageRef cg = image.CGImage;
    if (!cg) return nil;
    enum { W = 32, H = 32, BUCKETS = 12 };
    uint8_t px[W * H * 4];
    memset(px, 0, sizeof(px));
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(px, W, H, 8, W * 4, cs, kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(cs);
    if (!ctx) return nil;
    CGContextSetInterpolationQuality(ctx, kCGInterpolationMedium);
    CGContextDrawImage(ctx, CGRectMake(0, 0, W, H), cg);
    CGContextRelease(ctx);

    double weight[BUCKETS] = {0}, rs[BUCKETS] = {0}, gs[BUCKETS] = {0}, bs[BUCKETS] = {0};
    double darkW = 0, dr = 0, dg = 0, db = 0;
    for (size_t i = 0; i < W * H; i++) {
        CGFloat r = px[i * 4] / 255.0, g = px[i * 4 + 1] / 255.0, b = px[i * 4 + 2] / 255.0;
        CGFloat mx = MAX(r, MAX(g, b)), mn = MIN(r, MIN(g, b));
        CGFloat bri = mx, sat = mx > 0 ? (mx - mn) / mx : 0;
        if (bri < 0.12 || sat < 0.15) { darkW += 1; dr += r; dg += g; db += b; continue; }
        CGFloat hue;
        if (mx == mn) hue = 0;
        else if (mx == r) hue = fmod((g - b) / (mx - mn), 6) / 6.0;
        else if (mx == g) hue = ((b - r) / (mx - mn) + 2) / 6.0;
        else hue = ((r - g) / (mx - mn) + 4) / 6.0;
        if (hue < 0) hue += 1;
        int k = MIN(BUCKETS - 1, (int)(hue * BUCKETS));
        double w = sat * bri;
        weight[k] += w; rs[k] += r * w; gs[k] += g * w; bs[k] += b * w;
    }
    NSMutableArray<NSNumber *> *order = [NSMutableArray array];
    for (int k = 0; k < BUCKETS; k++) if (weight[k] > 0.5) [order addObject:@(k)];
    double *wp = weight;
    [order sortUsingComparator:^NSComparisonResult(NSNumber *a, NSNumber *b) { return wp[a.intValue] > wp[b.intValue] ? NSOrderedAscending : NSOrderedDescending; }];

    NSMutableArray<UIColor *> *out = [NSMutableArray array];
    NSMutableArray<NSNumber *> *usedHues = [NSMutableArray array];
    for (NSNumber *n in order) {
        int k = n.intValue;
        BOOL close = NO;
        for (NSNumber *u in usedHues) { int d = abs(u.intValue - k); if (MIN(d, BUCKETS - d) < 2) close = YES; }
        if (close) continue;
        [usedHues addObject:n];
        UIColor *c = [UIColor colorWithRed:rs[k] / weight[k] green:gs[k] / weight[k] blue:bs[k] / weight[k] alpha:1];
        CGFloat h, s, b, a;
        [c getHue:&h saturation:&s brightness:&b alpha:&a];
        [out addObject:[UIColor colorWithHue:h saturation:MAX(s, 0.45) brightness:MIN(MAX(b, 0.55), 0.92) alpha:1]];
        if (out.count == 3) break;
    }
    if (!out.count) return nil;
    // Fill out a 3-color palette with shades of what we have (and the art's dark tone).
    UIColor *dark = darkW > 0 ? [UIColor colorWithRed:dr / darkW green:dg / darkW blue:db / darkW alpha:1] : UIColor.blackColor;
    while (out.count < 3) [out addObject:[self blend:out.firstObject with:dark amount:out.count == 1 ? 0.45 : 0.7]];
    return out;
}

+ (UIColor *)dominantColorForImage:(UIImage *)image { return [self paletteForImage:image].firstObject; }

@end

#pragma mark - Toast

@implementation MSToast

+ (UIViewController *)topViewController {
    UIWindow *win = nil;
    for (UIScene *s in UIApplication.sharedApplication.connectedScenes) {
        if (![s isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *w in ((UIWindowScene *)s).windows) if (w.isKeyWindow) win = w;
    }
    UIViewController *vc = win.rootViewController;
    while (vc.presentedViewController && !vc.presentedViewController.isBeingDismissed) vc = vc.presentedViewController;
    return vc;
}

+ (void)show:(NSString *)text symbol:(NSString *)symbol {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIWindow *win = nil;
        for (UIScene *s in UIApplication.sharedApplication.connectedScenes) {
            if (![s isKindOfClass:UIWindowScene.class]) continue;
            for (UIWindow *w in ((UIWindowScene *)s).windows) if (w.isKeyWindow) win = w;
            if (!win) win = ((UIWindowScene *)s).windows.firstObject;
        }
        if (!win) return;
        static __weak MSGlassView *current;
        [current removeFromSuperview];

        MSGlassView *g = [[MSGlassView alloc] initWithStyle:UIBlurEffectStyleSystemThinMaterial];
        g.capsule = YES;
        g.userInteractionEnabled = NO;
        UIStackView *row = [UIStackView new];
        row.spacing = 8;
        row.alignment = UIStackViewAlignmentCenter;
        if (symbol) {
            UIImageView *iv = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:symbol withConfiguration:
                               [UIImageSymbolConfiguration configurationWithPointSize:15 weight:UIImageSymbolWeightSemibold]]];
            iv.tintColor = win.tintColor;
            [row addArrangedSubview:iv];
        }
        UILabel *l = [UILabel new];
        l.text = text;
        l.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
        l.textColor = UIColor.labelColor;
        l.numberOfLines = 2;
        [row addArrangedSubview:l];
        [g.contentView addSubview:row];
        row.translatesAutoresizingMaskIntoConstraints = NO;
        g.translatesAutoresizingMaskIntoConstraints = NO;
        [win addSubview:g];
        [NSLayoutConstraint activateConstraints:@[
            [row.leadingAnchor constraintEqualToAnchor:g.leadingAnchor constant:18],
            [row.trailingAnchor constraintEqualToAnchor:g.trailingAnchor constant:-18],
            [row.topAnchor constraintEqualToAnchor:g.topAnchor constant:11],
            [row.bottomAnchor constraintEqualToAnchor:g.bottomAnchor constant:-11],
            [g.centerXAnchor constraintEqualToAnchor:win.centerXAnchor],
            [g.topAnchor constraintEqualToAnchor:win.safeAreaLayoutGuide.topAnchor constant:6],
            [g.widthAnchor constraintLessThanOrEqualToAnchor:win.widthAnchor constant:-40],
        ]];
        current = g;
        g.alpha = 0;
        g.transform = CGAffineTransformMakeTranslation(0, -30);
        [UIView animateWithDuration:0.5 delay:0 usingSpringWithDamping:0.75 initialSpringVelocity:0 options:0 animations:^{
            g.alpha = 1; g.transform = CGAffineTransformIdentity;
        } completion:nil];
        MSAfter(2.2, ^{
            [UIView animateWithDuration:0.3 animations:^{ g.alpha = 0; g.transform = CGAffineTransformMakeScale(0.9, 0.9); }
                             completion:^(BOOL f) { [g removeFromSuperview]; }];
        });
    });
}

@end
