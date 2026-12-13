#import "MSBackdrop.h"
#import "MSPrefs.h"
#import "MSTheme.h"
#import "MSNowPlaying.h"

@interface MSBackdropView ()
@property (nonatomic, strong) CAGradientLayer *gradient;
@property (nonatomic, strong) UIImageView *artView;
@property (nonatomic, strong) UIVisualEffectView *blur;
@property (nonatomic, strong) UIView *dim;
@end

@implementation MSBackdropView

+ (instancetype)backdropWithMode:(NSString *)mode {
    MSBackdropView *v = [[MSBackdropView alloc] initWithFrame:CGRectZero];
    v.fixedMode = mode;
    [v reload];
    return v;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.userInteractionEnabled = NO;
        self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        self.clipsToBounds = YES;
        self.accessibilityElementsHidden = YES;

        _gradient = [CAGradientLayer layer];
        [self.layer addSublayer:_gradient];

        _artView = [UIImageView new];
        _artView.contentMode = UIViewContentModeScaleAspectFill;
        _artView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [self addSubview:_artView];

        _blur = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemThickMaterialDark]];
        _blur.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [self addSubview:_blur];

        _dim = [UIView new];
        _dim.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [self addSubview:_dim];
        _dim.backgroundColor = UIColor.blackColor;   // set after adding, so the black-override sees it's ours

        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(reload) name:MS_INTERNAL_RELOAD object:nil];
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(artworkChanged) name:MS_TRACK_CHANGED object:nil];
    }
    return self;
}

- (void)dealloc { [NSNotificationCenter.defaultCenter removeObserver:self]; }

- (NSString *)mode { return self.fixedMode ?: [MSTheme current].backdropMode; }

- (void)layoutSubviews {
    [super layoutSubviews];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.gradient.frame = self.bounds;
    [CATransaction commit];
}

- (void)reload {
    NSString *mode = [self mode];
    MSTheme *t = [MSTheme current];
    BOOL artwork = [mode isEqualToString:@"artwork"];
    BOOL gradient = [mode isEqualToString:@"gradient"];

    self.artView.hidden = self.blur.hidden = !artwork;
    self.gradient.hidden = artwork;

    if (gradient || artwork) {
        NSMutableArray *cg = [NSMutableArray array];
        for (UIColor *c in [t gradientColors]) [cg addObject:(id)c.CGColor];
        self.gradient.colors = cg;
        NSString *dir = MSP.gradientDirection;
        if ([dir isEqualToString:@"horizontal"]) { self.gradient.startPoint = CGPointMake(0, 0.5); self.gradient.endPoint = CGPointMake(1, 0.5); }
        else if ([dir isEqualToString:@"vertical"]) { self.gradient.startPoint = CGPointMake(0.5, 0); self.gradient.endPoint = CGPointMake(0.5, 1); }
        else { self.gradient.startPoint = CGPointMake(0, 0); self.gradient.endPoint = CGPointMake(1, 1); }
    } else {
        // solid theme color
        UIColor *bg = t.background ?: UIColor.blackColor;
        self.gradient.colors = @[(id)bg.CGColor, (id)bg.CGColor];
    }
    self.dim.alpha = (gradient || artwork) ? MSP.backdropDim / 100.0 : 0;
    if (artwork) [self artworkChanged];
}

- (void)artworkChanged {
    if (![[self mode] isEqualToString:@"artwork"]) return;
    UIImage *img = [MSNowPlaying currentArtwork];
    if (!img) { self.artView.hidden = YES; self.gradient.hidden = NO; return; }   // fall back to gradient
    self.gradient.hidden = YES;
    self.artView.hidden = NO;
    [UIView transitionWithView:self.artView duration:0.6 options:UIViewAnimationOptionTransitionCrossDissolve
                    animations:^{ self.artView.image = img; } completion:nil];
}

@end

static const NSInteger kBackdropTag = 0x4D5342;

void MSInstallBackdrop(UIView *host, NSString *mode) {
    if (!host) return;
    MSBackdropView *existing = nil;
    if ([host isKindOfClass:UICollectionView.class]) {
        UIView *bv = ((UICollectionView *)host).backgroundView;
        if ([bv isKindOfClass:MSBackdropView.class]) existing = (MSBackdropView *)bv;
        if (!existing) ((UICollectionView *)host).backgroundView = [MSBackdropView backdropWithMode:mode];
        else if (![existing.fixedMode ?: @"" isEqualToString:mode ?: @""]) { existing.fixedMode = mode; [existing reload]; }
        return;
    }
    if ([host isKindOfClass:UITableView.class]) {
        UIView *bv = ((UITableView *)host).backgroundView;
        if ([bv isKindOfClass:MSBackdropView.class]) existing = (MSBackdropView *)bv;
        if (!existing) ((UITableView *)host).backgroundView = [MSBackdropView backdropWithMode:mode];
        else if (![existing.fixedMode ?: @"" isEqualToString:mode ?: @""]) { existing.fixedMode = mode; [existing reload]; }
        return;
    }
    existing = (MSBackdropView *)[host viewWithTag:kBackdropTag];
    if (![existing isKindOfClass:MSBackdropView.class]) existing = nil;
    if (!existing) {
        existing = [MSBackdropView backdropWithMode:mode];
        existing.tag = kBackdropTag;
        existing.frame = host.bounds;
        [host insertSubview:existing atIndex:0];
    } else {
        if (![existing.fixedMode ?: @"" isEqualToString:mode ?: @""]) { existing.fixedMode = mode; [existing reload]; }
        if (host.subviews.firstObject != existing) [host sendSubviewToBack:existing];
        existing.frame = host.bounds;
    }
}

void MSRemoveBackdrop(UIView *host) {
    if ([host isKindOfClass:UICollectionView.class] && [((UICollectionView *)host).backgroundView isKindOfClass:MSBackdropView.class]) {
        ((UICollectionView *)host).backgroundView = nil;
    } else if ([host isKindOfClass:UITableView.class] && [((UITableView *)host).backgroundView isKindOfClass:MSBackdropView.class]) {
        ((UITableView *)host).backgroundView = nil;
    }
    UIView *v = [host viewWithTag:kBackdropTag];
    if ([v isKindOfClass:MSBackdropView.class]) [v removeFromSuperview];
}
