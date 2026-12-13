#import "MSDiscordLogin.h"
#import <WebKit/WebKit.h>

@interface MSDiscordLoginController : UIViewController <WKNavigationDelegate, WKScriptMessageHandler>
@property (nonatomic, strong) WKWebView *web;
@property (nonatomic, strong) UIActivityIndicatorView *spinner;
@property (nonatomic, strong) UILabel *hint;
@property (nonatomic, strong) NSTimer *poll;
@property (nonatomic, copy) void (^completion)(NSString *token, NSString *username);
@property (nonatomic) BOOL done, checking;
@property (nonatomic, strong) NSMutableSet<NSString *> *tried;
@end

// Runs in Discord's page before its own scripts. Discord's web client sends the session token in the
// Authorization header of its API calls, and the login reply carries it as {"token": ...}: pass any
// token seen either way to the app. Nothing on the page is changed.
static NSString *const kCaptureJS =
@"(function(){"
 "function send(t){try{if(typeof t==='string'&&t.length>20)window.webkit.messageHandlers.mstoken.postMessage(t);}catch(e){}}"
 "var sh=XMLHttpRequest.prototype.setRequestHeader;"
 "XMLHttpRequest.prototype.setRequestHeader=function(k,v){if(String(k).toLowerCase()==='authorization')send(v);return sh.apply(this,arguments);};"
 "var op=XMLHttpRequest.prototype.open;"
 "XMLHttpRequest.prototype.open=function(m,u){var x=this;if(/\\/auth\\/(login|mfa)/.test(String(u))){x.addEventListener('load',function(){try{send(JSON.parse(x.responseText).token);}catch(e){}});}return op.apply(this,arguments);};"
 "if(window.fetch){var f=window.fetch;window.fetch=function(i,o){try{var h=o&&o.headers;var a=h&&(h.Authorization||h.authorization||(h.get&&h.get('Authorization')));if(a)send(a);}catch(e){}"
 "var p=f.apply(this,arguments);try{var u=String(i&&i.url?i.url:i);if(/\\/auth\\/(login|mfa)/.test(u))p.then(function(r){r.clone().json().then(function(j){send(j.token);});});}catch(e){}return p;};}"
 "})();";

// Fallback once the web client has loaded: its own storage (a fresh iframe's localStorage still has it).
static NSString *const kStorageJS =
@"(function(){try{var i=document.createElement('iframe');i.style.display='none';document.body.appendChild(i);"
 "var t=i.contentWindow.localStorage.getItem('token');i.remove();return t?t.replace(/^\"|\"$/g,''):'';}catch(e){return '';}})()";

@implementation MSDiscordLoginController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Log in with Discord";
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemCancel target:self action:@selector(cancel)];
    self.tried = [NSMutableSet set];

    WKWebViewConfiguration *cfg = [WKWebViewConfiguration new];
    cfg.websiteDataStore = [WKWebsiteDataStore nonPersistentDataStore];   // a clean session, nothing kept afterwards
    [cfg.userContentController addUserScript:[[WKUserScript alloc] initWithSource:kCaptureJS injectionTime:WKUserScriptInjectionTimeAtDocumentStart forMainFrameOnly:YES]];
    [cfg.userContentController addScriptMessageHandler:self name:@"mstoken"];
    self.web = [[WKWebView alloc] initWithFrame:self.view.bounds configuration:cfg];
    self.web.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.web.navigationDelegate = self;
    // Desktop Safari, so Discord shows its normal web login instead of "open the app".
    self.web.customUserAgent = @"Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/16.5 Safari/605.1.15";
    [self.view addSubview:self.web];

    self.hint = [UILabel new];
    self.hint.text = @"Loading Discord…";
    self.hint.font = [UIFont systemFontOfSize:14 weight:UIFontWeightMedium];
    self.hint.textColor = UIColor.secondaryLabelColor;
    self.hint.textAlignment = NSTextAlignmentCenter;
    self.hint.backgroundColor = [UIColor.systemBackgroundColor colorWithAlphaComponent:0.92];
    self.hint.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:self.hint];

    self.spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    self.spinner.translatesAutoresizingMaskIntoConstraints = NO;
    [self.spinner startAnimating];
    [self.view addSubview:self.spinner];

    [NSLayoutConstraint activateConstraints:@[
        [self.hint.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.hint.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [self.hint.bottomAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor],
        [self.hint.heightAnchor constraintEqualToConstant:34],
        [self.spinner.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [self.spinner.centerYAnchor constraintEqualToAnchor:self.view.centerYAnchor],
    ]];

    [self.web loadRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:@"https://discord.com/login"]]];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    __weak typeof(self) weakSelf = self;
    self.poll = [NSTimer scheduledTimerWithTimeInterval:1.5 repeats:YES block:^(NSTimer *t) { [weakSelf readStorage]; }];
}

