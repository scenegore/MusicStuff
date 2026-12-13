#import <UIKit/UIKit.h>

@interface MSLibraryTools : NSObject
// Edit title / artist / album / album artist / genre of the song that's playing (library songs only).
+ (void)editCurrentSongFrom:(UIViewController *)vc;
// "spread" = shuffle everything but never the same artist twice in a row,
// "albums" = albums in random order, songs in album order, "randomAlbum" = one random album.
+ (void)smartShuffle:(NSString *)mode;
+ (UIMenu *)smartShuffleMenu;
// Long-press menu for the mini player.
+ (void)showMiniPlayerMenuFrom:(UIView *)view;
@end
