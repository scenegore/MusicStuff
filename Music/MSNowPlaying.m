#import "MSNowPlaying.h"
#import "MSMediaRemote.h"
#import "MSPrefs.h"
#import "MSTheme.h"
#import "MSToast.h"
#import "MSStats.h"
#import "MSBackdrop.h"
#import "MSLyrics.h"
#import "MSLyricsOnline.h"
#import "MSFeatureCheck.h"
#import "MSLastFM.h"
#import "MSLibraryTools.h"
#import "MSNPGlass.h"
#import <MediaPlayer/MediaPlayer.h>
#import <AVFoundation/AVFoundation.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dlfcn.h>

static NSDictionary *MSSpringBoardSong(void);

// IMPORTANT: never use MPMusicPlayerController.systemMusicPlayer in here.
// Inside the Music app it makes synchronous XPC calls back into Music itself and deadlocks the main thread.
// Everything goes through MediaRemote instead, which is asynchronous.

#pragma mark - MediaRemote (resolved at runtime)

typedef void (*MRGetInfoFn)(dispatch_queue_t, void (^)(CFDictionaryRef));
typedef void (*MRRegisterFn)(dispatch_queue_t);
typedef Boolean (*MRSendCommandFn)(int, CFDictionaryRef);
typedef void (*MRSetElapsedFn)(double);
typedef void (*MRSetIntFn)(int);

enum { kMRPlay = 0, kMRPause = 1, kMRNextTrack = 4, kMRPreviousTrack = 5 };

static MRGetInfoFn MRGetInfo;
static MRRegisterFn MRRegister;
static MRSendCommandFn MRSendCommand;
static MRSetElapsedFn MRSetElapsed;
static MRSetIntFn MRSetShuffle, MRSetRepeat;

static void MRLoad(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        void *h = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_NOW);
        if (!h) return;
        MRGetInfo = (MRGetInfoFn)dlsym(h, "MRMediaRemoteGetNowPlayingInfo");
        MRRegister = (MRRegisterFn)dlsym(h, "MRMediaRemoteRegisterForNowPlayingNotifications");
        MRSendCommand = (MRSendCommandFn)dlsym(h, "MRMediaRemoteSendCommand");
        MRSetElapsed = (MRSetElapsedFn)dlsym(h, "MRMediaRemoteSetElapsedTime");
        MRSetShuffle = (MRSetIntFn)dlsym(h, "MRMediaRemoteSetShuffleMode");
        MRSetRepeat = (MRSetIntFn)dlsym(h, "MRMediaRemoteSetRepeatMode");
    });
}

static void MRCommand(int cmd) { MRLoad(); if (MRSendCommand) MRSendCommand(cmd, NULL); }
static void MRSeek(double t) { MRLoad(); if (MRSetElapsed) MRSetElapsed(MAX(t, 0)); }

#pragma mark - Cached now-playing snapshot (main thread only)

static NSDictionary *gInfo;          // last MediaRemote info dictionary
static NSString *gLastTrackKey;
static MPMediaItem *gLibraryItem;    // matching library item, if the song is in the library

static NSString *MRStr(NSString *k) { id v = gInfo[[@"kMRMediaRemoteNowPlayingInfo" stringByAppendingString:k]]; return [v isKindOfClass:NSString.class] ? v : nil; }
static double MRNum(NSString *k) { id v = gInfo[[@"kMRMediaRemoteNowPlayingInfo" stringByAppendingString:k]]; return [v respondsToSelector:@selector(doubleValue)] ? [v doubleValue] : 0; }
static NSData *MRData(NSString *k) { id v = gInfo[[@"kMRMediaRemoteNowPlayingInfo" stringByAppendingString:k]]; return [v isKindOfClass:NSData.class] ? v : nil; }

static double MSElapsed(void) {
    double elapsed = MRNum(@"ElapsedTime");
    double rate = MRNum(@"PlaybackRate");
    id ts = gInfo[@"kMRMediaRemoteNowPlayingInfoTimestamp"];
    if (rate > 0 && [ts isKindOfClass:NSDate.class]) elapsed += -[(NSDate *)ts timeIntervalSinceNow] * rate;
    return elapsed;
}
static double MSDuration(void) { return MRNum(@"Duration"); }

static NSTimer *gSleepTimer;
static NSDate *gSleepFireDate;
static BOOL gSleepEndOfTrack;
static UIImage *gArtwork;

float gMSSpeed = 1.0f;
NSHashTable *gMSPlayers;

static const void *kAttachedKey = &kAttachedKey;
static const void *kSeekKey = &kSeekKey;
static const void *kHiddenByNPKey = &kHiddenByNPKey;
static const void *kLyricsKey = &kLyricsKey;
static const void *kMusicDisabledKey = &kMusicDisabledKey;
static const void *kBottomRowKey = &kBottomRowKey;   // Music greyed the lyrics button (song has no Apple lyrics)

// Music disables its lyrics button for songs without Apple lyrics, which also blocks our tap.
// Keep it enabled (and remember Music wanted it off) so stored / LRCLIB lyrics can still open.
static void (*orig_mpbutton_setEnabled)(UIControl *, SEL, BOOL);
static void hook_mpbutton_setEnabled(UIControl *self, SEL _cmd, BOOL enabled) {
    if (objc_getAssociatedObject(self, kLyricsKey) && MSP.lyricsEnabled) {
        objc_setAssociatedObject(self, kMusicDisabledKey, enabled ? nil : @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        enabled = YES;
    }
    orig_mpbutton_setEnabled(self, _cmd, enabled);
}

static void (*orig_control_setEnabled)(UIControl *, SEL, BOOL);
static void hook_control_setEnabled(UIControl *self, SEL _cmd, BOOL enabled) {
    if (objc_getAssociatedObject(self, kLyricsKey) && MSP.lyricsEnabled) {
        objc_setAssociatedObject(self, kMusicDisabledKey, enabled ? nil : @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        enabled = YES;
    }
    orig_control_setEnabled(self, _cmd, enabled);
}


@interface MSNowPlaying ()
@property (nonatomic, weak) UIViewController *controller;
@property (nonatomic, strong) UILabel *infoLabel;
@property (nonatomic, strong) UIButton *sleepButton;
@property (nonatomic, strong) UIButton *speedButton;
@property (nonatomic, weak) UIImageView *coverView;
@property (nonatomic) NSInteger coverRetries;
@property (nonatomic) CFAbsoluteTime coverLastMiss;
@property (nonatomic, weak) UIPanGestureRecognizer *artPan;
@property (nonatomic, strong) MSGlassView *glassBar;
@property (nonatomic, weak) UIView *dragView;                 // cover (or its wrapper) being dragged
@property (nonatomic) CGAffineTransform dragBaseTransform;
@property (nonatomic) BOOL dragCommitted;
@property (nonatomic) int pendingDirection;                   // after a skip, until the new song arrives
@property (nonatomic, copy) NSString *pendingTrackKey;
@end

@implementation MSNowPlaying

#pragma mark - Global

+ (void)setup {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        MSHook(UIControl.class, @selector(setEnabled:), (IMP)hook_control_setEnabled, (IMP *)&orig_control_setEnabled);
        Class mp = NSClassFromString(@"MPButton");
        if (mp) MSHook(mp, @selector(setEnabled:), (IMP)hook_mpbutton_setEnabled, (IMP *)&orig_mpbutton_setEnabled);
    });
    [NSNotificationCenter.defaultCenter addObserverForName:MSLyricsStoreChanged object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) {
        [self lyricsStoreChanged];
    }];
    [MSLyricsStore start];
    MRLoad();
    if (MRRegister) MRRegister(dispatch_get_main_queue());
    MSFeatureReport(@"MediaRemote (player control)", MRGetInfo && MRSendCommand, MRGetInfo ? @"Loaded" : @"Not available");
    for (NSString *name in @[@"kMRMediaRemoteNowPlayingInfoDidChangeNotification",
                             @"kMRMediaRemoteNowPlayingApplicationIsPlayingDidChangeNotification"]) {
        [NSNotificationCenter.defaultCenter addObserverForName:name object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) {
            [self fetchInfo];
        }];
    }
    [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationWillResignActiveNotification
                                                    object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) {
        [self saveModes];
        [[MSStats shared] nowPlayingInfoChanged:gInfo];   // bank listening time so far
    }];
    [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationWillTerminateNotification
                                                    object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) {
        [[MSStats shared] flush];
    }];
    [self fetchInfo];
}

