#import <UIKit/UIKit.h>
#import <MediaPlayer/MediaPlayer.h>

#define MS_TRACK_CHANGED @"MSTrackDidChangeNotification"

// Adds overlays and gestures to Apple Music's full-screen player.
@interface MSNowPlaying : NSObject <UIGestureRecognizerDelegate>
+ (void)setup;                                      // global player observers (call once)
+ (void)attachToController:(UIViewController *)vc;  // idempotent
+ (BOOL)isNowPlayingController:(UIViewController *)vc;
+ (void)scanControlsInView:(UIView *)root;          // hide buttons, add seek gestures
+ (void)saveModes;
+ (void)restoreModes;
+ (UIImage *)currentArtwork;
+ (void)layoutTickForController:(UIViewController *)vc;
+ (void)setSpeed:(float)speed;
+ (double)currentElapsed;
+ (void)seekTo:(double)seconds;
+ (MPMediaItem *)currentLibraryItem;        // nil if the song isn't in the library
+ (NSString *)currentTrackKey;               // title|artist|album (same format SpringBoard builds)
+ (NSDictionary *)currentSong;
+ (NSDictionary *)currentSongLookingAtScreen:(BOOL)screen;   // NO: skip the (slower) on-screen fallback              // title, artist, album, duration (any may be missing)
+ (BOOL)skip:(int)direction;                // 1 = next, -1 = previous/restart (debounced)  // NO if a skip just happened
+ (void)startSleepTimer:(NSTimeInterval)secs;
+ (void)sleepAtEndOfSong;
+ (void)cancelSleep;
@end

extern float gMSSpeed;          // 1.0 = normal
extern NSHashTable *gMSPlayers; // AVPlayers seen in Music (weak)
