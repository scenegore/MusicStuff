#import "MSDiscord.h"
#import <UIKit/UIKit.h>
#import "../Shared/MSPrefs.h"
#import "../Shared/MSCommon.h"

// A port of iPresence (github.com/kainograze/iPresence, GPL-2.0) by kainograze.
// iPresence = a SpringBoard helper that writes the current song + a daemon running a mini Discord client.
// Here both halves live in SpringBoard: -nowPlaying:app: is the helper's state, the rest is the daemon
// (Core + PresenceUpdater + DCServerCommunicator), keeping its payloads, timings and application ID.
//
// Additions on top of iPresence: the status picture is Apple's iOS 27 Music icon, and the album cover
// can be shown. Discord only shows pictures that belong to an application:
//  - the Music icon is an outside image Discord proxies for the application;
//  - the album cover is the phone's own artwork (from the now playing info), uploaded as an asset of
//    YOUR Discord application (Settings → Discord → Application ID). Without one, only the icon shows.
// The token is only ever sent to Discord. It is never logged.

static NSString *const kGatewayURL = @"wss://gateway.discord.gg/?encoding=json&v=9";   // iPresence's
static NSString *const kIPresenceAppId = @"1460106321427955903";                       // iPresence's application
// Your own application (needed to upload album covers to); iPresence's when you haven't set one.
static NSString *MSDUserAppId(void) {
    NSString *s = [[MSP stringForKey:@"discordAppId"] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] ?: @"";
    return s.length >= 15 && [s rangeOfCharacterFromSet:NSCharacterSet.decimalDigitCharacterSet.invertedSet].location == NSNotFound ? s : nil;
}
static NSString *MSDAppId(void) { return MSDUserAppId() ?: kIPresenceAppId; }
static NSString *const kMusicBundle = @"com.apple.Music";
static NSString *const kMusicAppStoreId = @"1108187390";   // Apple Music on the App Store: its icon is the status picture
static NSString *const kMusicIconFallback = @"https://is1-ssl.mzstatic.com/image/thumb/Purple221/v4/ef/cf/1e/efcf1ef2-c20a-0363-c9eb-4f1de6bad7ec/musicValkyrie-0-0-1x_U007epad-0-1-0-85-220.png/512x512bb.png";

typedef NS_ENUM(NSInteger, DCConnectionState) { DCDisconnected, DCConnecting, DCIdentifying, DCConnected };

@interface MSDiscord () <NSURLSessionWebSocketDelegate>
@property (nonatomic, strong) dispatch_queue_t q;
@property (nonatomic, strong) NSURLSession *session;
// DCServerCommunicator
@property (nonatomic, strong) NSURLSessionWebSocketTask *socket;
@property (nonatomic) DCConnectionState state;
@property (nonatomic) NSInteger sequenceNumber;
@property (nonatomic, copy) NSString *sessionId;
@property (nonatomic) BOOL shouldResume;
@property (nonatomic, strong) dispatch_source_t heartbeat;
@property (nonatomic) BOOL ackPending;
@property (nonatomic) int reconnectAttempts;
@property (nonatomic) BOOL authFailed;
@property (nonatomic, copy) NSString *token;
@property (nonatomic, copy) NSString *status;
// Core
@property (nonatomic, strong) NSDictionary *currentState;   // iPresence's {musicIsPlaying, metadata{title, artist, album, start, end}}
@property (nonatomic, strong) dispatch_source_t asleepTimer;
// PresenceUpdater
@property (nonatomic) BOOL cooldownActive, pendingUpdate;
@property (nonatomic, copy) NSString *lastSent;
// Pictures
@property (nonatomic, copy) NSString *artStep;    // what happened to the last cover (for the report)
@property (nonatomic, copy) NSString *musicIcon;   // mp:external/... of the Music icon
@property (nonatomic) BOOL musicIconLoading;
@property (nonatomic) CFAbsoluteTime iconWaitStart;      // holding the first status until the icon is ready
@property (nonatomic) CFAbsoluteTime graceUntil;         // "nothing playing" not shown before this (gap between songs)
@property (nonatomic) NSUInteger stopGeneration;
@property (nonatomic, copy) NSString *lastSentSong;
@property (nonatomic) CFAbsoluteTime lastSendTime;
@property (nonatomic, copy) NSString *musicIconApp;   // application the icon was proxied for
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSString *> *artCache;   // song -> asset id ("" = uploading)
@property (nonatomic, strong) NSData *artData;        // the phone's artwork for the current song
@property (nonatomic, copy) NSString *artKey;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSString *> *appAssets;   // our asset names -> ids in your application
@property (nonatomic, copy) NSString *appAssetsFor;   // which application appAssets lists
@property (nonatomic) BOOL listingAssets;
@property (nonatomic, copy) NSString *artProblem;
@end

