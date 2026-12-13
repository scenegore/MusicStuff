#import "MSSettingsViewController.h"
#import "MSSettingsUI.h"
#import "MSLastFM.h"

static void MSMusicSettingsAction(NSString *action, UIViewController *from, void (^done)(void)) {
    if ([action isEqualToString:@"lastfmConnect"]) [[MSLastFM shared] connectFrom:from completion:done];
    else if ([action isEqualToString:@"lastfmDisconnect"]) { [[MSLastFM shared] disconnect]; if (done) done(); }
}

@implementation MSSettingsViewController
+ (void)presentFrom:(UIViewController *)vc {
    MSSettingsActionHandler = MSMusicSettingsAction;
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:[[MSSettingsHomeController alloc] initWithHost:MSSettingsHostMusic]];
    nav.modalPresentationStyle = UIModalPresentationPageSheet;
    nav.sheetPresentationController.prefersGrabberVisible = YES;
    [vc presentViewController:nav animated:YES completion:nil];
}
@end
