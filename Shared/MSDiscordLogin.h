#import <UIKit/UIKit.h>

// Loads Discord's own real web login (discord.com) in a web view. The user signs into their own
// account on Discord's actual page — their password only ever goes to Discord — and once Discord's
// web client has loaded, the account token it produces is read out and handed back. Same end result
// as pasting a token, the way iPresence does it. The token is the user's own session token.
@interface MSDiscordLogin : NSObject
// Presents the login over `presenter`. `completion` gets the checked token and the Discord username
// on success, or nil if cancelled.
+ (void)presentFrom:(UIViewController *)presenter completion:(void (^)(NSString *token, NSString *username))completion;
@end