@implementation MSDiscord

// Album covers already prepared (song -> picture), kept across resprings: preparing one takes a while.
static NSString *MSDArtCachePath(void) { return MSJBPath(@"/var/mobile/Library/MusicStuff/discord-art.plist"); }
static NSString *MSDIconCachePath(void) { return MSJBPath(@"/var/mobile/Library/MusicStuff/discord-icon.plist"); }

+ (instancetype)shared {
    static MSDiscord *d;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ d = [MSDiscord new]; });
    return d;
}

- (instancetype)init {
    if ((self = [super init])) {
        _q = dispatch_queue_create("musicstuff.discord", DISPATCH_QUEUE_SERIAL);
        NSOperationQueue *oq = [NSOperationQueue new];
        oq.underlyingQueue = _q;
        oq.maxConcurrentOperationCount = 1;
        _session = [NSURLSession sessionWithConfiguration:NSURLSessionConfiguration.ephemeralSessionConfiguration delegate:self delegateQueue:oq];
        _artCache = [NSMutableDictionary dictionary];
        NSDictionary *saved = [NSDictionary dictionaryWithContentsOfFile:MSDArtCachePath()];
        NSString *savedApp = saved[@"app"];
        if ([saved[@"covers"] isKindOfClass:NSDictionary.class] && [savedApp isEqualToString:MSDUserAppId() ?: @""])
            [_artCache addEntriesFromDictionary:saved[@"covers"]];
        _status = @"off";
        // The Music icon picture from last time, so the very first status after a respring already has it.
        NSDictionary *icon = [NSDictionary dictionaryWithContentsOfFile:MSDIconCachePath()];
        if ([icon[@"asset"] isKindOfClass:NSString.class] && [icon[@"app"] isKindOfClass:NSString.class]
            && NSDate.date.timeIntervalSince1970 - [icon[@"at"] doubleValue] < 3 * 86400) {   // refetched every few days
            _musicIcon = icon[@"asset"];
            _musicIconApp = icon[@"app"];
        }
    }
    return self;
}

static NSString *MSDToken(void) {
    NSString *t = [[MSP stringForKey:@"discordToken"] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] ?: @"";
    if ([t hasPrefix:@"\""] && [t hasSuffix:@"\""] && t.length > 2) t = [t substringWithRange:NSMakeRange(1, t.length - 2)];
    return t;
}
// iPresence: valOfShowAsDiscordStatus + a token.
static BOOL MSDEnabled(void) { return MSP.enabled && [MSP boolForKey:@"discordEnabled"] && MSDToken().length > 20; }

- (BOOL)isConnected {
    __block BOOL c;
    dispatch_sync(self.q, ^{ c = self.state == DCConnected; });
    return c;
}

- (NSString *)statusLine {
    __block NSString *s;
    dispatch_sync(self.q, ^{
        BOOL playing = [self.currentState[@"musicIsPlaying"] boolValue];
        s = [NSString stringWithFormat:@"%@%@%@; album art: %@", self.status, playing ? @", showing a song" : @"", self.musicIcon ? @"" : @", Music icon not loaded yet",
             !MSDUserAppId() ? @"needs an Application ID" : self.artProblem ?: [NSString stringWithFormat:@"ok (%lu uploaded; %@)", (unsigned long)self.appAssets.count, self.artStep ?: @"no cover sent yet"]];
    });
    return s;
}

#pragma mark - Settings (UserPreferences → Core settingsChanged)

- (void)prefsChanged {
    dispatch_async(self.q, ^{
        if (!MSDEnabled()) { [self sleep]; self.status = @"off"; return; }
        if (![MSDToken() isEqualToString:self.token ?: @""]) {
            // New login: start a fresh session (iPresence restarts the daemon's connection here).
            self.authFailed = NO;
            [self sleep];
            self.sessionId = nil;
        }
        self.lastSent = nil;
        [self core];
    });
}

