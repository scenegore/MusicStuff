// Testing-only screenshot tool (builds with MS_DEV_TOOLS=1; release builds leave it out).
// Music walks its screens and asks SpringBoard to capture the whole screen at each one; SpringBoard
// also opens Reachability for one, and takes the lock screen the next time it's shown with music.
// The pictures land in Music's folder (Library/MusicStuff/shots) and Feature Check shares them.
#import <Foundation/Foundation.h>

#define MS_SHOT_NOTIFY "com.musicstuff/shot"   // state = code below

enum { MSShotTab = 1 /* 1-9: tab index + 1 */, MSShotNowPlaying = 10, MSShotLyrics = 11, MSShotReach = 20, MSShotArmLock = 30, MSShotPlay = 40 };

static inline NSString *MSShotName(uint64_t code) {
    if (code >= MSShotTab && code < 10) return [NSString stringWithFormat:@"tab-%llu", code];
    switch (code) {
        case MSShotNowPlaying: return @"now-playing";
        case MSShotLyrics: return @"lyrics";
        case MSShotReach: return @"reachability";
        default: return [NSString stringWithFormat:@"shot-%llu", code];
    }
}