- (void)userContentController:(WKUserContentController *)ucc didReceiveScriptMessage:(WKScriptMessage *)message {
    if ([message.body isKindOfClass:NSString.class]) [self check:message.body];
}

- (void)webView:(WKWebView *)webView didFinishNavigation:(WKNavigation *)navigation {
    [self.spinner stopAnimating];
    NSString *url = webView.URL.absoluteString ?: @"";
    if ([url containsString:@"/login"] || [url containsString:@"/register"]) self.hint.text = @"Sign in to your Discord account";
    else { self.hint.text = @"Finishing sign-in…"; [self readStorage]; }
}

- (void)readStorage {
    if (self.done) return;
    NSString *url = self.web.URL.absoluteString ?: @"";
    if ([url containsString:@"/login"] || [url containsString:@"/register"]) return;   // not signed in yet
    __weak typeof(self) weakSelf = self;
    [self.web evaluateJavaScript:kStorageJS completionHandler:^(id result, NSError *error) {
        if ([result isKindOfClass:NSString.class]) [weakSelf check:result];
    }];
}

// Only keep a token Discord itself accepts: ask for the account it belongs to.
- (void)check:(NSString *)token {
    token = [token stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if ([token hasPrefix:@"\""] && [token hasSuffix:@"\""] && token.length > 2) token = [token substringWithRange:NSMakeRange(1, token.length - 2)];
    if (self.done || self.checking || token.length < 20 || [token hasPrefix:@"Bot "] || [token hasPrefix:@"Bearer "] || [self.tried containsObject:token]) return;
    [self.tried addObject:token];
    self.checking = YES;
    self.hint.text = @"Checking your account…";
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:@"https://discord.com/api/v10/users/@me"]];
    [req setValue:token forHTTPHeaderField:@"Authorization"];
    NSURLSession *s = [NSURLSession sessionWithConfiguration:NSURLSessionConfiguration.ephemeralSessionConfiguration];
    __weak typeof(self) weakSelf = self;
    [[s dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *r, NSError *e) {
        NSInteger code = [r isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)r).statusCode : 0;
        NSDictionary *me = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            weakSelf.checking = NO;
            if (code == 200 && [me isKindOfClass:NSDictionary.class]) {
                NSString *name = [me[@"global_name"] isKindOfClass:NSString.class] ? me[@"global_name"] : me[@"username"];
                [weakSelf finishWithToken:token username:[name isKindOfClass:NSString.class] ? name : nil];
            } else {
                weakSelf.hint.text = @"Finishing sign-in…";
            }
        });
    }] resume];
}

- (void)finishWithToken:(NSString *)token username:(NSString *)name {
    if (self.done) return;
    self.done = YES;
    [self.poll invalidate];
    [self.web.configuration.userContentController removeScriptMessageHandlerForName:@"mstoken"];
    void (^cb)(NSString *, NSString *) = self.completion;
    [self dismissViewControllerAnimated:YES completion:^{ if (cb) cb(token, name); }];
}

- (void)cancel {
    if (self.done) return;
    self.done = YES;
    [self.poll invalidate];
    [self.web.configuration.userContentController removeScriptMessageHandlerForName:@"mstoken"];
    void (^cb)(NSString *, NSString *) = self.completion;
    [self dismissViewControllerAnimated:YES completion:^{ if (cb) cb(nil, nil); }];
}

- (void)dealloc { [self.poll invalidate]; }

@end

@implementation MSDiscordLogin

+ (void)presentFrom:(UIViewController *)presenter completion:(void (^)(NSString *, NSString *))completion {
    MSDiscordLoginController *vc = [MSDiscordLoginController new];
    vc.completion = completion;
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    nav.modalPresentationStyle = UIModalPresentationFullScreen;
    UIViewController *host = presenter;
    while (host.presentedViewController) host = host.presentedViewController;
    [host presentViewController:nav animated:YES completion:nil];
}

@end
