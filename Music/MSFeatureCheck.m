#import "MSFeatureCheck.h"
#import <os/lock.h>
#import "MSPrefs.h"

static NSMutableDictionary<NSString *, NSArray *> *gReports;
static os_unfair_lock gLock = OS_UNFAIR_LOCK_INIT;

void MSFeatureReport(NSString *feature, BOOL ok, NSString *detail) {
    if (!feature) return;
    os_unfair_lock_lock(&gLock);
    if (!gReports) gReports = [NSMutableDictionary dictionary];
    NSArray *prev = gReports[feature];
    // Once something has been found, keep "found" (later scans of other screens shouldn't overwrite it).
    if (!(prev && [prev[1] boolValue] && !ok)) {
        gReports[feature] = @[feature, @(ok), detail ?: @"", [NSDate date]];
    }
    os_unfair_lock_unlock(&gLock);
    // Saved (debounced) so Settings → MusicStuff → Feature Check can show it.
    static BOOL queued;
    if (queued) return;
    queued = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        queued = NO;
        NSURL *url = [MSPrefs dataFileURL:@"features.plist"];
        [MSFeatureReports() writeToURL:url atomically:YES];
    });
}

NSArray<NSArray *> *MSFeatureReports(void) {
    os_unfair_lock_lock(&gLock);
    NSArray *all = [gReports.allValues copy] ?: @[];
    os_unfair_lock_unlock(&gLock);
    return [all sortedArrayUsingComparator:^NSComparisonResult(NSArray *a, NSArray *b) { return [a[0] compare:b[0]]; }];
}
