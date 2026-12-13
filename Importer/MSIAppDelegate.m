#import "MSIAppDelegate.h"
#import "MSImporter.h"

// Minimal companion app. Its job is to show up in the share sheet ("Open in" / app row) for audio
// files, then run the same tag editor and import pipeline the tweak uses inside Music.

@interface MSIRootViewController : UIViewController
@end

@implementation MSIRootViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    self.title = @"MusicStuff Importer";

    UIImageView *icon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"music.note.list"
        withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:64 weight:UIImageSymbolWeightSemibold]]];
    icon.tintColor = UIColor.systemPinkColor;

    UILabel *body = [UILabel new];
    body.numberOfLines = 0;
    body.textAlignment = NSTextAlignmentCenter;
    body.textColor = UIColor.secondaryLabelColor;
    body.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    body.text = @"Share an MP3 or M4A from Files, Safari or any app and pick MusicStuff Importer. You can edit the tags, then the song is added to your Music library.";

    UIButtonConfiguration *cfg = [UIButtonConfiguration filledButtonConfiguration];
    cfg.title = @"Choose Files…";
    cfg.image = [UIImage systemImageNamed:@"folder"];
    cfg.imagePadding = 8;
    cfg.baseBackgroundColor = UIColor.systemPinkColor;
    cfg.buttonSize = UIButtonConfigurationSizeLarge;
    __weak typeof(self) weakSelf = self;
    UIButton *choose = [UIButton buttonWithConfiguration:cfg primaryAction:[UIAction actionWithHandler:^(UIAction *a) {
        [[MSImportCoordinator shared] presentPickerFromViewController:weakSelf];
    }]];

    UIButtonConfiguration *openCfg = [UIButtonConfiguration plainButtonConfiguration];
    openCfg.title = @"Open Music";
    UIButton *open = [UIButton buttonWithConfiguration:openCfg primaryAction:[UIAction actionWithHandler:^(UIAction *a) {
        [UIApplication.sharedApplication openURL:[NSURL URLWithString:@"music://"] options:@{} completionHandler:nil];
    }]];

    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[icon, body, choose, open]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.alignment = UIStackViewAlignmentCenter;
    stack.spacing = 20;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [stack.centerYAnchor constraintEqualToAnchor:self.view.centerYAnchor],
        [stack.leadingAnchor constraintEqualToAnchor:self.view.layoutMarginsGuide.leadingAnchor constant:12],
        [stack.trailingAnchor constraintEqualToAnchor:self.view.layoutMarginsGuide.trailingAnchor constant:-12],
    ]];

    if (![MSImporter backendAvailable]) {
        body.text = [body.text stringByAppendingString:@"\n\n⚠️ The system import service wasn't found on this iOS version, so importing will fail."];
    }
}

@end

@implementation MSIAppDelegate

- (BOOL)application:(UIApplication *)app didFinishLaunchingWithOptions:(NSDictionary *)opts {
    self.window = [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:[MSIRootViewController new]];
    nav.navigationBar.prefersLargeTitles = YES;
    self.window.rootViewController = nav;
    self.window.tintColor = UIColor.systemPinkColor;
    [self.window makeKeyAndVisible];
    return YES;
}

// Files shared to us via "Open in" arrive here (copied into Documents/Inbox).
- (BOOL)application:(UIApplication *)app openURL:(NSURL *)url options:(NSDictionary<UIApplicationOpenURLOptionsKey, id> *)options {
    if (!url.isFileURL) return NO;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [[MSImportCoordinator shared] importURLs:@[url] fromViewController:self.window.rootViewController];
    });
    return YES;
}

@end