#pragma mark - SpringBoard helper: the current state

- (void)nowPlaying:(NSDictionary *)info app:(NSString *)app {
    NSString *title = info[@"kMRMediaRemoteNowPlayingInfoTitle"], *artist = info[@"kMRMediaRemoteNowPlayingInfoArtist"], *album = info[@"kMRMediaRemoteNowPlayingInfoAlbum"];
    double duration = [info[@"kMRMediaRemoteNowPlayingInfoDuration"] doubleValue];
    double elapsed = [info[@"kMRMediaRemoteNowPlayingInfoElapsedTime"] doubleValue];
    BOOL playing = [info[@"kMRMediaRemoteNowPlayingInfoPlaybackRate"] doubleValue] > 0;
    id ts = info[@"kMRMediaRemoteNowPlayingInfoTimestamp"];
    if (playing && [ts isKindOfClass:NSDate.class]) elapsed += MAX(0, -[(NSDate *)ts timeIntervalSinceNow]);
    // iPresence's helper only follows the Music (iPod) app.
    BOOL isMusic = !app.length || [app isEqualToString:kMusicBundle];
    if (![title isKindOfClass:NSString.class] || !title.length || !isMusic) { playing = NO; }

    NSMutableDictionary *metadata = [NSMutableDictionary dictionary];
    if ([title isKindOfClass:NSString.class]) metadata[@"title"] = title;
    if ([artist isKindOfClass:NSString.class] && artist.length) metadata[@"artist"] = artist;
    if ([album isKindOfClass:NSString.class] && album.length) metadata[@"album"] = album;
    long long now = (long long)(NSDate.date.timeIntervalSince1970 * 1000);
    long long start = now - (long long)(MAX(elapsed, 0) * 1000);
    metadata[@"start"] = @(start);
    // iPresence uses now + duration here, which runs the time bar past the song's end; start + duration is the real end.
    metadata[@"end"] = @(start + (long long)(MAX(duration, 0) * 1000));
    NSDictionary *state = @{@"musicIsPlaying": @(playing), @"metadata": metadata};
    NSData *artData = [info[@"kMRMediaRemoteNowPlayingInfoArtworkData"] isKindOfClass:NSData.class] ? info[@"kMRMediaRemoteNowPlayingInfoArtworkData"] : nil;
    NSString *artKey = [NSString stringWithFormat:@"%@|%@|%@", metadata[@"title"] ?: @"", metadata[@"artist"] ?: @"", metadata[@"album"] ?: @""];

    dispatch_async(self.q, ^{
        if (artData.length) {
            BOOL newArt = ![artKey isEqualToString:self.artKey] || !self.artData;
            self.artKey = artKey; self.artData = artData;
            if (newArt && self.artCache[artKey] == nil && self.state == DCConnected) { self.lastSent = nil; [self jsonSender]; }
        } else if (![artKey isEqualToString:self.artKey]) { self.artKey = artKey; self.artData = nil; }
        // Same song, still playing/paused, start within 3 s (MediaRemote's elapsed time wobbles): nothing changed.
        NSDictionary *old = self.currentState;
        if (old && [old[@"musicIsPlaying"] isEqual:state[@"musicIsPlaying"]]
            && [old[@"metadata"][@"title"] ?: @"" isEqualToString:metadata[@"title"] ?: @""]
            && llabs([old[@"metadata"][@"start"] longLongValue] - start) < 3000) return;
        self.currentState = state;
        [self core];
    });
}

#pragma mark - Core

- (void)core {
    if (!self.currentState) return;
    if (!MSDEnabled()) { [self sleep]; return; }
    if ([self.currentState[@"musicIsPlaying"] boolValue]) {
        self.graceUntil = 0;
        self.stopGeneration++;
        [self setAwake];
        [self jsonSender];
    } else {
        // Between two songs Music briefly reports "nothing playing": only clear the status if it stays
        // that way for 4 s, so the next song simply replaces the last one.
        NSUInteger gen = ++self.stopGeneration;
        if (!self.graceUntil) self.graceUntil = CFAbsoluteTimeGetCurrent() + 4;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(4.1 * NSEC_PER_SEC)), self.q, ^{
            if (gen != self.stopGeneration || [self.currentState[@"musicIsPlaying"] boolValue]) return;
            [self jsonSender];         // clears the status
            [self setAsleepTimer];     // and signs off after 5 minutes of nothing playing
        });
    }
}

