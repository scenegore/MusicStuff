// MusicStuff's settings screens (Settings app page and the in-app sheet share them).
#pragma once
#import "MSPrefs.h"
#import "MSGlass.h"
#import "MSSchema.h"

typedef NS_ENUM(NSInteger, MSSettingsHost) {
    MSSettingsHostSettingsApp,   // Preferences.app: restart = SpringBoard kills + reopens Music in the background
    MSSettingsHostMusic,         // inside Music: restart = SpringBoard reopens Music, this process exits
};

@interface MSSettingsHomeController : UITableViewController
- (instancetype)initWithHost:(MSSettingsHost)host;
@end

@interface MSSettingsPageController : UITableViewController
- (instancetype)initWithPage:(NSDictionary *)page host:(MSSettingsHost)host;
@end

@interface MSDiagnosticsController : UITableViewController
@end

// Listening stats dashboard; reads Music's plays.json (works from Settings or inside Music).
@interface MSStatsDashboardController : UIViewController
@end

UIColor *MSHex(NSString *hex);
void MSSettingsRestartMusic(MSSettingsHost host);
// Hooks for host-specific actions (Last.fm sign-in lives in the target that links MSLastFM).
extern void (*MSSettingsActionHandler)(NSString *action, UIViewController *from, void (^done)(void));
