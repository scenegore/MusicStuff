#import <UIKit/UIKit.h>

// "Test Everything" (Settings → MusicStuff → Feature Check): saves your settings, turns every feature
// on, restarts Music, lets Music test itself (Music/MSSelfTestRun.m), writes a report, then puts your
// settings back exactly as they were and restarts Music again.
//
// State lives in Music's folder (selftest.plist): {phase: armed|done, backup: {...}, started, launches}.

void MSSelfTestStart(void);                 // from any settings screen (Music or the Settings app)
NSDictionary *MSSelfTestState(void);
void MSSelfTestWriteState(NSDictionary *state);   // nil deletes it
void MSSelfTestRestore(NSString *why);      // put the saved settings back and clear the test
NSString *MSSelfTestLastReport(void);       // the last finished report, or nil
NSDate *MSSelfTestLastReportDate(void);
extern NSString *const MSSelfTestReportName;
