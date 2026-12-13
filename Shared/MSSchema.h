// Every setting MusicStuff shows, in one place. Drives both the Settings app page and the in-app sheet.
//
// page:  @{name, title, icon (SF Symbol), color (hex), subtitle, groups}
// group: @{title, footer, items}
// item:  @{type, key, label, ...}
//   type: switch | list (values, titles) | slider (min, max, unit) | text (placeholder) | secure | button (action, destructive)
//         | themes (theme carousel for `theme`)
//   restart: @YES when the change only shows after Music restarts
#pragma once
#import <Foundation/Foundation.h>

NSArray<NSDictionary *> *MSSchemaPages(void);
NSDictionary *MSSchemaItemForKey(NSString *key);
// Themes for the carousel: @[@[value, title, accentHex, backgroundHex, secondaryHex]]
NSArray<NSArray<NSString *> *> *MSSchemaThemes(void);
