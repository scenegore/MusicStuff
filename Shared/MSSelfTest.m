#import "MSSelfTest.h"
#import "MSPrefs.h"
#import "MSSchema.h"
#import "MSCommon.h"
#import <notify.h>

NSString *const MSSelfTestReportName = @"selftest-report.txt";

NSDictionary *MSSelfTestState(void) {
    NSURL *u = [MSPrefs musicFileURL:@"selftest.plist"];
    NSDictionary *d = u ? [NSDictionary dictionaryWithContentsOfURL:u] : nil;
    return [d isKindOfClass:NSDictionary.class] ? d : nil;
}

void MSSelfTestWriteState(NSDictionary *state) {
    NSURL *u = [MSPrefs musicFileURL:@"selftest.plist"];
    if (!u) return;
    if (!state) { [NSFileManager.defaultManager removeItemAtURL:u error:nil]; return; }
    [NSFileManager.defaultManager createDirectoryAtURL:u.URLByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
    [state writeToURL:u atomically:YES];
}

void MSSelfTestStart(void) {
    if (MSSelfTestState()) return;   // already running
    [MSP reload];
    NSDictionary *backup = [MSP.allValues copy] ?: @{};
    MSSelfTestWriteState(@{@"phase": @"armed", @"backup": backup, @"started": @(NSDate.date.timeIntervalSince1970), @"launches": @0});
    // Every on/off feature on.
    NSMutableDictionary *on = [NSMutableDictionary dictionaryWithObject:@YES forKey:@"enabled"];
    for (NSDictionary *page in MSSchemaPages())
        for (NSDictionary *g in page[@"groups"])
            for (NSDictionary *item in g[@"items"])
                if ([item[@"type"] isEqualToString:@"switch"] && [item[@"key"] length]) on[item[@"key"]] = @YES;
    [MSP setValues:on];
    // SpringBoard restarts Music in front.
    notify_post("com.musicstuff/restart-music-fg");
}

void MSSelfTestRestore(NSString *why) {
    NSDictionary *st = MSSelfTestState();
    NSDictionary *backup = st[@"backup"];
    if ([backup isKindOfClass:NSDictionary.class] && backup.count) {
        // Put back every value exactly, and drop anything the test added that wasn't saved before.
        NSMutableDictionary *vals = [backup mutableCopy];
        for (NSString *k in MSP.allValues) if (!vals[k] && ![k hasPrefix:@"_"]) vals[k] = [MSPrefs defaults][k] ?: @"";
        [MSP setValues:vals];
    }
    NSMutableDictionary *n = [st mutableCopy] ?: [NSMutableDictionary dictionary];
    [n removeObjectForKey:@"backup"];
    n[@"phase"] = @"done";
    n[@"restoredBecause"] = why ?: @"finished";
    MSSelfTestWriteState(n);
}

NSString *MSSelfTestLastReport(void) {
    NSURL *u = [MSPrefs musicFileURL:MSSelfTestReportName];
    return u ? [NSString stringWithContentsOfURL:u encoding:NSUTF8StringEncoding error:nil] : nil;
}

NSDate *MSSelfTestLastReportDate(void) {
    NSURL *u = [MSPrefs musicFileURL:MSSelfTestReportName];
    return u ? [NSFileManager.defaultManager attributesOfItemAtPath:u.path error:nil].fileModificationDate : nil;
}
