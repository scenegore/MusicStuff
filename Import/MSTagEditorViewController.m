#import "MSTagEditorViewController.h"
#import <PhotosUI/PhotosUI.h>

@interface MSTagEditorViewController () <UITextFieldDelegate, PHPickerViewControllerDelegate>
@property (nonatomic, strong) NSURL *url;
@property (nonatomic, strong) NSMutableDictionary *meta;
@property (nonatomic, strong) UIImage *artwork;
@property (nonatomic) NSUInteger remaining;
@property (nonatomic, strong) UIImageView *artView;
@property (nonatomic) BOOL finished;
@end

// key, label, numeric
static NSArray<NSArray *> *MSFields(void) {
    return @[@[@"title", @"Title", @NO], @[@"artist", @"Artist", @NO], @[@"album", @"Album", @NO],
             @[@"albumArtist", @"Album Artist", @NO], @[@"genre", @"Genre", @NO],
             @[@"year", @"Year", @YES], @[@"track", @"Track #", @YES]];
}

@implementation MSTagEditorViewController

- (instancetype)initWithURL:(NSURL *)url metadata:(NSMutableDictionary *)meta artwork:(UIImage *)art remaining:(NSUInteger)remaining {
    if ((self = [super initWithStyle:UITableViewStyleInsetGrouped])) {
        _url = url;
        _meta = meta ?: [NSMutableDictionary dictionary];
        _artwork = art;
        _remaining = remaining;
        self.modalInPresentation = YES;
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Import to Music";
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemCancel target:self action:@selector(cancel)];
    UIBarButtonItem *imp = [[UIBarButtonItem alloc] initWithTitle:@"Import" style:UIBarButtonItemStyleDone target:self action:@selector(import)];
    self.navigationItem.rightBarButtonItem = imp;

    NSMutableArray *bottom = [NSMutableArray arrayWithObjects:
        [[UIBarButtonItem alloc] initWithTitle:@"Skip" style:UIBarButtonItemStylePlain target:self action:@selector(skip)],
        [UIBarButtonItem flexibleSpaceItem], nil];
    if (self.remaining > 0) {
        [bottom addObject:[[UIBarButtonItem alloc] initWithTitle:[NSString stringWithFormat:@"Import All (%lu)", (unsigned long)self.remaining + 1]
                                                           style:UIBarButtonItemStylePlain target:self action:@selector(importAll)]];
    }
    self.toolbarItems = bottom;
    self.navigationController.toolbarHidden = NO;

    // Artwork header
    UIView *header = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 0, 230)];
    self.artView = [UIImageView new];
    self.artView.translatesAutoresizingMaskIntoConstraints = NO;
    self.artView.contentMode = UIViewContentModeScaleAspectFill;
    self.artView.clipsToBounds = YES;
    self.artView.layer.cornerRadius = 12;
    self.artView.backgroundColor = UIColor.tertiarySystemFillColor;
    self.artView.tintColor = UIColor.secondaryLabelColor;
    self.artView.userInteractionEnabled = YES;
    [self.artView addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(artworkTapped)]];
    [header addSubview:self.artView];

    UIButton *change = [UIButton buttonWithType:UIButtonTypeSystem];
    change.translatesAutoresizingMaskIntoConstraints = NO;
    change.showsMenuAsPrimaryAction = YES;
    [change setTitle:@"Edit Artwork" forState:UIControlStateNormal];
    __weak typeof(self) weakSelf = self;
    change.menu = [UIMenu menuWithChildren:@[
        [UIAction actionWithTitle:@"Choose Photo" image:[UIImage systemImageNamed:@"photo"] identifier:nil handler:^(UIAction *a) { [weakSelf pickArtwork]; }],
        [UIAction actionWithTitle:@"Paste Image" image:[UIImage systemImageNamed:@"doc.on.clipboard"] identifier:nil handler:^(UIAction *a) {
            UIImage *img = UIPasteboard.generalPasteboard.image;
            if (img) { weakSelf.artwork = img; [weakSelf refreshArt]; }
        }],
        [UIAction actionWithTitle:@"Remove Artwork" image:[UIImage systemImageNamed:@"trash"] identifier:nil handler:^(UIAction *a) {
            weakSelf.artwork = nil; [weakSelf refreshArt];
        }],
    ]];
    [header addSubview:change];

    [NSLayoutConstraint activateConstraints:@[
        [self.artView.topAnchor constraintEqualToAnchor:header.topAnchor constant:16],
        [self.artView.centerXAnchor constraintEqualToAnchor:header.centerXAnchor],
        [self.artView.widthAnchor constraintEqualToConstant:170],
        [self.artView.heightAnchor constraintEqualToConstant:170],
        [change.topAnchor constraintEqualToAnchor:self.artView.bottomAnchor constant:6],
        [change.centerXAnchor constraintEqualToAnchor:header.centerXAnchor],
    ]];
    self.tableView.tableHeaderView = header;
    self.tableView.keyboardDismissMode = UIScrollViewKeyboardDismissModeInteractive;
    [self refreshArt];
}

