// The Music side of "Test Everything" (see Shared/MSSelfTest.h). Runs on the launch after the test
// turned every feature on: walks every tab, opens and closes Now Playing, checks everything that can be
// checked from here (SpringBoard, Up Next, lyrics, Discord, Last.fm, stats, lock screen), writes the
// report, puts the saved settings back and restarts Music, which then opens the report.
#import <UIKit/UIKit.h>
#import <notify.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import "MSSelfTestRun.h"
#import "../Shared/MSSelfTest.h"
#import "../Shared/MSPrefs.h"
#import "../Shared/MSCommon.h"
#import "../Shared/MSSettingsUI.h"
#import "MSFeatureCheck.h"
#import "MSNowPlaying.h"
#import "MSSettingsViewController.h"

static NSMutableString *gOut;
static NSUInteger gPass, gFail, gInfo;

static void Line(NSString *mark, NSString *name, NSString *detail) {
    if ([mark isEqualToString:@"PASS"]) gPass++; else if ([mark isEqualToString:@"FAIL"]) gFail++; else gInfo++;
    [gOut appendFormat:@"[%@] %@%@\n", mark, name, detail.length ? [@": " stringByAppendingString:detail] : @""];
}

static void After(double s, dispatch_block_t b) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(s * NSEC_PER_SEC)), dispatch_get_main_queue(), b);
}

static UIWindow *KeyWindow(void) {
    for (UIScene *sc in UIApplication.sharedApplication.connectedScenes) {
        if (![sc isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *w in ((UIWindowScene *)sc).windows) if (w.isKeyWindow) return w;
    }
    for (UIScene *sc in UIApplication.sharedApplication.connectedScenes)
        if ([sc isKindOfClass:UIWindowScene.class]) return ((UIWindowScene *)sc).windows.firstObject;
    return nil;
}

static UIViewController *Top(void) {
    UIViewController *vc = KeyWindow().rootViewController;
    while (vc.presentedViewController && !vc.presentedViewController.isBeingDismissed) vc = vc.presentedViewController;
    return vc;
}

static UITabBarController *Tabs(void) {
    UIViewController *root = KeyWindow().rootViewController;
    NSMutableArray *st = [NSMutableArray arrayWithObject:root ?: [UIViewController new]];
    while (st.count) {
        UIViewController *v = st.lastObject; [st removeLastObject];
        if ([v isKindOfClass:UITabBarController.class]) return (UITabBarController *)v;
        [st addObjectsFromArray:v.childViewControllers];
    }
    return nil;
}

static UIView *FindView(UIView *root, BOOL (^match)(UIView *v)) {
    NSMutableArray *st = [NSMutableArray arrayWithObject:root];
    NSUInteger n = 0;
    while (st.count && n++ < 6000) {
        UIView *v = st.lastObject; [st removeLastObject];
        if (match(v)) return v;
        [st addObjectsFromArray:v.subviews];
    }
    return nil;
}

// Runs Music's own tap handler on the mini player, the one a real tap triggers (ours, named MS…, skipped).
static NSString *gTapUsed;
static UIGestureRecognizerState MSEndedState(id self, SEL _cmd) { return UIGestureRecognizerStateEnded; }

// Music's handler checks that the tap finished (state == ended). For this one call only, the gesture
// reports "ended": a throwaway subclass of its class, swapped in and straight back out.
static void CallAsEndedTap(UIGestureRecognizer *gr, id target, SEL action) {
    Class orig = object_getClass(gr);
    NSString *name = [@"MSSelfTestEnded_" stringByAppendingString:NSStringFromClass(orig)];
    Class sub = NSClassFromString(name);
    if (!sub) {
        sub = objc_allocateClassPair(orig, name.UTF8String, 0);
        if (sub) {
            class_addMethod(sub, @selector(state), (IMP)MSEndedState, "q@:");
            objc_registerClassPair(sub);
        }
    }
    if (sub) object_setClass(gr, sub);
    @try { ((void (*)(id, SEL, id))objc_msgSend)(target, action, gr); } @catch (__unused NSException *e) {}
    if (sub) object_setClass(gr, orig);
}
static BOOL FireMusicTap(UIView *root) {
    gTapUsed = nil;
    NSMutableArray *st = [NSMutableArray arrayWithObject:root];
    while (st.count) {
        UIView *v = st.firstObject; [st removeObjectAtIndex:0];
        for (UIGestureRecognizer *gr in v.gestureRecognizers) {
            if (![gr isKindOfClass:UITapGestureRecognizer.class] || !gr.enabled) continue;
            if (((UITapGestureRecognizer *)gr).numberOfTapsRequired != 1) continue;   // not double-tap gestures
            NSArray *targets = nil;
            @try { targets = [gr valueForKey:@"_targets"]; } @catch (__unused NSException *e) {}
            for (id t in targets) {
                id target = nil;
                @try { target = [t valueForKey:@"_target"]; } @catch (__unused NSException *e) {}
                Ivar iv = class_getInstanceVariable([t class], "_action");
                if (!target || !iv) continue;
                // Only Music's own handler (its code lives in MusicApplication), not ours or UIKit's.
                const char *img = class_getImageName([target class]);
                if (!img || !strstr(img, "MusicApplication")) continue;
                SEL action = *(SEL *)((uint8_t *)(__bridge void *)t + ivar_getOffset(iv));
                if (!action || ![target respondsToSelector:action]) continue;
                gTapUsed = [NSString stringWithFormat:@"%@ -%@", NSStringFromClass([target class]), NSStringFromSelector(action)];
                CallAsEndedTap(gr, target, action);
                return YES;
            }
        }
        [st addObjectsFromArray:v.subviews];
    }
    return NO;
}

#pragma mark - Network / other-process checks

static void HTTP(NSString *url, NSDictionary *headers, void (^done)(NSInteger code, NSData *data)) {
    NSMutableURLRequest *r = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:url] cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:10];
    [headers enumerateKeysAndObjectsUsingBlock:^(id k, id v, BOOL *s) { [r setValue:v forHTTPHeaderField:k]; }];
    [[NSURLSession.sharedSession dataTaskWithRequest:r completionHandler:^(NSData *d, NSURLResponse *resp, NSError *e) {
        NSInteger code = [resp isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)resp).statusCode : 0;
        dispatch_async(dispatch_get_main_queue(), ^{ done(code, d); });
    }] resume];
}

