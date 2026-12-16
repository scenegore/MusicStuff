#import "MSSettingsUI.h"
#import "MSDiscordLogin.h"
#import "MSSelfTest.h"
#import <notify.h>
#import "MSLogoData.h"

void (*MSSettingsActionHandler)(NSString *action, UIViewController *from, void (^done)(void));

UIColor *MSHex(NSString *hex) { return [MSArtColors colorFromHex:hex] ?: UIColor.systemPinkColor; }

static UIColor *MSBrand(void) { return MSHex(@"#FA2D48"); }

void MSSettingsRestartMusic(MSSettingsHost host) {
    if (host == MSSettingsHostMusic) {
        // SpringBoard reopens Music once this process is gone.
        notify_post("com.musicstuff/relaunch-music");
        MSAfter(0.25, ^{ exit(0); });
    } else {
        notify_post(MS_RESTART_MUSIC);
        [MSToast show:@"Music restarted" symbol:@"arrow.clockwise.circle.fill"];
    }
}

static NSString *MSPendingRestartKey = @"MSSettingsPendingRestart";

#pragma mark - Icon tile (rounded square with an SF Symbol, like Settings)

static UIImage *MSIconTile(NSString *symbol, UIColor *color, CGFloat size) {
    UIGraphicsImageRenderer *r = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(size, size)];
    return [r imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        CGRect b = CGRectMake(0, 0, size, size);
        UIBezierPath *p = [UIBezierPath bezierPathWithRoundedRect:b cornerRadius:size * 0.26];
        [p addClip];
        CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
        UIColor *top = [MSArtColors blend:color with:UIColor.whiteColor amount:0.18];
        NSArray *colors = @[(id)top.CGColor, (id)color.CGColor];
        CGGradientRef g = CGGradientCreateWithColors(cs, (__bridge CFArrayRef)colors, NULL);
        CGContextDrawLinearGradient(ctx.CGContext, g, CGPointZero, CGPointMake(0, size), 0);
        CGGradientRelease(g);
        CGColorSpaceRelease(cs);
        UIImage *sym = [[UIImage systemImageNamed:symbol withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:size * 0.5 weight:UIImageSymbolWeightSemibold]]
                        imageWithTintColor:UIColor.whiteColor renderingMode:UIImageRenderingModeAlwaysOriginal];
        CGSize s = sym.size;
        [sym drawInRect:CGRectMake((size - s.width) / 2, (size - s.height) / 2, s.width, s.height)];
    }];
}

#pragma mark - Hero header

@interface MSHeroView : UIView
@property (nonatomic, strong) CAGradientLayer *gradient;
@property (nonatomic, strong) UISwitch *toggle;
@property (nonatomic, strong) UILabel *status;
@property (nonatomic, strong) UIView *card;
@end

@implementation MSHeroView
- (instancetype)initWithFrame:(CGRect)f {
    if ((self = [super initWithFrame:f])) {
        UIView *card = [UIView new];
        card.translatesAutoresizingMaskIntoConstraints = NO;
        card.layer.cornerRadius = 28;
        card.layer.cornerCurve = kCACornerCurveContinuous;
        card.clipsToBounds = YES;
        [self addSubview:card];

        _gradient = [CAGradientLayer layer];
        _gradient.colors = @[(id)MSHex(@"#FA2D48").CGColor, (id)MSHex(@"#BF5AF2").CGColor, (id)MSHex(@"#5E5CE6").CGColor];
        _gradient.startPoint = CGPointMake(0, 0);
        _gradient.endPoint = CGPointMake(1, 1);
        [card.layer addSublayer:_gradient];
        CABasicAnimation *shift = [CABasicAnimation animationWithKeyPath:@"colors"];
        shift.toValue = @[(id)MSHex(@"#FF6B35").CGColor, (id)MSHex(@"#FA2D48").CGColor, (id)MSHex(@"#BF5AF2").CGColor];
        shift.duration = 6;
        shift.autoreverses = YES;
        shift.repeatCount = HUGE_VALF;
        [_gradient addAnimation:shift forKey:@"shift"];

        // The turntable logo, as a real circle (a capsule-shaped glass view drew a lens shape here).
        UIImage *logo = [UIImage imageWithData:[[NSData alloc] initWithBase64EncodedString:kMSLogoPNGBase64 options:0] scale:3];
        // The picture is already round (transparent corners), so no clipping at all, and a plain view, not
        // a UIImageView: Music's artwork styling rounds image views' corners, which cut it into a lens shape.
        // The app icon (rounded square, corners already transparent in the picture): a plain layer, no
        // clipping, so Music's artwork corner rounding can't reshape it.
        UIImage *tile = [UIImage imageWithData:[[NSData alloc] initWithBase64EncodedString:kMSIconTilePNGBase64 options:0] scale:3];
        UIView *disc = [UIView new];
        disc.layer.contents = (__bridge id)(tile ?: logo).CGImage;
        disc.layer.contentsGravity = kCAGravityResizeAspect;
        disc.layer.contentsScale = 3;
        disc.translatesAutoresizingMaskIntoConstraints = NO;
        [card addSubview:disc];

        UILabel *title = [UILabel new];
        title.text = @"MusicStuff";
        title.font = [UIFont fontWithDescriptor:[[UIFont systemFontOfSize:30 weight:UIFontWeightHeavy].fontDescriptor
                                                 fontDescriptorWithDesign:UIFontDescriptorSystemDesignRounded] size:30];
        title.textColor = UIColor.whiteColor;
        UILabel *sub = [UILabel new];
        sub.text = [NSString stringWithFormat:@"Version %@ · Apple Music, reimagined", MS_VERSION];
        sub.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
        sub.textColor = [UIColor colorWithWhite:1 alpha:0.8];
        sub.numberOfLines = 2;
        UIStackView *texts = [[UIStackView alloc] initWithArrangedSubviews:@[title, sub]];
        texts.axis = UILayoutConstraintAxisVertical;
        texts.spacing = 2;
        texts.translatesAutoresizingMaskIntoConstraints = NO;
        [card addSubview:texts];

        // Enable switch in a glass capsule.
        MSGlassView *pill = [[MSGlassView alloc] initWithStyle:UIBlurEffectStyleSystemUltraThinMaterialLight];
        pill.capsule = YES;
        pill.shadowEnabled = NO;
        pill.translatesAutoresizingMaskIntoConstraints = NO;
        _status = [UILabel new];
        _status.font = [UIFont systemFontOfSize:15 weight:UIFontWeightBold];
        _status.textColor = UIColor.whiteColor;
        _toggle = [UISwitch new];
        _toggle.onTintColor = [UIColor colorWithWhite:1 alpha:0.35];
        UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[_status, _toggle]];
        row.spacing = 10;
        row.alignment = UIStackViewAlignmentCenter;
        row.translatesAutoresizingMaskIntoConstraints = NO;
        [pill.contentView addSubview:row];
        [card addSubview:pill];

        [NSLayoutConstraint activateConstraints:@[
            [card.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:16],
            [card.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-16],
            [card.topAnchor constraintEqualToAnchor:self.topAnchor constant:8],
            [card.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-4],
            [disc.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:20],
            [disc.topAnchor constraintEqualToAnchor:card.topAnchor constant:20],
            [disc.widthAnchor constraintEqualToConstant:62], [disc.heightAnchor constraintEqualToConstant:62],
            [texts.leadingAnchor constraintEqualToAnchor:disc.trailingAnchor constant:14],
            [texts.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-16],
            [texts.centerYAnchor constraintEqualToAnchor:disc.centerYAnchor],
            [pill.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:20],
            [pill.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-20],
            [pill.topAnchor constraintEqualToAnchor:disc.bottomAnchor constant:18],
            [pill.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-20],
            [pill.heightAnchor constraintEqualToConstant:50],
            [row.leadingAnchor constraintEqualToAnchor:pill.leadingAnchor constant:18],
            [row.trailingAnchor constraintEqualToAnchor:pill.trailingAnchor constant:-10],
            [row.centerYAnchor constraintEqualToAnchor:pill.centerYAnchor],
        ]];
        self.card = card;
    }
    return self;
}
- (void)layoutSubviews {
    [super layoutSubviews];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.gradient.frame = self.card.bounds;
    [CATransaction commit];
}
- (void)updateStatus {
    self.toggle.on = MSP.enabled;
    self.status.text = MSP.enabled ? @"MusicStuff is on" : @"MusicStuff is off";
}
@end

#pragma mark - Restart pill