- (void)setAsleepTimer {
    if (self.asleepTimer || !self.socket) return;
    dispatch_source_t t = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, self.q);
    dispatch_source_set_timer(t, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(300 * NSEC_PER_SEC)), DISPATCH_TIME_FOREVER, NSEC_PER_SEC);
    __weak typeof(self) weakSelf = self;
    dispatch_source_set_event_handler(t, ^{ [weakSelf sleep]; weakSelf.status = @"asleep (nothing playing)"; });
    dispatch_resume(t);
    self.asleepTimer = t;
}

- (void)invalidateAsleepTimer {
    if (self.asleepTimer) { dispatch_source_cancel(self.asleepTimer); self.asleepTimer = nil; }
}

- (void)setAwake {
    [self invalidateAsleepTimer];
    if (self.socket || self.authFailed) return;
    [self startCommunicator];
}

- (void)sleep {
    [self invalidateAsleepTimer];
    [self disconnect];
    self.shouldResume = NO;
    self.reconnectAttempts = 0;
}

#pragma mark - PresenceUpdater

- (void)jsonSender {
    if (self.state != DCConnected) return;
    BOOL playing = [self.currentState[@"musicIsPlaying"] boolValue];
    if (!playing && CFAbsoluteTimeGetCurrent() < self.graceUntil) return;   // maybe just between songs
    // Hold the first status (up to 4 s) until Apple's Music icon is ready, so Discord never shows the app's own icon.
    if (playing && !self.musicIcon) {
        if (!self.iconWaitStart) {
            self.iconWaitStart = CFAbsoluteTimeGetCurrent();
            [self loadMusicIcon];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(4 * NSEC_PER_SEC)), self.q, ^{ [self jsonSender]; });
        }
        if (CFAbsoluteTimeGetCurrent() - self.iconWaitStart < 4) return;
    }
    NSString *song = playing ? self.currentState[@"metadata"][@"title"] : nil;
    BOOL newSong = playing && ![song ?: @"" isEqualToString:self.lastSentSong ?: @""];
    // The 5.5 s cooldown (iPresence's) is for small updates; a new song goes out right away.
    if (self.cooldownActive && !(newSong && CFAbsoluteTimeGetCurrent() - self.lastSendTime > 1.5)) { self.pendingUpdate = YES; return; }
    NSDictionary *activity = playing ? [self generateValidActivityJson] : nil;
    NSDictionary *presence = @{@"since": NSNull.null, @"activities": activity ? @[activity] : NSNull.null, @"status": @"idle", @"afk": @NO};
    NSData *d = [NSJSONSerialization dataWithJSONObject:presence options:NSJSONWritingSortedKeys error:nil];
    NSString *json = d ? [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] : nil;
    if ([json isEqualToString:self.lastSent]) return;
    self.lastSent = json;
    self.lastSentSong = song;
    self.lastSendTime = CFAbsoluteTimeGetCurrent();
    self.pendingUpdate = NO;
    [self startSenderCooldown];
    [self sendJSON:@{@"op": @3, @"d": presence}];
}

- (NSDictionary *)generateValidActivityJson {
    NSDictionary *m = self.currentState[@"metadata"];
    NSString *artist = m[@"artist"], *song = m[@"title"], *album = m[@"album"];
    NSString *name = artist ? [self trimString:artist toMaxLength:128] : @"iPod";
    NSString *details = song ? [self trimString:song toMaxLength:128] : @"Unknown Song";
    NSString *state = album ? [self trimString:[NSString stringWithFormat:@"%@ - %@", name, album] toMaxLength:128]
                            : [self trimString:[NSString stringWithFormat:@"%@ - Unknown Album", name] toMaxLength:128];
    NSMutableDictionary *json = [@{
        @"application_id": MSDAppId(),
        @"name": name,
        @"type": @2,
        @"state": state,
        @"details": details,
        @"timestamps": @{@"start": m[@"start"], @"end": m[@"end"]},
    } mutableCopy];

    // Pictures: the album cover (if found and turned on) with the Music icon in the corner, else the Music icon.
    NSMutableDictionary *assets = [NSMutableDictionary dictionary];
    NSString *key = [NSString stringWithFormat:@"%@|%@|%@", song ?: @"", artist ?: @"", album ?: @""];
    BOOL wantArt = [MSP boolForKey:@"discordArtwork"] && MSDUserAppId();
    NSString *art = wantArt ? self.artCache[key] : nil;
    if (wantArt && !art && [key isEqualToString:self.artKey] && self.artData) [self uploadArtwork:self.artData key:key];
    if (!self.musicIcon || ![self.musicIconApp isEqualToString:MSDAppId()]) [self loadMusicIcon];
    if (art.length) {
        assets[@"large_image"] = art;
        if (album) assets[@"large_text"] = [self trimString:album toMaxLength:128];
        if (self.musicIcon) { assets[@"small_image"] = self.musicIcon; assets[@"small_text"] = @"Apple Music"; }
    } else if (self.musicIcon) {
        assets[@"large_image"] = self.musicIcon;
        assets[@"large_text"] = @"Apple Music";
    }
    if (assets.count) json[@"assets"] = assets;
    return json;
}

