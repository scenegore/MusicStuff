// MusicStuff 2 — Music app hooks (rootless, iOS 15–16)
//
// The iOS 16 Music app is mostly Swift with private class names, so this hooks public UIKit
// classes and recognizes Music's views by class name or accessibility label, rather than
// relying on exact Swift symbols. If an Apple update renames something, only that one
// feature stops working, and Feature Check (Settings → MusicStuff → Diagnostics) shows which.
//
// Hooks use the Objective-C runtime directly (MSHook in MSCommon.h); no Logos/Substrate.

#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
#import <os/lock.h>
#import "MSCommon.h"
#import "MSPrefs.h"
#import "MSTheme.h"
#import "MSImporter.h"
#import "MSNowPlaying.h"
#import "MSBackdrop.h"
#import "MSStats.h"
#import "MSFeatureCheck.h"
#import "MSSettingsViewController.h"
#import "MSLyrics.h"
#import "MSLibraryTools.h"
#import "MSTabPill.h"
#import "MSSelfTestRun.h"
void MSDebugDumpInstall(void);
void MSDebugDump(NSString *reason);
#import "MSNPGlass.h"

static const void *kOriginalTabsKey = &kOriginalTabsKey;
static const void *kTabKindKey = &kTabKindKey;
static const void *kStartTabDoneKey = &kStartTabDoneKey;
static const void *kMainTabBarKey = &kMainTabBarKey;
static const void *kRAHiddenKey = &kRAHiddenKey;
static const void *kRACutoffKey = &kRACutoffKey;
static const void *kLibraryCVKey = &kLibraryCVKey;   // Library home (holds Recently Added)
static const void *kRAInsetKey = &kRAInsetKey;

static const NSInteger kImportItemTag = 0x4D53;
static const NSInteger kSearchItemTag = 0x4D54;
static const NSInteger kMenuItemTag = 0x4D55;
static const NSInteger kBackItemTag = 0x4D56;

#pragma mark - Small helpers


static UIColor *MSAccent(void) { return MSOn() ? [[MSTheme current] effectiveAccent] : nil; }
static MSTheme *MSPalette(void) { MSTheme *t = [MSTheme current]; return (MSOn() && t.hasPalette) ? t : nil; }
static BOOL MSBackdropOn(void) { return MSOn() && [MSTheme current].backdropActive; }


static BOOL MSContainsAny(NSString *haystack, NSArray<NSString *> *needles) {
    for (NSString *n in needles) if ([haystack rangeOfString:n].location != NSNotFound) return YES;
    return NO;
}

#pragma mark - View classification (cached per class)

typedef NS_OPTIONS(uint32_t, MSViewFlags) {
    MSFlagUpsell    = 1 << 0,
    MSFlagRoute     = 1 << 1,
    MSFlagExplicit  = 1 << 2,
    MSFlagArtwork   = 1 << 3,
    MSFlagSeparator = 1 << 4,
    MSFlagNoRecolor = 1 << 5,   // artwork, video, our own backdrop: never touch their black
    MSFlagMiniPlayer = 1 << 6,  // the mini player bar above the tab bar
    MSFlagVolume    = 1 << 7,   // Now Playing volume slider (hidden before it's ever drawn)
    MSFlagComputed  = 1u << 31,
};

static NSMapTable<Class, NSNumber *> *gClassFlags;
static os_unfair_lock gClassFlagsLock = OS_UNFAIR_LOCK_INIT;

static MSViewFlags MSFlagsForClass(Class cls) {
    os_unfair_lock_lock(&gClassFlagsLock);
    if (!gClassFlags) gClassFlags = [NSMapTable strongToStrongObjectsMapTable];
    NSNumber *cached = [gClassFlags objectForKey:cls];
    os_unfair_lock_unlock(&gClassFlagsLock);
    if (cached) return cached.unsignedIntValue;

    MSViewFlags f = MSFlagComputed;
    // Walk up to the first UIKit class so Swift subclasses inherit their parent's role.
    for (Class c = cls; c && c != UIView.class; c = class_getSuperclass(c)) {
        NSString *n = NSStringFromClass(c).lowercaseString;
        if (MSContainsAny(n, @[@"upsell", @"subscriptionoffer", @"offerbanner", @"paywall", @"joinapplemusic", @"subscribebanner"])) f |= MSFlagUpsell;
        if (MSContainsAny(n, @[@"routepicker", @"routebutton"])) f |= MSFlagRoute;
        if (MSContainsAny(n, @[@"explicit"])) f |= MSFlagExplicit;
        if (MSContainsAny(n, @[@"artworkview", @"artworkcomponent", @"artworkimage", @"artworkcontainer"])) f |= MSFlagArtwork;
        if (MSContainsAny(n, @[@"separator", @"hairline"])) f |= MSFlagSeparator;
        if (MSContainsAny(n, @[@"artwork", @"video", @"avplayer", @"playerlayer", @"backdrop", @"motion"])) f |= MSFlagNoRecolor;
        if (c == cls && (MSContainsAny(n, @[@"miniplayer", @"nowplayingbar", @"minimizedplayer"]) || [n hasSuffix:@"palettecontainerview"])) f |= MSFlagMiniPlayer;
        if (MSContainsAny(n, @[@"volumeslider", @"volumeview", @"volumecontrol", @"mpvolume"])) f |= MSFlagVolume;
        if ([n hasPrefix:@"ui"] || [n hasPrefix:@"_ui"]) break;
    }
    os_unfair_lock_lock(&gClassFlagsLock);
    [gClassFlags setObject:@(f) forKey:cls];
    os_unfair_lock_unlock(&gClassFlagsLock);
    return f;
}

static void MSApplyRadius(UIView *v) {
    double r = MSP.artworkRadius;
    if (r <= 0) return;
    CGFloat side = MIN(v.bounds.size.width, v.bounds.size.height);
    if (side < 30) return;   // tiny glyphs, not artwork
    // Radius is a percentage of the artwork size so it looks the same on every screen.
    CGFloat radius = side * MIN(r, 50) / 100.0;
    if (fabs(v.layer.cornerRadius - radius) > 0.5) {
        v.layer.cornerRadius = radius;
        v.layer.cornerCurve = kCACornerCurveContinuous;
        v.layer.masksToBounds = YES;
    }
}

#pragma mark - Other tweaks' pure-black backgrounds (e.g. OLED dark mode tweaks)

static BOOL MSIsPureBlack(UIColor *c, UITraitCollection *tc) {
    if (!c) return NO;
    UIColor *r = tc ? [c resolvedColorWithTraitCollection:tc] : c;
    CGFloat R = 1, G = 1, B = 1, A = 0;
    if (![r getRed:&R green:&G blue:&B alpha:&A]) {
        CGFloat w = 1;
        if (![r getWhite:&w alpha:&A]) return NO;
        R = G = B = w;
    }
    return A > 0.9 && R < 0.03 && G < 0.03 && B < 0.03;
}

static BOOL MSIsPureWhite(UIColor *c, UITraitCollection *tc) {
    if (!c) return NO;
    UIColor *r = tc ? [c resolvedColorWithTraitCollection:tc] : c;
    CGFloat R = 0, G = 0, B = 0, A = 0;
    if (![r getRed:&R green:&G blue:&B alpha:&A]) {
        CGFloat w = 0;
        if (![r getWhite:&w alpha:&A]) return NO;
        R = G = B = w;
    }
    return A > 0.9 && R > 0.97 && G > 0.97 && B > 0.97;
}

// Light themes: Apple's (and other tweaks') plain white rows show up as white blocks, the same
// way pure black ones did on dark themes.
static BOOL MSLightOverrideActive(void) {
    if (!MSOn() || !MSP.overrideOtherTweaks) return NO;
    MSTheme *t = [MSTheme current];
    return t.hasPalette && !t.isDark && !t.backdropActive && !MSIsPureWhite(t.background, nil);
}

static BOOL MSOverrideActive(void) {
    if (!MSOn() || !MSP.overrideOtherTweaks) return NO;
    MSTheme *t = [MSTheme current];
    if (t.backdropActive) return YES;
    // A black theme (AMOLED) wants black, so leave it.
    return t.hasPalette && !MSIsPureBlack(t.background, nil);
}

// Replace a pure-black background with the theme's background (or transparent over a gradient/artwork background).
static UIColor *MSFixBlack(UIView *v, UIColor *c) {
    BOOL dark = MSOverrideActive(), light = MSLightOverrideActive();
    if (!c || (!dark && !light)) return c;
    if ([v isKindOfClass:UIImageView.class] || [v isKindOfClass:UIWindow.class] || [v isKindOfClass:MSBackdropView.class]) return c;
    if ([v.superview isKindOfClass:MSBackdropView.class]) return c;
    if (MSFlagsForClass(v.class) & MSFlagNoRecolor) return c;
    MSTheme *t = [MSTheme current];
    if (light && MSIsPureWhite(c, v.traitCollection)) return t.background;
    if (!dark || !MSIsPureBlack(c, v.traitCollection)) return c;
    return t.backdropActive ? UIColor.clearColor : t.background;
}

