#import "MSTheme.h"
#import "MSPrefs.h"

@interface MSTheme ()
@property (nonatomic, readwrite) BOOL hasPalette;
@property (nonatomic, readwrite) BOOL isDark;
@property (nonatomic, readwrite, strong) UIColor *accent;
@property (nonatomic, readwrite, strong) UIColor *background;
@property (nonatomic, readwrite, strong) UIColor *secondaryBackground;
@property (nonatomic, readwrite, strong) UIColor *tertiaryBackground;
@property (nonatomic, readwrite, strong) UIColor *text;
@property (nonatomic, readwrite, strong) UIColor *secondaryText;
@property (nonatomic, readwrite, strong) UIColor *tertiaryText;
@property (nonatomic, readwrite, strong) UIColor *separator;
@end

@implementation MSTheme

+ (instancetype)current {
    static MSTheme *t;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ t = [MSTheme new]; [t rebuild]; });
    return t;
}

// name: @[accent, background, secondary, text, isDark]
+ (NSDictionary<NSString *, NSArray *> *)presets {
    return @{
        @"amoled":   @[@"#FF375F", @"#000000", @"#0D0D0D", @"#FFFFFF", @YES],
        @"midnight": @[@"#7B93FF", @"#0B1026", @"#161D3D", @"#E6E9FF", @YES],
        @"sakura":   @[@"#E0568A", @"#FFF5F7", @"#FFE3EA", @"#3B1F2B", @NO],
        @"forest":   @[@"#4CC38A", @"#0F1A14", @"#18281F", @"#E3F1E7", @YES],
        @"sunset":   @[@"#FF7A45", @"#1C0F16", @"#2B1820", @"#FFE9E0", @YES],
        @"ocean":    @[@"#0A84FF", @"#EEF6FF", @"#DCEBFF", @"#0B2340", @NO],
        @"lavender": @[@"#B79CFF", @"#17132A", @"#231C3D", @"#EEE8FF", @YES],
        @"crimson":  @[@"#FF3B4E", @"#140608", @"#240C10", @"#FFE5E8", @YES],
        @"mint":     @[@"#2EC4A0", @"#F1FBF8", @"#DDF4EE", @"#10332B", @NO],
        @"mono":     @[@"#FFFFFF", @"#0A0A0A", @"#1A1A1A", @"#F2F2F2", @YES],
        @"vaporwave":@[@"#00E5FF", @"#1B0B2E", @"#2C1248", @"#FFD6F5", @YES],
        @"coffee":   @[@"#D4A373", @"#1C140F", @"#2A1F17", @"#F3E6D8", @YES],
        @"rosegold": @[@"#C9787E", @"#FFF4F1", @"#F7E1DC", @"#3D2326", @NO],
        @"cyber":    @[@"#FCEE0A", @"#0C0C10", @"#18181F", @"#E9F9FF", @YES],
        @"ice":      @[@"#5AC8FA", @"#F2FAFF", @"#E0F1FB", @"#0D2A3A", @NO],
        @"bloodmoon":@[@"#FF5E3A", @"#0E0507", @"#1E0B0E", @"#F7D9D2", @YES],
        @"matcha":   @[@"#8DB255", @"#141A10", @"#1F2818", @"#EAF2DE", @YES],
        @"bubblegum":@[@"#FF5FA2", @"#FFF0F7", @"#FFDCEB", @"#4A1230", @NO],
    };
}

// name: @[color, color, (color)]
+ (NSDictionary<NSString *, NSArray<NSString *> *> *)gradientPresets {
    return @{
        @"aurora":   @[@"#0F2027", @"#203A43", @"#2C5364"],
        @"dusk":     @[@"#2B1055", @"#7597DE"],
        @"ember":    @[@"#200122", @"#6F0000"],
        @"neon":     @[@"#12005E", @"#8E2DE2", @"#FF0080"],
        @"peach":    @[@"#FF0844", @"#FFB199"],
        @"lagoon":   @[@"#0B486B", @"#1B8A8A", @"#3CD3AD"],
        @"candy":    @[@"#A6C1EE", @"#FBC2EB"],
        @"forest":   @[@"#0B3D20", @"#1E5631", @"#4C9A2A"],
        @"midnight": @[@"#000000", @"#141E30", @"#243B55"],
        @"sunrise":  @[@"#F83600", @"#F9D423"],
        @"mono":     @[@"#000000", @"#434343"],
    };
}

