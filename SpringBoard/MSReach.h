// Reachability player: the song that's playing, with controls, in the space Reachability opens at
// the top of the screen.

#import <Foundation/Foundation.h>

void MSReachInit(void);                          // installs the hooks (SpringBoard only)
void MSReachNowPlaying(NSDictionary *info);      // MediaRemote now playing info, on every change
void MSReachPrefsChanged(void);
BOOL MSReachWorking(void);                       // on and its hooks are in
NSString *MSReachStatusLine(void);
void MSReachForce(BOOL on);                      // screenshots: show it even when switched off
void MSReachToggle(void);                        // open / close Reachability

// Set by SpringBoard.m: asks MediaRemote for the current song again.
extern void (*MSReachFetchInfo)(void);