+ (UIImage *)currentArtwork { return gArtwork; }
+ (double)currentElapsed {
    if (MRStr(@"Title").length || MRNum(@"ElapsedTime") > 0) return MSElapsed();
    NSDictionary *sb = MSSpringBoardSong();   // SpringBoard's copy of the now playing info
    if (sb) {
        double e = [sb[@"elapsed"] doubleValue], rate = [sb[@"rate"] doubleValue], at = [sb[@"at"] doubleValue];
        if (rate > 0 && at > 0) e += (NSDate.date.timeIntervalSince1970 - at) * rate;
        return e;
    }
    for (AVPlayer *p in gMSPlayers.allObjects) {
        if (p.rate > 0 && p.currentItem) { double t = CMTimeGetSeconds(p.currentTime); return isnan(t) ? 0 : t; }
    }
    return 0;
}
+ (MPMediaItem *)currentLibraryItem { return gLibraryItem; }
+ (NSString *)currentTrackKey { return gLastTrackKey; }
// MediaRemote inside Music often has no title for Music's own song, so try every source in turn:
// MediaRemote, the now playing info center, the system music player, then what Now Playing shows.
// SpringBoard writes what's playing to a small file (and posts com.musicstuff/np-now) because
// MediaRemote inside Music often leaves out Music's own song. Only trusted while fresh-ish and from Music.
static CFAbsoluteTime gSBSongReadAt;
void MSForgetSpringBoardSong(void) { gSBSongReadAt = 0; }
static NSDictionary *MSSpringBoardSong(void) {
    static NSDictionary *cached; CFAbsoluteTime readAt = gSBSongReadAt;
    if (CFAbsoluteTimeGetCurrent() - readAt < 0.5) return cached;
    gSBSongReadAt = CFAbsoluteTimeGetCurrent();
    cached = nil;
    NSDictionary *d = [NSDictionary dictionaryWithContentsOfFile:MSJBPath(@"/var/mobile/Library/MusicStuff/nowplaying.plist")];
    if (![d isKindOfClass:NSDictionary.class] || ![d[@"title"] isKindOfClass:NSString.class]) return nil;
    NSString *app = d[@"app"];
    if ([app isKindOfClass:NSString.class] && app.length && ![app isEqualToString:MS_MUSIC_BUNDLE]) return nil;
    cached = d;
    return d;
}
static UIView *MSFindNowPlayingRoot(void);
static void MSOnScreenTitleArtist(UIView *root, NSString **title, NSString **artist);
+ (NSDictionary *)currentSong { return [self currentSongLookingAtScreen:YES]; }
+ (NSDictionary *)currentSongLookingAtScreen:(BOOL)screen {
    NSString *title = MRStr(@"Title"), *artist = MRStr(@"Artist"), *album = MRStr(@"Album");
    double duration = MSDuration();
    NSString *via = title.length ? @"MediaRemote" : nil;
    if (!title.length) {
        NSDictionary *ic = MPNowPlayingInfoCenter.defaultCenter.nowPlayingInfo;
        if ([ic[MPMediaItemPropertyTitle] length]) {
            title = ic[MPMediaItemPropertyTitle]; artist = artist ?: ic[MPMediaItemPropertyArtist]; album = album ?: ic[MPMediaItemPropertyAlbumTitle];
            if (duration <= 0) duration = [ic[MPMediaItemPropertyPlaybackDuration] doubleValue];
            via = @"info center";
        }
    }
    if (!title.length) {
        NSDictionary *sb = MSSpringBoardSong();
        if ([sb[@"title"] length]) {
            title = sb[@"title"]; artist = artist ?: sb[@"artist"]; album = album ?: sb[@"album"];
            if (duration <= 0) duration = [sb[@"duration"] doubleValue];
            via = @"SpringBoard";
        }
    }
    if (!title.length && screen) {
        UIView *root = MSFindNowPlayingRoot();
        if (root) { MSOnScreenTitleArtist(root, &title, &artist); if (title.length) via = @"screen"; }
    }
    MPMediaItem *item = gLibraryItem;
    if (!artist.length) artist = item.artist;
    if (!album.length) album = item.albumTitle;
    if (duration <= 0) duration = item.playbackDuration;
    NSMutableDictionary *d = [NSMutableDictionary dictionary];
    if (title.length) d[@"title"] = title;
    if (artist.length) d[@"artist"] = artist;
    if (album.length) d[@"album"] = album;
    if (via) d[@"via"] = via;
    d[@"duration"] = @(duration);
    return d;
}

+ (BOOL)skip:(int)direction {
    static CFAbsoluteTime last;
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (now - last < 0.7) return NO;   // one gesture = one skip, even if two recognizers fire
    last = now;
    MSHaptic(UIImpactFeedbackStyleMedium);
    if (direction > 0) MRCommand(kMRNextTrack);
    else if (MSElapsed() > 3) MRSeek(0);   // like the back button: restart unless near the start
    else MRCommand(kMRPreviousTrack);
    return YES;
}

+ (void)sleepAtEndOfSong {
    [self cancelSleep];
    gSleepEndOfTrack = YES;
    [self armEndOfTrack];
    [MSToast show:@"Music will pause after this song" symbol:@"moon.zzz.fill"];
    [NSNotificationCenter.defaultCenter postNotificationName:MS_TRACK_CHANGED object:nil];
}
+ (void)seekTo:(double)seconds { MRSeek(seconds); }

#pragma mark - Lyrics button

// Tapped the native lyrics button: show lyrics stored with the song if there are any,
// otherwise hand the tap back to Music.
// Now Playing's controls view, wherever it is on screen.
static UIView *MSFindNowPlayingRoot(void) {
    for (UIWindow *w in UIApplication.sharedApplication.windows) {
        __block UIView *found = nil;
        MSWalk(w, 5000, ^BOOL(UIView *v) {
            if (found) return NO;
            if ([NSStringFromClass([v.nextResponder class]) containsString:@"NowPlayingControlsViewController"]) { found = v; return NO; }
            return YES;
        });
        if (found.window) return found;
    }
    return nil;
}

+ (void)lyricsTapped:(UITapGestureRecognizer *)tap { [self openLyricsFor:(UIControl *)tap.view]; }

+ (void)lyricsOverlayTapped:(UIButton *)overlay {
    UIControl *button = objc_getAssociatedObject(overlay, kLyricsKey);
    [UIView animateWithDuration:0.1 animations:^{ button.transform = CGAffineTransformMakeScale(0.85, 0.85); } completion:^(BOOL d) {
        [UIView animateWithDuration:0.3 delay:0 usingSpringWithDamping:0.5 initialSpringVelocity:0 options:0 animations:^{ button.transform = CGAffineTransformIdentity; } completion:nil];
    }];
    [self openLyricsFor:button];
}

// Last resort: the title and artist as Now Playing shows them (MPUMarqueeView labels / artist button).
static void MSOnScreenTitleArtist(UIView *root, NSString **title, NSString **artist) {
    NSMutableArray<NSArray *> *found = [NSMutableArray array];   // [y, text]
    MSWalk(root, 1500, ^BOOL(UIView *v) {
        if (![v isKindOfClass:NSClassFromString(@"MPUMarqueeView")]) return YES;
        __block NSString *t = nil;
        MSWalk(v, 20, ^BOOL(UIView *x) {
            if (t) return NO;
            if ([x isKindOfClass:UILabel.class] && ((UILabel *)x).text.length) t = ((UILabel *)x).text;
            else if ([x isKindOfClass:UIButton.class] && [(UIButton *)x titleForState:UIControlStateNormal].length) t = [(UIButton *)x titleForState:UIControlStateNormal];
            return YES;
        });
        if (t) [found addObject:@[@([v convertRect:v.bounds toView:nil].origin.y), t]];
        return NO;
    });
    // Title is the upper line, artist the one below it (tree order isn't screen order).
    [found sortUsingComparator:^NSComparisonResult(NSArray *a, NSArray *b) { return [a[0] compare:b[0]]; }];
    NSMutableArray<NSString *> *texts = [NSMutableArray array];
    for (NSArray *f in found) [texts addObject:f[1]];
    if (texts.count > 0 && !(*title).length) *title = texts[0];
    if (texts.count > 1 && !(*artist).length) {
        NSString *a = texts[1];
        NSRange dash = [a rangeOfString:@" — "];   // "Artist — Album"
        *artist = dash.location != NSNotFound ? [a substringToIndex:dash.location] : a;
    }
}

// Lyrics are looked up once per song by MSLyricsStore (when the song starts). The button only shows
// them; if the lookup is still running, they open as soon as it finishes (if Now Playing is still up).
static __weak UIControl *gLyricsButton;
static NSString *gPendingOpenKey;

static BOOL MSRootVisible(UIView *r) { return r.window && !r.hidden && r.alpha > 0.01 && r.window.alpha > 0.01; }

+ (UIView *)lyricsRootFor:(UIView *)button {
    UIView *root = nil;
    for (UIView *p = button.superview; p; p = p.superview) {
        root = p;
        if ([NSStringFromClass([p.nextResponder class]) containsString:@"ControlsViewController"] || p.bounds.size.height >= 700) break;
    }
    if (MSRootVisible(root) && button.window) return root;
    UIView *r = MSFindNowPlayingRoot();
    return MSRootVisible(r) ? r : nil;
}

+ (void)musicOwnLyrics:(UIControl *)button {
    BOOL musicHasLyrics = button && !objc_getAssociatedObject(button, kMusicDisabledKey);
    if (musicHasLyrics && [button isKindOfClass:UIControl.class]) [button sendActionsForControlEvents:UIControlEventTouchUpInside];
    else [MSToast show:@"No lyrics found for this song" symbol:@"quote.bubble"];
}

// The queue button: rightmost button in the lyrics button's row.
static UIControl *MSQueueButtonNear(UIView *lyrics) {
    UIControl *q = nil;
    for (UIView *sib in lyrics.superview.subviews) {
        if (sib == lyrics || ![sib isKindOfClass:UIControl.class] || [sib.accessibilityIdentifier isEqualToString:@"msoverlay"] || sib.hidden) continue;
        if (!q || sib.frame.origin.x > q.frame.origin.x) q = (UIControl *)sib;
    }
    return q.frame.origin.x > lyrics.frame.origin.x ? q : nil;
}

