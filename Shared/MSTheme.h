#import <UIKit/UIKit.h>

@interface MSTheme : NSObject
+ (instancetype)current;
- (void)rebuild;                 // re-read prefs

@property (nonatomic, readonly) BOOL hasPalette;   // a non-default theme is selected
@property (nonatomic, readonly) BOOL isDark;
@property (nonatomic, readonly, strong) UIColor *accent;
@property (nonatomic, readonly, strong) UIColor *background;
@property (nonatomic, readonly, strong) UIColor *secondaryBackground;
@property (nonatomic, readonly, strong) UIColor *tertiaryBackground;
@property (nonatomic, readonly, strong) UIColor *text;
@property (nonatomic, readonly, strong) UIColor *secondaryText;
@property (nonatomic, readonly, strong) UIColor *tertiaryText;
@property (nonatomic, readonly, strong) UIColor *separator;

// Set from the current track's artwork when "adaptive accent" is on.
@property (nonatomic, strong) UIColor *artworkAccent;

// Accent to actually use: artwork > theme > nil (leave Apple's).
- (UIColor *)effectiveAccent;

- (UIFont *)styledFont:(UIFont *)font;   // applies rounded/serif/mono design
- (void)applyToAllWindows;
- (void)applyToWindow:(UIWindow *)window;
- (void)applyAppearanceProxies;          // nav/tab bar backgrounds, title fonts

// Backgrounds (gradient / artwork behind the whole app)
@property (nonatomic, readonly) BOOL backdropActive;
@property (nonatomic, readonly) BOOL isDynamic;            // "Dynamic" theme: artwork behind everything
- (NSString *)backdropMode;                                  // none, gradient, artwork (Dynamic forces artwork)
- (NSArray<UIColor *> *)gradientColors;
+ (NSDictionary<NSString *, NSArray<NSString *> *> *)gradientPresets;
- (UIColor *)blend:(UIColor *)a with:(UIColor *)b amount:(CGFloat)t;

+ (UIColor *)colorFromHex:(NSString *)hex;
+ (UIColor *)dominantColorForImage:(UIImage *)image;
@end
