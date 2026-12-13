#import <UIKit/UIKit.h>

// Records what you listen to in Music (locally, inside Music's own container) and summarizes it.
// A play counts once you've listened 30 seconds, or half the song if it is shorter than a minute.
@interface MSStats : NSObject
+ (instancetype)shared;
- (void)nowPlayingInfoChanged:(NSDictionary *)info;   // raw MediaRemote dictionary (nil = nothing playing)
- (void)flush;                                        // finish the current play, e.g. on app exit
- (NSArray<NSDictionary *> *)playsSince:(NSDate *)date;
- (void)clear;
@end

#import "MSSettingsUI.h"
#define MSStatsViewController MSStatsDashboardController