@interface MSRestartPill : MSGlassView
@property (nonatomic, strong) UIButton *button;
@end
@implementation MSRestartPill
- (instancetype)initWithTarget:(id)target action:(SEL)action {
    if ((self = [super initWithStyle:UIBlurEffectStyleSystemThinMaterial])) {
        self.capsule = YES;
        _button = [UIButton buttonWithType:UIButtonTypeSystem];
        UIButtonConfiguration *c = [UIButtonConfiguration plainButtonConfiguration];
        c.image = [UIImage systemImageNamed:@"arrow.clockwise.circle.fill"];
        c.imagePadding = 8;
        c.attributedTitle = [[NSAttributedString alloc] initWithString:@"Restart Music to apply"
                                                            attributes:@{NSFontAttributeName: [UIFont systemFontOfSize:16 weight:UIFontWeightBold]}];
        c.baseForegroundColor = MSBrand();
        _button.configuration = c;
        _button.translatesAutoresizingMaskIntoConstraints = NO;
        [_button addTarget:target action:action forControlEvents:UIControlEventTouchUpInside];
        [self.contentView addSubview:_button];
        [NSLayoutConstraint activateConstraints:@[
            [_button.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:18],
            [_button.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-18],
            [_button.topAnchor constraintEqualToAnchor:self.topAnchor],
            [_button.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
        ]];
    }
    return self;
}
@end

// Shows the pill at the bottom of `vc` whenever a restart-only setting changed.
static void MSUpdateRestartPill(UIViewController *vc, SEL action) {
    static const void *kPillKey = &kPillKey;
    MSRestartPill *pill = objc_getAssociatedObject(vc, kPillKey);
    BOOL want = [NSUserDefaults.standardUserDefaults boolForKey:MSPendingRestartKey];
    UIView *host = vc.navigationController.view ?: vc.view;
    if (want && !pill) {
        pill = [[MSRestartPill alloc] initWithTarget:vc action:action];
        pill.translatesAutoresizingMaskIntoConstraints = NO;
        [host addSubview:pill];
        [NSLayoutConstraint activateConstraints:@[
            [pill.centerXAnchor constraintEqualToAnchor:host.centerXAnchor],
            [pill.bottomAnchor constraintEqualToAnchor:host.safeAreaLayoutGuide.bottomAnchor constant:-12],
            [pill.heightAnchor constraintEqualToConstant:52],
        ]];
        objc_setAssociatedObject(vc, kPillKey, pill, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        pill.transform = CGAffineTransformMakeTranslation(0, 120);
        [UIView animateWithDuration:0.55 delay:0 usingSpringWithDamping:0.75 initialSpringVelocity:0 options:0
                         animations:^{ pill.transform = CGAffineTransformIdentity; } completion:nil];
    } else if (!want && pill) {
        objc_setAssociatedObject(vc, kPillKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [UIView animateWithDuration:0.3 animations:^{ pill.transform = CGAffineTransformMakeTranslation(0, 120); }
                         completion:^(BOOL f) { [pill removeFromSuperview]; }];
    }
    if (pill) [host bringSubviewToFront:pill];
    UIEdgeInsets i = ((UITableViewController *)vc).tableView.contentInset;
    if ([vc isKindOfClass:UITableViewController.class]) {
        i.bottom = want ? 80 : 0;
        ((UITableViewController *)vc).tableView.contentInset = i;
    }
}

static void MSMarkRestartNeeded(NSDictionary *item) {
    if ([item[@"restart"] boolValue]) [NSUserDefaults.standardUserDefaults setBool:YES forKey:MSPendingRestartKey];
}

#pragma mark - Theme carousel cell

@interface MSThemeCell : UITableViewCell <UICollectionViewDataSource, UICollectionViewDelegate>
@property (nonatomic, strong) UICollectionView *collection;
@property (nonatomic, copy) void (^onPick)(NSString *value);
@end

@interface MSThemeSwatch : UICollectionViewCell
@property (nonatomic, strong) UIView *disc, *accentDot, *ring;
@property (nonatomic, strong) UILabel *name;
@end
@implementation MSThemeSwatch
- (instancetype)initWithFrame:(CGRect)f {
    if ((self = [super initWithFrame:f])) {
        _ring = [[UIView alloc] initWithFrame:CGRectMake(4, 4, 60, 60)];
        _ring.layer.cornerRadius = 30;
        _ring.layer.borderWidth = 2.5;
        [self.contentView addSubview:_ring];
        _disc = [[UIView alloc] initWithFrame:CGRectMake(9, 9, 50, 50)];
        _disc.layer.cornerRadius = 25;
        _disc.clipsToBounds = YES;
        _disc.layer.borderWidth = 0.5;
        _disc.layer.borderColor = [UIColor colorWithWhite:0.5 alpha:0.4].CGColor;
        [self.contentView addSubview:_disc];
        _accentDot = [[UIView alloc] initWithFrame:CGRectMake(25, 25, 25, 25)];
        [_disc addSubview:_accentDot];
        _name = [[UILabel alloc] initWithFrame:CGRectMake(-6, 70, 80, 16)];
        _name.font = [UIFont systemFontOfSize:12 weight:UIFontWeightSemibold];
        _name.textAlignment = NSTextAlignmentCenter;
        _name.textColor = UIColor.secondaryLabelColor;
        [self.contentView addSubview:_name];
    }
    return self;
}
@end

@implementation MSThemeCell
- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)rid {
    if ((self = [super initWithStyle:style reuseIdentifier:rid])) {
        UICollectionViewFlowLayout *l = [UICollectionViewFlowLayout new];
        l.scrollDirection = UICollectionViewScrollDirectionHorizontal;
        l.itemSize = CGSizeMake(68, 92);
        l.minimumLineSpacing = 8;
        l.sectionInset = UIEdgeInsetsMake(10, 12, 6, 12);
        _collection = [[UICollectionView alloc] initWithFrame:CGRectZero collectionViewLayout:l];
        _collection.backgroundColor = UIColor.clearColor;
        _collection.showsHorizontalScrollIndicator = NO;
        _collection.dataSource = self;
        _collection.delegate = self;
        [_collection registerClass:MSThemeSwatch.class forCellWithReuseIdentifier:@"s"];
        _collection.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:_collection];
        [NSLayoutConstraint activateConstraints:@[
            [_collection.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor],
            [_collection.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor],
            [_collection.topAnchor constraintEqualToAnchor:self.contentView.topAnchor],
            [_collection.heightAnchor constraintEqualToConstant:112],
            [_collection.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor],
        ]];
        self.selectionStyle = UITableViewCellSelectionStyleNone;
    }
    return self;
}
- (NSInteger)collectionView:(UICollectionView *)cv numberOfItemsInSection:(NSInteger)s { return MSSchemaThemes().count; }
- (UICollectionViewCell *)collectionView:(UICollectionView *)cv cellForItemAtIndexPath:(NSIndexPath *)ip {
    MSThemeSwatch *c = [cv dequeueReusableCellWithReuseIdentifier:@"s" forIndexPath:ip];
    NSArray *t = MSSchemaThemes()[ip.item];
    c.disc.backgroundColor = MSHex(t[3]);
    c.accentDot.backgroundColor = MSHex(t[2]);
    c.name.text = t[1];
    NSString *cur = [MSP stringForKey:@"theme"];
    BOOL on = [cur isEqualToString:t[0]] || ([cur isEqualToString:@"amoled"] && [t[0] isEqualToString:@"oled"]);
    c.ring.layer.borderColor = (on ? MSHex(t[2]) : UIColor.clearColor).CGColor;
    c.name.textColor = on ? UIColor.labelColor : UIColor.secondaryLabelColor;
    if ([t[0] isEqualToString:@"dynamic"]) {
        CAGradientLayer *g = [CAGradientLayer layer];
        g.frame = c.disc.bounds;
        g.colors = @[(id)MSHex(@"#FF375F").CGColor, (id)MSHex(@"#BF5AF2").CGColor, (id)MSHex(@"#0A84FF").CGColor];
        g.startPoint = CGPointZero; g.endPoint = CGPointMake(1, 1);
        g.name = @"dyn";
        for (CALayer *l in [c.disc.layer.sublayers copy]) if ([l.name isEqualToString:@"dyn"]) [l removeFromSuperlayer];
        [c.disc.layer insertSublayer:g atIndex:0];
        c.accentDot.hidden = YES;
    } else {
        for (CALayer *l in [c.disc.layer.sublayers copy]) if ([l.name isEqualToString:@"dyn"]) [l removeFromSuperlayer];
        c.accentDot.hidden = NO;
    }
    return c;
}
- (void)collectionView:(UICollectionView *)cv didSelectItemAtIndexPath:(NSIndexPath *)ip {
    [[UISelectionFeedbackGenerator new] selectionChanged];
    if (self.onPick) self.onPick(MSSchemaThemes()[ip.item][0]);
    [cv reloadData];
}
@end

#pragma mark - Slider cell

// A slider drawn with plain views. The system UISlider showed nothing in these rows (in Music its
// track and knob come out invisible), so this one owns its whole look: a rounded track, the filled
// part in the page's color and a white knob. Drag anywhere or tap to jump.
@interface MSSlider : UIControl
@property (nonatomic) float minimumValue, maximumValue, value;
@property (nonatomic, strong) UIColor *minimumTrackTintColor;
@property (nonatomic, strong) UIView *track, *fill, *knob;
- (void)setValue:(float)v animated:(BOOL)animated;
@end
@implementation MSSlider
- (instancetype)initWithFrame:(CGRect)f {
    if ((self = [super initWithFrame:f])) {
        _maximumValue = 1;
        _track = [UIView new];
        _track.backgroundColor = [UIColor colorWithWhite:0.5 alpha:0.35];
        _track.userInteractionEnabled = NO;
        _fill = [UIView new];
        _fill.backgroundColor = UIColor.systemBlueColor;
        _fill.userInteractionEnabled = NO;
        _knob = [UIView new];
        _knob.backgroundColor = UIColor.whiteColor;
        _knob.userInteractionEnabled = NO;
        _knob.layer.shadowColor = UIColor.blackColor.CGColor;
        _knob.layer.shadowOpacity = 0.25;
        _knob.layer.shadowRadius = 3;
        _knob.layer.shadowOffset = CGSizeMake(0, 1);
        for (UIView *v in @[_track, _fill, _knob]) [self addSubview:v];
        self.isAccessibilityElement = YES;
        self.accessibilityTraits = UIAccessibilityTraitAdjustable;
    }
    return self;
}
- (CGSize)intrinsicContentSize { return CGSizeMake(UIViewNoIntrinsicMetric, 32); }
- (void)setMinimumTrackTintColor:(UIColor *)c { _minimumTrackTintColor = c; self.fill.backgroundColor = c ?: UIColor.systemBlueColor; }
- (float)fraction { float r = self.maximumValue - self.minimumValue; return r > 0 ? MAX(0, MIN(1, (self.value - self.minimumValue) / r)) : 0; }
- (void)setValue:(float)v { _value = MAX(self.minimumValue, MIN(self.maximumValue, v)); [self setNeedsLayout]; }
- (void)setValue:(float)v animated:(BOOL)animated {
    self.value = v;
    if (animated) [UIView animateWithDuration:0.2 animations:^{ [self layoutIfNeeded]; }];
}
- (CGFloat)knobSize { return 26; }
- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = self.bounds.size.width, h = self.bounds.size.height, k = self.knobSize, th = 4;
    CGFloat x = k / 2 + (w - k) * self.fraction;
    self.track.frame = CGRectMake(k / 2, (h - th) / 2, MAX(0, w - k), th);
    self.track.layer.cornerRadius = th / 2;
    self.fill.frame = CGRectMake(k / 2, (h - th) / 2, MAX(0, x - k / 2), th);
    self.fill.layer.cornerRadius = th / 2;
    self.knob.frame = CGRectMake(x - k / 2, (h - k) / 2, k, k);
    self.knob.layer.cornerRadius = k / 2;
}
- (void)moveTo:(UITouch *)t {
    CGFloat w = self.bounds.size.width, k = self.knobSize;
    float f = MAX(0, MIN(1, ([t locationInView:self].x - k / 2) / MAX(1, w - k)));
    float v = self.minimumValue + f * (self.maximumValue - self.minimumValue);
    if (fabsf(v - self.value) < 0.0001f) return;
    self.value = v;
    [self layoutIfNeeded];
    [self sendActionsForControlEvents:UIControlEventValueChanged];
}
- (BOOL)beginTrackingWithTouch:(UITouch *)t withEvent:(UIEvent *)e { [self moveTo:t]; return YES; }
- (BOOL)continueTrackingWithTouch:(UITouch *)t withEvent:(UIEvent *)e { [self moveTo:t]; return YES; }
// Only horizontal drags: a vertical swipe still scrolls the settings list.
- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)g {
    if ([g isKindOfClass:UIPanGestureRecognizer.class] && g.view != self) {
        CGPoint v = [(UIPanGestureRecognizer *)g velocityInView:self];
        return fabs(v.y) > fabs(v.x);
    }
    return YES;
}
- (NSString *)accessibilityValue { return [NSString stringWithFormat:@"%.0f", round(self.value)]; }
- (void)accessibilityIncrement { float step = (self.maximumValue - self.minimumValue) / 20; [self setValue:self.value + step animated:YES]; [self sendActionsForControlEvents:UIControlEventValueChanged | UIControlEventTouchUpInside]; }
- (void)accessibilityDecrement { float step = (self.maximumValue - self.minimumValue) / 20; [self setValue:self.value - step animated:YES]; [self sendActionsForControlEvents:UIControlEventValueChanged | UIControlEventTouchUpInside]; }
@end

