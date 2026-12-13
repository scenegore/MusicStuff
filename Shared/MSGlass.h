// "Liquid glass" building blocks, approximated with iOS 15/16 APIs:
// a thin blur, a faint tint, a bright specular rim that fades toward the bottom, and a soft shadow.
#pragma once
#import "MSCommon.h"

@interface MSGlassView : UIView
@property (nonatomic, readonly, strong) UIVisualEffectView *blurView;
@property (nonatomic, readonly, strong) UIView *contentView;   // put subviews here
@property (nonatomic) BOOL capsule;                            // corner radius = height / 2
@property (nonatomic) CGFloat cornerRadius;                    // used when capsule == NO
@property (nonatomic, strong) UIColor *tintOverlay;            // optional color wash (e.g. artwork color)
@property (nonatomic) BOOL shadowEnabled;
@property (nonatomic) CGFloat rimStrength;                     // 0–1, default 1
- (instancetype)initWithStyle:(UIBlurEffectStyle)style;

// One look for every glass surface (tab pill, circle, mini player, Now Playing bar, toasts).
//   liquid: blur + top sheen + bright rim (iOS 26)   frosted: blur only   solid: `fill` color, no blur
// `fill`: the theme's card color (used by solid, and as a wash on the others when `tinted`).
+ (void)setGlobalLook:(NSString *)look fill:(UIColor *)fill tinted:(BOOL)tinted;
@end

// A capsule button with an SF Symbol and/or title, used in the Now Playing extras bar and menus.
@interface MSGlassButton : UIButton
+ (instancetype)buttonWithSymbol:(NSString *)symbol title:(NSString *)title;
@end

@interface MSArtColors : NSObject
// Up to 3 vivid, distinct colors from the artwork (most dominant first); nil for greyscale art.
+ (NSArray<UIColor *> *)paletteForImage:(UIImage *)image;
+ (UIColor *)dominantColorForImage:(UIImage *)image;
+ (UIColor *)colorFromHex:(NSString *)hex;
+ (UIColor *)blend:(UIColor *)a with:(UIColor *)b amount:(CGFloat)t;
+ (BOOL)isLight:(UIColor *)c;
@end

@interface MSToast : NSObject
+ (void)show:(NSString *)text symbol:(NSString *)symbol;
+ (UIViewController *)topViewController;
@end
