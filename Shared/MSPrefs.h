// Settings storage + typed access.
//
// Storage: two copies of one plist, both stamped with "_writtenAt" so the newer one wins:
//   shared   /var/jb/var/mobile/Library/MusicStuff/prefs.plist          (Settings, SpringBoard)
//   mirror   <Music's data container>/Library/MusicStuff/prefs.plist     (Music is sandboxed and reads this one;
//            Settings writes it through Music's container path)
// cfprefsd is never used, so there's no caching lag and no "tap Apply twice".
//
// Every property below is a key in +defaults. Getters are generated at runtime: BOOL getters
// return NO while the tweak is disabled (except `enabled` itself), so a feature check is just MSP.someFeature.
#pragma once
#import "MSCommon.h"

#define MS_DOMAIN @"com.musicstuff.prefs"
#define MS_INTERNAL_RELOAD @"MSPrefsDidReloadNotification"

@interface MSPrefs : NSObject
+ (instancetype)shared;
+ (NSDictionary<NSString *, id> *)defaults;
+ (NSString *)sharedPath;
+ (NSURL *)musicContainerURL;
+ (NSURL *)musicFileURL:(NSString *)name;   // <Music container>/Library/MusicStuff/<name>
+ (NSURL *)dataFileURL:(NSString *)name;    // this process's own MusicStuff folder (Music: same as above)

- (void)reload;
- (NSDictionary *)allValues;
- (id)objectForKey:(NSString *)key;
- (BOOL)boolForKey:(NSString *)key;
- (double)doubleForKey:(NSString *)key;
- (NSString *)stringForKey:(NSString *)key;
- (void)setObject:(id)value forKey:(NSString *)key;   // saves both copies, posts MS_PREFS_CHANGED
- (void)setValues:(NSDictionary *)values;
- (void)resetAll;

@property (nonatomic, readonly) BOOL enabled;

// Appearance
@property (nonatomic, readonly, copy) NSString *theme;
@property (nonatomic, readonly, copy) NSString *customAccent, *customBackground, *customSecondary, *customText;
@property (nonatomic, readonly) BOOL customIsDark;
@property (nonatomic, readonly) BOOL adaptiveAccent;
@property (nonatomic, readonly) BOOL overrideOtherTweaks;
@property (nonatomic, readonly, copy) NSString *fontDesign;
@property (nonatomic, readonly) BOOL boldTitles;
@property (nonatomic, readonly) double artworkRadius;
@property (nonatomic, readonly) BOOL hideSeparators;
@property (nonatomic, readonly) BOOL clearNavBar;
@property (nonatomic, readonly, copy) NSString *backdrop;
@property (nonatomic, readonly, copy) NSString *gradientPreset, *gradientColor1, *gradientColor2, *gradientColor3, *gradientDirection;
@property (nonatomic, readonly) double backdropDim;

// Tab bar & layout (2.0: glass pill)
@property (nonatomic, readonly) BOOL pillTabBar;
@property (nonatomic, readonly) BOOL pillSelection;
@property (nonatomic, readonly, copy) NSString *miniPlayerStyle;
@property (nonatomic, readonly, copy) NSString *glassLook;      // liquid | frosted | solid
@property (nonatomic, readonly) BOOL glassThemeTint;   // circle | card | default
@property (nonatomic, readonly) BOOL hideTabBar;
@property (nonatomic, readonly) BOOL hideListenNow, hideBrowse, hideRadio, hideSearch;
@property (nonatomic, readonly) BOOL iconOnlyTabs;
@property (nonatomic, readonly, copy) NSString *startTab;
@property (nonatomic, readonly, copy) NSString *gridColumns;
@property (nonatomic, readonly, copy) NSString *recentlyAddedColumns;
@property (nonatomic, readonly) BOOL hideRecentlyAdded, hideAccountButton;
@property (nonatomic, readonly) BOOL hideUpsells, hideExplicit, hideAirPlay, hideLyricsButton, hideQueueButton;

// Now Playing
@property (nonatomic, readonly) BOOL npGlass;              // 2.0: glass controls + animated artwork background
@property (nonatomic, readonly) BOOL npAnimatedBackground;
@property (nonatomic, readonly, copy) NSString *npCoverShape;
@property (nonatomic, readonly) BOOL hideVolumeSlider;
@property (nonatomic, readonly) BOOL speedButton, sleepTimer, showAudioInfo, copyInfoGesture;
@property (nonatomic, readonly) BOOL swipeArtwork, doubleTapLike, haptics, miniPlayerGestures;

// Playback
@property (nonatomic, readonly) BOOL seekLongPress;
@property (nonatomic, readonly) double seekInterval;
@property (nonatomic, readonly) BOOL rememberModes;

// Lyrics
@property (nonatomic, readonly) BOOL lyricsEnabled, lyricsOnline, lyricsKeepAwake;
@property (nonatomic, readonly, copy) NSString *lyricsSize;

// Lock screen
@property (nonatomic, readonly) BOOL lsGlassPlayer;        // 2.0
@property (nonatomic, readonly) BOOL lsSwipeTitle, lsNoBigArt, lsHideAirPlay, lsHideVolume, lsHideRouteLabel;
@property (nonatomic, readonly) BOOL lsArtworkBackground;
@property (nonatomic, readonly) BOOL lsLyrics;
@property (nonatomic, readonly) double lsLyricsSize, lsLyricsPosition;   // pt; 0 = just above the lock screen buttons … 100 = middle            // synced lyric line near the bottom of the lock screen
@property (nonatomic, readonly, copy) NSString *lsArtworkStyle;
@property (nonatomic, readonly) double lsArtworkBlurAmount, lsArtworkDim;

// Up Next (NextUp 3, built in)
@property (nonatomic, readonly) BOOL nuEnabled, nuLockScreen, nuControlCenter, nuDynamicIsland, nuMusic, nuPodcasts, nuSpotify, nuYouTube, nuYouTubeMusic, nuSoundCloud;

// Library
@property (nonatomic, readonly) BOOL importButton, editSongInfo, smartShuffle, statsEnabled;

// Last.fm
@property (nonatomic, readonly) BOOL lastfmEnabled, lastfmNowPlaying;
@property (nonatomic, readonly, copy) NSString *lastfmApiKey, *lastfmSecret, *lastfmSession, *lastfmUser;
@end

#define MSP [MSPrefs shared]
static inline BOOL MSOn(void) { return MSP.enabled; }

static inline void MSHaptic(UIImpactFeedbackStyle style) {
    if (!MSP.haptics) return;
    UIImpactFeedbackGenerator *g = [[UIImpactFeedbackGenerator alloc] initWithStyle:style];
    [g impactOccurred];
}