- (NSArray<UIColor *> *)gradientColors {
    MSPrefs *p = MSP;
    NSArray<NSString *> *hex = nil;
    if ([p.gradientPreset isEqualToString:@"custom"]) {
        NSMutableArray *h = [NSMutableArray array];
        for (NSString *s in @[p.gradientColor1 ?: @"", p.gradientColor2 ?: @"", p.gradientColor3 ?: @""]) if (s.length) [h addObject:s];
        hex = h;
    } else if ([p.gradientPreset isEqualToString:@"theme"]) {
        if (self.hasPalette) {
            return @[self.background, [self blend:self.background with:self.accent amount:0.35]];
        }
        hex = [MSTheme gradientPresets][@"midnight"];
    } else {
        hex = [MSTheme gradientPresets][p.gradientPreset] ?: [MSTheme gradientPresets][@"aurora"];
    }
    NSMutableArray *out = [NSMutableArray array];
    for (NSString *s in hex) { UIColor *c = [MSTheme colorFromHex:s]; if (c) [out addObject:c]; }
    if (out.count == 1) [out addObject:out.firstObject];
    if (!out.count) return @[UIColor.blackColor, UIColor.darkGrayColor];
    return out;
}

- (BOOL)isDynamic { return MSP.enabled && [MSP.theme isEqualToString:@"dynamic"]; }

// Dynamic theme = blurred artwork of the current song behind the whole app.
- (NSString *)backdropMode { return self.isDynamic ? @"artwork" : MSP.backdrop; }

- (BOOL)backdropActive {
    NSString *b = [self backdropMode];
    return MSP.enabled && ([b isEqualToString:@"gradient"] || [b isEqualToString:@"artwork"]);
}

- (void)rebuild {
    MSPrefs *p = MSP;
    NSString *name = p.enabled ? p.theme : @"default";
    NSArray *def = nil;
    if ([name isEqualToString:@"custom"]) {
        def = @[p.customAccent ?: @"#FF375F", p.customBackground ?: @"#000000",
                p.customSecondary ?: @"#111111", p.customText ?: @"#FFFFFF", @(p.customIsDark)];
    } else if ([name isEqualToString:@"dynamic"]) {
        // light text over dimmed artwork; accent comes from the cover (see effectiveAccent)
        def = @[@"#FFFFFF", @"#000000", @"#1C1C1E", @"#FFFFFF", @YES];
    } else {
        def = [MSTheme presets][name];
    }

    if (!def) {
        self.hasPalette = NO;
        self.accent = self.background = self.secondaryBackground = self.tertiaryBackground = nil;
        self.text = self.secondaryText = self.tertiaryText = self.separator = nil;
        return;
    }

    self.hasPalette = YES;
    self.accent = [MSTheme colorFromHex:def[0]];
    self.background = [MSTheme colorFromHex:def[1]];
    self.secondaryBackground = [MSTheme colorFromHex:def[2]];
    self.text = [MSTheme colorFromHex:def[3]];
    self.isDark = [def[4] boolValue];
    self.tertiaryBackground = [self blend:self.secondaryBackground with:self.text amount:0.06];
    self.secondaryText = [self.text colorWithAlphaComponent:0.62];
    self.tertiaryText = [self.text colorWithAlphaComponent:0.36];
    self.separator = [self.text colorWithAlphaComponent:0.14];
}