- (void)refreshArt {
    if (self.artwork) {
        self.artView.image = self.artwork;
        self.artView.contentMode = UIViewContentModeScaleAspectFill;
    } else {
        self.artView.image = [UIImage systemImageNamed:@"music.note"];
        self.artView.contentMode = UIViewContentModeCenter;
    }
}

#pragma mark - Table

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tv { return 2; }

- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s {
    return s == 0 ? MSFields().count : 2;
}

- (NSString *)tableView:(UITableView *)tv titleForHeaderInSection:(NSInteger)s {
    return s == 0 ? @"Tags" : @"File";
}

- (NSString *)tableView:(UITableView *)tv titleForFooterInSection:(NSInteger)s {
    if (s == 1) return @"Tags are written into a copy of the file. Your original file is never changed.";
    return nil;
}

- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
    if (ip.section == 1) {
        UITableViewCell *c = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:nil];
        c.selectionStyle = UITableViewCellSelectionStyleNone;
        if (ip.row == 0) {
            c.textLabel.text = @"Name";
            c.detailTextLabel.text = self.url.lastPathComponent;
        } else {
            c.textLabel.text = @"Length";
            long long ms = [self.meta[@"durationMs"] longLongValue];
            c.detailTextLabel.text = ms > 0 ? [NSString stringWithFormat:@"%lld:%02lld", ms / 60000, (ms / 1000) % 60] : @"—";
        }
        return c;
    }

    NSArray *f = MSFields()[ip.row];
    UITableViewCell *c = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    c.selectionStyle = UITableViewCellSelectionStyleNone;

    UILabel *label = [UILabel new];
    label.text = f[1];
    label.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    label.translatesAutoresizingMaskIntoConstraints = NO;
    [label setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

    UITextField *tf = [UITextField new];
    tf.translatesAutoresizingMaskIntoConstraints = NO;
    tf.textAlignment = NSTextAlignmentRight;
    tf.clearButtonMode = UITextFieldViewModeWhileEditing;
    tf.placeholder = [f[2] boolValue] ? @"None" : @"Unknown";
    tf.text = [self.meta[f[0]] description];
    tf.tag = ip.row;
    tf.delegate = self;
    tf.returnKeyType = ip.row == (NSInteger)MSFields().count - 1 ? UIReturnKeyDone : UIReturnKeyNext;
    if ([f[2] boolValue]) tf.keyboardType = UIKeyboardTypeNumberPad;
    [tf addTarget:self action:@selector(fieldChanged:) forControlEvents:UIControlEventEditingChanged];

    [c.contentView addSubview:label];
    [c.contentView addSubview:tf];
    UILayoutGuide *m = c.contentView.layoutMarginsGuide;
    [NSLayoutConstraint activateConstraints:@[
        [label.leadingAnchor constraintEqualToAnchor:m.leadingAnchor],
        [label.centerYAnchor constraintEqualToAnchor:c.contentView.centerYAnchor],
        [tf.leadingAnchor constraintEqualToAnchor:label.trailingAnchor constant:12],
        [tf.trailingAnchor constraintEqualToAnchor:m.trailingAnchor],
        [tf.topAnchor constraintEqualToAnchor:c.contentView.topAnchor],
        [tf.bottomAnchor constraintEqualToAnchor:c.contentView.bottomAnchor],
        [c.contentView.heightAnchor constraintGreaterThanOrEqualToConstant:44],
    ]];
    return c;
}