@interface MSSliderCell : UITableViewCell
@property (nonatomic, strong) MSSlider *slider;
@property (nonatomic, strong) UILabel *title, *value;
@property (nonatomic, copy) NSString *unit;
@end
@implementation MSSliderCell
- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)rid {
    if ((self = [super initWithStyle:style reuseIdentifier:rid])) {
        _title = [UILabel new];
        _value = [UILabel new];
        _value.font = [UIFont monospacedDigitSystemFontOfSize:15 weight:UIFontWeightSemibold];
        _value.textColor = UIColor.secondaryLabelColor;
        _slider = [MSSlider new];
        UIStackView *top = [[UIStackView alloc] initWithArrangedSubviews:@[_title, _value]];
        UIStackView *v = [[UIStackView alloc] initWithArrangedSubviews:@[top, _slider]];
        v.axis = UILayoutConstraintAxisVertical;
        v.spacing = 6;
        v.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:v];
        UILayoutGuide *m = self.contentView.layoutMarginsGuide;
        [NSLayoutConstraint activateConstraints:@[
            [v.leadingAnchor constraintEqualToAnchor:m.leadingAnchor], [v.trailingAnchor constraintEqualToAnchor:m.trailingAnchor],
            [v.topAnchor constraintEqualToAnchor:m.topAnchor], [v.bottomAnchor constraintEqualToAnchor:m.bottomAnchor],
        ]];
        self.selectionStyle = UITableViewCellSelectionStyleNone;
    }
    return self;
}
- (void)showValue { self.value.text = [NSString stringWithFormat:@"%.0f%@", round(self.slider.value), self.unit ?: @""]; }
@end

#pragma mark - Page

@interface MSSettingsPageController () <UITextFieldDelegate>
@property (nonatomic, strong) NSDictionary *page;
@property (nonatomic) MSSettingsHost host;
@property (nonatomic, strong) UIColor *tint;
@end

@implementation MSSettingsPageController

