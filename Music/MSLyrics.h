#import <UIKit/UIKit.h>
#import <MediaPlayer/MediaPlayer.h>

// Lyrics that are already stored with the user's own songs:
//   1. ID3 SYLT frame (synchronized lyrics) in the file
//   2. ID3 USLT / iTunes ©lyr tag in the file — parsed as LRC if it has [mm:ss.xx] timestamps
//   3. The lyrics field in the music library (copied over by iTunes/Finder sync)
// Nothing is fetched from the internet.

@interface MSLyricLine : NSObject
@property (nonatomic) double time;          // seconds; < 0 for unsynced lyrics
@property (nonatomic, copy) NSString *text;
@end

@interface MSLyrics : NSObject
+ (void)loadForItem:(MPMediaItem *)item completion:(void (^)(NSArray<MSLyricLine *> *lines, BOOL synced, NSString *source))completion;
+ (NSArray<MSLyricLine *> *)parseLRC:(NSString *)text synced:(BOOL *)synced;
+ (NSArray<MSLyricLine *> *)parseSYLT:(NSData *)data;
@end

@interface MSLyricsViewController : UIViewController
@property (nonatomic, copy) void (^onDismiss)(void);
- (instancetype)initWithLines:(NSArray<MSLyricLine *> *)lines synced:(BOOL)synced title:(NSString *)title artist:(NSString *)artist;
+ (void)showLines:(NSArray<MSLyricLine *> *)lines synced:(BOOL)synced title:(NSString *)title artist:(NSString *)artist;
@end

// One lyrics lookup per song, started when the song changes (not when the button is tapped), and
// remembered: reopening lyrics or replaying a song never searches again. Also hands synced lyrics
// to SpringBoard for the lock screen line.
typedef NS_ENUM(NSInteger, MSLyricsState) { MSLyricsIdle, MSLyricsLoading, MSLyricsReady, MSLyricsNone };
extern NSString *const MSLyricsStoreChanged;   // posted on the main thread whenever the state below changes

@interface MSLyricsStore : NSObject
+ (instancetype)shared;
+ (void)start;
@property (nonatomic, readonly, copy) NSString *trackKey;   // the song these lyrics belong to
@property (nonatomic, readonly) MSLyricsState state;
@property (nonatomic, readonly, copy) NSArray<MSLyricLine *> *lines;
@property (nonatomic, readonly) BOOL synced;
@property (nonatomic, readonly, copy) NSString *source;
- (void)songChanged;   // re-check what's playing now
- (void)loadNowWithTitle:(NSString *)title artist:(NSString *)artist;   // if nothing was tried yet (hints may be nil)
@end

// Lyrics inside Now Playing, in place of the cover (styled like Music's own lyrics view).
@interface MSLyricsPanel : UIView
+ (void)showLines:(NSArray<MSLyricLine *> *)lines synced:(BOOL)synced inRoot:(UIView *)root;
+ (BOOL)isShowing;
+ (void)dismiss;
+ (NSString *)pendingReopenKey;
+ (void)clearPendingReopen;
@end