#pragma mark - Mini player gestures

static const void *kMiniKey = &kMiniKey;

@interface MSMiniPlayerGestures : NSObject <UIGestureRecognizerDelegate>
@end

@implementation MSMiniPlayerGestures
+ (instancetype)shared { static MSMiniPlayerGestures *g; static dispatch_once_t o; dispatch_once(&o, ^{ g = [self new]; }); return g; }
- (void)swiped:(UISwipeGestureRecognizer *)s { if (MSP.miniPlayerGestures) [MSNowPlaying skip:s.direction == UISwipeGestureRecognizerDirectionLeft ? 1 : -1]; }
- (void)pressed:(UILongPressGestureRecognizer *)lp {
    if (lp.state != UIGestureRecognizerStateBegan || !MSP.miniPlayerGestures) return;
    UIImpactFeedbackGenerator *h = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
    [h impactOccurred];
    [MSLibraryTools showMiniPlayerMenuFrom:lp.view];
}
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)a shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)b { return YES; }
@end

static void MSAttachMiniPlayer(UIView *v) {
    if (objc_getAssociatedObject(v, kMiniKey)) return;
    for (UIView *p = v.superview; p; p = p.superview) if (objc_getAssociatedObject(p, kMiniKey)) return;   // only the outermost bar
    if (v.bounds.size.width < 200 || v.bounds.size.height > 120) return;   // a bar, not the full player
    MSMiniPlayerGestures *g = [MSMiniPlayerGestures shared];
    for (NSNumber *dir in @[@(UISwipeGestureRecognizerDirectionLeft), @(UISwipeGestureRecognizerDirectionRight)]) {
        UISwipeGestureRecognizer *s = [[UISwipeGestureRecognizer alloc] initWithTarget:g action:@selector(swiped:)];
        s.direction = dir.unsignedIntegerValue;
        s.delegate = g;
        [v addGestureRecognizer:s];
    }
    UILongPressGestureRecognizer *lp = [[UILongPressGestureRecognizer alloc] initWithTarget:g action:@selector(pressed:)];
    lp.minimumPressDuration = 0.5;
    lp.delegate = g;
    [v addGestureRecognizer:lp];
    objc_setAssociatedObject(v, kMiniKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    MSFeatureReport(@"Mini player gestures", YES, NSStringFromClass(v.class));
}

static void MSProcessView(UIView *v) {
    if (!MSOn()) return;
    if (v.backgroundColor && ((MSOverrideActive() && MSIsPureBlack(v.backgroundColor, v.traitCollection)) ||
                              (MSLightOverrideActive() && MSIsPureWhite(v.backgroundColor, v.traitCollection)))) {
        v.backgroundColor = v.backgroundColor;   // runs through the setBackgroundColor: hook
    }
    MSViewFlags f = MSFlagsForClass(v.class);
    if (!(f & ~(MSFlagComputed | MSFlagNoRecolor))) return;
    MSPrefs *p = MSP;
    if ((f & MSFlagUpsell) && p.hideUpsells) MSForceHide(v, YES);
    if ((f & MSFlagRoute) && p.hideAirPlay) MSForceHide(v, YES);
    if ((f & MSFlagExplicit) && p.hideExplicit) MSForceHide(v, YES);
    if ((f & MSFlagSeparator) && p.hideSeparators) MSForceHide(v, YES);
    if ((f & MSFlagVolume) && p.hideVolumeSlider) MSForceHide(v, YES);
    if (f & MSFlagArtwork) MSApplyRadius(v);
    if (f & MSFlagMiniPlayer) MSTabPillAdoptMiniPlayer(v);
    if ((f & MSFlagMiniPlayer) && p.miniPlayerGestures) {
        // sized after layout, so try again shortly after it appears
        MSAttachMiniPlayer(v);
        __weak UIView *weakV = v;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ if (weakV.window) MSAttachMiniPlayer(weakV); });
    }
}

#pragma mark - Tabs

static NSArray<NSString *> *MSTabOrder(void) {
    // iOS 16 Music tab order, used only when a tab can't be recognized any other way.
    return @[@"listennow", @"browse", @"radio", @"library", @"search"];
}

static NSString *MSKindForTab(UIViewController *vc, NSUInteger index) {
    NSMutableArray *names = [NSMutableArray arrayWithObject:NSStringFromClass(vc.class)];
    if ([vc isKindOfClass:UINavigationController.class]) {
        UIViewController *root = ((UINavigationController *)vc).viewControllers.firstObject;
        if (root) [names addObject:NSStringFromClass(root.class)];
    }
    NSString *joined = [[names componentsJoinedByString:@" "] lowercaseString];
    if (MSContainsAny(joined, @[@"listennow", @"foryou", @"home"])) return @"listennow";
    if (MSContainsAny(joined, @[@"browse"])) return @"browse";
    if (MSContainsAny(joined, @[@"radio"])) return @"radio";
    if (MSContainsAny(joined, @[@"library"])) return @"library";
    if (MSContainsAny(joined, @[@"search"])) return @"search";

    NSString *title = vc.tabBarItem.title.lowercaseString ?: @"";
    NSDictionary *titles = @{@"listen now": @"listennow", @"browse": @"browse", @"radio": @"radio", @"library": @"library", @"search": @"search"};
    if (titles[title]) return titles[title];

    return index < MSTabOrder().count ? MSTabOrder()[index] : nil;
}

static BOOL MSTabHidden(NSString *kind) {
    MSPrefs *p = MSP;
    if ([kind isEqualToString:@"listennow"]) return p.hideListenNow;
    if ([kind isEqualToString:@"browse"]) return p.hideBrowse;
    if ([kind isEqualToString:@"radio"]) return p.hideRadio;
    if ([kind isEqualToString:@"search"]) return p.hideSearch && !p.hideTabBar;   // no tab bar: Search lives in the header
    return NO;   // Library always stays
}

static NSArray *MSFilterTabs(NSArray<UIViewController *> *vcs) {
    NSMutableArray *out = [NSMutableArray array];
    [vcs enumerateObjectsUsingBlock:^(UIViewController *vc, NSUInteger i, BOOL *stop) {
        NSString *kind = objc_getAssociatedObject(vc, kTabKindKey);
        if (!kind) {
            kind = MSKindForTab(vc, i);
            if (kind) objc_setAssociatedObject(vc, kTabKindKey, kind, OBJC_ASSOCIATION_COPY_NONATOMIC);
        }
        [out addObject:vc];   // keep every tab: Music maps titles/pages by index (removing one mislabels the rest)
    }];
    NSMutableArray *kinds = [NSMutableArray array];
    for (UIViewController *vc in vcs) [kinds addObject:objc_getAssociatedObject(vc, kTabKindKey) ?: @"?"];
    MSFeatureReport(@"Tabs recognized", ![kinds containsObject:@"?"], [kinds componentsJoinedByString:@", "]);
    return out.count ? out : vcs;
}

static void MSStyleTabBar(UITabBarController *tbc) {
    UITabBar *bar = tbc.tabBar;
    if (!objc_getAssociatedObject(tbc, kOriginalTabsKey)) return;
    objc_setAssociatedObject(bar, kMainTabBarKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    MSTabPillAdoptTabBar(bar);

    MSFeatureReport(@"Tab bar", YES, @"Main tab bar found");
    if (MSP.hideTabBar) {
        MSForceHide(bar, YES);
        bar.userInteractionEnabled = NO;
    } else {
        MSForceHide(bar, NO);
        bar.userInteractionEnabled = YES;
    }
    [bar invalidateIntrinsicContentSize];
    [tbc.view setNeedsLayout];

    if (!MSP.iconOnlyTabs) return;
    for (UITabBarItem *item in bar.items) {
        item.title = nil;
        item.imageInsets = UIEdgeInsetsMake(6, 0, -6, 0);
    }
}

static BOOL MSIsMainTabController(UITabBarController *tbc, NSArray *vcs) {
    return vcs.count >= 3 && vcs.count <= 6;
}

static NSHashTable<UITabBarController *> *gTabControllers;

// Which tab buttons to leave out (the tab itself stays in Music, see MSFilterTabs).
static BOOL MSTabIndexHidden(UITabBar *bar, NSUInteger index) {
    for (UITabBarController *tbc in gTabControllers.allObjects) {
        if (tbc.tabBar != bar) continue;
        NSArray *vcs = tbc.viewControllers;
        if (index >= vcs.count) return NO;
        return MSTabHidden(objc_getAssociatedObject(vcs[index], kTabKindKey));
    }
    return NO;
}

static void MSReapplyTabs(void) {
    for (UITabBarController *tbc in gTabControllers.allObjects) {
        NSArray *orig = objc_getAssociatedObject(tbc, kOriginalTabsKey);
        if (orig) [tbc setViewControllers:orig animated:NO];
    }
}

static NSString *MSTabKindOfNav(UIViewController *vc) {
    UINavigationController *nav = vc.navigationController;
    if (!nav || nav.viewControllers.firstObject != vc) return nil;
    return objc_getAssociatedObject(nav, kTabKindKey);
}

static BOOL MSSelectTab(UITabBarController *tbc, NSString *kind) {
    __block BOOL found = NO;
    [tbc.viewControllers enumerateObjectsUsingBlock:^(UIViewController *vc, NSUInteger i, BOOL *stop) {
        if ([objc_getAssociatedObject(vc, kTabKindKey) isEqualToString:kind]) {
            tbc.selectedIndex = i;
            found = *stop = YES;
        }
    }];
    return found;
}

static BOOL MSHasTab(UITabBarController *tbc, NSString *kind) {
    if (MSTabHidden(kind)) return NO;
    for (UIViewController *vc in tbc.viewControllers) if ([objc_getAssociatedObject(vc, kTabKindKey) isEqualToString:kind]) return YES;
    return NO;
}

#pragma mark - Navigation chrome (import, search, menu, back to Library)

static NSMutableArray *MSItemsWithoutTags(NSArray *items, NSArray<NSNumber *> *tags) {
    NSMutableArray *out = [NSMutableArray array];
    for (UIBarButtonItem *i in items) if (![tags containsObject:@(i.tag)]) [out addObject:i];
    return out;
}

static void MSPresentStats(UIViewController *from) {
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:[MSStatsViewController new]];
    nav.modalPresentationStyle = UIModalPresentationPageSheet;
    [from presentViewController:nav animated:YES completion:nil];
}

