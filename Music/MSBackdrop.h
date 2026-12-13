#import <UIKit/UIKit.h>

// A non-interactive background view: gradient, blurred current artwork, or solid theme color.
@interface MSBackdropView : UIView
+ (instancetype)backdropWithMode:(NSString *)mode;   // gradient, artwork, theme; nil = follow prefs.backdrop
@property (nonatomic, copy) NSString *fixedMode;
- (void)reload;
@end

// Installs (or removes) a backdrop at the back of a view. Idempotent.
void MSInstallBackdrop(UIView *host, NSString *mode);
void MSRemoveBackdrop(UIView *host);