// Is the queue (Playing Next) up? Then the cover is a small thumbnail at the top.
static BOOL MSQueueShowing(UIView *root, UIControl *queueButton) {
    if (queueButton.selected) return YES;
    __block CGFloat widest = 0;
    MSWalk(root, 1500, ^BOOL(UIView *v) {
        if ([MSClassName(v) containsString:@"nowplayingcontentview"] && !v.hidden)
            widest = MAX(widest, [v convertRect:v.bounds toView:root].size.width);
        return YES;
    });
    return widest > 0 && widest < root.bounds.size.width * 0.45;
}

+ (void)openLyricsFor:(UIControl *)button { [self openLyricsFor:button allowQueueClose:YES]; }

+ (void)openLyricsFor:(UIControl *)button allowQueueClose:(BOOL)allowQueueClose {
    // The lyrics button toggles, like Music's own.
    if ([MSLyricsPanel isShowing] || gPendingOpenKey) { [MSLyricsPanel dismiss]; gPendingOpenKey = nil; return; }
    gLyricsButton = button;
    // Like Music: lyrics replace the queue. Close the queue first, then open once the cover is back.
    UIView *root = [self lyricsRootFor:button];
    UIControl *queue = MSQueueButtonNear(button);
    if (allowQueueClose && root && MSQueueShowing(root, queue)) {
        if (queue) [queue sendActionsForControlEvents:UIControlEventTouchUpInside];
        MSAfter(0.5, ^{ [self openLyricsFor:button allowQueueClose:NO]; });
        return;
    }
    if (root && MSQueueShowing(root, queue)) return;   // queue wouldn't close: never draw over it
    MSLyricsStore *st = [MSLyricsStore shared];
    [st songChanged];   // make sure it's this song's lyrics, not the last one's
    switch (st.state) {
        case MSLyricsReady: {
            UIView *r = [self lyricsRootFor:button];
            if (r) [MSLyricsPanel showLines:st.lines synced:st.synced inRoot:r];
            return;
        }
        case MSLyricsNone:
            [self musicOwnLyrics:button];
            return;
        case MSLyricsIdle: {
            NSString *title = nil, *artist = nil;
            MSOnScreenTitleArtist([self lyricsRootFor:button] ?: MSFindNowPlayingRoot(), &title, &artist);
            [st loadNowWithTitle:title artist:artist];
            if (st.state == MSLyricsReady || st.state == MSLyricsNone) { gPendingOpenKey = nil; [self openLyricsFor:button]; return; }
        }   // fall through
        case MSLyricsLoading:
            gPendingOpenKey = st.trackKey;
            [MSToast show:@"Finding lyrics…" symbol:@"quote.bubble"];
            return;
    }
}

// The store finished (or the song changed): open lyrics someone asked for, or reopen after a song change.
+ (void)lyricsStoreChanged {
    MSLyricsStore *st = [MSLyricsStore shared];
    if (st.state == MSLyricsLoading || st.state == MSLyricsIdle) {
        if (gPendingOpenKey && ![gPendingOpenKey isEqualToString:st.trackKey ?: @""]) gPendingOpenKey = nil;   // song changed while waiting
        return;
    }
    BOOL asked = gPendingOpenKey && [gPendingOpenKey isEqualToString:st.trackKey ?: @""];
    BOOL reopen = [[MSLyricsPanel pendingReopenKey] isEqualToString:st.trackKey ?: @""];
    gPendingOpenKey = nil;
    if (reopen) [MSLyricsPanel clearPendingReopen];
    if (!asked && !reopen) return;
    UIControl *button = gLyricsButton;
    UIView *r = button ? [self lyricsRootFor:button] : nil;
    if (!r) return;   // Now Playing was closed meanwhile: don't pop up over anything else
    if (MSQueueShowing(r, MSQueueButtonNear(button))) return;   // never on top of the queue
    if (st.state == MSLyricsReady) { if (![MSLyricsPanel isShowing]) [MSLyricsPanel showLines:st.lines synced:st.synced inRoot:r]; }
    else if (asked) [self musicOwnLyrics:button];
}

// Queue / AirPlay in the bottom row: close our lyrics so they don't sit on top of what opens.
+ (void)bottomRowTapped:(UIControl *)c { if ([MSLyricsPanel isShowing]) [MSLyricsPanel dismiss]; gPendingOpenKey = nil; }

#pragma mark - Speed

+ (void)setSpeed:(float)speed {
    gMSSpeed = speed;
    for (AVPlayer *p in gMSPlayers.allObjects) {
        if (p.rate > 0) p.rate = 1.0f;   // the AVPlayer hook maps 1.0 → current speed
    }
    [NSNotificationCenter.defaultCenter postNotificationName:MS_TRACK_CHANGED object:nil];
    if (speed != 1.0f) [MSToast show:[NSString stringWithFormat:@"Playback speed %@", [self speedText]] symbol:@"speedometer"];
}

+ (NSString *)speedText {
    NSString *s = [NSString stringWithFormat:@"%.2f", gMSSpeed];
    while ([s hasSuffix:@"0"]) s = [s substringToIndex:s.length - 1];
    if ([s hasSuffix:@"."]) s = [s substringToIndex:s.length - 1];
    return [s stringByAppendingString:@"×"];
}

+ (void)fetchInfo {
    MRLoad();
    if (!MRGetInfo) return;
    MRGetInfo(dispatch_get_main_queue(), ^(CFDictionaryRef info) {
        gInfo = info ? [(__bridge NSDictionary *)info copy] : nil;
        [[MSStats shared] nowPlayingInfoChanged:gInfo];
        [[MSLastFM shared] updateTitle:MRStr(@"Title") artist:MRStr(@"Artist") album:MRStr(@"Album")
                              duration:MSDuration() playing:MRNum(@"PlaybackRate") > 0];
        NSString *key = [NSString stringWithFormat:@"%@|%@|%@", MRStr(@"Title"), MRStr(@"Artist"), MRStr(@"Album")];
        BOOL changed = ![key isEqualToString:gLastTrackKey ?: @""];
        gLastTrackKey = key;
        if (changed) [self trackChanged];
        else if (gSleepEndOfTrack) [self armEndOfTrack];   // re-arm after seeking/pausing
    });
}

+ (void)trackChanged {
    gLibraryItem = nil;
    NSData *art = MRData(@"ArtworkData");
    gArtwork = art ? [UIImage imageWithData:art] : nil;
    if (MSP.adaptiveAccent || [MSTheme current].isDynamic) {
        UIImage *img = gArtwork;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            UIColor *c = img ? [MSTheme dominantColorForImage:img] : nil;
            dispatch_async(dispatch_get_main_queue(), ^{
                [MSTheme current].artworkAccent = c;
                [UIView animateWithDuration:0.4 animations:^{ [[MSTheme current] applyToAllWindows]; }];
            });
        });
    }
    if (gSleepEndOfTrack) [self armEndOfTrack];
    [self lookupLibraryItem];
    [NSNotificationCenter.defaultCenter postNotificationName:MS_TRACK_CHANGED object:nil];
}

// Find the playing song in the local library (reads the media DB in-process, off the main thread).
+ (void)lookupLibraryItem {
    NSString *title = MRStr(@"Title"), *artist = MRStr(@"Artist");
    double duration = MSDuration();
    NSString *expectKey = gLastTrackKey;
    if (!title.length) return;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        if (MPMediaLibrary.authorizationStatus != MPMediaLibraryAuthorizationStatusAuthorized) return;
        MPMediaQuery *q = [MPMediaQuery songsQuery];
        [q addFilterPredicate:[MPMediaPropertyPredicate predicateWithValue:title forProperty:MPMediaItemPropertyTitle]];
        if (artist.length) [q addFilterPredicate:[MPMediaPropertyPredicate predicateWithValue:artist forProperty:MPMediaItemPropertyArtist]];
        MPMediaItem *best = nil;
        for (MPMediaItem *it in q.items) {
            if (duration <= 0 || fabs(it.playbackDuration - duration) < 2.5) { best = it; break; }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (![expectKey isEqualToString:gLastTrackKey]) return;
            gLibraryItem = best;
            [NSNotificationCenter.defaultCenter postNotificationName:MS_TRACK_CHANGED object:nil];
        });
    });
}

+ (void)saveModes {
    if (!MSP.rememberModes || !gInfo) return;
    NSUserDefaults *d = [[NSUserDefaults alloc] initWithSuiteName:MS_DOMAIN];
    id s = gInfo[@"kMRMediaRemoteNowPlayingInfoShuffleMode"], r = gInfo[@"kMRMediaRemoteNowPlayingInfoRepeatMode"];
    if (s) [d setObject:s forKey:@"savedShuffle"];
    if (r) [d setObject:r forKey:@"savedRepeat"];
}

+ (void)restoreModes {
    if (!MSP.rememberModes) return;
    MRLoad();
    NSUserDefaults *d = [[NSUserDefaults alloc] initWithSuiteName:MS_DOMAIN];
    id s = [d objectForKey:@"savedShuffle"], r = [d objectForKey:@"savedRepeat"];
    if (s && MRSetShuffle) MRSetShuffle([s intValue]);
    if (r && MRSetRepeat) MRSetRepeat([r intValue]);
}

