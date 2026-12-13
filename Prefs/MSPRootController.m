// Settings → MusicStuff. Preferences.app loads this bundle; the page itself is MSSettingsHomeController.
#import "MSSettingsUI.h"
#import "MSLastFM.h"

@interface PSViewController : UIViewController
@end
@interface PSListController : PSViewController
@end

static void MSPAction(NSString *action, UIViewController *from, void (^done)(void)) {
    if ([action isEqualToString:@"lastfmConnect"]) [[MSLastFM shared] connectFrom:from completion:done];
    else if ([action isEqualToString:@"lastfmDisconnect"]) { [[MSLastFM shared] disconnect]; if (done) done(); }
}

@interface MSPRootController : PSListController
@property (nonatomic, strong) MSSettingsHomeController *home;
@end

@implementation MSPRootController

- (NSMutableArray *)specifiers { return [NSMutableArray array]; }   // no PSSpecifier UI: we embed our own

- (void)viewDidLoad {
    [super viewDidLoad];
    MSSettingsActionHandler = MSPAction;
    [MSP reload];
    self.title = @"MusicStuff";
    for (UIView *v in self.view.subviews) v.hidden = YES;   // PSListController's empty table
    self.home = [[MSSettingsHomeController alloc] initWithHost:MSSettingsHostSettingsApp];
    [self addChildViewController:self.home];
    self.home.view.frame = self.view.bounds;
    self.home.view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self.view addSubview:self.home.view];
    [self.home didMoveToParentViewController:self];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self.view bringSubviewToFront:self.home.view];
}

// Pages push onto Settings' own navigation stack.
- (UINavigationController *)navigationController { return [super navigationController]; }

@end