- (void)startSenderCooldown {
    self.cooldownActive = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(5.5 * NSEC_PER_SEC)), self.q, ^{
        self.cooldownActive = NO;
        if (self.pendingUpdate) [self jsonSender];
    });
}

- (NSString *)trimString:(NSString *)string toMaxLength:(NSUInteger)maxLength {
    if (string.length < 2) string = [string stringByAppendingString:@"⠀"];   // Discord needs 2+ characters
    if (string.length <= maxLength) return string;
    NSString *substring = [string substringToIndex:maxLength - 3];
    NSRange range = [substring rangeOfCharacterFromSet:NSCharacterSet.whitespaceAndNewlineCharacterSet options:NSBackwardsSearch];
    if (range.location != NSNotFound) substring = [substring substringToIndex:range.location];
    return [substring stringByAppendingString:@"..."];
}

#pragma mark - DCServerCommunicator

- (void)startCommunicator {
    if (self.socket || !MSDEnabled()) return;
    self.token = MSDToken();
    self.state = DCConnecting;
    self.status = @"connecting";
    self.socket = [self.session webSocketTaskWithURL:[NSURL URLWithString:kGatewayURL]];
    self.socket.maximumMessageSize = 16 * 1024 * 1024;
    [self.socket resume];
    [self receive];
}

- (void)disconnect {
    if (self.heartbeat) { dispatch_source_cancel(self.heartbeat); self.heartbeat = nil; }
    if (self.socket) [self.socket cancelWithCloseCode:NSURLSessionWebSocketCloseCodeNormalClosure reason:nil];
    self.socket = nil;
    self.state = DCDisconnected;
    self.lastSent = nil;
}

// iPresence: back off 2, 4, 8 … 60 s and resume the session if there is one.
- (void)reconnect {
    [self disconnect];
    if (self.authFailed || !MSDEnabled()) return;
    NSTimeInterval delay = MIN(pow(2, self.reconnectAttempts) * 2, 60);
    self.reconnectAttempts++;
    self.shouldResume = self.sessionId != nil;
    self.status = [NSString stringWithFormat:@"reconnecting in %.0f s", delay];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), self.q, ^{
        if (!self.socket && [self.currentState[@"musicIsPlaying"] boolValue]) [self startCommunicator];
    });
}

- (void)forceReconnect {
    self.sessionId = nil;
    self.shouldResume = NO;
    [self reconnect];
}

- (void)receive {
    NSURLSessionWebSocketTask *task = self.socket;
    [task receiveMessageWithCompletionHandler:^(NSURLSessionWebSocketMessage *msg, NSError *err) {
        dispatch_async(self.q, ^{
            if (task != self.socket) return;
            if (err) {
                if (task.closeCode == 4004) {   // Authentication failed
                    self.authFailed = YES;
                    [self disconnect];
                    self.status = @"login rejected by Discord: log in again";
                    return;
                }
                [self reconnect];
                return;
            }
            NSData *data = msg.type == NSURLSessionWebSocketMessageTypeString ? [msg.string dataUsingEncoding:NSUTF8StringEncoding] : msg.data;
            NSDictionary *json = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
            if ([json isKindOfClass:NSDictionary.class]) [self processTextCallback:json];
            [self receive];
        });
    }];
}

