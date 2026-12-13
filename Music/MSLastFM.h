#import <UIKit/UIKit.h>

// Last.fm scrobbling through the official API (https://www.last.fm/api).
// Sign-in uses Last.fm's web authentication: the user approves MusicStuff on last.fm in a Safari
// window, so the tweak never handles their password. Only the resulting session key is stored.
@interface MSLastFM : NSObject
+ (instancetype)shared;
- (void)updateTitle:(NSString *)title artist:(NSString *)artist album:(NSString *)album
           duration:(double)duration playing:(BOOL)playing;
- (void)flush;   // send queued scrobbles now
- (void)connectFrom:(UIViewController *)vc completion:(void (^)(void))completion;
- (void)disconnect;
- (NSString *)statusText;
@end
