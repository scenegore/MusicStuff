#import <Foundation/Foundation.h>

// Runs the Music side of "Test Everything" if one is in progress (see Shared/MSSelfTest.h).
void MSSelfTestOnLaunch(BOOL guardTripped);

#if MS_DEV_TOOLS
void MSShotsOnLaunch(void);   // takes the testing screenshots if Feature Check asked for them
#endif