- (instancetype)initWithPage:(NSDictionary *)page host:(MSSettingsHost)host {
    if ((self = [super initWithStyle:UITableViewStyleInsetGrouped])) {
        _page = page;
        _host = host;
        _tint = MSHex(page[@"color"]);
        self.title = page[@"title"];
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.tableView.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    self.tableView.estimatedRowHeight = 52;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    [self.tableView registerClass:MSThemeCell.class forCellReuseIdentifier:@"themes"];
    [self.tableView registerClass:MSSliderCell.class forCellReuseIdentifier:@"slider"];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [MSP reload];
    [self.tableView reloadData];
    MSUpdateRestartPill(self, @selector(restartTapped));
}

- (void)restartTapped {
    [NSUserDefaults.standardUserDefaults setBool:NO forKey:MSPendingRestartKey];
    MSUpdateRestartPill(self, @selector(restartTapped));
    MSSettingsRestartMusic(self.host);
}

- (NSArray *)groups { return self.page[@"groups"]; }
- (NSDictionary *)itemAt:(NSIndexPath *)ip { return self.groups[ip.section][@"items"][ip.row]; }

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tv { return self.groups.count; }
- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s { return [self.groups[s][@"items"] count]; }
- (NSString *)tableView:(UITableView *)tv titleForHeaderInSection:(NSInteger)s { NSString *t = self.groups[s][@"title"]; return t.length ? t : nil; }
- (NSString *)tableView:(UITableView *)tv titleForFooterInSection:(NSInteger)s {
    NSString *f = self.groups[s][@"footer"];
    if ([self.page[@"name"] isEqualToString:@"LastFM"] && [self.groups[s][@"title"] isEqualToString:@"Account"]) {
        NSString *user = [MSP stringForKey:@"lastfmUser"];
        NSString *state = [MSP stringForKey:@"lastfmSession"].length ? [NSString stringWithFormat:@"Connected as %@.", user.length ? user : @"you"] : @"Not connected.";
        return [NSString stringWithFormat:@"%@ %@", state, f];
    }
    if ([self.page[@"name"] isEqualToString:@"Discord"] && [self.groups[s][@"title"] isEqualToString:@"Account"]) {
        NSString *user = [MSP stringForKey:@"discordUser"];
        NSString *state = [MSP stringForKey:@"discordToken"].length ? [NSString stringWithFormat:@"Logged in as %@.", user.length ? user : @"you"] : @"Not logged in.";
        return [NSString stringWithFormat:@"%@ %@", state, f];
    }
    return f.length ? f : nil;
}

- (void)save:(id)value item:(NSDictionary *)item {
    [MSP setObject:value forKey:item[@"key"]];
    MSMarkRestartNeeded(item);
    MSUpdateRestartPill(self, @selector(restartTapped));
}

- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
    NSDictionary *item = [self itemAt:ip];
    NSString *type = item[@"type"], *key = item[@"key"];
    __weak typeof(self) weakSelf = self;

    if ([type isEqualToString:@"themes"]) {
        MSThemeCell *c = [tv dequeueReusableCellWithIdentifier:@"themes" forIndexPath:ip];
        c.onPick = ^(NSString *value) { [weakSelf save:value item:item]; };
        [c.collection reloadData];
        return c;
    }
    if ([type isEqualToString:@"slider"]) {
        MSSliderCell *c = [tv dequeueReusableCellWithIdentifier:@"slider" forIndexPath:ip];
        c.title.text = item[@"label"];
        c.unit = item[@"unit"];
        c.slider.minimumValue = [item[@"min"] floatValue];
        c.slider.maximumValue = [item[@"max"] floatValue];
        c.slider.value = [MSP doubleForKey:key];
        c.slider.minimumTrackTintColor = self.tint;
        [c showValue];
        [c.slider removeTarget:nil action:NULL forControlEvents:UIControlEventAllEvents];
        // Saved while dragging too (so the lock screen follows live), at most ~8 times a second.
        // Fixed identifiers: adding replaces the reused cell's old actions (which saved to another setting's key).
        [c.slider addAction:[UIAction actionWithTitle:@"" image:nil identifier:@"ms.slider.change" handler:^(UIAction *a) {
            [c showValue];
            static CFAbsoluteTime last;
            if (CFAbsoluteTimeGetCurrent() - last > 0.12) { last = CFAbsoluteTimeGetCurrent(); [weakSelf save:@(round(c.slider.value)) item:item]; }
        }] forControlEvents:UIControlEventValueChanged];
        [c.slider addAction:[UIAction actionWithTitle:@"" image:nil identifier:@"ms.slider.save" handler:^(UIAction *a) { [weakSelf save:@(round(c.slider.value)) item:item]; }]
           forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside];
        return c;
    }

    UITableViewCell *c = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:nil];
    c.textLabel.text = item[@"label"];
    c.selectionStyle = UITableViewCellSelectionStyleNone;

    if ([type isEqualToString:@"switch"]) {
        UISwitch *sw = [UISwitch new];
        sw.onTintColor = self.tint;
        sw.on = [MSP boolForKey:key];
        [sw addAction:[UIAction actionWithHandler:^(UIAction *a) {
            [[UIImpactFeedbackGenerator.alloc initWithStyle:UIImpactFeedbackStyleLight] impactOccurred];
            [weakSelf save:@(sw.on) item:item];
        }] forControlEvents:UIControlEventValueChanged];
        c.accessoryView = sw;
    } else if ([type isEqualToString:@"list"]) {
        // Pop-up menu button: pick in place, no extra page.
        NSArray *values = item[@"values"], *titles = item[@"titles"];
        id cur = [MSP objectForKey:key];
        NSMutableArray *actions = [NSMutableArray array];
        for (NSUInteger i = 0; i < values.count; i++) {
            id v = values[i];
            UIAction *a = [UIAction actionWithTitle:titles[i] image:nil identifier:nil handler:^(UIAction *x) { [weakSelf save:v item:item]; }];
            if ([[cur description] isEqualToString:[v description]]) a.state = UIMenuElementStateOn;
            [actions addObject:a];
        }
        UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
        UIButtonConfiguration *cfg = [UIButtonConfiguration plainButtonConfiguration];
        cfg.baseForegroundColor = UIColor.secondaryLabelColor;
        cfg.image = [UIImage systemImageNamed:@"chevron.up.chevron.down" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:11 weight:UIImageSymbolWeightSemibold]];
        cfg.imagePlacement = NSDirectionalRectEdgeTrailing;
        cfg.imagePadding = 4;
        cfg.contentInsets = NSDirectionalEdgeInsetsMake(6, 8, 6, 0);
        b.configuration = cfg;
        b.menu = [UIMenu menuWithChildren:actions];
        b.showsMenuAsPrimaryAction = YES;
        b.changesSelectionAsPrimaryAction = YES;
        [b sizeToFit];
        c.accessoryView = b;
    } else if ([type isEqualToString:@"text"] || [type isEqualToString:@"secure"]) {
        UITextField *tf = [[UITextField alloc] initWithFrame:CGRectMake(0, 0, 170, 32)];
        tf.text = [MSP stringForKey:key];
        tf.placeholder = item[@"placeholder"];
        tf.textAlignment = NSTextAlignmentRight;
        tf.secureTextEntry = [type isEqualToString:@"secure"];
        if ([item[@"keyboard"] isEqualToString:@"numbers"]) {
            tf.keyboardType = UIKeyboardTypeNumberPad;
            UIToolbar *bar = [[UIToolbar alloc] initWithFrame:CGRectMake(0, 0, 320, 44)];
            __weak UITextField *weakTF = tf;
            bar.items = @[[[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemFlexibleSpace target:nil action:nil],
                          [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone primaryAction:[UIAction actionWithHandler:^(UIAction *x) { [weakTF resignFirstResponder]; }]]];
            [bar sizeToFit];
            tf.inputAccessoryView = bar;
        }
        tf.autocorrectionType = UITextAutocorrectionTypeNo;
        tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
        tf.returnKeyType = UIReturnKeyDone;
        tf.textColor = UIColor.secondaryLabelColor;
        tf.delegate = self;
        [tf addAction:[UIAction actionWithHandler:^(UIAction *a) { [weakSelf save:tf.text ?: @"" item:item]; }] forControlEvents:UIControlEventEditingDidEnd];
        c.accessoryView = tf;
    } else if ([type isEqualToString:@"button"]) {
        c.textLabel.textColor = [item[@"destructive"] boolValue] ? UIColor.systemRedColor : self.tint;
        c.textLabel.font = [UIFont systemFontOfSize:17 weight:UIFontWeightSemibold];
        c.selectionStyle = UITableViewCellSelectionStyleDefault;
        if ([item[@"action"] isEqualToString:@"lastfmConnect"] && [MSP stringForKey:@"lastfmSession"].length) c.textLabel.text = @"Reconnect Last.fm…";
        if ([item[@"action"] isEqualToString:@"discordLogin"] && [MSP stringForKey:@"discordToken"].length) c.textLabel.text = @"Log in again…";
    }
    return c;
}

- (BOOL)textFieldShouldReturn:(UITextField *)tf { [tf resignFirstResponder]; return NO; }

- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tv deselectRowAtIndexPath:ip animated:YES];
    NSDictionary *item = [self itemAt:ip];
    if (![item[@"type"] isEqualToString:@"button"]) return;
    [self.view endEditing:YES];
    __weak typeof(self) weakSelf = self;
    NSString *action = item[@"action"];
    if ([action isEqualToString:@"discordLogin"]) {
        [MSDiscordLogin presentFrom:self completion:^(NSString *token, NSString *username) {
            if (!token.length) return;
            [MSP setValues:@{@"discordToken": token, @"discordUser": username ?: @"", @"discordEnabled": @YES}];
            [MSP reload];
            [weakSelf.tableView reloadData];
        }];
        return;
    }
    if ([action isEqualToString:@"discordLogout"]) {
        [MSP setValues:@{@"discordToken": @"", @"discordUser": @""}];
        [MSP reload];
        [self.tableView reloadData];
        return;
    }
    if (MSSettingsActionHandler) MSSettingsActionHandler(item[@"action"], self, ^{ [MSP reload]; [weakSelf.tableView reloadData]; });
}

