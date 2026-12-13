#import <Foundation/Foundation.h>

// Discord "Listening to Apple Music" status, the way iPresence (github.com/kainograze/iPresence, GPL-2.0)
// does it: a tiny Discord client that signs in with your token over the gateway and sets your activity
// from the now playing info. iPresence runs it in its own daemon fed by a SpringBoard helper; here it
// lives in SpringBoard itself, which is always running and already has the now playing info.
@interface MSDiscord : NSObject
+ (instancetype)shared;
// Called on every now playing change. app = bundle id of the now playing app (only Music is shown).
- (void)nowPlaying:(NSDictionary *)info app:(NSString *)app;
- (void)prefsChanged;
- (NSString *)statusLine;   // for the lock screen report
- (BOOL)isConnected;
@end