static void MSInstallLibraryChrome(UIViewController *vc) {
    UITabBarController *tbc = vc.tabBarController;
    __weak UIViewController *weakVC = vc;
    __weak UITabBarController *weakTBC = tbc;
    MSPrefs *p = MSP;

    // Left: import
    NSMutableArray *left = MSItemsWithoutTags(vc.navigationItem.leftBarButtonItems, @[@(kImportItemTag)]);
    if (p.importButton) {
        UIAction *pick = [UIAction actionWithTitle:@"Import Songs" image:[UIImage systemImageNamed:@"square.and.arrow.down"] identifier:nil handler:^(UIAction *a) {
            [[MSImportCoordinator shared] presentPickerFromViewController:weakVC];
        }];
        UIBarButtonItem *btn = [[UIBarButtonItem alloc] initWithPrimaryAction:pick];
        btn.image = [UIImage systemImageNamed:@"square.and.arrow.down"];
        btn.tag = kImportItemTag;
        btn.accessibilityLabel = @"Import Songs";
        [left addObject:btn];
    }
    vc.navigationItem.leftBarButtonItems = left;

    // Right: search + menu (appended after Apple's Edit button, so they sit to its left)
    NSMutableArray *right = MSItemsWithoutTags(vc.navigationItem.rightBarButtonItems, @[@(kSearchItemTag), @(kMenuItemTag)]);
    if (p.hideTabBar && tbc && MSHasTab(tbc, @"search")) {
        UIBarButtonItem *search = [[UIBarButtonItem alloc] initWithPrimaryAction:[UIAction actionWithTitle:@"Search"
            image:[UIImage systemImageNamed:@"magnifyingglass"] identifier:nil handler:^(UIAction *a) { MSSelectTab(weakTBC, @"search"); }]];
        search.image = [UIImage systemImageNamed:@"magnifyingglass"];
        search.tag = kSearchItemTag;
        [right addObject:search];
    }

    NSMutableArray *menu = [NSMutableArray array];
    [menu addObject:[UIAction actionWithTitle:@"MusicStuff Settings" image:[UIImage systemImageNamed:@"gearshape"] identifier:nil handler:^(UIAction *a) {
        if (weakVC) [MSSettingsViewController presentFrom:weakVC];
    }]];
    MSFeatureReport(@"Library header buttons", YES, @"Settings menu added to Library");
    if (p.smartShuffle) [menu addObject:[MSLibraryTools smartShuffleMenu]];
    if (p.editSongInfo) {
        [menu addObject:[UIAction actionWithTitle:@"Edit Current Song…" image:[UIImage systemImageNamed:@"pencil"] identifier:nil handler:^(UIAction *a) {
            [MSLibraryTools editCurrentSongFrom:weakVC];
        }]];
    }
    if (p.hideTabBar && tbc) {
        NSArray *tabs = @[@[@"listennow", @"Listen Now", @"play.circle"], @[@"browse", @"Browse", @"square.grid.2x2"],
                          @[@"radio", @"Radio", @"dot.radiowaves.left.and.right"]];
        for (NSArray *t in tabs) {
            if (!MSHasTab(tbc, t[0])) continue;
            NSString *kind = t[0];
            [menu addObject:[UIAction actionWithTitle:t[1] image:[UIImage systemImageNamed:t[2]] identifier:nil handler:^(UIAction *a) {
                MSSelectTab(weakTBC, kind);
            }]];
        }
    }
    if (p.statsEnabled) {
        [menu addObject:[UIAction actionWithTitle:@"Listening Stats" image:[UIImage systemImageNamed:@"chart.bar.xaxis"] identifier:nil handler:^(UIAction *a) {
            if (weakVC) MSPresentStats(weakVC);
        }]];
    }
    if (menu.count) {
        UIBarButtonItem *more = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"ellipsis.circle"]
                                                                  menu:[UIMenu menuWithTitle:@"MusicStuff" children:menu]];
        more.tag = kMenuItemTag;
        more.accessibilityLabel = @"More";
        [right addObject:more];
    }
    vc.navigationItem.rightBarButtonItems = right;
}

// Without a tab bar, every other tab's root screen gets a "Library" button to get back.
static void MSInstallBackToLibrary(UIViewController *vc, NSString *kind) {
    NSMutableArray *left = MSItemsWithoutTags(vc.navigationItem.leftBarButtonItems, @[@(kBackItemTag)]);
    if (MSP.hideTabBar && vc.tabBarController) {
        __weak UITabBarController *weakTBC = vc.tabBarController;
        UIBarButtonItem *back = [[UIBarButtonItem alloc] initWithPrimaryAction:[UIAction actionWithTitle:@"Library"
            image:[UIImage systemImageNamed:@"chevron.backward"] identifier:nil handler:^(UIAction *a) { MSSelectTab(weakTBC, @"library"); }]];
        back.tag = kBackItemTag;
        [left insertObject:back atIndex:0];
    }
    vc.navigationItem.leftBarButtonItems = left;
}

static void MSInstallChrome(UIViewController *vc) {
    NSString *kind = MSTabKindOfNav(vc);
    if (!kind) return;
    if ([kind isEqualToString:@"library"]) MSInstallLibraryChrome(vc);
    else MSInstallBackToLibrary(vc, kind);
}

static void MSRefreshAllChrome(void) {
    for (UITabBarController *tbc in gTabControllers.allObjects) {
        for (UIViewController *tab in tbc.viewControllers) {
            if ([tab isKindOfClass:UINavigationController.class]) {
                UIViewController *root = ((UINavigationController *)tab).viewControllers.firstObject;
                if (root) MSInstallChrome(root);
            }
        }
    }
}

#pragma mark - Library layout

static UICollectionView *MSFindCollectionView(UIView *v, int depth) {
    if ([v isKindOfClass:UICollectionView.class]) return (UICollectionView *)v;
    if (depth > 3) return nil;
    for (UIView *s in v.subviews) { UICollectionView *cv = MSFindCollectionView(s, depth + 1); if (cv) return cv; }
    return nil;
}

static BOOL MSViewHasText(UIView *v, NSString *text, int depth) {
    if ([v isKindOfClass:UILabel.class] && [((UILabel *)v).text caseInsensitiveCompare:text] == NSOrderedSame) return YES;
    if (depth > 4) return NO;
    for (UIView *s in v.subviews) if (MSViewHasText(s, text, depth + 1)) return YES;
    return NO;
}

// Music puts the account button in the navigation item's private large-title accessory slot.
static UIView *MSLargeTitleAccessory(UINavigationItem *item) {
    for (NSString *k in @[@"_largeTitleAccessoryView", @"largeTitleAccessoryView"]) {
        @try {
            id v = [item valueForKey:k];
            if ([v isKindOfClass:UIView.class]) return v;
        } @catch (__unused NSException *e) {}
    }
    return nil;
}

