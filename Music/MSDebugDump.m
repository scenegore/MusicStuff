// Writes Music's on-screen view tree to <Music container>/Library/MusicStuff/debug.txt so it can be
// shared from Settings → MusicStuff → Feature Check. Only class names, frames and accessibility
// labels: no song files, no account data.
#import "MSPrefs.h"
#import "MSFeatureCheck.h"

static void MSDumpView(UIView *v, NSMutableString *out, int depth, NSUInteger *count) {
    if (*count > 6000 || depth > 60) return;
    (*count)++;
    CGRect f = v.window ? [v convertRect:v.bounds toView:nil] : v.frame;
    NSMutableString *line = [NSMutableString string];
    for (int i = 0; i < depth; i++) [line appendString:@" "];
    [line appendFormat:@"%@ (%.0f,%.0f %.0fx%.0f)", NSStringFromClass(v.class), f.origin.x, f.origin.y, f.size.width, f.size.height];
    if (v.hidden) [line appendString:@" HIDDEN"];
    if (v.alpha < 0.99) [line appendFormat:@" a=%.2f", v.alpha];
    if (!v.userInteractionEnabled) [line appendString:@" noUI"];
    if (!CGAffineTransformIsIdentity(v.transform)) [line appendFormat:@" t=(%.0f,%.0f)", v.transform.tx, v.transform.ty];
    if ([v isKindOfClass:UIControl.class]) [line appendFormat:@" %@", ((UIControl *)v).enabled ? @"enabled" : @"DISABLED"];
    if (v.accessibilityLabel.length) [line appendFormat:@" ax='%@'", [v.accessibilityLabel substringToIndex:MIN(40, v.accessibilityLabel.length)]];
    if (v.accessibilityIdentifier.length) [line appendFormat:@" id='%@'", v.accessibilityIdentifier];
    if ([v isKindOfClass:UILabel.class] && ((UILabel *)v).text.length) [line appendFormat:@" text='%@'", [((UILabel *)v).text substringToIndex:MIN(30, ((UILabel *)v).text.length)]];
    if ([v isKindOfClass:UIImageView.class] && ((UIImageView *)v).image) [line appendString:@" img"];
    if ([v isKindOfClass:UICollectionView.class]) [line appendFormat:@" layout=%@", NSStringFromClass(((UICollectionView *)v).collectionViewLayout.class)];
    if (v.layer.mask) [line appendString:@" masked"];
    // Mid-animation, what's actually drawn (the frames above are where things will end up).
    CALayer *pl = v.layer.presentationLayer, *wl = v.window.layer.presentationLayer;
    if (pl && wl) {
        CGRect pr = [pl convertRect:pl.bounds toLayer:wl];
        CGRect mr = [v convertRect:v.bounds toView:nil];
        if (fabs(pr.origin.x - mr.origin.x) + fabs(pr.origin.y - mr.origin.y) + fabs(pr.size.width - mr.size.width) + fabs(pr.size.height - mr.size.height) > 2)
            [line appendFormat:@" pres=(%.0f,%.0f %.0fx%.0f)", pr.origin.x, pr.origin.y, pr.size.width, pr.size.height];
        if (fabs(pl.opacity - v.layer.opacity) > 0.01) [line appendFormat:@" pres_a=%.2f", pl.opacity];
    }
    for (UIGestureRecognizer *g in v.gestureRecognizers) [line appendFormat:@" [%@%@]", NSStringFromClass(g.class), g.enabled ? @"" : @" off"];
    UIResponder *n = v.nextResponder;
    if ([n isKindOfClass:UIViewController.class]) [line appendFormat:@" <VC %@>", NSStringFromClass(n.class)];
    [out appendString:line];
    [out appendString:@"\n"];
    for (UIView *s in v.subviews) MSDumpView(s, out, depth + 1, count);
}

void MSDebugDump(NSString *reason) {
    @try {
        NSMutableString *out = [NSMutableString string];
        [out appendFormat:@"MusicStuff %@ debug dump (%@) %@\niOS %@\n\n", MS_VERSION, reason, [NSDate date], UIDevice.currentDevice.systemVersion];
        [out appendString:@"== Feature Check ==\n"];
        for (NSArray *r in MSFeatureReports()) [out appendFormat:@"%@ %@: %@\n", [r[1] boolValue] ? @"OK " : @"BAD", r[0], r[2]];
        NSUInteger count = 0;
        for (UIWindow *w in UIApplication.sharedApplication.windows) {
            if (w.hidden) continue;
            [out appendFormat:@"\n== Window %@ level %.0f ==\n", NSStringFromClass(w.class), w.windowLevel];
            MSDumpView(w, out, 0, &count);
        }
        NSURL *url = [MSPrefs dataFileURL:[NSString stringWithFormat:@"debug-%@.txt", reason]];
        [out writeToURL:url atomically:YES encoding:NSUTF8StringEncoding error:nil];
    } @catch (__unused NSException *e) {}
}

// Snapshots: Library a few seconds after launch, Now Playing after it opens, and whatever is on
// screen when Music goes to the background.
void MSDebugDumpInstall(void) {
    [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidFinishLaunchingNotification object:nil queue:NSOperationQueue.mainQueue
                                                usingBlock:^(NSNotification *n) { MSAfter(6, ^{ MSDebugDump(@"library"); }); }];
    [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationWillResignActiveNotification object:nil queue:NSOperationQueue.mainQueue
                                                usingBlock:^(NSNotification *n) { MSDebugDump(@"last"); }];
}