static NSString *Enc(NSString *s) { return [s ?: @"" stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.URLQueryAllowedCharacterSet] ?: @""; }

// Steps run one after another; each calls next() when finished.
typedef void (^Step)(dispatch_block_t next);
static NSMutableDictionary *gState;   // selftest.plist, saved before every step so a crash can be traced and skipped

static void SaveProgress(NSUInteger i, NSString *name) {
    gState[@"next"] = @(i);
    if (name) gState[@"step"] = name; else [gState removeObjectForKey:@"step"];
    gState[@"log"] = [gOut copy];
    gState[@"counts"] = @[@(gPass), @(gFail), @(gInfo)];
    MSSelfTestWriteState(gState);
}

static void RunSteps(NSArray<NSArray *> *steps, NSUInteger i, dispatch_block_t done) {
    if (i >= steps.count) { SaveProgress(i, nil); done(); return; }
    __block BOOL called = NO;
    dispatch_block_t next = ^{ if (called) return; called = YES; RunSteps(steps, i + 1, done); };
    SaveProgress(i, steps[i][0]);
    @try { ((Step)steps[i][1])(next); } @catch (NSException *e) { Line(@"FAIL", @"Test step crashed", e.reason); next(); }
    After(20, next);   // never hang on one step
}

static NSArray<NSArray *> *Steps(void) {
    NSMutableArray<NSArray *> *s = [NSMutableArray array];

    // 1. Every tab.
    [s addObject:@[@"Visit every tab", ^(dispatch_block_t next) {
        UITabBarController *t = Tabs();
        if (!t) { Line(@"FAIL", @"Tabs", @"Music's tab bar controller wasn't found"); next(); return; }
        NSUInteger count = t.viewControllers.count, start = t.selectedIndex;
        __block NSUInteger i = 0;
        static void (^visit)(void);   // kept alive until the walk ends
        visit = ^{
            if (i >= count) {
                t.selectedIndex = start;
                Line(@"PASS", @"Tabs", [NSString stringWithFormat:@"opened all %lu tabs", (unsigned long)count]);
                After(1.0, next);
                // Last: this releases the block that is running right now, so nothing it holds may be used after.
                dispatch_async(dispatch_get_main_queue(), ^{ visit = nil; });
                return;
            }
            t.selectedIndex = i;
            NSString *name = t.viewControllers[i].tabBarItem.title ?: [NSString stringWithFormat:@"tab %lu", (unsigned long)i];
            Line(@"INFO", @"Tab", [NSString stringWithFormat:@"%@ (%@)", name, NSStringFromClass(t.selectedViewController.class)]);
            i++;
            After(1.6, ^{ if (visit) visit(); });
        };
        visit();
    }]];

    // 2. Open Now Playing from the mini player, wait, close it.
    [s addObject:@[@"Open and close Now Playing", ^(dispatch_block_t next) {
        UIWindow *w = KeyWindow();
        UIView *mini = FindView(w, ^BOOL(UIView *v) {
            NSString *n = NSStringFromClass(v.class);
            return ([n containsString:@"MiniPlayer"] || [n containsString:@"PaletteContainerView"]) && !v.hidden && v.alpha > 0.05 && v.window && v.bounds.size.height > 30;
        });
        if (!mini) { Line(@"INFO", @"Now Playing", @"no mini player (play a song before testing to cover Now Playing)"); next(); return; }
        BOOL tapped = FireMusicTap(mini);
        if (!tapped) { [mini accessibilityActivate]; }
        After(3.5, ^{
            UIViewController *top = Top();
            BOOL showing = [MSNowPlaying isNowPlayingController:top] || [NSStringFromClass(top.class) containsString:@"NowPlaying"];
            Line(showing ? @"PASS" : @"FAIL", @"Open Now Playing", showing ? NSStringFromClass(top.class)
                 : tapped ? [NSString stringWithFormat:@"ran Music's mini player tap (%@) but Now Playing didn't open", gTapUsed] : @"no Music tap handler found on the mini player");
            if (!showing) { next(); return; }
            After(3.0, ^{   // let lyrics, glass, sleep timer etc. attach and report
                [top dismissViewControllerAnimated:YES completion:nil];
                After(2.0, ^{
                    BOOL closed = ![MSNowPlaying isNowPlayingController:Top()];
                    Line(closed ? @"PASS" : @"FAIL", @"Close Now Playing", closed ? @"" : @"still open");
                    next();
                });
            });
        });
    }]];

    // 3. Current song.
    [s addObject:@[@"Now playing info", ^(dispatch_block_t next) {
        NSDictionary *song = [MSNowPlaying currentSongLookingAtScreen:YES];
        if ([song[@"title"] length]) Line(@"PASS", @"Now playing info", [NSString stringWithFormat:@"%@ — %@", song[@"title"], song[@"artist"] ?: @"?"]);
        else Line(@"INFO", @"Now playing info", @"no song (play something before testing for lyrics / Discord / lock screen checks)");
        next();
    }]];

    // 4. SpringBoard part (lock screen, Up Next host, Discord).
    [s addObject:@[@"SpringBoard part", ^(dispatch_block_t next) {
        static int token;
        if (!token) notify_register_check("com.musicstuff/selftest-pong", &token);
        notify_set_state(token, 0);
        notify_post("com.musicstuff/selftest-ping");
        After(1.5, ^{
            uint64_t v = 0;
            notify_get_state(token, &v);
            if (!(v & 1)) { Line(@"FAIL", @"SpringBoard part", @"didn't answer (respring, or MusicStuffSB isn't loaded)"); next(); return; }
            Line(@"PASS", @"SpringBoard part", @"answered");
            Line(v & 2 ? @"PASS" : @"FAIL", @"Up Next (NextUp 3) in SpringBoard", v & 2 ? @"loaded" : @"MusicStuffNextUp isn't loaded in SpringBoard");
            Line(v & 32 ? @"PASS" : @"FAIL", @"libSandy (needed by Up Next)", v & 32 ? @"installed" : @"not found");
            Line(v & 4 ? @"PASS" : @"INFO", @"SpringBoard sees the song", v & 4 ? @"yes" : @"nothing playing");
            if ([MSP boolForKey:@"reachPlayer"]) Line(v & 64 ? @"PASS" : @"FAIL", @"Reachability player", v & 64 ? @"hooked into Reachability (swipe down on the bottom edge to see it)" : @"Reachability's views weren't found on this iOS (see the lock screen report)");
            if (MSP.lsLyrics) Line(v & 16 ? @"PASS" : @"INFO", @"Lock screen lyrics file", v & 16 ? @"synced lyrics loaded for this song" : @"no synced lyrics for this song (or nothing playing)");
            if ([MSP boolForKey:@"discordEnabled"] && [MSP stringForKey:@"discordToken"].length)
                Line(v & 8 ? @"PASS" : (v & 4) ? @"FAIL" : @"INFO", @"Discord connection",
                     v & 8 ? @"connected" : (v & 4) ? @"not connected while a song plays (see the lock screen report's Discord line)"
                                                    : @"signed off because nothing is playing (like iPresence); play a song to test it");
            next();
        });
    }]];

    // 5. Up Next in Music.
    [s addObject:@[@"Up Next in Music", ^(dispatch_block_t next) {
        BOOL nu = NSClassFromString(@"NUNextUpManager") != nil;
        Line(nu ? @"PASS" : @"FAIL", @"Up Next (NextUp 3) in Music", nu ? @"loaded" : @"not loaded in Music");
        next();
    }]];

    // 6. Online lyrics (LRCLIB).
    [s addObject:@[@"Online lyrics", ^(dispatch_block_t next) {
        NSDictionary *song = [MSNowPlaying currentSongLookingAtScreen:NO];
        NSString *url = [song[@"title"] length]
            ? [NSString stringWithFormat:@"https://lrclib.net/api/search?track_name=%@&artist_name=%@", Enc(song[@"title"]), Enc(song[@"artist"])]
            : @"https://lrclib.net/api/search?q=hello";
        HTTP(url, @{@"User-Agent": @"MusicStuff"}, ^(NSInteger code, NSData *d) {
            id j = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
            NSUInteger hits = [j isKindOfClass:NSArray.class] ? [j count] : 0;
            Line(code == 200 ? @"PASS" : @"FAIL", @"Online lyrics (LRCLIB)",
                 code == 200 ? [NSString stringWithFormat:@"reachable, %lu result(s)%@", (unsigned long)hits, [song[@"title"] length] ? @" for this song" : @""]
                             : [NSString stringWithFormat:@"HTTP %ld", (long)code]);
            next();
        });
    }]];

    // 7. Discord login + Application ID.
    [s addObject:@[@"Discord", ^(dispatch_block_t next) {
        NSString *token = [MSP stringForKey:@"discordToken"];
        if (!token.length) { Line(@"INFO", @"Discord", @"not logged in"); next(); return; }
        HTTP(@"https://discord.com/api/v9/users/@me", @{@"Authorization": token}, ^(NSInteger code, NSData *d) {
            Line(code == 200 ? @"PASS" : @"FAIL", @"Discord login", code == 200 ? @"accepted" : [NSString stringWithFormat:@"rejected (HTTP %ld): log in again", (long)code]);
            NSString *app = [MSP stringForKey:@"discordAppId"];
            if (!app.length) { Line(@"INFO", @"Discord album art", @"no Application ID set (only the Music icon shows)"); next(); return; }
            HTTP([NSString stringWithFormat:@"https://discord.com/api/v9/oauth2/applications/%@/assets", Enc(app)], @{@"Authorization": token}, ^(NSInteger c2, NSData *d2) {
                Line(c2 == 200 ? @"PASS" : @"FAIL", @"Discord album art (Application ID)", c2 == 200 ? @"your app accepts uploads" : [NSString stringWithFormat:@"HTTP %ld: is that Application ID one of your apps?", (long)c2]);
                next();
            });
        });
    }]];

    // 8. Last.fm.
    [s addObject:@[@"Last.fm", ^(dispatch_block_t next) {
        if (![MSP stringForKey:@"lastfmSession"].length) { Line(@"INFO", @"Last.fm", @"not connected"); next(); return; }
        HTTP([NSString stringWithFormat:@"https://ws.audioscrobbler.com/2.0/?method=user.getinfo&user=%@&api_key=%@&format=json", Enc([MSP stringForKey:@"lastfmUser"]), Enc([MSP stringForKey:@"lastfmApiKey"])], nil, ^(NSInteger code, NSData *d) {
            Line(code == 200 ? @"PASS" : @"FAIL", @"Last.fm", code == 200 ? [NSString stringWithFormat:@"connected as %@", [MSP stringForKey:@"lastfmUser"]] : [NSString stringWithFormat:@"HTTP %ld", (long)code]);
            next();
        });
    }]];

    // 9. Stats + settings storage.
    [s addObject:@[@"Stats and settings", ^(dispatch_block_t next) {
        NSURL *c = [MSPrefs musicContainerURL];
        NSString *path = [c.path stringByAppendingPathComponent:@"Library/Application Support/MusicStuff/plays.json"];
        NSArray *plays = [NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:path] ?: NSData.data options:0 error:nil];
        Line(@"INFO", @"Listening stats", [NSString stringWithFormat:@"%lu plays recorded", (unsigned long)([plays isKindOfClass:NSArray.class] ? plays.count : 0)]);
        [MSP reload];
        Line([MSP boolForKey:@"enabled"] ? @"PASS" : @"FAIL", @"Settings storage", @"read back the test settings");
        next();
    }]];

    // 10. Everything the features themselves reported while the test ran.
    [s addObject:@[@"Feature reports", ^(dispatch_block_t next) {
        NSArray *reports = MSFeatureReports();
        [gOut appendString:@"\n== What each feature found in Music ==\n"];
        if (!reports.count) Line(@"FAIL", @"Feature reports", @"none came in");
        for (NSArray *r in reports) Line([r[1] boolValue] ? @"PASS" : @"FAIL", r[0], r[2]);
        next();
    }]];
    return s;
}