@end

#pragma mark - Stats summary (shared by the home card and the dashboard)

static NSArray<NSDictionary *> *MSLoadPlays(void) {
    NSURL *c = [MSPrefs musicContainerURL];
    NSString *path = [c.path stringByAppendingPathComponent:@"Library/Application Support/MusicStuff/plays.json"];
    NSData *d = path ? [NSData dataWithContentsOfFile:path] : nil;
    NSArray *a = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
    return [a isKindOfClass:NSArray.class] ? a : @[];
}

static NSArray<NSDictionary *> *MSPlaysSince(NSArray *plays, NSTimeInterval since) {
    NSMutableArray *out = [NSMutableArray array];
    for (NSDictionary *p in plays) if ([p[@"ts"] doubleValue] >= since) [out addObject:p];
    return out;
}

// @[@[name, count, secs]] sorted by count, for `field` (artist / title / album).
static NSArray<NSArray *> *MSTop(NSArray<NSDictionary *> *plays, NSString *field, NSUInteger limit) {
    NSMutableDictionary<NSString *, NSMutableArray *> *agg = [NSMutableDictionary dictionary];
    for (NSDictionary *p in plays) {
        NSString *k = p[field];
        if (![k isKindOfClass:NSString.class] || !k.length) continue;
        if ([field isEqualToString:@"title"]) k = [NSString stringWithFormat:@"%@\n%@", k, p[@"artist"] ?: @""];
        NSMutableArray *e = agg[k] ?: (agg[k] = [@[k, @0, @0] mutableCopy]);
        e[1] = @([e[1] integerValue] + 1);
        e[2] = @([e[2] doubleValue] + [p[@"secs"] doubleValue]);
    }
    NSArray *sorted = [agg.allValues sortedArrayUsingComparator:^NSComparisonResult(NSArray *a, NSArray *b) {
        return [b[1] compare:a[1]];
    }];
    return [sorted subarrayWithRange:NSMakeRange(0, MIN(limit, sorted.count))];
}

static NSString *MSMinutes(double secs) {
    if (secs >= 3600 * 10) return [NSString stringWithFormat:@"%.0f h", secs / 3600];
    if (secs >= 3600) return [NSString stringWithFormat:@"%.1f h", secs / 3600];
    return [NSString stringWithFormat:@"%.0f min", secs / 60];
}

static NSInteger MSStreakDays(NSArray<NSDictionary *> *plays) {
    NSCalendar *cal = NSCalendar.currentCalendar;
    NSMutableSet *days = [NSMutableSet set];
    for (NSDictionary *p in plays) [days addObject:[cal startOfDayForDate:[NSDate dateWithTimeIntervalSince1970:[p[@"ts"] doubleValue]]]];
    NSInteger streak = 0;
    NSDate *d = [cal startOfDayForDate:NSDate.date];
    if (![days containsObject:d]) d = [cal dateByAddingUnit:NSCalendarUnitDay value:-1 toDate:d options:0];
    while ([days containsObject:d]) { streak++; d = [cal dateByAddingUnit:NSCalendarUnitDay value:-1 toDate:d options:0]; }
    return streak;
}

#pragma mark - Home

@interface MSSettingsHomeController ()
@property (nonatomic) MSSettingsHost host;
@property (nonatomic, strong) MSHeroView *hero;
@property (nonatomic, strong) NSArray *weekPlays;
@end

typedef NS_ENUM(NSInteger, MSHomeSection) { MSHomeStats, MSHomePages, MSHomeTools, MSHomeCount };

@implementation MSSettingsHomeController

- (instancetype)initWithHost:(MSSettingsHost)host {
    if ((self = [super initWithStyle:UITableViewStyleInsetGrouped])) {
        _host = host;
        self.title = @"MusicStuff";
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    self.hero = [[MSHeroView alloc] initWithFrame:CGRectMake(0, 0, self.view.bounds.size.width, 196)];
    __weak typeof(self) weakSelf = self;
    [self.hero.toggle addAction:[UIAction actionWithHandler:^(UIAction *a) {
        [[UIImpactFeedbackGenerator.alloc initWithStyle:UIImpactFeedbackStyleMedium] impactOccurred];
        [MSP setObject:@(weakSelf.hero.toggle.on) forKey:@"enabled"];
        [NSUserDefaults.standardUserDefaults setBool:YES forKey:MSPendingRestartKey];
        [weakSelf.hero updateStatus];
        MSUpdateRestartPill(weakSelf, @selector(restartTapped));
    }] forControlEvents:UIControlEventValueChanged];
    self.tableView.tableHeaderView = self.hero;
    if (self.host == MSSettingsHostMusic) {
        self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone
            primaryAction:[UIAction actionWithHandler:^(UIAction *a) { [weakSelf dismissViewControllerAnimated:YES completion:nil]; }]];
    }
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [MSP reload];
    [self.hero updateStatus];
    self.weekPlays = MSPlaysSince(MSLoadPlays(), NSDate.date.timeIntervalSince1970 - 7 * 86400);
    [self.tableView reloadData];
    MSUpdateRestartPill(self, @selector(restartTapped));
}

- (void)restartTapped {
    [NSUserDefaults.standardUserDefaults setBool:NO forKey:MSPendingRestartKey];
    MSUpdateRestartPill(self, @selector(restartTapped));
    MSSettingsRestartMusic(self.host);
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tv { return MSHomeCount; }
- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s {
    if (s == MSHomeStats) return 1;
    if (s == MSHomePages) return MSSchemaPages().count;
    return 3;   // restart, diagnostics, reset
}
- (NSString *)tableView:(UITableView *)tv titleForHeaderInSection:(NSInteger)s {
    return s == MSHomeStats ? @"This Week" : s == MSHomePages ? @"Settings" : nil;
}
- (NSString *)tableView:(UITableView *)tv titleForFooterInSection:(NSInteger)s {
    if (s != MSHomeTools) return nil;
    return @"Most changes apply right away. A few (marked by the Restart pill) need Music to restart.";
}

- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
    UITableViewCell *c = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
    c.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    if (ip.section == MSHomeStats) {
        double secs = 0;
        for (NSDictionary *p in self.weekPlays) secs += [p[@"secs"] doubleValue];
        NSArray *top = MSTop(self.weekPlays, @"artist", 1).firstObject;
        c.imageView.image = MSIconTile(@"chart.bar.xaxis", MSHex(@"#FF2D55"), 36);
        c.textLabel.text = self.weekPlays.count ? [NSString stringWithFormat:@"%@ · %lu plays", MSMinutes(secs), (unsigned long)self.weekPlays.count] : @"Listening Stats";
        c.textLabel.font = [UIFont systemFontOfSize:17 weight:UIFontWeightBold];
        c.detailTextLabel.text = top ? [NSString stringWithFormat:@"Top artist: %@", top[0]] : @"Play something in Music to fill this in";
        c.detailTextLabel.textColor = UIColor.secondaryLabelColor;
        return c;
    }
    if (ip.section == MSHomePages) {
        NSDictionary *p = MSSchemaPages()[ip.row];
        c.imageView.image = MSIconTile(p[@"icon"], MSHex(p[@"color"]), 30);
        c.textLabel.text = p[@"title"];
        c.detailTextLabel.text = p[@"subtitle"];
        c.detailTextLabel.textColor = UIColor.secondaryLabelColor;
        return c;
    }
    NSArray *tools = @[@[@"arrow.clockwise", @"Restart Music", @"#0A84FF"], @[@"stethoscope", @"Feature Check", @"#30D158"],
                       @[@"arrow.counterclockwise", @"Reset All Settings", @"#FF453A"]];
    NSArray *t = tools[ip.row];
    c.imageView.image = MSIconTile(t[0], MSHex(t[2]), 30);
    c.textLabel.text = t[1];
    c.accessoryType = ip.row == 1 ? UITableViewCellAccessoryDisclosureIndicator : UITableViewCellAccessoryNone;
    if (ip.row == 2) c.textLabel.textColor = UIColor.systemRedColor;
    return c;
}

- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tv deselectRowAtIndexPath:ip animated:YES];
    if (ip.section == MSHomeStats) {
        [self.navigationController pushViewController:[MSStatsDashboardController new] animated:YES];
    } else if (ip.section == MSHomePages) {
        [self.navigationController pushViewController:[[MSSettingsPageController alloc] initWithPage:MSSchemaPages()[ip.row] host:self.host] animated:YES];
    } else if (ip.row == 0) {
        [self restartTapped];
    } else if (ip.row == 1) {
        [self.navigationController pushViewController:[MSDiagnosticsController new] animated:YES];
    } else {
        UIAlertController *a = [UIAlertController alertControllerWithTitle:@"Reset All Settings?" message:@"Your Last.fm sign-in and listening stats are kept."
                                                            preferredStyle:UIAlertControllerStyleActionSheet];
        __weak typeof(self) weakSelf = self;
        [a addAction:[UIAlertAction actionWithTitle:@"Reset" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *x) {
            [MSP resetAll];
            [NSUserDefaults.standardUserDefaults setBool:YES forKey:MSPendingRestartKey];
            [weakSelf viewWillAppear:NO];
        }]];
        [a addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
        a.popoverPresentationController.sourceView = [tv cellForRowAtIndexPath:ip];
        [self presentViewController:a animated:YES completion:nil];
    }
}

@end

#pragma mark - Diagnostics

@interface MSDiagnosticsController ()
@property (nonatomic, strong) NSArray<NSArray *> *reports;   // @[name, ok, detail, date]
@property (nonatomic, copy) NSString *lockReport;
@property (nonatomic, copy) NSString *testReport;
@end

@implementation MSDiagnosticsController

- (void)ms_close { [self dismissViewControllerAnimated:YES completion:nil]; }

- (instancetype)init {
    if ((self = [super initWithStyle:UITableViewStyleInsetGrouped])) self.title = @"Feature Check";
    return self;
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    NSURL *url = [MSPrefs musicFileURL:@"features.plist"];
    NSArray *a = url ? [NSArray arrayWithContentsOfURL:url] : nil;
    self.reports = [a sortedArrayUsingComparator:^NSComparisonResult(NSArray *x, NSArray *y) {
        if ([x[1] boolValue] != [y[1] boolValue]) return [x[1] boolValue] ? NSOrderedDescending : NSOrderedAscending;   // problems first
        return [x[0] compare:y[0]];
    }] ?: @[];
    self.lockReport = [NSString stringWithContentsOfFile:@"/var/mobile/Library/MusicStuff/lockscreen-report.txt" encoding:NSUTF8StringEncoding error:nil];
    if (!self.lockReport.length) {   // inside Music (sandboxed): SpringBoard also leaves a copy in Music's folder
        NSURL *copy = [MSPrefs musicFileURL:@"lockscreen-report.txt"];
        if (copy) self.lockReport = [NSString stringWithContentsOfURL:copy encoding:NSUTF8StringEncoding error:nil];
    }
    self.testReport = MSSelfTestLastReport();
    notify_post("com.musicstuff/share-crash");   // SpringBoard copies Music's newest crash log summary over
    [self.tableView reloadData];
}

// Sections: 0 actions, 1 last full test, 2 in Music, 3 lock screen.
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tv { return 4; }
- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s { return s == 0 ? (MS_DEV_TOOLS ? 4 : 2) : s == 1 ? 1 : s == 2 ? MAX(self.reports.count, 1) : 1; }
- (NSString *)tableView:(UITableView *)tv titleForHeaderInSection:(NSInteger)s { return s == 0 ? nil : s == 1 ? @"Last Full Test" : s == 2 ? @"In Music" : @"Lock Screen"; }
- (NSString *)tableView:(UITableView *)tv titleForFooterInSection:(NSInteger)s {
    if (s == 1) return @"Test Everything saves your settings, turns every feature on, restarts Music and tests each part: every tab, Now Playing, Up Next, lyrics, the lock screen, Discord and Last.fm. Then it puts your settings back exactly as they were, restarts Music and shows this report. Play a song first so the song features get tested too. Tap the report to share it.";
    if (s == 0) return @"Saves what Music has on screen (layout only: view names, sizes and button labels) plus these results into one text file you can send, e.g. with Tailscale or AirDrop. Open Music, show the problem, then come back here.";
    if (s == 2) return @"Each feature reports here once it finds what it needs inside Music on this phone. Open Music, play a song and open Now Playing, then come back. A warning means that feature can't work on this iOS version.";
    return @"Lock the phone with music playing, wake the screen for a few seconds, then check here.";
}

- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
    UITableViewCell *c = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
    c.detailTextLabel.numberOfLines = 0;
    c.detailTextLabel.textColor = UIColor.secondaryLabelColor;
    c.selectionStyle = UITableViewCellSelectionStyleNone;
#if MS_DEV_TOOLS
    if (ip.section == 0 && ip.row >= 2) {   // testing builds only
        BOOL take = ip.row == 2;
        NSUInteger n = MSShotsFiles().count;
        c.textLabel.text = take ? @"Take Screenshots" : [NSString stringWithFormat:@"Share Screenshots (%lu)", (unsigned long)n];
        c.detailTextLabel.text = take ? @"Testing build only: Music restarts and photographs each screen, Now Playing and Reachability; the lock screen one is taken the next time you wake it with music playing." : nil;
        c.textLabel.textColor = MSBrand();
        c.textLabel.font = [UIFont systemFontOfSize:17 weight:UIFontWeightSemibold];
        c.imageView.image = [UIImage systemImageNamed:take ? @"camera.viewfinder" : @"photo.on.rectangle"];
        c.imageView.tintColor = MSBrand();
        c.selectionStyle = UITableViewCellSelectionStyleDefault;
        return c;
    }
#endif
    if (ip.section == 0 && ip.row == 1) {
        c.textLabel.text = MSSelfTestState() ? @"Test running…" : @"Test Everything";
        c.textLabel.textColor = MSBrand();
        c.textLabel.font = [UIFont systemFontOfSize:17 weight:UIFontWeightSemibold];
        c.imageView.image = [UIImage systemImageNamed:@"checklist"];
        c.imageView.tintColor = MSBrand();
        c.selectionStyle = UITableViewCellSelectionStyleDefault;
        return c;
    }
    if (ip.section == 1) {
        NSDate *when = MSSelfTestLastReportDate();
        NSString *first = [[self.testReport componentsSeparatedByString:@"\n"] count] > 1 ? [self.testReport componentsSeparatedByString:@"\n"][1] : nil;
        c.textLabel.text = self.testReport.length ? (first ?: @"Report") : @"No full test yet";
        c.detailTextLabel.text = self.testReport.length ? [NSString stringWithFormat:@"%@\n\n%@", when ? [NSDateFormatter localizedStringFromDate:when dateStyle:NSDateFormatterMediumStyle timeStyle:NSDateFormatterShortStyle] : @"", self.testReport] : nil;
        c.detailTextLabel.font = [UIFont monospacedSystemFontOfSize:10 weight:UIFontWeightRegular];
        c.selectionStyle = self.testReport.length ? UITableViewCellSelectionStyleDefault : UITableViewCellSelectionStyleNone;
        return c;
    }
    if (ip.section == 0) {
        c.textLabel.text = @"Share Debug Report";
        c.textLabel.textColor = MSBrand();
        c.textLabel.font = [UIFont systemFontOfSize:17 weight:UIFontWeightSemibold];
        c.imageView.image = [UIImage systemImageNamed:@"square.and.arrow.up"];
        c.imageView.tintColor = MSBrand();
        c.selectionStyle = UITableViewCellSelectionStyleDefault;
        return c;
    }
    if (ip.section == 3) {
        c.textLabel.text = self.lockReport.length ? @"Lock screen report" : @"No lock screen report yet";
        c.detailTextLabel.text = self.lockReport;
        c.detailTextLabel.font = [UIFont monospacedSystemFontOfSize:10 weight:UIFontWeightRegular];
        c.selectionStyle = UITableViewCellSelectionStyleDefault;
        return c;
    }
    if (!self.reports.count) {
        c.textLabel.text = @"Nothing reported yet";
        c.detailTextLabel.text = @"Open Music and use it for a minute first.";
        return c;
    }
    NSArray *r = self.reports[ip.row];
    BOOL ok = [r[1] boolValue];
    c.imageView.image = [UIImage systemImageNamed:ok ? @"checkmark.circle.fill" : @"exclamationmark.triangle.fill"];
    c.imageView.tintColor = ok ? UIColor.systemGreenColor : UIColor.systemOrangeColor;
    c.textLabel.text = r[0];
    c.detailTextLabel.text = r[2];
    return c;
}

- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tv deselectRowAtIndexPath:ip animated:YES];
#if MS_DEV_TOOLS
    if (ip.section == 0 && ip.row == 2) {
        UIAlertController *a = [UIAlertController alertControllerWithTitle:@"Take Screenshots?"
            message:@"Music restarts, presses play and goes through each tab, Now Playing and Reachability by itself (about 30 seconds, don't touch it)." preferredStyle:UIAlertControllerStyleAlert];
        [a addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
        [a addAction:[UIAlertAction actionWithTitle:@"Start" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) { MSShotsStart(); }]];
        [self presentViewController:a animated:YES completion:nil];
        return;
    }
    if (ip.section == 0 && ip.row == 3) {
        NSArray *files = MSShotsFiles();
        if (!files.count) { [MSToast show:@"No screenshots yet" symbol:@"photo"]; return; }
        UIActivityViewController *a = [[UIActivityViewController alloc] initWithActivityItems:files applicationActivities:nil];
        a.popoverPresentationController.sourceView = [tv cellForRowAtIndexPath:ip];
        [self presentViewController:a animated:YES completion:nil];
        return;
    }
#endif
    if (ip.section == 0 && ip.row == 1) { [self askToTest]; return; }
    if (ip.section == 0) { [self shareReport:[tv cellForRowAtIndexPath:ip]]; return; }
    if (ip.section == 1 && self.testReport.length) {
        NSURL *out = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:@"MusicStuff-full-test.txt"]];
        [self.testReport writeToURL:out atomically:YES encoding:NSUTF8StringEncoding error:nil];
        UIActivityViewController *a = [[UIActivityViewController alloc] initWithActivityItems:@[out] applicationActivities:nil];
        a.popoverPresentationController.sourceView = [tv cellForRowAtIndexPath:ip];
        [self presentViewController:a animated:YES completion:nil];
        return;
    }
    if (ip.section == 3 && self.lockReport.length) {
        UIPasteboard.generalPasteboard.string = self.lockReport;
        [MSToast show:@"Report copied" symbol:@"doc.on.doc.fill"];
    }
}

- (void)askToTest {
    if (MSSelfTestState()) return;
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"Test Everything?"
        message:@"Every feature gets turned on, Music restarts and tests itself for about a minute (don't touch it), then your settings are put back exactly as they are now and the report opens. Play a song first for the most complete test."
        preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [a addAction:[UIAlertAction actionWithTitle:@"Start" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) { MSSelfTestStart(); }]];
    [self presentViewController:a animated:YES completion:nil];
}

- (void)shareReport:(UIView *)source {
    NSMutableString *all = [NSMutableString stringWithFormat:@"MusicStuff %@ debug report\n\n", MS_VERSION];
    for (NSString *name in @[@"library", @"opening", @"nowplaying", @"closing", @"last"]) {
        NSURL *u = [MSPrefs musicFileURL:[NSString stringWithFormat:@"debug-%@.txt", name]];
        NSString *t = u ? [NSString stringWithContentsOfURL:u encoding:NSUTF8StringEncoding error:nil] : nil;
        [all appendFormat:@"########## %@ ##########\n%@\n\n", name, t ?: @"(missing: open that screen in Music first)"];
    }
    if (self.lockReport.length) [all appendFormat:@"########## lock screen ##########\n%@\n", self.lockReport];
    NSURL *crash = [MSPrefs musicFileURL:@"crash-latest.txt"];
    NSString *crashText = crash ? [NSString stringWithContentsOfURL:crash encoding:NSUTF8StringEncoding error:nil] : nil;
    [all appendFormat:@"########## last Music crash ##########\n%@\n", crashText.length ? crashText : @"(none in the last 6 hours)"];
    if (self.testReport.length) [all appendFormat:@"########## last full test ##########\n%@\n", self.testReport];
    NSURL *out = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:@"MusicStuff-debug.txt"]];
    [all writeToURL:out atomically:YES encoding:NSUTF8StringEncoding error:nil];
    UIActivityViewController *a = [[UIActivityViewController alloc] initWithActivityItems:@[out] applicationActivities:nil];
    a.popoverPresentationController.sourceView = source;
    [self presentViewController:a animated:YES completion:nil];
}

@end

#pragma mark - Stats dashboard

@interface MSBarChart : UIView
@property (nonatomic, copy) NSArray<NSNumber *> *values;   // minutes per day, oldest first
@property (nonatomic, copy) NSArray<NSString *> *labels;
@property (nonatomic, strong) UIColor *color;
@end
@implementation MSBarChart
- (void)setValues:(NSArray<NSNumber *> *)v { _values = [v copy]; [self setNeedsDisplay]; }
- (void)drawRect:(CGRect)rect {
    NSUInteger n = self.values.count;
    if (!n) return;
    double mx = 1;
    for (NSNumber *x in self.values) mx = MAX(mx, x.doubleValue);
    CGFloat labelH = 18, topPad = 18, gap = 10;
    CGFloat w = (self.bounds.size.width - gap * (n - 1)) / n;
    CGFloat H = self.bounds.size.height - labelH - topPad;
    NSDictionary *lab = @{NSFontAttributeName: [UIFont systemFontOfSize:11 weight:UIFontWeightSemibold], NSForegroundColorAttributeName: UIColor.secondaryLabelColor};
    NSDictionary *val = @{NSFontAttributeName: [UIFont monospacedDigitSystemFontOfSize:10 weight:UIFontWeightBold], NSForegroundColorAttributeName: UIColor.secondaryLabelColor};
    for (NSUInteger i = 0; i < n; i++) {
        double v = self.values[i].doubleValue;
        CGFloat h = MAX(4, H * v / mx);
        CGRect bar = CGRectMake(i * (w + gap), topPad + H - h, w, h);
        UIBezierPath *p = [UIBezierPath bezierPathWithRoundedRect:bar cornerRadius:MIN(6, w / 2)];
        [(i == n - 1 ? self.color : [self.color colorWithAlphaComponent:0.45]) setFill];
        [p fill];
        if (v > 0) {
            NSString *t = [NSString stringWithFormat:@"%.0f", v];
            CGSize s = [t sizeWithAttributes:val];
            [t drawAtPoint:CGPointMake(CGRectGetMidX(bar) - s.width / 2, CGRectGetMinY(bar) - s.height - 1) withAttributes:val];
        }
        NSString *l = i < self.labels.count ? self.labels[i] : @"";
        CGSize s = [l sizeWithAttributes:lab];
        [l drawAtPoint:CGPointMake(CGRectGetMidX(bar) - s.width / 2, self.bounds.size.height - labelH + 3) withAttributes:lab];
    }
}
@end

@interface MSStatsDashboardController ()
@property (nonatomic, strong) UIScrollView *scroll;
@property (nonatomic, strong) UIStackView *stack;
@property (nonatomic, strong) UISegmentedControl *range;
@property (nonatomic, strong) NSArray *allPlays;
@end