#pragma mark - Detection

+ (BOOL)isNowPlayingController:(UIViewController *)vc {
    NSString *name = NSStringFromClass(vc.class);
    if ([name rangeOfString:@"NowPlaying" options:NSCaseInsensitiveSearch].location == NSNotFound) return NO;
    for (NSString *bad in @[@"Mini", @"Queue", @"Lyrics", @"Container", @"Transition", @"Bar"]) {
        if ([name rangeOfString:bad options:NSCaseInsensitiveSearch].location != NSNotFound) return NO;
    }
    // Never attach to the app's root or anything that contains the tab bar.
    UIWindow *w = vc.viewIfLoaded.window;
    if (!w || w.rootViewController == vc || vc.tabBarController == vc || [vc isKindOfClass:UITabBarController.class]) return NO;
    for (UIViewController *child in vc.childViewControllers) if ([child isKindOfClass:UITabBarController.class]) return NO;
    return vc.view.bounds.size.height > 400;
}

static BOOL MSSubtreeAttached(UIViewController *vc) {
    if (objc_getAssociatedObject(vc, kAttachedKey)) return YES;
    for (UIViewController *c in vc.childViewControllers) if (MSSubtreeAttached(c)) return YES;
    return NO;
}

+ (void)attachToController:(UIViewController *)vc {
    if (!MSP.enabled || objc_getAssociatedObject(vc, kAttachedKey)) return;
    // Music nests several "NowPlaying" controllers; attach to only one, or every gesture fires twice.
    for (UIViewController *p = vc.parentViewController; p; p = p.parentViewController) {
        if (objc_getAssociatedObject(p, kAttachedKey)) return;
    }
    if (MSSubtreeAttached(vc)) return;
    MSNowPlaying *np = [MSNowPlaying new];
    np.controller = vc;
    objc_setAssociatedObject(vc, kAttachedKey, np, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [np install];
    MSFeatureReport(@"Now Playing screen", YES, NSStringFromClass(vc.class));
    extern void MSDebugDump(NSString *);
    MSAfter(2.5, ^{ MSDebugDump(@"nowplaying"); });
}

#pragma mark - Per-controller

- (void)install {
    UIView *v = self.controller.view;

    BOOL glass = MSP.npGlass;
    [self applyBackground];

    if (MSP.speedButton) {
        self.speedButton = [UIButton buttonWithType:UIButtonTypeSystem];
        self.speedButton.translatesAutoresizingMaskIntoConstraints = NO;
        self.speedButton.tintColor = [UIColor colorWithWhite:1 alpha:0.85];
        self.speedButton.titleLabel.font = [UIFont monospacedDigitSystemFontOfSize:14 weight:UIFontWeightBold];
        self.speedButton.showsMenuAsPrimaryAction = YES;
        self.speedButton.accessibilityLabel = @"Playback Speed";
        if (!glass) [v addSubview:self.speedButton];
        if (!glass) [NSLayoutConstraint activateConstraints:@[
            [self.speedButton.trailingAnchor constraintEqualToAnchor:v.safeAreaLayoutGuide.trailingAnchor constant:-18],
            [self.speedButton.topAnchor constraintEqualToAnchor:v.safeAreaLayoutGuide.topAnchor constant:12],
            [self.speedButton.heightAnchor constraintEqualToConstant:36],
            [self.speedButton.widthAnchor constraintGreaterThanOrEqualToConstant:44],
        ]];
        [self rebuildSpeedMenu];
    }

    if (MSP.showAudioInfo) {
        self.infoLabel = [UILabel new];
        self.infoLabel.translatesAutoresizingMaskIntoConstraints = NO;
        self.infoLabel.font = [UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightSemibold];
        self.infoLabel.textColor = [UIColor colorWithWhite:1 alpha:0.75];
        self.infoLabel.textAlignment = NSTextAlignmentCenter;
        self.infoLabel.userInteractionEnabled = NO;
        if (!glass) [v addSubview:self.infoLabel];
        if (!glass) [NSLayoutConstraint activateConstraints:@[
            [self.infoLabel.centerXAnchor constraintEqualToAnchor:v.centerXAnchor],
            [self.infoLabel.topAnchor constraintEqualToAnchor:v.safeAreaLayoutGuide.topAnchor constant:22],
        ]];
    }

    if (MSP.sleepTimer) {
        self.sleepButton = [UIButton buttonWithType:UIButtonTypeSystem];
        self.sleepButton.translatesAutoresizingMaskIntoConstraints = NO;
        self.sleepButton.tintColor = [UIColor colorWithWhite:1 alpha:0.85];
        self.sleepButton.showsMenuAsPrimaryAction = YES;
        self.sleepButton.accessibilityLabel = @"Sleep Timer";
        if (!glass) [v addSubview:self.sleepButton];
        if (!glass) [NSLayoutConstraint activateConstraints:@[
            [self.sleepButton.leadingAnchor constraintEqualToAnchor:v.safeAreaLayoutGuide.leadingAnchor constant:18],
            [self.sleepButton.topAnchor constraintEqualToAnchor:v.safeAreaLayoutGuide.topAnchor constant:12],
            [self.sleepButton.widthAnchor constraintEqualToConstant:36],
            [self.sleepButton.heightAnchor constraintEqualToConstant:36],
        ]];
        [self rebuildSleepMenu];
    }

    if (glass) {
        NSMutableArray *items = [NSMutableArray array];
        if (self.sleepButton) [items addObject:self.sleepButton];
        if (self.infoLabel) {
            self.infoLabel.textColor = [UIColor colorWithWhite:1 alpha:0.85];
            [self.infoLabel setContentCompressionResistancePriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
            [items addObject:self.infoLabel];
        }
        if (self.speedButton) [items addObject:self.speedButton];
        if (items.count) {
            for (UIButton *b in @[self.sleepButton ?: (id)NSNull.null, self.speedButton ?: (id)NSNull.null]) {
                if (![b isKindOfClass:UIButton.class]) continue;
                b.tintColor = UIColor.whiteColor;
                [b.widthAnchor constraintGreaterThanOrEqualToConstant:36].active = YES;
            }
            self.glassBar = MSNPGlassBar(v, items);
            MSFeatureReport(@"Glass Now Playing controls", YES, [NSString stringWithFormat:@"%lu item(s)", (unsigned long)items.count]);
        }
    }

    if (MSP.swipeArtwork) {
        // Drag the cover itself: it follows the finger and slides off when the song changes.
        UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(artPanned:)];
        pan.delegate = self;
        pan.maximumNumberOfTouches = 1;
        pan.cancelsTouchesInView = NO;
        [v addGestureRecognizer:pan];
        self.artPan = pan;
    }
    if (MSP.doubleTapLike) {
        UITapGestureRecognizer *t = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(doubleTapped:)];
        t.numberOfTapsRequired = 2;
        t.delegate = self;
        t.cancelsTouchesInView = NO;
        t.delaysTouchesEnded = NO;
        [v addGestureRecognizer:t];
    }
    if (MSP.copyInfoGesture) {
        UILongPressGestureRecognizer *lp = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(longPressed:)];
        lp.minimumPressDuration = 0.6;
        lp.delegate = self;
        lp.cancelsTouchesInView = NO;
        [v addGestureRecognizer:lp];
    }

    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(refresh) name:MS_TRACK_CHANGED object:nil];
    [MSNowPlaying fetchInfo];
    [self refresh];

    // Music builds the player lazily, so scan a few times.
    for (NSNumber *delay in @[@0.1, @0.8, @2.0]) {
        __weak typeof(self) weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay.doubleValue * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            UIView *root = weakSelf.controller.viewIfLoaded;
            if (root) [MSNowPlaying scanControlsInView:root];
        });
    }
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

// Hide Music's own full-screen background layers so our backdrop shows. Matches by name, two levels deep.
static BOOL MSHasContent(UIView *v, int depth) {
    if ([v isKindOfClass:UIControl.class] || [v isKindOfClass:UILabel.class] || [v isKindOfClass:UISlider.class]) return YES;
    if (depth > 5) return NO;
    for (UIView *s in v.subviews) if (MSHasContent(s, depth + 1)) return YES;
    return NO;
}