static void Finish(NSDictionary *state) {
    NSURL *lockCopy = [MSPrefs musicFileURL:@"lockscreen-report.txt"];
    NSString *lock = lockCopy ? [NSString stringWithContentsOfURL:lockCopy encoding:NSUTF8StringEncoding error:nil] : nil;
    NSDateFormatter *f = [NSDateFormatter new];
    f.dateStyle = NSDateFormatterMediumStyle; f.timeStyle = NSDateFormatterMediumStyle;
    NSString *head = [NSString stringWithFormat:@"MusicStuff %@ full test, %@ (iOS %@)\n%lu passed, %lu failed, %lu notes\n"
                      "Every feature was turned on for the test; your own settings were put back afterwards.\n\n",
                      MS_VERSION, [f stringFromDate:NSDate.date], UIDevice.currentDevice.systemVersion,
                      (unsigned long)gPass, (unsigned long)gFail, (unsigned long)gInfo];
    NSMutableString *all = [NSMutableString stringWithString:head];
    [all appendString:gOut];
    if (lock.length) [all appendFormat:@"\n== Lock screen (SpringBoard) ==\n%@\n", lock];
    NSURL *crash = [MSPrefs musicFileURL:@"crash-latest.txt"];
    NSString *crashText = crash ? [NSString stringWithContentsOfURL:crash encoding:NSUTF8StringEncoding error:nil] : nil;
    if (crashText.length) [all appendFormat:@"\n== Music's latest crash (last 6 hours) ==\n%@\n", crashText];
    NSURL *u = [MSPrefs musicFileURL:MSSelfTestReportName];
    [all writeToURL:u atomically:YES encoding:NSUTF8StringEncoding error:nil];

    MSSelfTestRestore(@"finished");
    After(0.8, ^{ notify_post("com.musicstuff/restart-music-fg"); });
}

