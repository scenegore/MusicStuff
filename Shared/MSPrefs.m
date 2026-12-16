#import "MSPrefs.h"

const void *kMSForceHiddenKey = &kMSForceHiddenKey;

@interface MSPrefs ()
@property (atomic, copy) NSDictionary *store;
@end

@implementation MSPrefs

@dynamic enabled, theme, customAccent, customBackground, customSecondary, customText, customIsDark, adaptiveAccent, overrideOtherTweaks, fontDesign, boldTitles, artworkRadius, hideSeparators, clearNavBar, backdrop, gradientPreset, gradientColor1, gradientColor2, gradientColor3, gradientDirection, backdropDim, pillTabBar, pillSelection, miniPlayerStyle, glassLook, glassThemeTint, hideTabBar, hideListenNow, hideBrowse, hideRadio, hideSearch, iconOnlyTabs, startTab, gridColumns, recentlyAddedColumns, hideRecentlyAdded, hideAccountButton, hideUpsells, hideExplicit, hideAirPlay, hideLyricsButton, hideQueueButton, npGlass, npAnimatedBackground, npCoverShape, hideVolumeSlider, speedButton, sleepTimer, showAudioInfo, copyInfoGesture, swipeArtwork, doubleTapLike, haptics, miniPlayerGestures, seekLongPress, seekInterval, rememberModes, lyricsEnabled, lyricsOnline, lyricsKeepAwake, lyricsSize, lsGlassPlayer, lsSwipeTitle, lsNoBigArt, lsHideAirPlay, lsHideVolume, lsHideRouteLabel, lsArtworkBackground, lsLyrics, lsLyricsSize, lsLyricsPosition, nuEnabled, nuLockScreen, nuControlCenter, nuDynamicIsland, nuMusic, nuPodcasts, nuSpotify, nuYouTube, nuYouTubeMusic, nuSoundCloud, lsArtworkStyle, lsArtworkBlurAmount, lsArtworkDim, importButton, editSongInfo, smartShuffle, statsEnabled, lastfmEnabled, lastfmNowPlaying, lastfmApiKey, lastfmSecret, lastfmSession, lastfmUser;

+ (instancetype)shared {
    static MSPrefs *s;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [MSPrefs new]; [s reload]; });
    return s;
}

+ (NSDictionary *)defaults {
    static NSDictionary *d;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        d = @{
            @"enabled": @YES,
            // Appearance
            @"theme": @"default", @"customAccent": @"#FF375F", @"customBackground": @"#000000",
            @"customSecondary": @"#111111", @"customText": @"#FFFFFF", @"customIsDark": @YES,
            @"adaptiveAccent": @NO, @"overrideOtherTweaks": @YES, @"fontDesign": @"default", @"boldTitles": @NO,
            @"artworkRadius": @0, @"hideSeparators": @NO, @"clearNavBar": @YES,
            @"backdrop": @"none", @"gradientPreset": @"aurora", @"gradientColor1": @"#1A1A40", @"gradientColor2": @"#7A0BC0",
            @"gradientColor3": @"", @"gradientDirection": @"diagonal", @"backdropDim": @30,
            // Tab bar & layout
            @"pillTabBar": @YES, @"pillSelection": @YES, @"miniPlayerStyle": @"circle", @"glassLook": @"frosted", @"glassThemeTint": @YES,
            @"hideTabBar": @NO, @"hideListenNow": @NO, @"hideBrowse": @NO, @"hideRadio": @NO, @"hideSearch": @NO,
            @"iconOnlyTabs": @NO, @"startTab": @"default", @"gridColumns": @"default", @"recentlyAddedColumns": @"default",
            @"hideRecentlyAdded": @NO, @"hideAccountButton": @NO,
            @"hideUpsells": @YES, @"hideExplicit": @NO, @"hideAirPlay": @NO, @"hideLyricsButton": @NO, @"hideQueueButton": @NO,
            // Now Playing
            @"npGlass": @YES, @"npAnimatedBackground": @YES, @"npCoverShape": @"default", @"hideVolumeSlider": @NO,
            @"speedButton": @YES, @"sleepTimer": @YES, @"showAudioInfo": @YES, @"copyInfoGesture": @YES,
            @"swipeArtwork": @YES, @"doubleTapLike": @NO, @"haptics": @YES, @"miniPlayerGestures": @YES,
            // Playback
            @"seekLongPress": @YES, @"seekInterval": @15, @"rememberModes": @NO,
            // Lyrics
            @"lyricsEnabled": @YES, @"lyricsOnline": @YES, @"lyricsKeepAwake": @NO, @"lyricsSize": @"medium",
            // Lock screen
            @"lsGlassPlayer": @YES, @"lsSwipeTitle": @YES, @"lsNoBigArt": @NO, @"lsHideAirPlay": @NO, @"lsHideVolume": @YES,
            @"lsHideRouteLabel": @NO, @"lsArtworkBackground": @NO, @"lsLyrics": @YES, @"nuEnabled": @YES, @"nuLockScreen": @YES, @"nuControlCenter": @YES, @"nuDynamicIsland": @YES, @"nuMusic": @YES, @"nuPodcasts": @YES, @"nuSpotify": @YES, @"nuYouTube": @YES, @"nuYouTubeMusic": @YES, @"nuSoundCloud": @YES, @"lsLyricsSize": @20, @"lsLyricsPosition": @0, @"lsArtworkStyle": @"blur",
            @"lsArtworkBlurAmount": @10, @"lsArtworkDim": @25,
            @"lsLayout": @"standard", @"lsHideTimes": @NO, @"lsHideProgress": @NO, @"lsHideViz": @NO, @"lsHideHeadphones": @NO, @"lsHidePrev": @NO, @"lsHideNext": @NO, @"lsHideControls": @NO, @"lsTransparent": @NO,
            // Library
            @"importButton": @YES, @"editSongInfo": @YES, @"smartShuffle": @YES, @"statsEnabled": @YES,
            // Last.fm
            @"lastfmEnabled": @NO, @"lastfmNowPlaying": @YES, @"lastfmApiKey": @"", @"lastfmSecret": @"",
            @"lastfmSession": @"", @"lastfmUser": @"",
            // Discord
            @"discordEnabled": @NO, @"discordToken": @"", @"discordUser": @"", @"discordArtwork": @YES, @"discordAppId": @"",
            // Reachability player
            @"reachPlayer": @NO, @"reachLayout": @"side", @"reachBackground": @"artwork", @"reachArtSize": @120, @"reachFontScale": @100, @"reachHideAlbum": @NO, @"reachHideArrow": @NO, @"reachHeight": @0, @"reachKeepOpen": @0,
        };
    });
    return d;
}