// Hide Music's own full-screen background layers so our backdrop shows. A background is any
// full-size layer with no buttons or text inside it (names aren't reliable). Content containers
// are walked into, two levels deep.
- (void)hideStockBackgroundIn:(UIView *)root {
    CGFloat area = root.bounds.size.width * root.bounds.size.height;
    if (area < 1) return;
    root.backgroundColor = UIColor.clearColor;
    NSMutableArray *level = [root.subviews mutableCopy];
    for (int depth = 0; depth < 3; depth++) {
        NSMutableArray *next = [NSMutableArray array];
        for (UIView *v in level) {
            if ([v isKindOfClass:MSBackdropView.class] || [v.superview isKindOfClass:MSBackdropView.class]) continue;
            if (v == self.infoLabel || v == self.sleepButton || v == self.speedButton) continue;
            BOOL big = v.bounds.size.width * v.bounds.size.height >= area * 0.85;
            if (!big) continue;
            if (!MSHasContent(v, 0)) {
                v.alpha = 0;
                objc_setAssociatedObject(v, kHiddenByNPKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            } else {
                v.backgroundColor = UIColor.clearColor;
                [next addObjectsFromArray:v.subviews];
            }
        }
        level = next;
    }
}

- (NSString *)backgroundMode {
    return @"default";   // the Now Playing background option was removed in 1.6.1: Music's own background stays
}

- (void)applyBackground {
    if (MSP.npGlass) { MSNPGlassInstallBackground(self.controller, gArtwork); return; }
    NSString *bg = [self backgroundMode];
    UIView *v = self.controller.viewIfLoaded;
    if (!v || [bg isEqualToString:@"default"]) return;
    MSInstallBackdrop(v, bg);
    [self hideStockBackgroundIn:v];
}

- (void)rebuildSpeedMenu {
    if (!self.speedButton) return;
    [self.speedButton setTitle:[MSNowPlaying speedText] forState:UIControlStateNormal];
    NSMutableArray *speeds = [NSMutableArray array];
    for (NSNumber *n in @[@0.5, @0.75, @1.0, @1.25, @1.5, @1.75, @2.0]) {
        float f = n.floatValue;
        UIAction *a = [UIAction actionWithTitle:[NSString stringWithFormat:@"%@×", n] image:nil identifier:nil handler:^(UIAction *x) {
            [MSNowPlaying setSpeed:f];
        }];
        if (fabsf(f - gMSSpeed) < 0.01f) a.state = UIMenuElementStateOn;
        [speeds addObject:a];
    }
    UIAction *eq = [UIAction actionWithTitle:@"Equalizer…" image:[UIImage systemImageNamed:@"slider.vertical.3"] identifier:nil handler:^(UIAction *x) {
        // Music's own settings page (Settings → Music) holds the system EQ, which works on every song.
        [UIApplication.sharedApplication openURL:[NSURL URLWithString:UIApplicationOpenSettingsURLString] options:@{} completionHandler:nil];
    }];
    NSMutableArray *extras = [NSMutableArray arrayWithObject:eq];
    if (MSP.editSongInfo) {
        __weak typeof(self) weakSelf = self;
        [extras addObject:[UIAction actionWithTitle:@"Edit Song Info…" image:[UIImage systemImageNamed:@"pencil"] identifier:nil handler:^(UIAction *x) {
            [MSLibraryTools editCurrentSongFrom:weakSelf.controller];
        }]];
    }
    self.speedButton.menu = [UIMenu menuWithTitle:@"Playback Speed" children:[@[
        [UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:speeds]] arrayByAddingObjectsFromArray:extras]];
}

// Called from the controller's viewDidLayoutSubviews.
- (void)layoutTick {
    // Music sometimes restores its own background: re-apply ours (at most once a second).
    static CFAbsoluteTime lastBg;
    if (CFAbsoluteTimeGetCurrent() - lastBg > 1.0) { lastBg = CFAbsoluteTimeGetCurrent(); [self applyBackground]; }
    NSString *shape = MSP.npCoverShape;
    if (MSP.npGlass) {
        UIView *mover = self.dragView ? nil : [self coverMover];
        if (mover) MSNPGlassStyleCover(mover, [shape isEqualToString:@"default"] ? @"rounded" : shape);
        [self.glassBar.superview bringSubviewToFront:self.glassBar];
    }
    if ([shape isEqualToString:@"default"]) return;
    UIImageView *cover = self.coverView;
    if (!cover.window) {
        cover = self.coverView = [self findCover];
        if (!cover && CFAbsoluteTimeGetCurrent() - self.coverLastMiss > 3) self.coverRetries = 0;   // a new opening: retry again
        if (!cover) self.coverLastMiss = CFAbsoluteTimeGetCurrent();
        if (cover) { self.coverRetries = 0; MSFeatureReport(@"Cover shape", YES, NSStringFromClass(cover.class)); }
        else if (self.coverRetries < 15) {
            // Right after opening, the cover isn't laid out yet and Music may not lay out again: look again shortly.
            self.coverRetries++;
            __weak typeof(self) weakSelf = self;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                if (weakSelf.controller.view.window) [weakSelf layoutTick];
            });
        } else {
            MSFeatureReport(@"Cover shape", NO, @"Couldn't find the artwork in the player");
        }
    }
    if (!cover) return;
    CGFloat side = MIN(cover.bounds.size.width, cover.bounds.size.height);
    CGFloat r = [shape isEqualToString:@"circle"] ? side / 2 : [shape isEqualToString:@"rounded"] ? side * 0.08 : 0;
    for (UIView *v = cover; v && v != self.controller.view; v = v.superview) {
        // apply to the image and any wrapper of the same size (Music clips on a container)
        if (fabs(v.bounds.size.width - cover.bounds.size.width) > 2) break;
        v.layer.cornerRadius = r;
        v.layer.cornerCurve = [shape isEqualToString:@"circle"] ? kCACornerCurveCircular : kCACornerCurveContinuous;
        v.layer.masksToBounds = YES;
    }
}

// The cover is the largest image view in the top 60% of the player.
- (UIImageView *)findCover {
    UIView *root = self.controller.view;
    UIImageView *best = nil;
    CGFloat bestArea = 150 * 150;
    NSMutableArray *stack = [NSMutableArray arrayWithObject:root];
    NSUInteger visited = 0;
    while (stack.count && visited++ < 3000) {
        UIView *v = stack.lastObject;
        [stack removeLastObject];
        [stack addObjectsFromArray:v.subviews];
        if (![v isKindOfClass:UIImageView.class] || v.hidden || [v isKindOfClass:MSBackdropView.class] || [v.superview isKindOfClass:MSBackdropView.class]) continue;
        CGRect f = [v convertRect:v.bounds toView:root];
        if (CGRectGetMidY(f) > root.bounds.size.height * 0.6) continue;
        if (f.size.width > root.bounds.size.width * 0.98) continue;   // full-width = background, not cover
        CGFloat area = f.size.width * f.size.height;
        if (area > bestArea) { bestArea = area; best = (UIImageView *)v; }
    }
    return best;
}

+ (void)layoutTickForController:(UIViewController *)vc {
    MSNowPlaying *np = objc_getAssociatedObject(vc, kAttachedKey);
    [np layoutTick];
}

- (void)refresh {
    if (MSP.npGlass) MSNPGlassUpdateArtwork(self.controller, gArtwork);
    // The song changed after an artwork drag: slide the new cover in.
    if (self.pendingDirection && ![gLastTrackKey ?: @"" isEqualToString:self.pendingTrackKey ?: @""]) {
        __weak typeof(self) weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.1 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ if (weakSelf.pendingDirection) [weakSelf slideCoverIn]; });
    }
    UIView *root = self.controller.viewIfLoaded;
    if (root) [MSNowPlaying scanControlsInView:root];
    [self rebuildSleepMenu];
    [self rebuildSpeedMenu];
    if (!self.infoLabel) return;

    if (!gInfo) { self.infoLabel.text = nil; return; }
    NSURL *assetURL = gLibraryItem.assetURL;
    if (!assetURL) { self.infoLabel.text = @"STREAMING"; return; }

    AVURLAsset *asset = [AVURLAsset URLAssetWithURL:assetURL options:nil];
    __weak typeof(self) weakSelf = self;
    [asset loadValuesAsynchronouslyForKeys:@[@"tracks"] completionHandler:^{
        AVAssetTrack *track = [asset tracksWithMediaType:AVMediaTypeAudio].firstObject;
        NSString *text = [MSNowPlaying describeTrack:track];
        dispatch_async(dispatch_get_main_queue(), ^{ weakSelf.infoLabel.text = text; });
    }];
}

+ (NSString *)describeTrack:(AVAssetTrack *)track {
    if (!track) return nil;
    CMFormatDescriptionRef fd = (__bridge CMFormatDescriptionRef)track.formatDescriptions.firstObject;
    const AudioStreamBasicDescription *asbd = fd ? CMAudioFormatDescriptionGetStreamBasicDescription(fd) : NULL;
    NSString *codec = @"AUDIO";
    double rate = 0;
    if (asbd) {
        rate = asbd->mSampleRate;
        switch (asbd->mFormatID) {
            case kAudioFormatMPEGLayer3: codec = @"MP3"; break;
            case kAudioFormatMPEG4AAC: codec = @"AAC"; break;
            case kAudioFormatMPEG4AAC_HE: case kAudioFormatMPEG4AAC_HE_V2: codec = @"HE-AAC"; break;
            case kAudioFormatAppleLossless: codec = @"ALAC"; break;
            case kAudioFormatLinearPCM: codec = @"PCM"; break;
            case kAudioFormatFLAC: codec = @"FLAC"; break;
            case kAudioFormatEnhancedAC3: codec = @"E-AC-3"; break;
            default: break;
        }
    }
    NSMutableArray *parts = [NSMutableArray arrayWithObject:codec];
    if (track.estimatedDataRate > 0) [parts addObject:[NSString stringWithFormat:@"%.0f KBPS", track.estimatedDataRate / 1000.0]];
    if (rate > 0) [parts addObject:[NSString stringWithFormat:@"%.1f KHZ", rate / 1000.0]];
    return [parts componentsJoinedByString:@" · "];
}

#pragma mark - Drag the artwork to skip