static void ShowReport(void) {
    MSSelfTestWriteState(nil);
    __block int tries = 0;
    static void (^show)(void);   // kept alive until shown
    show = ^{
        UIViewController *top = Top();
        if (!top || !Tabs()) { if (++tries < 20) After(0.5, ^{ if (show) show(); }); else dispatch_async(dispatch_get_main_queue(), ^{ show = nil; }); return; }
        dispatch_async(dispatch_get_main_queue(), ^{ show = nil; });
        MSDiagnosticsController *d = [MSDiagnosticsController new];
        d.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone target:d action:@selector(ms_close)];
        UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:d];
        [top presentViewController:nav animated:YES completion:nil];
    };
    After(2.0, show);
}

void MSSelfTestOnLaunch(BOOL guardTripped) {
    NSDictionary *st = MSSelfTestState();
    if (!st) return;
    NSString *phase = st[@"phase"];
    if ([phase isEqualToString:@"done"]) { if (!guardTripped) ShowReport(); return; }
    if (![phase isEqualToString:@"armed"]) { MSSelfTestWriteState(nil); return; }

    NSInteger launches = [st[@"launches"] integerValue] + 1;
    gState = [st mutableCopy];
    gState[@"launches"] = @(launches);
    MSSelfTestWriteState(gState);
    notify_post("com.musicstuff/share-crash");   // SpringBoard copies the newest crash log summary over
    double age = NSDate.date.timeIntervalSince1970 - [st[@"started"] doubleValue];
    if (guardTripped || launches > 6 || age > 900) {
        NSString *why = guardTripped || launches > 6 ? @"Music kept closing with every feature on" : @"The test didn't finish within 15 minutes";
        NSMutableString *msg = [NSMutableString stringWithFormat:@"MusicStuff %@ full test\n\n[FAIL] %@. Your settings were put back.\n", MS_VERSION, why];
        if ([st[@"log"] length]) [msg appendFormat:@"\nWhat ran before that:\n%@", st[@"log"]];
        NSURL *crash = [MSPrefs musicFileURL:@"crash-latest.txt"];
        NSString *crashText = crash ? [NSString stringWithContentsOfURL:crash encoding:NSUTF8StringEncoding error:nil] : nil;
        if (crashText.length) [msg appendFormat:@"\n== Music's latest crash ==\n%@", crashText];
        [msg writeToURL:[MSPrefs musicFileURL:MSSelfTestReportName] atomically:YES encoding:NSUTF8StringEncoding error:nil];
        MSSelfTestRestore(why);
        if (!guardTripped) After(1, ^{ notify_post("com.musicstuff/restart-music-fg"); });
        return;
    }
    gOut = [NSMutableString stringWithString:st[@"log"] ?: @""];
    NSArray *counts = st[@"counts"];
    gPass = [counts.firstObject unsignedIntegerValue]; gFail = counts.count > 1 ? [counts[1] unsignedIntegerValue] : 0; gInfo = counts.count > 2 ? [counts[2] unsignedIntegerValue] : 0;
    NSUInteger startAt = 0;
    if (st[@"step"]) {
        // Music closed while this step ran: that's a crash. Note it and carry on with the next step.
        Line(@"FAIL", st[@"step"], @"Music crashed during this step (crash log at the end)");
        startAt = [st[@"next"] unsignedIntegerValue] + 1;
    } else if (launches > 1) {
        Line(@"FAIL", @"Starting Music with every feature on", @"Music crashed before the test began (crash log at the end)");
    }
    // Give Music time to build its screens and the features time to attach.
    After(5.0, ^{ RunSteps(Steps(), startAt, ^{ Finish(st); }); });
}

