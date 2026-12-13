#pragma once
#import "MSPrefs.h"
#import "MSTheme.h"
#import "MSGlass.h"

// iOS 26-style floating glass tab bar, with Music's mini player restyled as a glass card above it.
void MSTabPillInstall(void);
void MSTabPillAdoptTabBar(UITabBar *bar);      // Music's main tab bar
void MSTabPillAdoptMiniPlayer(UIView *mini);   // the mini player bar
void MSTabPillMiniLayout(UIView *v);           // from UIView -layoutSubviews
void MSTabPillRefreshAll(void);
void MSTabPillSuspend(BOOL suspend);
void MSTabPillShowForClose(void);
void MSTabPillFadeIn(void);                    // Now Playing finished closing: fade the pill + circle in
void MSTabPillNPOpening(BOOL opening);        // Now Playing opening: let it show while it grows out of the mini player
CGFloat MSTabPillExtraHeight(UITabBar *bar);  // added to the bar height so the pill sits higher

// Set by the tab code: YES for tabs the user hid (their buttons are left out of the bar).
extern BOOL (*MSTabPillHiddenIndex)(UITabBar *bar, NSUInteger index);
