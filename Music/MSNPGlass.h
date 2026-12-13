#pragma once
#import "MSPrefs.h"
#import "MSGlass.h"

// 2.0 glass Now Playing: an animated "aurora" built from the artwork's colors behind the player,
// and a floating glass capsule that holds MusicStuff's own controls (sleep, info, speed).
@interface MSNPAuroraView : UIView
- (void)setArtwork:(UIImage *)image animated:(BOOL)animated;
@end

// Puts the aurora behind `vc.view` and hides Music's own full-screen background layers.
void MSNPGlassInstallBackground(UIViewController *vc, UIImage *artwork);
void MSNPGlassUpdateArtwork(UIViewController *vc, UIImage *artwork);
void MSNPGlassRemoveBackground(UIViewController *vc);

// A capsule bar pinned to the top of `host`, centered, holding `items` left to right.
MSGlassView *MSNPGlassBar(UIView *host, NSArray<UIView *> *items);

// Rounded corners + floating shadow on the cover (its shadow lives on a sibling so clipping still works).
void MSNPGlassStyleCover(UIView *cover, NSString *shape);