// The view that actually moves: the cover and any wrapper of the same size (Music wraps the image
// in containers that carry its shadow / pause-shrink animation).
- (UIView *)coverMover {
    UIImageView *cover = self.coverView.window ? self.coverView : (self.coverView = [self findCover]);
    UIView *mover = cover;
    for (UIView *v = cover.superview; v && v != self.controller.view; v = v.superview) {
        if (fabs(v.bounds.size.width - cover.bounds.size.width) > 2 || fabs(v.bounds.size.height - cover.bounds.size.height) > 2) break;
        mover = v;
    }
    return mover;
}

- (void)artPanned:(UIPanGestureRecognizer *)g {
    UIView *root = self.controller.view;
    CGFloat dx = [g translationInView:root].x;
    switch (g.state) {
        case UIGestureRecognizerStateBegan: {
            self.dragCommitted = NO;
            self.dragView = self.pendingDirection ? nil : [self coverMover];
            self.dragBaseTransform = self.dragView.transform;   // keep Music's own (e.g. paused) scale
            break;
        }
        case UIGestureRecognizerStateChanged: {
            UIView *m = self.dragView;
            if (self.dragCommitted || !m) break;
            CGFloat threshold = MIN(m.bounds.size.width * 0.35, 130);
            if (fabs(dx) >= threshold) { [self commitArtDrag:dx < 0 ? 1 : -1]; break; }
            m.transform = CGAffineTransformConcat(self.dragBaseTransform, CGAffineTransformMakeTranslation(dx, 0));
            m.alpha = MAX(0.2, 1 - fabs(dx) / (m.bounds.size.width * 0.9));
            break;
        }
        case UIGestureRecognizerStateEnded:
        case UIGestureRecognizerStateCancelled:
        case UIGestureRecognizerStateFailed: {
            UIView *m = self.dragView;
            if (self.dragCommitted) break;
            if (!m) {   // no cover found: still skip on a clear flick
                CGFloat vx = [g velocityInView:root].x;
                if (g.state == UIGestureRecognizerStateEnded && fabs(vx) > 600) [MSNowPlaying skip:vx < 0 ? 1 : -1];
                break;
            }
            CGFloat vx = [g velocityInView:root].x;
            BOOL flick = g.state == UIGestureRecognizerStateEnded && fabs(vx) > 800 && fabs(dx) > 20 && (vx < 0) == (dx < 0);
            if (flick) { [self commitArtDrag:dx < 0 ? 1 : -1]; break; }
            CGAffineTransform base = self.dragBaseTransform;
            [UIView animateWithDuration:0.4 delay:0 usingSpringWithDamping:0.75 initialSpringVelocity:0 options:UIViewAnimationOptionBeginFromCurrentState animations:^{
                m.transform = base; m.alpha = 1;
            } completion:nil];
            self.dragView = nil;
            break;
        }
        default: break;
    }
}

- (void)commitArtDrag:(int)dir {
    self.dragCommitted = YES;
    UIView *m = self.dragView;
    CGAffineTransform base = self.dragBaseTransform;
    if (![MSNowPlaying skip:dir]) {   // a skip just happened: no second one, put the cover back
        [UIView animateWithDuration:0.35 delay:0 usingSpringWithDamping:0.8 initialSpringVelocity:0 options:UIViewAnimationOptionBeginFromCurrentState animations:^{
            m.transform = base; m.alpha = 1;
        } completion:nil];
        self.dragView = nil;
        return;
    }
    self.pendingDirection = dir;
    self.pendingTrackKey = gLastTrackKey;
    CGFloat off = (dir > 0 ? -1 : 1) * (self.controller.view.bounds.size.width);
    [UIView animateWithDuration:0.22 delay:0 options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionBeginFromCurrentState animations:^{
        m.transform = CGAffineTransformConcat(base, CGAffineTransformMakeTranslation(off, 0)); m.alpha = 0;
    } completion:nil];
    // No new song (end of queue, or "previous" restarting the song)? Bring the cover back.
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((dir < 0 ? 0.55 : 1.5) * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (weakSelf.pendingDirection) [weakSelf slideCoverIn];
    });
}

// Like Up Next: the new cover comes in from the far side, fading in, and eases to a stop.
- (void)slideCoverIn {
    int dir = self.pendingDirection;
    UIView *m = self.dragView;
    CGAffineTransform base = self.dragBaseTransform;
    self.pendingDirection = 0;
    self.dragView = nil;
    if (!m) return;
    CGFloat from = (dir > 0 ? 1 : -1) * self.controller.view.bounds.size.width * 0.6;
    [UIView performWithoutAnimation:^{
        m.transform = CGAffineTransformConcat(base, CGAffineTransformMakeTranslation(from, 0));
        m.alpha = 0;
    }];
    [UIView animateWithDuration:0.38 delay:0 options:UIViewAnimationOptionCurveEaseOut animations:^{
        m.transform = base; m.alpha = 1;
    } completion:nil];
}

#pragma mark - Gestures

// Only react in the artwork area: upper part of the player, not on buttons or sliders.
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)g shouldReceiveTouch:(UITouch *)touch {
    UIView *v = self.controller.view;
    CGPoint p = [touch locationInView:v];
    if (p.y > v.bounds.size.height * 0.58 || p.y < 60) return NO;
    for (UIView *t = touch.view; t && t != v; t = t.superview) {
        if ([t isKindOfClass:UIControl.class] || [t isKindOfClass:UIScrollView.class]) return NO;
    }
    return YES;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)a shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)b {
    return YES;
}

// Only sideways drags start the artwork drag (Music's own swipe-down-to-close keeps working).
- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)g {
    if (g != self.artPan) return YES;
    CGPoint v = [(UIPanGestureRecognizer *)g velocityInView:g.view];
    return fabs(v.x) > fabs(v.y) * 1.3;
}

- (void)doubleTapped:(UITapGestureRecognizer *)t {
    MPMediaItem *item = gLibraryItem;
    BOOL attempted = NO;
    // Private MPMediaEntity setter; likedState 2 = loved. Only works for songs in your library.
    SEL sel = NSSelectorFromString(@"setValue:forProperty:withCompletionBlock:");
    if (item && [item respondsToSelector:sel]) {
        ((void (*)(id, SEL, id, id, id))objc_msgSend)(item, sel, @2, @"likedState", nil);
        attempted = YES;
    }
    MSHaptic(UIImpactFeedbackStyleHeavy);
    if (attempted) [self popHeartAt:[t locationInView:self.controller.view]];
    else [MSToast show:@"Love only works for songs in your library" symbol:@"heart.slash"];
}

- (void)popHeartAt:(CGPoint)p {
    UIImageView *h = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"heart.fill"
        withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:80]]];
    h.tintColor = [[MSTheme current] effectiveAccent] ?: [UIColor colorWithRed:1 green:0.22 blue:0.37 alpha:1];
    h.center = p;
    h.transform = CGAffineTransformMakeScale(0.3, 0.3);
    h.userInteractionEnabled = NO;
    [self.controller.view addSubview:h];
    [UIView animateWithDuration:0.35 delay:0 usingSpringWithDamping:0.5 initialSpringVelocity:0.8 options:0 animations:^{
        h.transform = CGAffineTransformIdentity;
    } completion:^(BOOL f) {
        [UIView animateWithDuration:0.4 delay:0.3 options:0 animations:^{
            h.alpha = 0; h.transform = CGAffineTransformMakeTranslation(0, -60);
        } completion:^(BOOL f2) { [h removeFromSuperview]; }];
    }];
}

- (void)longPressed:(UILongPressGestureRecognizer *)lp {
    if (lp.state != UIGestureRecognizerStateBegan) return;
    NSString *title = MRStr(@"Title");
    if (!title.length) return;
    NSMutableString *s = [NSMutableString stringWithString:title];
    NSString *artist = MRStr(@"Artist"), *album = MRStr(@"Album");
    if (artist.length) [s appendFormat:@" — %@", artist];
    if (album.length) [s appendFormat:@" (%@)", album];
    UIPasteboard.generalPasteboard.string = s;
    MSHaptic(UIImpactFeedbackStyleRigid);
    [MSToast show:@"Copied song info" symbol:@"doc.on.doc.fill"];
}

#pragma mark - Sleep timer