- (void)processTextCallback:(NSDictionary *)r {
    NSInteger op = [r[@"op"] integerValue];
    switch (op) {
        case 10: {   // Hello
            double interval = [r[@"d"][@"heartbeat_interval"] doubleValue] / 1000.0;
            [self startHeartbeat:MAX(interval, 5)];
            if (self.shouldResume && self.sessionId) { [self sendResume]; self.shouldResume = NO; }
            else { self.state = DCIdentifying; [self sendIdentify]; }
            break;
        }
        case 0: {
            if (r[@"s"] != NSNull.null) self.sequenceNumber = [r[@"s"] integerValue];
            NSString *t = r[@"t"];
            if ([t isEqualToString:@"READY"]) {
                id sid = r[@"d"][@"session_id"];
                self.sessionId = [sid isKindOfClass:NSString.class] ? sid : nil;
            }
            if ([t isEqualToString:@"READY"] || [t isEqualToString:@"RESUMED"]) {
                self.state = DCConnected;
                self.status = @"connected";
                self.reconnectAttempts = 0;
                self.lastSent = nil;
                [self jsonSender];   // PresenceUpdater wakes on "connected"
            }
            break;
        }
        case 11: self.ackPending = NO; break;   // Heartbeat ACK
        case 1: [self sendHeartbeat]; break;    // Heartbeat request
        case 7: [self reconnect]; break;        // Reconnect
        case 9: [self forceReconnect]; break;   // Invalid session
        default: break;
    }
}

- (void)sendResume {
    [self sendJSON:@{@"op": @6, @"d": @{@"token": self.token ?: @"", @"session_id": self.sessionId ?: @"", @"seq": @(self.sequenceNumber)}}];
}

- (void)sendIdentify {
    [self sendJSON:@{@"op": @2, @"d": @{
        @"token": self.token ?: @"",
        @"properties": @{@"os": @"iOS", @"$browser": @"Discord iOS"},
        @"large_threshold": @"50",
    }}];
}

- (void)startHeartbeat:(double)interval {
    if (self.heartbeat) dispatch_source_cancel(self.heartbeat);
    self.ackPending = NO;
    dispatch_source_t t = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, self.q);
    uint64_t ns = (uint64_t)(interval * NSEC_PER_SEC);
    dispatch_source_set_timer(t, dispatch_time(DISPATCH_TIME_NOW, (int64_t)ns), ns, NSEC_PER_SEC);
    __weak typeof(self) weakSelf = self;
    dispatch_source_set_event_handler(t, ^{
        if (weakSelf.ackPending) { [weakSelf reconnect]; return; }   // no reply to the last heartbeat
        [weakSelf sendHeartbeat];
    });
    dispatch_resume(t);
    self.heartbeat = t;
}

- (void)sendHeartbeat {
    self.ackPending = YES;
    [self sendJSON:@{@"op": @1, @"d": @(self.sequenceNumber)}];
}

- (void)sendJSON:(NSDictionary *)dictionary {
    if (!self.socket || self.state == DCDisconnected) return;
    NSData *d = [NSJSONSerialization dataWithJSONObject:dictionary options:0 error:nil];
    if (!d) return;
    NSString *s = [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding];
    [self.socket sendMessage:[[NSURLSessionWebSocketMessage alloc] initWithString:s] completionHandler:^(NSError *e) {}];
}

#pragma mark - Pictures (through iPresence's application ID)

// Discord turns an outside image URL into an "mp:external/..." picture for an application.
- (void)proxyImage:(NSString *)url done:(void (^)(NSString *asset))done {
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:
        [NSURL URLWithString:[NSString stringWithFormat:@"https://discord.com/api/v9/applications/%@/external-assets", MSDAppId()]]];
    req.HTTPMethod = @"POST";
    [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    [req setValue:self.token ?: MSDToken() forHTTPHeaderField:@"Authorization"];
    req.HTTPBody = [NSJSONSerialization dataWithJSONObject:@{@"urls": @[url]} options:0 error:nil];
    [[self.session dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *r, NSError *e) {
        id json = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        NSString *path = [json isKindOfClass:NSArray.class] ? [[json firstObject] valueForKey:@"external_asset_path"] : nil;
        done([path isKindOfClass:NSString.class] ? [@"mp:" stringByAppendingString:path] : nil);
    }] resume];
}