- (UIColor *)blend:(UIColor *)a with:(UIColor *)b amount:(CGFloat)t {
    CGFloat r1, g1, b1, a1, r2, g2, b2, a2;
    [a getRed:&r1 green:&g1 blue:&b1 alpha:&a1];
    [b getRed:&r2 green:&g2 blue:&b2 alpha:&a2];
    return [UIColor colorWithRed:r1 + (r2 - r1) * t green:g1 + (g2 - g1) * t blue:b1 + (b2 - b1) * t alpha:1];
}

- (UIColor *)effectiveAccent {
    if ((MSP.adaptiveAccent || self.isDynamic) && self.artworkAccent) return self.artworkAccent;
    return self.hasPalette ? self.accent : nil;
}

#pragma mark - Fonts

- (UIFont *)styledFont:(UIFont *)font {
    if (!font || !MSP.enabled) return font;
    NSString *d = MSP.fontDesign;
    UIFontDescriptorSystemDesign design = nil;
    if ([d isEqualToString:@"rounded"]) design = UIFontDescriptorSystemDesignRounded;
    else if ([d isEqualToString:@"serif"]) design = UIFontDescriptorSystemDesignSerif;
    else if ([d isEqualToString:@"mono"]) design = UIFontDescriptorSystemDesignMonospaced;
    if (!design) return font;
    UIFontDescriptor *desc = [font.fontDescriptor fontDescriptorWithDesign:design];
    return desc ? [UIFont fontWithDescriptor:desc size:font.pointSize] : font;
}

#pragma mark - Applying

- (void)applyToWindow:(UIWindow *)window {
    if (!window) return;
    UIColor *accent = [self effectiveAccent];
    if (accent) window.tintColor = accent;
    if (self.hasPalette) {
        window.overrideUserInterfaceStyle = self.isDark ? UIUserInterfaceStyleDark : UIUserInterfaceStyleLight;
    } else if (self.backdropActive) {
        window.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;   // backgrounds are dimmed, so light text
    }
}

- (void)applyToAllWindows {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *w in ((UIWindowScene *)scene).windows) {
            [self applyToWindow:w];
        }
    }
}

- (void)applyAppearanceProxies {
    MSPrefs *p = MSP;
    if (!p.enabled) return;

    if (self.backdropActive) {
        // See-through bars so the gradient / artwork shows behind them.
        UIColor *text = self.text ?: UIColor.whiteColor;
        UINavigationBarAppearance *nav = [UINavigationBarAppearance new];
        [nav configureWithDefaultBackground];
        nav.backgroundEffect = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemUltraThinMaterialDark];
        nav.backgroundColor = UIColor.clearColor;
        nav.shadowColor = UIColor.clearColor;
        nav.titleTextAttributes = @{NSForegroundColorAttributeName: text};
        nav.largeTitleTextAttributes = p.boldTitles
            ? @{NSForegroundColorAttributeName: text, NSFontAttributeName: [self styledFont:[UIFont systemFontOfSize:36 weight:UIFontWeightHeavy]]}
            : @{NSForegroundColorAttributeName: text};
        UINavigationBar.appearance.standardAppearance = nav;
        UINavigationBar.appearance.compactAppearance = nav;
        UINavigationBarAppearance *edge = [nav copy];
        [edge configureWithTransparentBackground];
        edge.titleTextAttributes = nav.titleTextAttributes;
        edge.largeTitleTextAttributes = nav.largeTitleTextAttributes;
        UINavigationBar.appearance.scrollEdgeAppearance = edge;

        UITabBarAppearance *tab = [UITabBarAppearance new];
        [tab configureWithDefaultBackground];
        tab.backgroundEffect = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemThinMaterialDark];
        tab.shadowColor = UIColor.clearColor;
        UITabBar.appearance.standardAppearance = tab;
        UITabBar.appearance.scrollEdgeAppearance = tab;
        return;
    }

    if (self.hasPalette) {
        UINavigationBarAppearance *nav = [UINavigationBarAppearance new];
        [nav configureWithOpaqueBackground];
        nav.backgroundColor = self.background;
        nav.shadowColor = p.hideSeparators ? UIColor.clearColor : self.separator;
        nav.titleTextAttributes = @{NSForegroundColorAttributeName: self.text};
        nav.largeTitleTextAttributes = @{NSForegroundColorAttributeName: self.text};
        if (p.boldTitles) {
            nav.largeTitleTextAttributes = @{NSForegroundColorAttributeName: self.text,
                                             NSFontAttributeName: [self styledFont:[UIFont systemFontOfSize:36 weight:UIFontWeightHeavy]]};
        }
        UINavigationBar.appearance.standardAppearance = nav;
        UINavigationBar.appearance.compactAppearance = nav;

        UINavigationBarAppearance *scrollEdge = [nav copy];
        [scrollEdge configureWithTransparentBackground];
        scrollEdge.titleTextAttributes = nav.titleTextAttributes;
        scrollEdge.largeTitleTextAttributes = nav.largeTitleTextAttributes;
        UINavigationBar.appearance.scrollEdgeAppearance = scrollEdge;

        UITabBarAppearance *tab = [UITabBarAppearance new];
        [tab configureWithOpaqueBackground];
        tab.backgroundColor = self.secondaryBackground;
        tab.shadowColor = p.hideSeparators ? UIColor.clearColor : self.separator;
        UITabBar.appearance.standardAppearance = tab;
        UITabBar.appearance.scrollEdgeAppearance = tab;
    } else if (p.boldTitles) {
        UINavigationBar.appearance.largeTitleTextAttributes =
            @{NSFontAttributeName: [self styledFont:[UIFont systemFontOfSize:36 weight:UIFontWeightHeavy]]};
    }
}