- (void)rebuildSleepMenu {
    if (!self.sleepButton) return;
    BOOL active = gSleepTimer || gSleepEndOfTrack;
    [self.sleepButton setImage:[UIImage systemImageNamed:active ? @"moon.zzz.fill" : @"moon.zzz"] forState:UIControlStateNormal];

    NSMutableArray *items = [NSMutableArray array];
    for (NSNumber *mins in @[@5, @10, @15, @30, @45, @60, @90]) {
        [items addObject:[UIAction actionWithTitle:[NSString stringWithFormat:@"%@ minutes", mins] image:nil identifier:nil handler:^(UIAction *a) {
            [MSNowPlaying startSleepTimer:mins.doubleValue * 60];
        }]];
    }
    [items addObject:[UIAction actionWithTitle:@"End of Current Song" image:[UIImage systemImageNamed:@"music.note"] identifier:nil handler:^(UIAction *a) {
        [MSNowPlaying cancelSleep];
        gSleepEndOfTrack = YES;
        [MSNowPlaying armEndOfTrack];
        [MSToast show:@"Music will pause after this song" symbol:@"moon.zzz.fill"];
        [NSNotificationCenter.defaultCenter postNotificationName:MS_TRACK_CHANGED object:nil];
    }]];

    NSString *title = @"Sleep Timer";
    if (gSleepFireDate && !gSleepEndOfTrack) {
        NSInteger left = (NSInteger)ceil([gSleepFireDate timeIntervalSinceNow] / 60.0);
        title = [NSString stringWithFormat:@"Sleep Timer · %ld min left", (long)MAX(left, 0)];
    } else if (gSleepEndOfTrack) {
        title = @"Sleep Timer · end of song";
    }
    NSMutableArray *children = [NSMutableArray arrayWithObject:[UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:items]];
    if (active) {
        UIAction *off = [UIAction actionWithTitle:@"Turn Off Timer" image:[UIImage systemImageNamed:@"xmark"] identifier:nil handler:^(UIAction *a) {
            [MSNowPlaying cancelSleep];
            [MSToast show:@"Sleep timer off" symbol:@"moon.zzz"];
            [NSNotificationCenter.defaultCenter postNotificationName:MS_TRACK_CHANGED object:nil];
        }];
        off.attributes = UIMenuElementAttributesDestructive;
        [children addObject:off];
    }
    self.sleepButton.menu = [UIMenu menuWithTitle:title children:children];
}

+ (void)cancelSleep {
    [gSleepTimer invalidate];
    gSleepTimer = nil;
    gSleepFireDate = nil;
    gSleepEndOfTrack = NO;
}

+ (void)startSleepTimer:(NSTimeInterval)secs {
    [self cancelSleep];
    gSleepFireDate = [NSDate dateWithTimeIntervalSinceNow:secs];
    gSleepTimer = [NSTimer scheduledTimerWithTimeInterval:secs repeats:NO block:^(NSTimer *t) { [MSNowPlaying sleepNow]; }];
    [MSToast show:[NSString stringWithFormat:@"Music will pause in %.0f min", secs / 60] symbol:@"moon.zzz.fill"];
    [NSNotificationCenter.defaultCenter postNotificationName:MS_TRACK_CHANGED object:nil];
}

+ (void)armEndOfTrack {
    [gSleepTimer invalidate];
    gSleepTimer = nil;
    double left = MSDuration() - MSElapsed();
    if (left <= 0 || isnan(left) || MRNum(@"PlaybackRate") <= 0) return;   // re-armed on next info change
    gSleepTimer = [NSTimer scheduledTimerWithTimeInterval:MAX(left - 0.4, 0.1) repeats:NO block:^(NSTimer *t) { [MSNowPlaying sleepNow]; }];
}

+ (void)sleepNow {
    MRCommand(kMRPause);
    [self cancelSleep];
    [NSNotificationCenter.defaultCenter postNotificationName:MS_TRACK_CHANGED object:nil];
}

#pragma mark - Control scan

static NSString *MSLabelOf(UIView *v) {
    NSString *l = [NSString stringWithFormat:@"%@ %@", v.accessibilityLabel ?: @"", v.accessibilityIdentifier ?: @""];
    return l.lowercaseString;
}


static const void *kCollapseKey = &kCollapseKey;
static const void *kOverlayKey = &kOverlayKey;