// The official Apple Music icon (black and white since iOS 27), taken from Music's App Store listing.
- (void)loadMusicIcon {
    if (self.musicIconLoading || !MSDToken().length) return;
    self.musicIconLoading = YES;
    NSString *forApp = MSDAppId();
    NSURL *lookup = [NSURL URLWithString:[@"https://itunes.apple.com/lookup?id=" stringByAppendingString:kMusicAppStoreId]];
    [[self.session dataTaskWithURL:lookup completionHandler:^(NSData *data, NSURLResponse *r, NSError *e) {
        NSDictionary *json = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        NSString *url = [json isKindOfClass:NSDictionary.class] ? [[json[@"results"] firstObject] valueForKey:@"artworkUrl512"] : nil;
        if (![url isKindOfClass:NSString.class] || !url.length) url = kMusicIconFallback;
        else url = [url stringByReplacingOccurrencesOfString:@"512x512bb.jpg" withString:@"512x512bb.png"];
        [self proxyImage:url done:^(NSString *asset) {
            self.musicIconLoading = NO;
            if (!asset) return;
            self.musicIcon = asset;
            self.musicIconApp = forApp;
            [@{@"asset": asset, @"app": forApp, @"at": @(NSDate.date.timeIntervalSince1970)} writeToFile:MSDIconCachePath() atomically:YES];
            self.lastSent = nil;
            [self jsonSender];
        }];
    }] resume];
}

#pragma mark - Album cover from the phone (uploaded to your application)

static NSString *MSDAssetName(NSString *key) {
    // Asset names: lowercase letters, digits and _ only. A stable hash of the song so it's uploaded once.
    uint64_t h = 1469598103934665603ULL;
    for (NSUInteger i = 0; i < key.length; i++) { h ^= [key characterAtIndex:i]; h *= 1099511628211ULL; }
    return [NSString stringWithFormat:@"ms_%016llx", h];
}

- (NSMutableURLRequest *)appRequest:(NSString *)path method:(NSString *)method {
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:
        [NSString stringWithFormat:@"https://discord.com/api/v9/oauth2/applications/%@/assets%@", MSDUserAppId(), path ?: @""]]];
    req.HTTPMethod = method;
    [req setValue:self.token ?: MSDToken() forHTTPHeaderField:@"Authorization"];
    [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    return req;
}

// Square 512 px PNG (Discord wants rich presence pictures at least 512 px).
static NSData *MSDSquarePNG(NSData *data) {
    UIImage *img = [UIImage imageWithData:data];
    if (!img || img.size.width < 1) return nil;
    UIGraphicsImageRendererFormat *f = [UIGraphicsImageRendererFormat preferredFormat];
    f.scale = 1; f.opaque = YES;
    UIGraphicsImageRenderer *r = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(512, 512) format:f];
    return [r PNGDataWithActions:^(UIGraphicsImageRendererContext *ctx) {
        CGSize s = img.size;
        CGFloat k = 512 / MIN(s.width, s.height);
        CGSize d = CGSizeMake(s.width * k, s.height * k);
        [img drawInRect:CGRectMake((512 - d.width) / 2, (512 - d.height) / 2, d.width, d.height)];
    }];
}

- (void)uploadArtwork:(NSData *)data key:(NSString *)key {
    NSString *appId = MSDUserAppId();
    if (!appId) return;
    if (![self.appAssetsFor isEqualToString:appId]) {
        // First: see what's already in your application, so songs are only uploaded once.
        if (self.listingAssets) return;
        self.listingAssets = YES;
        [[self.session dataTaskWithRequest:[self appRequest:nil method:@"GET"] completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
            self.listingAssets = NO;
            NSInteger code = [r isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)r).statusCode : 0;
            id json = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
            if (code != 200 || ![json isKindOfClass:NSArray.class]) {
                self.artProblem = code == 403 || code == 404 ? @"that Application ID isn't one of your Discord apps" : [NSString stringWithFormat:@"couldn't read your app's assets (HTTP %ld)", (long)code];
                return;
            }
            self.artProblem = nil;
            self.appAssets = [NSMutableDictionary dictionary];
            for (NSDictionary *a in json)
                if ([a isKindOfClass:NSDictionary.class] && [a[@"name"] hasPrefix:@"ms_"]) self.appAssets[a[@"name"]] = [NSString stringWithFormat:@"%@", a[@"id"]];
            self.appAssetsFor = appId;
            [self uploadArtwork:data key:key];
        }] resume];
        return;
    }
    NSString *name = MSDAssetName(key);
    NSString *existing = self.appAssets[name];
    if (existing) { self.artCache[key] = @""; [self waitForAsset:existing key:key tries:45]; return; }   // already uploaded: just its picture link

    self.artCache[key] = @"";   // uploading
    if (self.artCache.count > 300) [self.artCache removeAllObjects];
    [self trimAssets];
    NSData *png = MSDSquarePNG(data);
    if (!png) { [self.artCache removeObjectForKey:key]; return; }
    NSMutableURLRequest *req = [self appRequest:nil method:@"POST"];
    req.HTTPBody = [NSJSONSerialization dataWithJSONObject:@{
        @"name": name, @"type": @"1",
        @"image": [@"data:image/png;base64," stringByAppendingString:[png base64EncodedStringWithOptions:0]],
    } options:0 error:nil];
    [[self.session dataTaskWithRequest:req completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
        NSInteger code = [r isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)r).statusCode : 0;
        id json = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
        id assetId = [json isKindOfClass:NSDictionary.class] ? json[@"id"] : nil;
        if (code / 100 != 2 || !assetId) {
            self.artProblem = [NSString stringWithFormat:@"upload failed (HTTP %ld)", (long)code];
            [self.artCache removeObjectForKey:key];
            return;
        }
        self.artProblem = nil;
        NSString *aid = [NSString stringWithFormat:@"%@", assetId];
        self.appAssets[name] = aid;
        [self waitForAsset:aid key:key tries:0];
    }] resume];
}