- (void)fieldChanged:(UITextField *)tf {
    NSArray *f = MSFields()[tf.tag];
    NSString *t = [tf.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    if (!t.length) [self.meta removeObjectForKey:f[0]];
    else self.meta[f[0]] = [f[2] boolValue] ? @(t.integerValue) : t;
}

- (BOOL)textFieldShouldReturn:(UITextField *)tf {
    NSIndexPath *nextIP = [NSIndexPath indexPathForRow:tf.tag + 1 inSection:0];
    UITableViewCell *next = tf.tag + 1 < (NSInteger)MSFields().count ? [self.tableView cellForRowAtIndexPath:nextIP] : nil;
    for (UIView *v in next.contentView.subviews) {
        if ([v isKindOfClass:UITextField.class]) { [v becomeFirstResponder]; return NO; }
    }
    [tf resignFirstResponder];
    return NO;
}

#pragma mark - Artwork

- (void)artworkTapped { [self pickArtwork]; }

- (void)pickArtwork {
    PHPickerConfiguration *cfg = [PHPickerConfiguration new];
    cfg.filter = PHPickerFilter.imagesFilter;
    cfg.selectionLimit = 1;
    PHPickerViewController *p = [[PHPickerViewController alloc] initWithConfiguration:cfg];
    p.delegate = self;
    [self presentViewController:p animated:YES completion:nil];
}

- (void)picker:(PHPickerViewController *)picker didFinishPicking:(NSArray<PHPickerResult *> *)results {
    [picker dismissViewControllerAnimated:YES completion:nil];
    NSItemProvider *prov = results.firstObject.itemProvider;
    if (![prov canLoadObjectOfClass:UIImage.class]) return;
    [prov loadObjectOfClass:UIImage.class completionHandler:^(id<NSItemProviderReading> obj, NSError *err) {
        if (![(NSObject *)obj isKindOfClass:UIImage.class]) return;
        UIImage *img = [self squareCrop:(UIImage *)obj];
        dispatch_async(dispatch_get_main_queue(), ^{ self.artwork = img; [self refreshArt]; });
    }];
}

// Center-crop to square, max 1200px.
- (UIImage *)squareCrop:(UIImage *)img {
    CGFloat side = MIN(img.size.width, img.size.height);
    CGFloat out = MIN(side, 1200);
    UIGraphicsImageRendererFormat *fmt = [UIGraphicsImageRendererFormat preferredFormat];
    fmt.scale = 1;
    UIGraphicsImageRenderer *r = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(out, out) format:fmt];
    return [r imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        CGFloat scale = out / side;
        CGFloat w = img.size.width * scale, h = img.size.height * scale;
        [img drawInRect:CGRectMake((out - w) / 2, (out - h) / 2, w, h)];
    }];
}

#pragma mark - Actions

- (void)finish:(MSTagEditorResult)r {
    if (self.finished) return;
    self.finished = YES;
    [self.view endEditing:YES];
    NSDictionary *m = [self.meta copy];
    UIImage *a = self.artwork;
    void (^cb)(MSTagEditorResult, NSDictionary *, UIImage *) = self.onFinish;
    [self.navigationController dismissViewControllerAnimated:YES completion:^{ if (cb) cb(r, m, a); }];
}

- (void)import { [self finish:MSTagEditorResultImport]; }
- (void)importAll { [self finish:MSTagEditorResultImportAll]; }
- (void)skip { [self finish:MSTagEditorResultSkip]; }
- (void)cancel { [self finish:MSTagEditorResultCancel]; }

@end