#pragma mark - Generated getters

// Clamped ranges for numeric settings.
static double MSClamp(NSString *key, double v) {
    static NSDictionary<NSString *, NSArray *> *ranges;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        ranges = @{@"artworkRadius": @[@0, @50], @"backdropDim": @[@0, @80], @"seekInterval": @[@1, @120],
                   @"lsArtworkBlurAmount": @[@0, @30], @"lsArtworkDim": @[@0, @80]};
    });
    NSArray *r = ranges[key];
    return r ? MIN(MAX(v, [r[0] doubleValue]), [r[1] doubleValue]) : v;
}

static BOOL MSGetBool(MSPrefs *self, SEL _cmd) {
    NSString *key = NSStringFromSelector(_cmd);
    if (![key isEqualToString:@"enabled"] && ![key isEqualToString:@"customIsDark"] && ![self boolForKey:@"enabled"]) return NO;
    return [self boolForKey:key];
}
static double MSGetDouble(MSPrefs *self, SEL _cmd) {
    NSString *key = NSStringFromSelector(_cmd);
    return MSClamp(key, [self doubleForKey:key]);
}
static NSString *MSGetString(MSPrefs *self, SEL _cmd) {
    return [[self stringForKey:NSStringFromSelector(_cmd)] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] ?: @"";
}

+ (BOOL)resolveInstanceMethod:(SEL)sel {
    objc_property_t prop = class_getProperty(self, sel_getName(sel));
    if (prop && [self defaults][NSStringFromSelector(sel)]) {
        char *type = property_copyAttributeValue(prop, "T");
        BOOL added = NO;
        if (type) {
            if (type[0] == 'B' || type[0] == 'c') added = class_addMethod(self, sel, (IMP)MSGetBool, "B@:");
            else if (type[0] == 'd') added = class_addMethod(self, sel, (IMP)MSGetDouble, "d@:");
            else if (type[0] == '@') added = class_addMethod(self, sel, (IMP)MSGetString, "@@:");
            free(type);
        }
        if (added) return YES;
    }
    return [super resolveInstanceMethod:sel];
}

#pragma mark - Storage

+ (NSString *)sharedPath { return MSJBPath(@"/var/mobile/Library/MusicStuff/prefs.plist"); }

+ (NSURL *)musicContainerURL {
    static NSURL *url;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        if (MSIsProcess(MS_MUSIC_BUNDLE)) { url = [NSURL fileURLWithPath:NSHomeDirectory()]; return; }
        Class proxyClass = NSClassFromString(@"LSApplicationProxy");
        SEL make = NSSelectorFromString(@"applicationProxyForIdentifier:");
        if (![proxyClass respondsToSelector:make]) return;
        id proxy = ((id (*)(id, SEL, id))objc_msgSend)(proxyClass, make, MS_MUSIC_BUNDLE);
        @try { url = [proxy valueForKey:@"dataContainerURL"]; } @catch (__unused NSException *e) {}
    });
    return url;
}

