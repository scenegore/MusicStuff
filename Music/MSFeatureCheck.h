#import <Foundation/Foundation.h>

// Every feature that depends on finding something in Music's UI reports here, so the
// in-app Feature Check page can show what was actually found on this device.
void MSFeatureReport(NSString *feature, BOOL ok, NSString *detail);
NSArray<NSArray *> *MSFeatureReports(void);   // @[name, @(ok), detail, date], sorted by name