static void MSLibraryLayoutTick(UIViewController *vc) {
    // Account (profile) button next to the large title
    UIView *accessory = MSLargeTitleAccessory(vc.navigationItem);
    if (accessory) {
        MSFeatureReport(@"Account button", YES, [NSString stringWithFormat:@"Large-title accessory (%@)", NSStringFromClass(accessory.class)]);
        if (MSP.hideAccountButton) { MSForceHide(accessory, YES); accessory.alpha = 0; accessory.userInteractionEnabled = NO; }
        else if (objc_getAssociatedObject(accessory, kMSForceHiddenKey)) { MSForceHide(accessory, NO); accessory.alpha = 1; accessory.userInteractionEnabled = YES; }
    }
    UINavigationBar *bar = vc.navigationController.navigationBar;
    if (bar) {
        NSMutableArray *stack = [bar.subviews mutableCopy];
        NSUInteger visited = 0;
        while (stack.count && visited++ < 400) {
            UIView *v = stack.lastObject; [stack removeLastObject];
            [stack addObjectsFromArray:v.subviews];
            NSString *label = [NSString stringWithFormat:@"%@ %@ %@", v.accessibilityLabel ?: @"", v.accessibilityIdentifier ?: @"",
                               NSStringFromClass(v.class)].lowercaseString;
            // Fallback: any account/profile control or image in the bar (also walks the large-title view).
            BOOL isAccount = MSContainsAny(label, @[@"account", @"profile", @"avatar", @"personcircle", @"person.crop.circle"]);
            if (isAccount && ([v isKindOfClass:UIControl.class] || [v isKindOfClass:UIImageView.class] || v.isAccessibilityElement)) {
                if (!accessory) MSFeatureReport(@"Account button", YES, [NSString stringWithFormat:@"Found by label (%@)", NSStringFromClass(v.class)]);
                if (MSP.hideAccountButton) { MSForceHide(v, YES); v.alpha = 0; }
                else if (objc_getAssociatedObject(v, kMSForceHiddenKey)) { MSForceHide(v, NO); v.alpha = 1; }
            }
        }
        if (!accessory) MSFeatureReport(@"Account button", NO, @"No account button found in Library's title bar");
    }

    // "Recently Added" (the last section of Library)
    UICollectionView *cv = MSFindCollectionView(vc.view, 0);
    if (!cv) return;
    if (!objc_getAssociatedObject(cv, kLibraryCVKey)) {
        objc_setAssociatedObject(cv, kLibraryCVKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (![MSP.recentlyAddedColumns isEqualToString:@"default"]) [cv.collectionViewLayout invalidateLayout];
    }
    if (!MSP.hideRecentlyAdded) {
        if (objc_getAssociatedObject(cv, kRACutoffKey)) {
            for (UIView *s in cv.subviews) if (objc_getAssociatedObject(s, kRAHiddenKey)) {
                objc_setAssociatedObject(s, kRAHiddenKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                s.hidden = NO;
            }
            NSNumber *inset = objc_getAssociatedObject(cv, kRAInsetKey);
            if (inset) { UIEdgeInsets i = cv.contentInset; i.bottom = inset.doubleValue; cv.contentInset = i; }
            objc_setAssociatedObject(cv, kRACutoffKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            objc_setAssociatedObject(cv, kRAInsetKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        return;
    }

    CGFloat cutoff = CGFLOAT_MAX;
    for (UIView *s in cv.subviews) {
        if ([s isKindOfClass:UICollectionReusableView.class] && ![s isKindOfClass:UICollectionViewCell.class] && MSViewHasText(s, @"Recently Added", 0)) {
            cutoff = MIN(cutoff, s.frame.origin.y);
        }
    }
    MSFeatureReport(@"Recently Added header", cutoff != CGFLOAT_MAX || objc_getAssociatedObject(cv, kRACutoffKey) != nil, cutoff != CGFLOAT_MAX ? @"Found" : @"Heading not visible (English only)");
    NSNumber *stored = objc_getAssociatedObject(cv, kRACutoffKey);
    if (cutoff == CGFLOAT_MAX) { if (!stored) return; cutoff = stored.doubleValue; }
    objc_setAssociatedObject(cv, kRACutoffKey, @(cutoff), OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    for (UIView *s in cv.subviews) {
        if (![s isKindOfClass:UICollectionReusableView.class]) continue;
        BOOL below = s.frame.origin.y >= cutoff - 0.5;
        if (below) { s.hidden = YES; objc_setAssociatedObject(s, kRAHiddenKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC); }
        else if (objc_getAssociatedObject(s, kRAHiddenKey)) { s.hidden = NO; objc_setAssociatedObject(s, kRAHiddenKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC); }
    }
    // Stop scrolling into the empty space.
    if (!objc_getAssociatedObject(cv, kRAInsetKey)) objc_setAssociatedObject(cv, kRAInsetKey, @(cv.contentInset.bottom), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    CGFloat wantBottom = MIN(0, cutoff - cv.contentSize.height);
    if (fabs(cv.contentInset.bottom - wantBottom) > 1) {
        UIEdgeInsets i = cv.contentInset; i.bottom = wantBottom; cv.contentInset = i;
    }
}

#pragma mark - Hooks: colors

// One hook per UIColor class getter; `expr` returns a replacement or nil to keep Music's color.
#define MS_COLOR_HOOK(name, expr) \
    static UIColor *(*orig_##name)(id, SEL); \
    static UIColor *hook_##name(id self, SEL _cmd) { UIColor *c = (expr); return c ?: orig_##name(self, _cmd); }

static UIColor *MSBackdropTint(UIColor *themeColor, CGFloat white, CGFloat alpha) {
    MSTheme *t = [MSTheme current];
    return [(t.hasPalette ? themeColor : [UIColor colorWithWhite:white alpha:1]) colorWithAlphaComponent:alpha];
}

MS_COLOR_HOOK(sysBG,        MSBackdropOn() ? UIColor.clearColor : MSPalette().background)
MS_COLOR_HOOK(sysGroupedBG, MSBackdropOn() ? UIColor.clearColor : MSPalette().background)
MS_COLOR_HOOK(sysBG2,        MSBackdropOn() ? MSBackdropTint([MSTheme current].secondaryBackground, 0.12, 0.45) : MSPalette().secondaryBackground)
MS_COLOR_HOOK(sysGroupedBG2, MSBackdropOn() ? MSBackdropTint([MSTheme current].secondaryBackground, 0.12, 0.45) : MSPalette().secondaryBackground)
MS_COLOR_HOOK(sysBG3,        MSBackdropOn() ? MSBackdropTint([MSTheme current].tertiaryBackground, 0.18, 0.55) : MSPalette().tertiaryBackground)
MS_COLOR_HOOK(sysGroupedBG3, MSBackdropOn() ? MSBackdropTint([MSTheme current].tertiaryBackground, 0.18, 0.55) : MSPalette().tertiaryBackground)
MS_COLOR_HOOK(label,   MSPalette().text)
MS_COLOR_HOOK(label2,  MSPalette().secondaryText)
MS_COLOR_HOOK(label3,  MSPalette().tertiaryText)
MS_COLOR_HOOK(sep,     (MSOn() && MSP.hideSeparators) ? UIColor.clearColor : MSPalette().separator)
MS_COLOR_HOOK(opSep,   (MSOn() && MSP.hideSeparators) ? UIColor.clearColor : MSPalette().separator)
MS_COLOR_HOOK(pink,    MSAccent())

// Music's red/pink accent ships in its asset catalog.
static BOOL MSIsAccentName(NSString *name) {
    return name && MSContainsAny(name.lowercaseString, @[@"accent", @"tint", @"keycolor", @"systempink"]);
}
static UIColor *(*orig_colorNamedBundle)(id, SEL, NSString *, NSBundle *, UITraitCollection *);
static UIColor *hook_colorNamedBundle(id self, SEL _cmd, NSString *name, NSBundle *bundle, UITraitCollection *tc) {
    UIColor *a = MSAccent();
    if (a && MSIsAccentName(name)) return a;
    return orig_colorNamedBundle(self, _cmd, name, bundle, tc);
}
static UIColor *(*orig_colorNamed)(id, SEL, NSString *);
static UIColor *hook_colorNamed(id self, SEL _cmd, NSString *name) {
    UIColor *a = MSAccent();
    if (a && MSIsAccentName(name)) return a;
    return orig_colorNamed(self, _cmd, name);
}

#pragma mark - Hooks: fonts

static BOOL gStyleFonts;
static UIFont *MSFont(UIFont *f) { return gStyleFonts ? [[MSTheme current] styledFont:f] : f; }

static UIFont *(*orig_sysFont)(id, SEL, CGFloat);
static UIFont *hook_sysFont(id self, SEL _cmd, CGFloat s) { return MSFont(orig_sysFont(self, _cmd, s)); }
static UIFont *(*orig_sysFontW)(id, SEL, CGFloat, UIFontWeight);
static UIFont *hook_sysFontW(id self, SEL _cmd, CGFloat s, UIFontWeight w) { return MSFont(orig_sysFontW(self, _cmd, s, w)); }
static UIFont *(*orig_boldFont)(id, SEL, CGFloat);
static UIFont *hook_boldFont(id self, SEL _cmd, CGFloat s) { return MSFont(orig_boldFont(self, _cmd, s)); }
static UIFont *(*orig_prefFont)(id, SEL, UIFontTextStyle);
static UIFont *hook_prefFont(id self, SEL _cmd, UIFontTextStyle st) { return MSFont(orig_prefFont(self, _cmd, st)); }
static UIFont *(*orig_prefFontTC)(id, SEL, UIFontTextStyle, UITraitCollection *);
static UIFont *hook_prefFontTC(id self, SEL _cmd, UIFontTextStyle st, UITraitCollection *tc) { return MSFont(orig_prefFontTC(self, _cmd, st, tc)); }

#pragma mark - Hooks: windows

static BOOL MSIsMainWindow(UIWindow *w) {
    for (UITabBarController *tbc in gTabControllers.allObjects) if (tbc.viewIfLoaded.window == w) return YES;
    return NO;
}

static void (*orig_win_becomeKey)(UIWindow *, SEL);
static void hook_win_becomeKey(UIWindow *self, SEL _cmd) { orig_win_becomeKey(self, _cmd); [[MSTheme current] applyToWindow:self]; }
static void (*orig_win_makeKey)(UIWindow *, SEL);
static void hook_win_makeKey(UIWindow *self, SEL _cmd) { orig_win_makeKey(self, _cmd); [[MSTheme current] applyToWindow:self]; }
static void (*orig_win_layout)(UIWindow *, SEL);
static void hook_win_layout(UIWindow *self, SEL _cmd) {
    orig_win_layout(self, _cmd);
    if (MSBackdropOn() && MSIsMainWindow(self)) MSInstallBackdrop(self, nil);
    else if ([self viewWithTag:0x4D5342]) MSRemoveBackdrop(self);
}

#pragma mark - Hooks: views

static void (*orig_view_didMove)(UIView *, SEL);
static void hook_view_didMove(UIView *self, SEL _cmd) {
    orig_view_didMove(self, _cmd);
    if (self.window) MSProcessView(self);
}

static void (*orig_view_layout)(UIView *, SEL);
static void hook_view_layout(UIView *self, SEL _cmd) {
    orig_view_layout(self, _cmd);
    if (!MSOn()) return;
    MSViewFlags f = MSFlagsForClass(self.class);
    if (f & MSFlagArtwork) MSApplyRadius(self);
    if (f & MSFlagMiniPlayer) MSTabPillMiniLayout(self);
    // A plain slider labeled "Volume" (label can arrive after it's added): hide it on its first layout,
    // which still happens before it's drawn, so it never flashes.
    if (MSP.hideVolumeSlider && [self isKindOfClass:UISlider.class] && !MSIsForceHidden(self) &&
        [self.accessibilityLabel rangeOfString:@"volume" options:NSCaseInsensitiveSearch].location != NSNotFound) {
        MSForceHide(self, YES);
        MSFeatureReport(@"Volume slider", YES, @"Hidden before it's drawn");
    }
}

static void (*orig_view_setHidden)(UIView *, SEL, BOOL);
static void hook_view_setHidden(UIView *self, SEL _cmd, BOOL hidden) {
    if (!hidden && MSIsForceHidden(self)) hidden = YES;
    orig_view_setHidden(self, _cmd, hidden);
}

static void (*orig_view_setBG)(UIView *, SEL, UIColor *);
static void hook_view_setBG(UIView *self, SEL _cmd, UIColor *c) { orig_view_setBG(self, _cmd, MSFixBlack(self, c)); }

static UIBackgroundConfiguration *MSFixConfig(UIView *cell, UIBackgroundConfiguration *cfg) {
    UIColor *fixed = MSFixBlack(cell, cfg.backgroundColor);
    if (cfg && fixed != cfg.backgroundColor) { cfg = [cfg copy]; cfg.backgroundColor = fixed; }
    return cfg;
}
static void (*orig_tvcell_bgcfg)(UITableViewCell *, SEL, UIBackgroundConfiguration *);
static void hook_tvcell_bgcfg(UITableViewCell *self, SEL _cmd, UIBackgroundConfiguration *cfg) { orig_tvcell_bgcfg(self, _cmd, MSFixConfig(self, cfg)); }
static void (*orig_cvcell_bgcfg)(UICollectionViewCell *, SEL, UIBackgroundConfiguration *);
static void hook_cvcell_bgcfg(UICollectionViewCell *self, SEL _cmd, UIBackgroundConfiguration *cfg) { orig_cvcell_bgcfg(self, _cmd, MSFixConfig(self, cfg)); }

static void (*orig_tv_didMove)(UITableView *, SEL);
static void hook_tv_didMove(UITableView *self, SEL _cmd) {
    orig_tv_didMove(self, _cmd);
    if (!self.window) return;
    if (MSOn() && MSP.hideSeparators) self.separatorStyle = UITableViewCellSeparatorStyleNone;
    MSTheme *t = MSPalette();
    if (t && !t.backdropActive && self.style != UITableViewStylePlain) self.backgroundColor = t.background;
}

static CGSize (*orig_tabbar_sizeThatFits)(UITabBar *, SEL, CGSize);
static CGSize hook_tabbar_sizeThatFits(UITabBar *self, SEL _cmd, CGSize size) {
    CGSize r = orig_tabbar_sizeThatFits(self, _cmd, size);
    if (MSOn() && MSP.hideTabBar && objc_getAssociatedObject(self, kMainTabBarKey)) {
        r.height = self.window ? self.window.safeAreaInsets.bottom : 0;   // just the home-indicator area
    } else if (MSOn()) {
        r.height += MSTabPillExtraHeight(self);
    }
    return r;
}

#pragma mark - Hooks: grid columns

// The collection view whose layout is being built right now, so Library's Recently Added grid can
// have its own column count.
static __weak UICollectionView *gLayoutCV;

static NSInteger MSWantedColumns(void) {
    if (!MSOn()) return 2;
    NSString *v = MSP.gridColumns;
    UICollectionView *cv = gLayoutCV;
    if (cv && objc_getAssociatedObject(cv, kLibraryCVKey) && ![MSP.recentlyAddedColumns isEqualToString:@"default"]) v = MSP.recentlyAddedColumns;
    NSInteger n = v.integerValue;
    return n >= 2 && n <= 5 ? n : 2;
}

static NSInteger MSGridCount(NSInteger count) {
    if (count == 2) MSFeatureReport(@"Grid columns", YES, @"Music builds 2-column grids the standard way");
    return count == 2 ? MSWantedColumns() : count;
}
static id (*orig_group_count)(id, SEL, NSCollectionLayoutSize *, NSCollectionLayoutItem *, NSInteger);
static id hook_group_count(id self, SEL _cmd, NSCollectionLayoutSize *s, NSCollectionLayoutItem *i, NSInteger n) { return orig_group_count(self, _cmd, s, i, MSGridCount(n)); }
static id (*orig_group_repeat)(id, SEL, NSCollectionLayoutSize *, NSCollectionLayoutItem *, NSInteger);
static id hook_group_repeat(id self, SEL _cmd, NSCollectionLayoutSize *s, NSCollectionLayoutItem *i, NSInteger n) { return orig_group_repeat(self, _cmd, s, i, MSGridCount(n)); }

// Music's album grids give each item half the width (fractionalWidth 0.5) instead of a column
// count, so more columns also needs this: half-width items become 1/n.
static id (*orig_fracWidth)(id, SEL, CGFloat);
static id hook_fracWidth(id self, SEL _cmd, CGFloat fraction) {
    if (fabs(fraction - 0.5) < 0.001) {
        MSFeatureReport(@"Grid columns", YES, @"Music's grids use half-width items");
        NSInteger n = MSWantedColumns();
        if (n != 2) return orig_fracWidth(self, _cmd, 1.0 / n);
    }
    return orig_fracWidth(self, _cmd, fraction);
}

// Music's Library grids (Recently Added, Albums…) give items a fixed width of about half the screen.
// Only inside the Library tab: other tabs use half-width cards in sideways shelves.
static BOOL MSCVInLibrary(UICollectionView *cv) {
    for (UIResponder *r = cv; r; r = r.nextResponder) {
        if ([r isKindOfClass:UIViewController.class]) {
            UINavigationController *nav = ((UIViewController *)r).navigationController;
            return [objc_getAssociatedObject(nav, kTabKindKey) isEqualToString:@"library"];
        }
    }
    return NO;
}

static CGFloat gGridOrigW = 0, gGridNewW = 0;   // last width change in this layout pass, to shrink the matching heights
static id (*orig_absDim)(id, SEL, CGFloat);
static id hook_absDim(id self, SEL _cmd, CGFloat v) {
    UICollectionView *cv = gLayoutCV;
    if (!cv || !MSOn()) return orig_absDim(self, _cmd, v);
    CGFloat W = cv.bounds.size.width;
    if (W < 200 || !MSCVInLibrary(cv)) return orig_absDim(self, _cmd, v);
    NSInteger n = MSWantedColumns();
    if (v > W * 0.36 && v < W * 0.5) {
        MSFeatureReport(@"Grid columns", YES, [NSString stringWithFormat:@"Library grid items %.0fpt wide", v]);
        if (n == 2) return orig_absDim(self, _cmd, v);
        CGFloat spacing = W - 40 - 2 * v;
        if (spacing < 4 || spacing > 40) spacing = 16;
        CGFloat nv = floor((W - 40 - spacing * (n - 1)) / n);
        gGridOrigW = v; gGridNewW = nv;
        return orig_absDim(self, _cmd, nv);
    }
    // The item's height: artwork (same as the width) plus its text.
    if (gGridOrigW > 0 && v >= gGridOrigW && v < gGridOrigW + 100) return orig_absDim(self, _cmd, v - (gGridOrigW - gGridNewW));
    return orig_absDim(self, _cmd, v);
}

// Flow-layout grids (Library's Recently Added on iOS 16): resize half-width items to 1/n.
static NSInteger MSColumnsForCV(UICollectionView *cv) {
    NSString *v = MSP.gridColumns;
    if (objc_getAssociatedObject(cv, kLibraryCVKey) && ![MSP.recentlyAddedColumns isEqualToString:@"default"]) v = MSP.recentlyAddedColumns;
    NSInteger n = v.integerValue;
    return n >= 2 && n <= 5 ? n : 2;
}

static CGSize MSAdjustGridSize(UICollectionView *cv, UICollectionViewLayout *layout, CGSize sz) {
    if (!MSOn() || ![layout isKindOfClass:UICollectionViewFlowLayout.class] || !MSCVInLibrary(cv)) return sz;
    UICollectionViewFlowLayout *flow = (UICollectionViewFlowLayout *)layout;
    if (flow.scrollDirection != UICollectionViewScrollDirectionVertical) return sz;
    CGFloat W = cv.bounds.size.width;
    if (W < 200 || sz.width <= W * 0.36 || sz.width >= W * 0.5) return sz;
    MSFeatureReport(@"Grid columns", YES, [NSString stringWithFormat:@"Library grid items %.0fpt wide (flow layout)", sz.width]);
    NSInteger n = MSColumnsForCV(cv);
    if (n == 2) return sz;
    CGFloat avail = W - flow.sectionInset.left - flow.sectionInset.right - cv.contentInset.left - cv.contentInset.right;
    if (avail - 2 * sz.width > 40) avail = W - 40;   // margins come from elsewhere: Music uses 20pt
    CGFloat spacing = avail - 2 * sz.width;
    if (spacing < 4 || spacing > 40) spacing = 16;
    CGFloat nw = floor((avail - spacing * (n - 1)) / n);
    return CGSizeMake(nw, MAX(nw, sz.height - (sz.width - nw)));
}

static void MSHookFlowDelegate(id delegate) {
    SEL sel = @selector(collectionView:layout:sizeForItemAtIndexPath:);
    if (!delegate || ![delegate respondsToSelector:sel]) return;
    static NSMutableSet<Class> *done;
    if (!done) done = [NSMutableSet set];
    Class c = object_getClass(delegate);
    if ([done containsObject:c]) return;
    [done addObject:c];
    Method m = class_getInstanceMethod(c, sel);
    if (!m) return;
    IMP orig = method_getImplementation(m);
    IMP neu = imp_implementationWithBlock(^CGSize(id me, UICollectionView *cv, UICollectionViewLayout *l, NSIndexPath *ip) {
        CGSize sz = ((CGSize (*)(id, SEL, id, id, id))orig)(me, sel, cv, l, ip);
        return MSAdjustGridSize(cv, l, sz);
    });
    class_replaceMethod(c, sel, neu, method_getTypeEncoding(m));
}

static const void *kOrigItemSizeKey = &kOrigItemSizeKey;
static void (*orig_flow_prepare)(UICollectionViewFlowLayout *, SEL);
static void hook_flow_prepare(UICollectionViewFlowLayout *self, SEL _cmd) {
    UICollectionView *cv = self.collectionView;
    if (cv && MSOn() && MSCVInLibrary(cv)) {
        MSHookFlowDelegate(cv.delegate);
        // Fixed itemSize (no delegate method): adjust it directly, from the original size.
        NSValue *o = objc_getAssociatedObject(self, kOrigItemSizeKey);
        CGSize base = o ? o.CGSizeValue : self.itemSize;
        CGSize want = MSAdjustGridSize(cv, self, base);
        if (!CGSizeEqualToSize(want, base) && !o) objc_setAssociatedObject(self, kOrigItemSizeKey, [NSValue valueWithCGSize:base], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (o || !CGSizeEqualToSize(want, base)) if (!CGSizeEqualToSize(self.itemSize, want)) self.itemSize = want;
    }
    orig_flow_prepare(self, _cmd);
}

static void (*orig_comp_prepare)(UICollectionViewLayout *, SEL);
static void hook_comp_prepare(UICollectionViewLayout *self, SEL _cmd) {
    UICollectionView *prev = gLayoutCV;
    gLayoutCV = self.collectionView;
    gGridOrigW = gGridNewW = 0;
    orig_comp_prepare(self, _cmd);
    gLayoutCV = prev;
    gGridOrigW = gGridNewW = 0;
}

#pragma mark - Hooks: tab bar controller

static void (*orig_tbc_setVCs)(UITabBarController *, SEL, NSArray *, BOOL);
static void hook_tbc_setVCs(UITabBarController *self, SEL _cmd, NSArray *vcs, BOOL animated) {
    if (MSIsMainTabController(self, vcs)) {
        if (!gTabControllers) gTabControllers = [NSHashTable weakObjectsHashTable];
        [gTabControllers addObject:self];
        objc_setAssociatedObject(self, kOriginalTabsKey, vcs, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        vcs = MSFilterTabs(vcs);
    }
    orig_tbc_setVCs(self, _cmd, vcs, animated);
    MSStyleTabBar(self);
    if (objc_getAssociatedObject(self, kOriginalTabsKey)) dispatch_async(dispatch_get_main_queue(), ^{ MSRefreshAllChrome(); });
}

static void (*orig_tbc_didAppear)(UITabBarController *, SEL, BOOL);
static void hook_tbc_didAppear(UITabBarController *self, SEL _cmd, BOOL animated) {
    orig_tbc_didAppear(self, _cmd, animated);
    MSStyleTabBar(self);
    if (objc_getAssociatedObject(self, kStartTabDoneKey) || !objc_getAssociatedObject(self, kOriginalTabsKey)) return;
    objc_setAssociatedObject(self, kStartTabDoneKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    NSString *want = MSP.startTab;
    if (!want.length || [want isEqualToString:@"default"]) want = MSP.hideTabBar ? @"library" : nil;
    if (want) MSSelectTab(self, want);
    NSString *cur = self.selectedViewController ? objc_getAssociatedObject(self.selectedViewController, kTabKindKey) : nil;
    if (cur && MSTabHidden(cur)) MSSelectTab(self, @"library");
}

#pragma mark - Hooks: view controllers

static BOOL MSNeedsModalBackdrop(UIViewController *vc) {
    if (!vc.presentingViewController || vc.parentViewController) return NO;
    for (Class c in @[UIAlertController.class, UIActivityViewController.class, UIDocumentPickerViewController.class, UISearchController.class]) {
        if ([vc isKindOfClass:c]) return NO;
    }
    NSString *n = NSStringFromClass(vc.class).lowercaseString;
    if (MSContainsAny(n, @[@"nowplaying", @"picker", @"menu", @"popover", @"remote", @"contextmenu"])) return NO;
    if ([vc isKindOfClass:UINavigationController.class]) {
        UIViewController *root = ((UINavigationController *)vc).viewControllers.firstObject;
        if (root && MSContainsAny(NSStringFromClass(root.class).lowercaseString, @[@"nowplaying"])) return NO;
    }
    UIModalPresentationStyle s = vc.modalPresentationStyle;
    return s != UIModalPresentationOverFullScreen && s != UIModalPresentationOverCurrentContext && s != UIModalPresentationPopover;
}

static void (*orig_vc_willAppear)(UIViewController *, SEL, BOOL);
static void hook_vc_willAppear(UIViewController *self, SEL _cmd, BOOL animated) {
    orig_vc_willAppear(self, _cmd, animated);
    if (!MSOn()) return;
    // Opening Now Playing: the screen behind shrinks into a card that clips the pill. Hide it until
    // Now Playing closes again (Music hides the tab bar meanwhile anyway).
    if ([NSStringFromClass(self.class) containsString:@"NowPlayingViewController"]) {
        BOOL opening = !self.viewIfLoaded.window;
        for (UIViewController *c = self; c && !opening; c = c.parentViewController) if (c.isBeingPresented || c.isMovingToParentViewController) opening = YES;
        if (opening) {
            MSTabPillSuspend(YES);
            MSTabPillNPOpening(YES);
            MSAfter(0.15, ^{ MSDebugDump(@"opening"); });
            id<UIViewControllerTransitionCoordinator> tc = self.transitionCoordinator;
            if (tc) [tc animateAlongsideTransition:nil completion:^(id<UIViewControllerTransitionCoordinatorContext> ctx) { MSTabPillNPOpening(NO); }];
            else MSTabPillNPOpening(NO);
        }
    }
    MSInstallChrome(self);
    if (MSBackdropOn() && MSNeedsModalBackdrop(self)) MSInstallBackdrop(self.view, nil);
}

static void (*orig_vc_didAppear)(UIViewController *, SEL, BOOL);
static void hook_vc_didAppear(UIViewController *self, SEL _cmd, BOOL animated) {
    orig_vc_didAppear(self, _cmd, animated);
    if (MSOn() && [MSNowPlaying isNowPlayingController:self]) [MSNowPlaying attachToController:self];
}

// No "card stack": opening Now Playing shrinks the container holding the whole app (tab bar controller)
// into a rounded card. Keep that container full-screen and square.
static BOOL MSHoldsTabBarController(UIView *v) {
    for (UIView *s in v.subviews) {
        if ([s.nextResponder isKindOfClass:UITabBarController.class]) return YES;
        for (UIView *t in s.subviews) if ([t.nextResponder isKindOfClass:UITabBarController.class]) return YES;
    }
    return NO;
}
static BOOL MSPinContainer(UIView *v) {
    return MSOn() && v.superview && v.window && v.superview.bounds.size.height >= 400 && MSHoldsTabBarController(v);
}
static void (*orig_ds_setFrame)(UIView *, SEL, CGRect);
static void hook_ds_setFrame(UIView *self, SEL _cmd, CGRect f) {
    if (MSPinContainer(self)) f = self.superview.bounds;
    orig_ds_setFrame(self, _cmd, f);
}
static void (*orig_ds_setBounds)(UIView *, SEL, CGRect);
static void hook_ds_setBounds(UIView *self, SEL _cmd, CGRect b) {
    if (MSPinContainer(self)) b.size = self.superview.bounds.size;
    orig_ds_setBounds(self, _cmd, b);
}
static void (*orig_ds_setCenter)(UIView *, SEL, CGPoint);
static void hook_ds_setCenter(UIView *self, SEL _cmd, CGPoint c) {
    if (MSPinContainer(self)) c = CGPointMake(CGRectGetMidX(self.superview.bounds), CGRectGetMidY(self.superview.bounds));
    orig_ds_setCenter(self, _cmd, c);
}
static void (*orig_ds_setTransform)(UIView *, SEL, CGAffineTransform);
static void hook_ds_setTransform(UIView *self, SEL _cmd, CGAffineTransform t) {
    if (MSPinContainer(self)) {
        t = CGAffineTransformIdentity;
        if (self.layer.cornerRadius > 0) self.layer.cornerRadius = 0;
    }
    orig_ds_setTransform(self, _cmd, t);
}

// Closing Now Playing: Music shrinks the whole screen into the mini player's bar shape. With the
// circle there is no bar, so fade it out over the end of the animation instead.
static void (*orig_vc_willDisappear)(UIViewController *, SEL, BOOL);
static void hook_vc_willDisappear(UIViewController *self, SEL _cmd, BOOL animated) {
    orig_vc_willDisappear(self, _cmd, animated);
    if (!MSOn() || ![NSStringFromClass(self.class) containsString:@"NowPlayingViewController"]) return;
    // Only when Now Playing itself goes away, not when something (the queue, a menu) covers it.
    BOOL closing = NO;
    for (UIViewController *c = self; c; c = c.parentViewController) if (c.isBeingDismissed || c.isMovingFromParentViewController) closing = YES;
    if (!closing) return;
    MSAfter(0.12, ^{ MSDebugDump(@"closing"); });
    if (![MSP.miniPlayerStyle isEqualToString:@"circle"] || !MSP.pillTabBar) return;
    // Fade the sheet itself (its rounded dark container), not just the player inside it: the container
    // ends up over the tab pill and cut its top off in 2.0.14.
    UIView *v = self.presentationController.presentedView ?: self.viewIfLoaded;
    if (!v) v = self.viewIfLoaded;
    id<UIViewControllerTransitionCoordinator> tc = self.transitionCoordinator;
    if (!v || !tc) return;
    MSTabPillShowForClose();
    [tc animateAlongsideTransition:^(id<UIViewControllerTransitionCoordinatorContext> ctx) {
        [UIView animateKeyframesWithDuration:0 delay:0 options:0 animations:^{
            [UIView addKeyframeWithRelativeStartTime:0.35 relativeDuration:0.45 animations:^{ v.alpha = 0; }];
        } completion:nil];
    } completion:^(id<UIViewControllerTransitionCoordinatorContext> ctx) {
        v.alpha = 1;   // drag let go: back to normal; closed: it's off screen, and must be visible next time
        if (ctx.isCancelled) MSTabPillSuspend(YES);   // Now Playing stays open: hide the pill again
        else MSTabPillFadeIn();                         // closed: Music shows the bar now, fade it in
    }];
}

static void (*orig_vc_didLayout)(UIViewController *, SEL);
static void hook_vc_didLayout(UIViewController *self, SEL _cmd) {
    orig_vc_didLayout(self, _cmd);
    if (!MSOn()) return;
    // Attach as soon as Now Playing is laid out in a window (not after it appears), so the old look doesn't flash.
    if ([NSStringFromClass(self.class) rangeOfString:@"NowPlaying"].location != NSNotFound && [MSNowPlaying isNowPlayingController:self])
        [MSNowPlaying attachToController:self];
    [MSNowPlaying layoutTickForController:self];
    if ([MSTabKindOfNav(self) isEqualToString:@"library"]) MSLibraryLayoutTick(self);
}

#pragma mark - Hooks: playback speed

static void MSTrackPlayer(AVPlayer *p) {
    if (!gMSPlayers) gMSPlayers = [NSHashTable weakObjectsHashTable];
    [gMSPlayers addObject:p];
}
static void (*orig_av_setRate)(AVPlayer *, SEL, float);
static void hook_av_setRate(AVPlayer *self, SEL _cmd, float rate) {
    MSTrackPlayer(self);
    MSFeatureReport(@"Playback speed", YES, @"Music's player found");
    if (gMSSpeed != 1.0f && fabsf(rate - 1.0f) < 0.001f) rate = gMSSpeed;
    orig_av_setRate(self, _cmd, rate);
}
static void (*orig_av_play)(AVPlayer *, SEL);
static void hook_av_play(AVPlayer *self, SEL _cmd) {
    MSTrackPlayer(self);
    orig_av_play(self, _cmd);
    if (gMSSpeed != 1.0f) [self setRate:1.0f];
}

#pragma mark - Hooks: haptics

static void (*orig_ctl_send)(UIControl *, SEL, SEL, id, UIEvent *);
static void hook_ctl_send(UIControl *self, SEL _cmd, SEL action, id target, UIEvent *event) {
    orig_ctl_send(self, _cmd, action, target, event);
    if (!MSP.haptics || event.type != UIEventTypeTouches) return;
    if ([self isKindOfClass:UISlider.class] || [self isKindOfClass:UITextField.class]) return;
    static UIImpactFeedbackGenerator *gen;
    static CFTimeInterval last;
    CFTimeInterval now = CACurrentMediaTime();
    if (now - last < 0.08) return;
    last = now;
    if (!gen) gen = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
    [gen impactOccurred];
}

#pragma mark - Prefs

static void MSApplyGlassLook(void) {
    MSTheme *t = [MSTheme current];
    UIColor *fill = t.hasPalette ? t.secondaryBackground : nil;
    [MSGlassView setGlobalLook:MSP.glassLook fill:fill tinted:MSP.glassThemeTint && t.hasPalette];
}

// Column settings take effect at once: redo every Library grid's layout.
static void MSRelayoutLibraryGrids(void) {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *w in ((UIWindowScene *)scene).windows) {
            MSWalk(w, 4000, ^BOOL(UIView *v) {
                if (![v isKindOfClass:UICollectionView.class]) return YES;
                UICollectionView *cv = (UICollectionView *)v;
                UICollectionViewLayout *l = cv.collectionViewLayout;
                if ([l isKindOfClass:UICollectionViewFlowLayout.class] && MSCVInLibrary(cv)) {
                    [l invalidateLayout];
                    [cv reloadData];
                }
                return YES;
            });
        }
    }
}

static void MSPrefsChanged(void) {
    [MSP reload];
    [[MSTheme current] rebuild];
    MSApplyGlassLook();
    if (!MSP.adaptiveAccent && ![MSTheme current].isDynamic) [MSTheme current].artworkAccent = nil;
    gStyleFonts = MSP.enabled && ![MSP.fontDesign isEqualToString:@"default"];
    os_unfair_lock_lock(&gClassFlagsLock);
    [gClassFlags removeAllObjects];
    os_unfair_lock_unlock(&gClassFlagsLock);
    dispatch_async(dispatch_get_main_queue(), ^{
        [[MSTheme current] applyToAllWindows];
        MSReapplyTabs();
        MSRefreshAllChrome();
        MSTabPillRefreshAll();
        MSRelayoutLibraryGrids();
        for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
            if ([scene isKindOfClass:UIWindowScene.class]) for (UIWindow *w in ((UIWindowScene *)scene).windows) [w setNeedsLayout];
        }
        [NSNotificationCenter.defaultCenter postNotificationName:MS_INTERNAL_RELOAD object:nil];
    });
}

// Crash/hang guard: count launches that don't survive 15 seconds. After 3 in a row the tweak
// stays out of the way for one launch so Music is usable and settings can be changed.
static BOOL MSLaunchGuardTripped(void) {
    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:@"MusicStuff.launchguard"];
    int count = [[NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil] intValue];
    if (count >= 3) {
        [NSFileManager.defaultManager removeItemAtPath:path error:nil];
        return YES;
    }
    [[NSString stringWithFormat:@"%d", count + 1] writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
    MSAfter(15, ^{ [NSFileManager.defaultManager removeItemAtPath:path error:nil]; });
    return NO;
}

#define HOOK(cls, sel, name) MSHook(cls, sel, (IMP)hook_##name, (IMP *)&orig_##name)
#define HOOKC(cls, sel, name) MSHookClass(cls, sel, (IMP)hook_##name, (IMP *)&orig_##name)

// See-through top bar: no frosted blur or hairline once content scrolls under the navigation bar.
static BOOL MSClearNav(void) { return MSOn() && MSP.clearNavBar; }
static UINavigationBarAppearance *MSClearAppearance(UINavigationBarAppearance *a) {
    if (!a) return a;
    a = [a copy];
    a.backgroundEffect = nil;
    a.backgroundColor = UIColor.clearColor;
    a.backgroundImage = nil;
    a.shadowColor = UIColor.clearColor;
    a.shadowImage = nil;
    return a;
}
#define MS_NAV_SETTER(cls, prop) \
static void (*orig_##cls##_##prop)(id, SEL, UINavigationBarAppearance *); \
static void hook_##cls##_##prop(id self, SEL _cmd, UINavigationBarAppearance *a) { \
    orig_##cls##_##prop(self, _cmd, MSClearNav() ? MSClearAppearance(a) : a); }
MS_NAV_SETTER(navbar, setStandardAppearance)
MS_NAV_SETTER(navbar, setCompactAppearance)
MS_NAV_SETTER(navitem, setStandardAppearance)
MS_NAV_SETTER(navitem, setCompactAppearance)
static void (*orig_navbar_didMoveToWindow)(UINavigationBar *, SEL);
static void hook_navbar_didMoveToWindow(UINavigationBar *self, SEL _cmd) {
    orig_navbar_didMoveToWindow(self, _cmd);
    if (!self.window || !MSClearNav()) return;
    static const void *kClearedKey = &kClearedKey;
    if (objc_getAssociatedObject(self, kClearedKey)) return;
    objc_setAssociatedObject(self, kClearedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    self.standardAppearance = self.standardAppearance;   // goes through the hook above
    if (self.compactAppearance) self.compactAppearance = self.compactAppearance;
    MSFeatureReport(@"See-through top bar", YES, @"Navigation bar frosting removed");
}

__attribute__((constructor)) static void MSMusicInit(void) {
    @autoreleasepool {
        if (MSLaunchGuardTripped()) {
            NSLog(@"[MusicStuff] Music failed to start 3 times in a row; tweak disabled for this launch.");
            MSSelfTestOnLaunch(YES);   // a full test in progress: put the settings back
            return;
        }
        [MSP reload];
        [[MSTheme current] rebuild];
        MSApplyGlassLook();
        gStyleFonts = MSP.enabled && ![MSP.fontDesign isEqualToString:@"default"];

        int token;
        notify_register_dispatch(MS_PREFS_CHANGED, &token, dispatch_get_main_queue(), ^(int t) { MSPrefsChanged(); });

        [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidFinishLaunchingNotification object:nil
                                                         queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) {
            [[MSTheme current] applyAppearanceProxies];
            [MSNowPlaying setup];
            MSAfter(2, ^{ [MSNowPlaying restoreModes]; });
            MSSelfTestOnLaunch(NO);
#if MS_DEV_TOOLS
            MSShotsOnLaunch();
#endif
        }];

        Class C = UIColor.class;
        HOOKC(C, @selector(systemBackgroundColor), sysBG);
        HOOKC(C, @selector(systemGroupedBackgroundColor), sysGroupedBG);
        HOOKC(C, @selector(secondarySystemBackgroundColor), sysBG2);
        HOOKC(C, @selector(secondarySystemGroupedBackgroundColor), sysGroupedBG2);
        HOOKC(C, @selector(tertiarySystemBackgroundColor), sysBG3);
        HOOKC(C, @selector(tertiarySystemGroupedBackgroundColor), sysGroupedBG3);
        HOOKC(C, @selector(labelColor), label);
        HOOKC(C, @selector(secondaryLabelColor), label2);
        HOOKC(C, @selector(tertiaryLabelColor), label3);
        HOOKC(C, @selector(separatorColor), sep);
        HOOKC(C, @selector(opaqueSeparatorColor), opSep);
        HOOKC(C, @selector(systemPinkColor), pink);
        HOOKC(C, @selector(colorNamed:inBundle:compatibleWithTraitCollection:), colorNamedBundle);
        HOOKC(C, @selector(colorNamed:), colorNamed);

        Class F = UIFont.class;
        HOOKC(F, @selector(systemFontOfSize:), sysFont);
        HOOKC(F, @selector(systemFontOfSize:weight:), sysFontW);
        HOOKC(F, @selector(boldSystemFontOfSize:), boldFont);
        HOOKC(F, @selector(preferredFontForTextStyle:), prefFont);
        HOOKC(F, @selector(preferredFontForTextStyle:compatibleWithTraitCollection:), prefFontTC);

        HOOK(UIWindow.class, @selector(becomeKeyWindow), win_becomeKey);
        HOOK(UIWindow.class, @selector(makeKeyAndVisible), win_makeKey);
        HOOK(UIWindow.class, @selector(layoutSubviews), win_layout);

        HOOK(UIView.class, @selector(didMoveToWindow), view_didMove);
        HOOK(UIView.class, @selector(layoutSubviews), view_layout);
        HOOK(UIView.class, @selector(setHidden:), view_setHidden);
        HOOK(UIView.class, @selector(setBackgroundColor:), view_setBG);
        HOOK(UITableViewCell.class, @selector(setBackgroundConfiguration:), tvcell_bgcfg);
        HOOK(UICollectionViewCell.class, @selector(setBackgroundConfiguration:), cvcell_bgcfg);
        HOOK(UITableView.class, @selector(didMoveToWindow), tv_didMove);
        HOOK(UITabBar.class, @selector(sizeThatFits:), tabbar_sizeThatFits);

        HOOKC(NSCollectionLayoutGroup.class, @selector(horizontalGroupWithLayoutSize:subitem:count:), group_count);
        HOOKC(NSCollectionLayoutGroup.class, @selector(horizontalGroupWithLayoutSize:repeatingSubitem:count:), group_repeat);
        HOOKC(NSCollectionLayoutDimension.class, @selector(fractionalWidthDimension:), fracWidth);
        HOOK(UICollectionViewCompositionalLayout.class, @selector(prepareLayout), comp_prepare);
        HOOKC(NSCollectionLayoutDimension.class, @selector(absoluteDimension:), absDim);
        HOOK(UICollectionViewFlowLayout.class, @selector(prepareLayout), flow_prepare);

        HOOK(UITabBarController.class, @selector(setViewControllers:animated:), tbc_setVCs);
        HOOK(UITabBarController.class, @selector(viewDidAppear:), tbc_didAppear);

        HOOK(UIViewController.class, @selector(viewWillAppear:), vc_willAppear);
        HOOK(UINavigationBar.class, @selector(setStandardAppearance:), navbar_setStandardAppearance);
        HOOK(UINavigationBar.class, @selector(setCompactAppearance:), navbar_setCompactAppearance);
        HOOK(UINavigationItem.class, @selector(setStandardAppearance:), navitem_setStandardAppearance);
        HOOK(UINavigationItem.class, @selector(setCompactAppearance:), navitem_setCompactAppearance);
        HOOK(UINavigationBar.class, @selector(didMoveToWindow), navbar_didMoveToWindow);
        HOOK(UIViewController.class, @selector(viewDidAppear:), vc_didAppear);
        HOOK(UIViewController.class, @selector(viewDidLayoutSubviews), vc_didLayout);
        HOOK(UIViewController.class, @selector(viewWillDisappear:), vc_willDisappear);
        Class ds = NSClassFromString(@"UIDropShadowView");
        if (ds) {
            HOOK(ds, @selector(setFrame:), ds_setFrame);
            HOOK(ds, @selector(setBounds:), ds_setBounds);
            HOOK(ds, @selector(setCenter:), ds_setCenter);
            HOOK(ds, @selector(setTransform:), ds_setTransform);
        }

        HOOK(AVPlayer.class, @selector(setRate:), av_setRate);
        HOOK(AVPlayer.class, @selector(play), av_play);

        HOOK(UIControl.class, @selector(sendAction:to:forEvent:), ctl_send);

        MSTabPillInstall();
        MSTabPillHiddenIndex = MSTabIndexHidden;
        MSDebugDumpInstall();
    }
}