// Full-brightness lyrics button even when Music thinks the song has no lyrics.
static void MSUngreyLyrics(UIControl *b) {
    if (![b isKindOfClass:UIControl.class]) return;
    if (!b.enabled) {
        objc_setAssociatedObject(b, kMusicDisabledKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        b.enabled = YES;
    }
    if ([b isKindOfClass:UIButton.class]) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
        ((UIButton *)b).adjustsImageWhenDisabled = NO;
#pragma clang diagnostic pop
    }
    if (b.alpha < 0.99 && b.alpha > 0.05) b.alpha = 1;
    b.tintAdjustmentMode = UIViewTintAdjustmentModeNormal;
    // Music greys the glyph itself (tint), not just the state: use the AirPlay / queue button's color.
    UIColor *normal = nil;
    for (UIView *sib in b.superview.subviews) {
        if (sib == b || ![sib isKindOfClass:UIControl.class] || [sib.accessibilityIdentifier isEqualToString:@"msoverlay"]) continue;
        for (UIView *iv in sib.subviews) if ([iv isKindOfClass:UIImageView.class]) { normal = iv.tintColor; break; }
        if (normal) break;
    }
    if (!normal) normal = UIColor.whiteColor;
    for (UIView *s in b.subviews) {
        if (![s isKindOfClass:UIImageView.class]) continue;
        UIImageView *iv = (UIImageView *)s;
        if (iv.alpha < 0.99 && iv.alpha > 0.05) iv.alpha = 1;
        if (iv.image && iv.image.renderingMode != UIImageRenderingModeAlwaysTemplate) iv.image = [iv.image imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
        if (![iv.tintColor isEqual:normal]) iv.tintColor = normal;
    }
    if (![b.tintColor isEqual:normal]) b.tintColor = normal;
}

// A clear button on top of Music's lyrics button. Music greys its button out (disabled, or no touches)
// for songs without Apple lyrics; the overlay still gets the tap, so stored / LRCLIB lyrics open.
static void MSLyricsOverlay(UIView *lyrics) {
    UIView *host = lyrics.superview;
    if (!host) return;
    UIButton *o = objc_getAssociatedObject(lyrics, kOverlayKey);
    if (!o) {
        o = [UIButton buttonWithType:UIButtonTypeCustom];
        o.accessibilityIdentifier = @"msoverlay";   // not "lyrics": the scan must not wrap it again
        [o addTarget:[MSNowPlaying class] action:@selector(lyricsOverlayTapped:) forControlEvents:UIControlEventTouchUpInside];
        objc_setAssociatedObject(o, kLyricsKey, lyrics, OBJC_ASSOCIATION_ASSIGN);
        objc_setAssociatedObject(lyrics, kOverlayKey, o, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        MSFeatureReport(@"Lyrics tap area", YES, @"Added over Music's lyrics button");
    }
    if (o.superview != host) [host addSubview:o];
    else if (host.subviews.lastObject != o) [host bringSubviewToFront:o];
    CGRect f = CGRectInset(lyrics.frame, -6, -6);
    if (!CGRectEqualToRect(o.frame, f)) o.frame = f;
    o.hidden = lyrics.hidden;
    objc_setAssociatedObject(lyrics, kLyricsKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    MSUngreyLyrics((UIControl *)lyrics);
}

// Hide the volume slider and try to reclaim its space. The "row" (the slider plus its side icons)
// is collapsed: hidden (which a UIStackView removes from layout) and pinned to zero height at high
// priority (which Auto Layout collapses). If Music lays this region out some other way, it just
// stays hidden with a gap — that part isn't reachable without reflowing Music's own layout.
static const void *kRowHeightKey = &kRowHeightKey;
static NSHashTable<UIView *> *gShiftedViews;

static BOOL MSLooksLikeArtwork(UIView *v) {
    CGSize z = v.bounds.size;
    return [MSClassName(v) containsString:@"artwork"] || (z.height > 150 && fabs(z.width - z.height) < z.width * 0.2);
}

// Music lays Now Playing out by frames, so hiding the volume row leaves its space empty and the
// controls above sit too high. Slide those controls down into the space (artwork stays put).
static void MSCloseVolumeGap(UIView *row) {
    CGFloat rowH = [objc_getAssociatedObject(row, kRowHeightKey) doubleValue];
    if (rowH < 8) rowH = 40;
    // The Now Playing controls root: the view owned by the controls view controller.
    UIView *root = row;
    for (UIView *p = row.superview; p; p = p.superview) {
        root = p;
        if ([NSStringFromClass([p.nextResponder class]) containsString:@"ControlsViewController"]) break;
        if (p.bounds.size.height >= 700) break;
    }
    CGFloat rowTop = [row convertRect:row.bounds toView:nil].origin.y;
    NSMutableArray<UIView *> *rows = [NSMutableArray array];
    MSWalk(root, 800, ^BOOL(UIView *v) {
        NSString *n = MSClassName(v);
        if ([n containsString:@"playertimecontrol"] || [n containsString:@"transportcontrolstackview"] ||
            [n containsString:@"nowplayingshufflebutton"] || [n containsString:@"nowplayingrepeatbutton"]) {
            [rows addObject:v];
            return NO;
        }
        if ([v isKindOfClass:NSClassFromString(@"MPUMarqueeView")]) {
            // Title + artist header: the widest ancestor below the controls root that isn't full-screen.
            UIView *h = v;
            if (v.bounds.size.height < 1) return NO;   // not laid out yet
            for (UIView *p = v.superview; p && p != root && p.bounds.size.height > 0 && p.bounds.size.height < 120; p = p.superview) h = p;
            if (![rows containsObject:h]) [rows addObject:h];
            return NO;
        }
        return YES;
    });
    NSMutableArray<UIView *> *above = [NSMutableArray array];
    for (UIView *v in rows) {
        CGRect r = [v convertRect:v.bounds toView:nil];
        r = CGRectOffset(r, 0, -v.transform.ty);
        if (CGRectGetMaxY(r) <= rowTop + 4 && CGRectGetMinY(r) > rowTop - 330) [above addObject:v];
    }
    if (!above.count) { MSFeatureReport(@"Volume gap", NO, @"Couldn't find the controls above the volume slider"); return; }
    CGFloat shift = round(rowH * 0.55);
    if (!gShiftedViews) gShiftedViews = [NSHashTable weakObjectsHashTable];
    for (UIView *v in gShiftedViews.allObjects) {
        if (v.bounds.size.height > 300) { v.transform = CGAffineTransformIdentity; [gShiftedViews removeObject:v]; }
    }
    for (UIView *v in above) {
        if (v.bounds.size.height > 300) continue;   // a whole container, not one row
        if (fabs(v.transform.ty - shift) > 0.5) v.transform = CGAffineTransformMakeTranslation(0, shift);
        [gShiftedViews addObject:v];
    }
    MSFeatureReport(@"Volume gap", YES, [NSString stringWithFormat:@"Moved %lu control row(s) down %.0fpt", (unsigned long)above.count, shift]);
}

static void MSResetVolumeGap(void) {
    for (UIView *v in gShiftedViews.allObjects) v.transform = CGAffineTransformIdentity;
    [gShiftedViews removeAllObjects];
}

// True if v holds any other Now Playing control (then it's a container, not the volume row).
static BOOL MSHoldsOtherControls(UIView *v, UIView *slider) {
    __block BOOL found = NO;
    MSWalk(v, 400, ^BOOL(UIView *x) {
        if (found || x == slider) return NO;
        NSString *n = MSClassName(x);
        if ([x isKindOfClass:NSClassFromString(@"MPUMarqueeView")] || [n containsString:@"playertimecontrol"] ||
            [n containsString:@"transportcontrolstackview"] || [n containsString:@"transportbutton"]) { found = YES; return NO; }
        return YES;
    });
    return found;
}

static void MSCollapseVolume(UIView *slider) {
    // While Now Playing is opening, views can be 0×0: wait until the slider has its real size,
    // or the climb below runs up into the controls container and hides everything (2.0.7/2.0.8 blank screen).
    // Undo an earlier bad pass: an ancestor hidden as the "volume row" that actually holds other controls.
    for (UIView *a = slider.superview; a; a = a.superview) {
        NSLayoutConstraint *c = objc_getAssociatedObject(a, kCollapseKey);
        if (c && MSHoldsOtherControls(a, slider)) {
            c.active = NO;
            objc_setAssociatedObject(a, kCollapseKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            a.hidden = NO;
        }
    }
    if (slider.bounds.size.width < 100 || slider.bounds.size.height < 10) return;
    UIView *row = slider;
    CGFloat w = slider.bounds.size.width;
    for (UIView *a = slider.superview; a && a.bounds.size.height > 0 && a.bounds.size.height < 90; a = a.superview) {
        if (a.bounds.size.width > w * 1.6) break;   // went past the row into a wider container
        if (MSHoldsOtherControls(a, slider)) break;
        row = a;
        w = MAX(w, a.bounds.size.width);
    }
    if (!objc_getAssociatedObject(row, kRowHeightKey) && row.bounds.size.height > 0)
        objc_setAssociatedObject(row, kRowHeightKey, @(row.bounds.size.height), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    row.hidden = YES;
    if (!objc_getAssociatedObject(row, kCollapseKey)) {
        NSLayoutConstraint *h = [row.heightAnchor constraintEqualToConstant:0];
        h.priority = 999;   // below Music's required constraints, so it can't throw
        h.active = YES;
        objc_setAssociatedObject(row, kCollapseKey, h, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    MSCloseVolumeGap(row);
}

+ (void)scanControlsInView:(UIView *)root {
    MSPrefs *p = MSP;
    if (!p.hideVolumeSlider && gShiftedViews.count) MSResetVolumeGap();
    if (!p.hideLyricsButton && !p.hideQueueButton && !p.hideAirPlay && !p.seekLongPress && !p.hideVolumeSlider && !p.lyricsEnabled) return;
    NSMutableArray *stack = [NSMutableArray arrayWithObject:root];
    NSUInteger visited = 0;
    while (stack.count && visited++ < 4000) {
        UIView *v = stack.lastObject;
        [stack removeLastObject];
        [stack addObjectsFromArray:v.subviews];

        NSString *cls = NSStringFromClass(v.class).lowercaseString;
        if (p.hideVolumeSlider && ([v isKindOfClass:MPVolumeView.class] || MSHas(cls, @[@"volumeslider", @"volumeview", @"volumecontrol"]) ||
                                   ([v isKindOfClass:UISlider.class] && MSHas(MSLabelOf(v), @[@"volume"])))) {
            MSFeatureReport(@"Volume slider", YES, NSStringFromClass(v.class));
            MSCollapseVolume(v);   // hide and try to close the gap it leaves
            continue;
        }
        NSString *label = MSLabelOf(v);
        // iOS 16: the bottom row (lyrics · AirPlay · queue) is a PassThroughStackView of unlabeled MPButtons;
        // lyrics is the leftmost one.
        if ([v isKindOfClass:UIControl.class] && [MSClassName(v.superview) containsString:@"passthroughstackview"] &&
            [MSClassName(v) isEqualToString:@"mpbutton"] && !MSHas(label, @[@"lyric"])) {
            UIView *first = nil;
            for (UIView *sib in v.superview.subviews)
                if ([MSClassName(sib) isEqualToString:@"mpbutton"] && (!first || sib.frame.origin.x < first.frame.origin.x)) first = sib;
            if (first == v) label = [label stringByAppendingString:@" lyrics"];
            else if (!MSHas(label, @[@"queue"])) label = [label stringByAppendingString:@" playing next queue"];
            if (first != v && !objc_getAssociatedObject(v, kBottomRowKey)) {
                [(UIControl *)v addTarget:[MSNowPlaying class] action:@selector(bottomRowTapped:) forControlEvents:UIControlEventTouchUpInside];
                objc_setAssociatedObject(v, kBottomRowKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
        }
        if (![v isKindOfClass:UIControl.class]) {
            // Some builds draw the lyrics button as a plain view; it still gets the overlay.
            if (MSHas(label, @[@"lyric"]) && v.bounds.size.width <= 90 && v.bounds.size.height <= 90) {
                MSFeatureReport(@"Lyrics button", YES, [NSString stringWithFormat:@"%@ (not a control)", NSStringFromClass(v.class)]);
                if (p.hideLyricsButton) v.hidden = YES;
                else if (p.lyricsEnabled) MSLyricsOverlay(v);
            }
            continue;
        }

        if (MSHas(label, @[@"lyric"])) {
            MSFeatureReport(@"Lyrics button", YES, [NSString stringWithFormat:@"%@", NSStringFromClass(v.class)]);
            if (!p.hideLyricsButton && p.lyricsEnabled) MSLyricsOverlay(v);
            if (p.hideLyricsButton) v.hidden = YES;
            else if (p.lyricsEnabled) {
                // Taps are handled by the overlay only (a second handler would open and close at once).
                UITapGestureRecognizer *old = objc_getAssociatedObject(v, kLyricsKey);
                if ([old isKindOfClass:UIGestureRecognizer.class]) [v removeGestureRecognizer:old];
                objc_setAssociatedObject(v, kLyricsKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                MSUngreyLyrics((UIControl *)v);
            } else {
                objc_setAssociatedObject(v, kLyricsKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
        }
        if (p.hideQueueButton && MSHas(label, @[@"queue", @"playing next", @"up next"])) v.hidden = YES;
        if (p.hideAirPlay && (MSHas(cls, @[@"routepicker", @"routebutton"]) || MSHas(label, @[@"airplay"]))) v.hidden = YES;

        if (p.seekLongPress && !objc_getAssociatedObject(v, kSeekKey)) {
            int dir = 0;
            if (MSHas(label, @[@"playing next", @"queue"])) dir = 0;
            else if (MSHas(label, @[@"next", @"skip forward", @"fast forward"])) dir = 1;
            else if (MSHas(label, @[@"previous", @"rewind"])) dir = -1;
            if (dir != 0) {
                UILongPressGestureRecognizer *lp = [[UILongPressGestureRecognizer alloc] initWithTarget:[MSNowPlaying class]
                                                                                                 action:dir > 0 ? @selector(seekForward:) : @selector(seekBack:)];
                lp.minimumPressDuration = 0.45;
                MSFeatureReport(dir > 0 ? @"Hold Next to seek" : @"Hold Previous to seek", YES, label);
                [v addGestureRecognizer:lp];
                objc_setAssociatedObject(v, kSeekKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
        }
    }
}

+ (void)seekBy:(NSTimeInterval)delta recognizer:(UILongPressGestureRecognizer *)lp {
    if (lp.state != UIGestureRecognizerStateBegan) return;
    double dur = MSDuration();
    double t = MAX(0, MSElapsed() + delta);
    if (dur > 0) t = MIN(t, dur - 1);
    MRSeek(t);
    MSHaptic(UIImpactFeedbackStyleLight);
    // Swallow the tap so the button doesn't also skip the track.
    if ([lp.view isKindOfClass:UIControl.class]) [(UIControl *)lp.view cancelTrackingWithEvent:nil];
}

+ (void)seekForward:(UILongPressGestureRecognizer *)lp { [self seekBy:MSP.seekInterval recognizer:lp]; }
+ (void)seekBack:(UILongPressGestureRecognizer *)lp { [self seekBy:-MSP.seekInterval recognizer:lp]; }

@end