- (void)saveArtCache {
    NSMutableDictionary *covers = [NSMutableDictionary dictionary];
    [self.artCache enumerateKeysAndObjectsUsingBlock:^(NSString *k, NSString *v, BOOL *stop) { if (v.length) covers[k] = v; }];
    NSString *path = MSDArtCachePath();
    [NSFileManager.defaultManager createDirectoryAtPath:path.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
    [@{@"app": MSDUserAppId() ?: @"", @"covers": covers} writeToFile:path atomically:YES];
}

// A new asset takes a little while to reach Discord's servers: keep showing the Music icon until it's there.
- (void)waitForAsset:(NSString *)aid key:(NSString *)key tries:(int)tries {
    NSURL *u = [NSURL URLWithString:[NSString stringWithFormat:@"https://cdn.discordapp.com/app-assets/%@/%@.png", MSDUserAppId(), aid]];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:u];
    req.cachePolicy = NSURLRequestReloadIgnoringLocalCacheData;   // a plain download: HEAD never came back ready
    [[self.session dataTaskWithRequest:req completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
        NSInteger code = [r isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)r).statusCode : 0;
        if (code == 200 || tries >= 45) {   // ready (or 90 s passed: use it anyway)
            // Sent as an "mp:" picture link (like the Music icon), the asset number as a fallback.
            [self proxyImage:u.absoluteString done:^(NSString *asset) {
                dispatch_async(self.q, ^{
                    self.artCache[key] = asset.length ? asset : aid;
                    [self saveArtCache];
                    self.artStep = [NSString stringWithFormat:@"last cover ready as %@ after %d checks", asset.length ? @"a picture link" : @"an asset number", tries + 1];
                    self.lastSent = nil;
                    [self jsonSender];
                    // Discord can drop an update that comes right after the song change's: send again.
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(6 * NSEC_PER_SEC)), self.q, ^{ self.lastSent = nil; [self jsonSender]; });
                });
            }];
            return;
        }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2 * NSEC_PER_SEC)), self.q, ^{ [self waitForAsset:aid key:key tries:tries + 1]; });
    }] resume];
}

// Discord allows 300 assets per application: past 250 of ours, delete the oldest.
- (void)trimAssets {
    if (self.appAssets.count < 250) return;
    NSArray *ids = [self.appAssets.allValues sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
        return a.length != b.length ? (a.length < b.length ? NSOrderedAscending : NSOrderedDescending) : [a compare:b];
    }];
    for (NSString *aid in [ids subarrayWithRange:NSMakeRange(0, 50)]) {
        [[self.session dataTaskWithRequest:[self appRequest:[@"/" stringByAppendingString:aid] method:@"DELETE"] completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {}] resume];
        for (NSString *n in [self.appAssets allKeysForObject:aid]) [self.appAssets removeObjectForKey:n];
        for (NSString *k in [self.artCache allKeysForObject:aid]) [self.artCache removeObjectForKey:k];
    }
}

@end