#pragma mark - Screenshots (testing builds only)

#if MS_DEV_TOOLS
#import "../Shared/MSShots.h"

static void ShotPost(uint64_t code) {
    static int token;
    if (!token) notify_register_check(MS_SHOT_NOTIFY, &token);
    notify_set_state(token, code);
    notify_post(MS_SHOT_NOTIFY);
}

static void ShotsFinish(void) {
    ShotPost(MSShotArmLock);
    MSShotsWriteState(@{@"phase": @"done", @"finished": @(NSDate.date.timeIntervalSince1970)});
    After(1.0, ^{
        UIAlertController *a = [UIAlertController alertControllerWithTitle:@"Screenshots taken"
            message:[NSString stringWithFormat:@"%lu so far. For the lock screen one, lock the phone and wake it with music playing (it's taken by itself). Then share them all from Settings → MusicStuff → Feature Check → Share Screenshots.", (unsigned long)MSShotsFiles().count]
            preferredStyle:UIAlertControllerStyleAlert];
        [a addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
        [Top() presentViewController:a animated:YES completion:nil];
    });
}

static void ShotsNowPlaying(void) {
    UITabBarController *tabs = Tabs();
    if (tabs.viewControllers.count) tabs.selectedIndex = 0;
    After(1.5, ^{
        UIView *mini = FindView(KeyWindow(), ^BOOL(UIView *v) {
            NSString *n = NSStringFromClass(v.class);
            return ([n containsString:@"MiniPlayer"] || [n containsString:@"PaletteContainerView"]) && !v.hidden && v.alpha > 0.05 && v.window && v.bounds.size.height > 30;
        });
        if (mini) FireMusicTap(mini);
        After(3.0, ^{
            BOOL open = [MSNowPlaying isNowPlayingController:Top()];
            if (open) ShotPost(MSShotNowPlaying);
            After(1.2, ^{
                if (open) [Top() dismissViewControllerAnimated:YES completion:nil];
                After(1.8, ^{
                    ShotPost(MSShotReach);   // SpringBoard opens Reachability, takes it, closes it (~4 s)
                    After(5.0, ^{ ShotsFinish(); });
                });
            });
        });
    });
}

static void ShotsTab(NSUInteger i) {
    UITabBarController *tabs = Tabs();
    NSUInteger count = MIN(tabs.viewControllers.count, (NSUInteger)9);
    if (i >= count) { ShotsNowPlaying(); return; }
    tabs.selectedIndex = i;
    After(2.0, ^{
        ShotPost(MSShotTab + i);
        After(1.0, ^{ ShotsTab(i + 1); });
    });
}

void MSShotsOnLaunch(void) {
    NSDictionary *st = MSShotsState();
    if (![st[@"phase"] isEqualToString:@"armed"]) return;
    NSMutableDictionary *n = [st mutableCopy];
    n[@"phase"] = @"running";   // a crash on the way doesn't start it again
    MSShotsWriteState(n);
    if (NSDate.date.timeIntervalSince1970 - [st[@"started"] doubleValue] > 600) return;
    ShotPost(MSShotPlay);   // SpringBoard presses play so the song screens have something
    After(3.5, ^{ ShotsTab(0); });
}
#endif