+ (NSURL *)musicFileURL:(NSString *)name {
    NSURL *c = [self musicContainerURL];
    return c ? [[c URLByAppendingPathComponent:@"Library/MusicStuff"] URLByAppendingPathComponent:name] : nil;
}

+ (NSURL *)dataFileURL:(NSString *)name {
    NSURL *dir = [NSURL fileURLWithPath:[NSHomeDirectory() stringByAppendingPathComponent:@"Library/MusicStuff"]];
    [NSFileManager.defaultManager createDirectoryAtURL:dir withIntermediateDirectories:YES attributes:nil error:nil];
    return [dir URLByAppendingPathComponent:name];
}

static NSDictionary *MSRead(NSString *path) {
    if (!path) return nil;
    NSDictionary *d = [NSDictionary dictionaryWithContentsOfFile:path];
    return [d isKindOfClass:NSDictionary.class] ? d : nil;
}

// 1.x stored settings in cfprefsd (Dopamine redirects it to this file): import once.
static NSDictionary *MSLegacyValues(void) {
    return MSRead(MSJBPath(@"/var/mobile/Library/Preferences/com.musicstuff.prefs.plist"));
}

- (void)reload {
    NSDictionary *shared = MSRead([MSPrefs sharedPath]);
    NSDictionary *mirror = MSRead([MSPrefs musicFileURL:@"prefs.plist"].path);
    double a = [shared[@"_writtenAt"] doubleValue], b = [mirror[@"_writtenAt"] doubleValue];
    NSDictionary *stored = (mirror && (!shared || b > a)) ? mirror : shared;
    BOOL imported = NO;
    if (!stored && !MSIsProcess(MS_MUSIC_BUNDLE)) { stored = MSLegacyValues(); imported = stored != nil; }

    NSMutableDictionary *v = [[MSPrefs defaults] mutableCopy];
    for (NSString *k in stored) if (v[k]) v[k] = stored[k];
    if ([v[@"theme"] isEqual:@"amoled"]) v[@"theme"] = @"oled";
    self.store = v;

    // Settings/SpringBoard: carry changes made inside Music over to the shared copy, and import 1.x settings.
    if (!MSIsProcess(MS_MUSIC_BUNDLE) && ((mirror && b > a + 0.5) || imported)) [self writeAll:v];
}

- (NSDictionary *)allValues { return self.store; }
- (id)objectForKey:(NSString *)key { return self.store[key]; }
- (BOOL)boolForKey:(NSString *)key { id o = self.store[key]; return [o respondsToSelector:@selector(boolValue)] && [o boolValue]; }
- (double)doubleForKey:(NSString *)key { id o = self.store[key]; return [o respondsToSelector:@selector(doubleValue)] ? [o doubleValue] : 0; }
- (NSString *)stringForKey:(NSString *)key {
    id o = self.store[key];
    if ([o isKindOfClass:NSString.class]) return o;
    return [o respondsToSelector:@selector(stringValue)] ? [o stringValue] : nil;
}

- (void)writeAll:(NSDictionary *)values {
    NSMutableDictionary *out = [NSMutableDictionary dictionary];
    NSDictionary *defs = [MSPrefs defaults];
    for (NSString *k in values) if (defs[k]) out[k] = values[k];
    out[@"_writtenAt"] = @(NSDate.date.timeIntervalSince1970);
    out[@"_version"] = MS_VERSION;

    NSMutableArray<NSString *> *paths = [NSMutableArray array];
    NSURL *mirror = [MSPrefs musicFileURL:@"prefs.plist"];
    if (mirror) [paths addObject:mirror.path];
    if (!MSIsProcess(MS_MUSIC_BUNDLE)) [paths addObject:[MSPrefs sharedPath]];
    for (NSString *p in paths) {
        [NSFileManager.defaultManager createDirectoryAtPath:p.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
        [out writeToFile:p atomically:YES];
    }
}

- (void)setObject:(id)value forKey:(NSString *)key {
    if (!key) return;
    [self setValues:@{key: value ?: [MSPrefs defaults][key] ?: @""}];
}

- (void)setValues:(NSDictionary *)values {
    NSMutableDictionary *v = [self.store mutableCopy];
    [v addEntriesFromDictionary:values];
    self.store = v;
    [self writeAll:v];
    notify_post(MS_PREFS_CHANGED);
}

- (void)resetAll {
    NSMutableDictionary *v = [[MSPrefs defaults] mutableCopy];
    // Keep the Last.fm sign-in: re-authorizing is a chore.
    for (NSString *k in @[@"lastfmApiKey", @"lastfmSecret", @"lastfmSession", @"lastfmUser"]) v[k] = self.store[k] ?: v[k];
    self.store = v;
    [self writeAll:v];
    notify_post(MS_PREFS_CHANGED);
}

@end