#pragma mark - Color helpers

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

// Picks the most vivid hue cluster rather than a muddy average, then clamps it so it stays readable as a tint.
+ (UIColor *)dominantColorForImage:(UIImage *)image {
    CGImageRef cg = image.CGImage;
    if (!cg) return nil;
    const size_t W = 24, H = 24;
    uint8_t px[W * H * 4];
    memset(px, 0, sizeof(px));
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(px, W, H, 8, W * 4, cs, kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(cs);
    if (!ctx) return nil;
    CGContextSetInterpolationQuality(ctx, kCGInterpolationMedium);
    CGContextDrawImage(ctx, CGRectMake(0, 0, W, H), cg);
    CGContextRelease(ctx);

    const int BUCKETS = 12;
    double weight[BUCKETS] = {0}, rs[BUCKETS] = {0}, gs[BUCKETS] = {0}, bs[BUCKETS] = {0};
    for (size_t i = 0; i < W * H; i++) {
        CGFloat r = px[i * 4] / 255.0, g = px[i * 4 + 1] / 255.0, b = px[i * 4 + 2] / 255.0;
        UIColor *c = [UIColor colorWithRed:r green:g blue:b alpha:1];
        CGFloat hue, sat, bri, al;
        [c getHue:&hue saturation:&sat brightness:&bri alpha:&al];
        if (bri < 0.15 || sat < 0.12) continue;
        int k = MIN(BUCKETS - 1, (int)(hue * BUCKETS));
        double w = sat * bri;
        weight[k] += w; rs[k] += r * w; gs[k] += g * w; bs[k] += b * w;
    }
    int best = -1;
    for (int k = 0; k < BUCKETS; k++) if (weight[k] > 0 && (best < 0 || weight[k] > weight[best])) best = k;
    if (best < 0) return nil;   // greyscale artwork: keep theme accent

    UIColor *c = [UIColor colorWithRed:rs[best] / weight[best] green:gs[best] / weight[best] blue:bs[best] / weight[best] alpha:1];
    CGFloat hue, sat, bri, al;
    [c getHue:&hue saturation:&sat brightness:&bri alpha:&al];
    return [UIColor colorWithHue:hue saturation:MAX(sat, 0.45) brightness:MIN(MAX(bri, 0.65), 0.95) alpha:1];
}

@end