@implementation MSStatsDashboardController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Listening Stats";
    self.view.backgroundColor = UIColor.systemGroupedBackgroundColor;
    self.scroll = [UIScrollView new];
    self.scroll.alwaysBounceVertical = YES;
    self.scroll.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:self.scroll];
    self.stack = [UIStackView new];
    self.stack.axis = UILayoutConstraintAxisVertical;
    self.stack.spacing = 16;
    self.stack.translatesAutoresizingMaskIntoConstraints = NO;
    [self.scroll addSubview:self.stack];
    [NSLayoutConstraint activateConstraints:@[
        [self.scroll.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.scroll.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [self.scroll.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [self.scroll.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
        [self.stack.leadingAnchor constraintEqualToAnchor:self.scroll.frameLayoutGuide.leadingAnchor constant:16],
        [self.stack.trailingAnchor constraintEqualToAnchor:self.scroll.frameLayoutGuide.trailingAnchor constant:-16],
        [self.stack.topAnchor constraintEqualToAnchor:self.scroll.contentLayoutGuide.topAnchor constant:12],
        [self.stack.bottomAnchor constraintEqualToAnchor:self.scroll.contentLayoutGuide.bottomAnchor constant:-30],
    ]];
    self.range = [[UISegmentedControl alloc] initWithItems:@[@"Week", @"Month", @"Year", @"All Time"]];
    self.range.selectedSegmentIndex = 0;
    __weak typeof(self) weakSelf = self;
    [self.range addAction:[UIAction actionWithHandler:^(UIAction *a) { [weakSelf rebuild]; }] forControlEvents:UIControlEventValueChanged];
    self.allPlays = MSLoadPlays();
    [self rebuild];
}

- (UIView *)card:(NSString *)title content:(UIView *)content {
    UIView *card = [UIView new];
    card.backgroundColor = UIColor.secondarySystemGroupedBackgroundColor;
    card.layer.cornerRadius = 22;
    card.layer.cornerCurve = kCACornerCurveContinuous;
    UIStackView *v = [UIStackView new];
    v.axis = UILayoutConstraintAxisVertical;
    v.spacing = 10;
    v.translatesAutoresizingMaskIntoConstraints = NO;
    if (title) {
        UILabel *t = [UILabel new];
        t.text = title.uppercaseString;
        t.font = [UIFont systemFontOfSize:12 weight:UIFontWeightBold];
        t.textColor = UIColor.secondaryLabelColor;
        [v addArrangedSubview:t];
    }
    [v addArrangedSubview:content];
    [card addSubview:v];
    [NSLayoutConstraint activateConstraints:@[
        [v.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:16],
        [v.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-16],
        [v.topAnchor constraintEqualToAnchor:card.topAnchor constant:14],
        [v.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-16],
    ]];
    return card;
}

- (UIView *)bigNumber:(NSString *)value label:(NSString *)label color:(UIColor *)color {
    UILabel *v = [UILabel new];
    v.text = value;
    v.font = [UIFont fontWithDescriptor:[[UIFont systemFontOfSize:26 weight:UIFontWeightHeavy].fontDescriptor fontDescriptorWithDesign:UIFontDescriptorSystemDesignRounded] size:26];
    v.textColor = color;
    v.adjustsFontSizeToFitWidth = YES;
    UILabel *l = [UILabel new];
    l.text = label;
    l.font = [UIFont systemFontOfSize:12 weight:UIFontWeightSemibold];
    l.textColor = UIColor.secondaryLabelColor;
    UIStackView *s = [[UIStackView alloc] initWithArrangedSubviews:@[v, l]];
    s.axis = UILayoutConstraintAxisVertical;
    s.spacing = 2;
    return s;
}

- (UIView *)rankList:(NSArray<NSArray *> *)rows color:(UIColor *)color songs:(BOOL)songs {
    UIStackView *list = [UIStackView new];
    list.axis = UILayoutConstraintAxisVertical;
    list.spacing = 12;
    NSInteger maxCount = [rows.firstObject[1] integerValue] ?: 1;
    [rows enumerateObjectsUsingBlock:^(NSArray *r, NSUInteger i, BOOL *stop) {
        NSArray *parts = [r[0] componentsSeparatedByString:@"\n"];
        UILabel *rank = [UILabel new];
        rank.text = [NSString stringWithFormat:@"%lu", (unsigned long)i + 1];
        rank.font = [UIFont monospacedDigitSystemFontOfSize:15 weight:UIFontWeightHeavy];
        rank.textColor = i < 3 ? color : UIColor.tertiaryLabelColor;
        [rank.widthAnchor constraintEqualToConstant:24].active = YES;
        UILabel *name = [UILabel new];
        name.text = parts[0];
        name.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
        UILabel *sub = [UILabel new];
        sub.text = songs && parts.count > 1 ? [NSString stringWithFormat:@"%@ · %@ plays", parts[1], r[1]]
                                            : [NSString stringWithFormat:@"%@ plays · %@", r[1], MSMinutes([r[2] doubleValue])];
        sub.font = [UIFont systemFontOfSize:12];
        sub.textColor = UIColor.secondaryLabelColor;
        UIView *track = [UIView new];
        track.backgroundColor = [color colorWithAlphaComponent:0.15];
        track.layer.cornerRadius = 2;
        UIView *fill = [UIView new];
        fill.backgroundColor = color;
        fill.layer.cornerRadius = 2;
        fill.translatesAutoresizingMaskIntoConstraints = NO;
        [track addSubview:fill];
        [NSLayoutConstraint activateConstraints:@[
            [track.heightAnchor constraintEqualToConstant:4],
            [fill.leadingAnchor constraintEqualToAnchor:track.leadingAnchor], [fill.topAnchor constraintEqualToAnchor:track.topAnchor],
            [fill.bottomAnchor constraintEqualToAnchor:track.bottomAnchor],
            [fill.widthAnchor constraintEqualToAnchor:track.widthAnchor multiplier:MAX(0.04, (CGFloat)[r[1] integerValue] / maxCount)],
        ]];
        UIStackView *texts = [[UIStackView alloc] initWithArrangedSubviews:@[name, sub, track]];
        texts.axis = UILayoutConstraintAxisVertical;
        texts.spacing = 3;
        UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[rank, texts]];
        row.spacing = 10;
        row.alignment = UIStackViewAlignmentTop;
        [list addArrangedSubview:row];
    }];
    if (!rows.count) {
        UILabel *e = [UILabel new];
        e.text = @"Nothing yet";
        e.textColor = UIColor.secondaryLabelColor;
        [list addArrangedSubview:e];
    }
    return list;
}

- (void)rebuild {
    for (UIView *v in self.stack.arrangedSubviews) { [self.stack removeArrangedSubview:v]; [v removeFromSuperview]; }
    [self.stack addArrangedSubview:self.range];

    NSTimeInterval now = NSDate.date.timeIntervalSince1970;
    NSArray *spans = @[@(7 * 86400), @(30 * 86400), @(365 * 86400), @(now)];
    NSArray *plays = MSPlaysSince(self.allPlays, now - [spans[self.range.selectedSegmentIndex] doubleValue]);
    double secs = 0;
    for (NSDictionary *p in plays) secs += [p[@"secs"] doubleValue];
    NSUInteger artists = [[NSSet setWithArray:[plays valueForKey:@"artist"]] count];
    UIColor *pink = MSHex(@"#FF2D55"), *purple = MSHex(@"#BF5AF2"), *orange = MSHex(@"#FF9F0A");

    // Hero numbers
    UIStackView *nums = [[UIStackView alloc] initWithArrangedSubviews:@[
        [self bigNumber:MSMinutes(secs) label:@"Listening" color:pink],
        [self bigNumber:[NSString stringWithFormat:@"%lu", (unsigned long)plays.count] label:@"Plays" color:purple],
        [self bigNumber:[NSString stringWithFormat:@"%lu", (unsigned long)artists] label:@"Artists" color:orange],
        [self bigNumber:[NSString stringWithFormat:@"%ldd", (long)MSStreakDays(self.allPlays)] label:@"Streak" color:MSHex(@"#30D158")],
    ]];
    nums.distribution = UIStackViewDistributionFillEqually;
    [self.stack addArrangedSubview:[self card:nil content:nums]];

    // Last 7 days
    NSCalendar *cal = NSCalendar.currentCalendar;
    NSDate *today = [cal startOfDayForDate:NSDate.date];
    NSMutableArray *vals = [NSMutableArray array], *labels = [NSMutableArray array];
    NSDateFormatter *f = [NSDateFormatter new];
    f.dateFormat = @"EEEEE";
    for (NSInteger d = 6; d >= 0; d--) {
        NSDate *day = [cal dateByAddingUnit:NSCalendarUnitDay value:-d toDate:today options:0];
        double from = day.timeIntervalSince1970, to = from + 86400, m = 0;
        for (NSDictionary *p in self.allPlays) { double ts = [p[@"ts"] doubleValue]; if (ts >= from && ts < to) m += [p[@"secs"] doubleValue] / 60; }
        [vals addObject:@(round(m))];
        [labels addObject:[f stringFromDate:day]];
    }
    MSBarChart *chart = [MSBarChart new];
    chart.backgroundColor = UIColor.clearColor;
    chart.color = pink;
    chart.labels = labels;
    chart.values = vals;
    [chart.heightAnchor constraintEqualToConstant:150].active = YES;
    [self.stack addArrangedSubview:[self card:@"Minutes, last 7 days" content:chart]];

    [self.stack addArrangedSubview:[self card:@"Top Artists" content:[self rankList:MSTop(plays, @"artist", 5) color:purple songs:NO]]];
    [self.stack addArrangedSubview:[self card:@"Top Songs" content:[self rankList:MSTop(plays, @"title", 8) color:pink songs:YES]]];
    [self.stack addArrangedSubview:[self card:@"Top Albums" content:[self rankList:MSTop(plays, @"album", 5) color:orange songs:NO]]];

    UILabel *foot = [UILabel new];
    foot.text = @"Counted when you listen 30 seconds or more in Music. Stored on this device only.";
    foot.font = [UIFont systemFontOfSize:12];
    foot.textColor = UIColor.secondaryLabelColor;
    foot.numberOfLines = 0;
    foot.textAlignment = NSTextAlignmentCenter;
    [self.stack addArrangedSubview:foot];
}

@end
