#import "MSLibraryTools.h"
#import "MSNowPlaying.h"
#import "MSPrefs.h"
#import "MSToast.h"
#import "MSFeatureCheck.h"
#import <MediaPlayer/MediaPlayer.h>
#import <objc/message.h>

#pragma mark - Song editor

@interface MSSongEditViewController : UITableViewController <UITextFieldDelegate, UITextViewDelegate>
@property (nonatomic, strong) MPMediaItem *item;
@property (nonatomic, strong) NSMutableDictionary *values;
@end

static NSArray<NSArray *> *MSEditFields(void) {
    return @[@[MPMediaItemPropertyTitle, @"Title"], @[MPMediaItemPropertyArtist, @"Artist"],
             @[MPMediaItemPropertyAlbumTitle, @"Album"], @[MPMediaItemPropertyAlbumArtist, @"Album Artist"],
             @[MPMediaItemPropertyGenre, @"Genre"]];
}

@implementation MSSongEditViewController

- (instancetype)initWithItem:(MPMediaItem *)item {
    if ((self = [super initWithStyle:UITableViewStyleInsetGrouped])) {
        _item = item;
        _values = [NSMutableDictionary dictionary];
        for (NSArray *f in MSEditFields()) {
            id v = [item valueForProperty:f[0]];
            if ([v isKindOfClass:NSString.class]) _values[f[0]] = v;
        }
        NSString *lyrics = [item valueForProperty:MPMediaItemPropertyLyrics];
        _values[MPMediaItemPropertyLyrics] = [lyrics isKindOfClass:NSString.class] ? lyrics : @"";
        self.title = @"Edit Song Info";
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemCancel target:self action:@selector(cancel)];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemSave target:self action:@selector(save)];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tv { return 2; }
- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s { return s == 0 ? MSEditFields().count : 1; }
- (NSString *)tableView:(UITableView *)tv titleForHeaderInSection:(NSInteger)s { return s == 1 ? @"Lyrics" : nil; }
- (NSString *)tableView:(UITableView *)tv titleForFooterInSection:(NSInteger)s {
    if (s == 1) return @"Paste or type this song's lyrics. Lines starting with timestamps like [01:23.45] (LRC format) scroll in sync in the lyrics viewer; plain text shows as a static page.";
    return @"Changes are saved to your music library on this device. Some screens in Music update after it restarts.";
}

- (UITableViewCell *)lyricsCell {
    UITableViewCell *c = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    c.selectionStyle = UITableViewCellSelectionStyleNone;
    UITextView *tv = [UITextView new];
    tv.translatesAutoresizingMaskIntoConstraints = NO;
    tv.font = [UIFont monospacedSystemFontOfSize:14 weight:UIFontWeightRegular];
    tv.backgroundColor = UIColor.clearColor;
    tv.autocorrectionType = UITextAutocorrectionTypeNo;
    tv.text = self.values[MPMediaItemPropertyLyrics];
    tv.delegate = self;
    [c.contentView addSubview:tv];
    UILayoutGuide *m = c.contentView.layoutMarginsGuide;
    [NSLayoutConstraint activateConstraints:@[
        [tv.leadingAnchor constraintEqualToAnchor:m.leadingAnchor], [tv.trailingAnchor constraintEqualToAnchor:m.trailingAnchor],
        [tv.topAnchor constraintEqualToAnchor:c.contentView.topAnchor constant:4], [tv.bottomAnchor constraintEqualToAnchor:c.contentView.bottomAnchor constant:-4],
        [tv.heightAnchor constraintEqualToConstant:260],
    ]];
    return c;
}

- (void)textViewDidChange:(UITextView *)tv { self.values[MPMediaItemPropertyLyrics] = tv.text ?: @""; }

- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
    if (ip.section == 1) return [self lyricsCell];
    UITableViewCell *c = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    c.selectionStyle = UITableViewCellSelectionStyleNone;
    NSArray *f = MSEditFields()[ip.row];
    UILabel *l = [UILabel new];
    l.text = f[1];
    [l setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    UITextField *tf = [UITextField new];
    tf.text = self.values[f[0]];
    tf.placeholder = @"Unknown";
    tf.textAlignment = NSTextAlignmentRight;
    tf.clearButtonMode = UITextFieldViewModeWhileEditing;
    tf.returnKeyType = UIReturnKeyDone;
    tf.delegate = self;
    NSString *prop = f[0];
    [tf addAction:[UIAction actionWithHandler:^(UIAction *a) {
        self.values[prop] = [((UITextField *)a.sender).text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    }] forControlEvents:UIControlEventEditingChanged];
    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[l, tf]];
    row.spacing = 12;
    row.translatesAutoresizingMaskIntoConstraints = NO;
    [c.contentView addSubview:row];
    UILayoutGuide *m = c.contentView.layoutMarginsGuide;
    [NSLayoutConstraint activateConstraints:@[
        [row.leadingAnchor constraintEqualToAnchor:m.leadingAnchor], [row.trailingAnchor constraintEqualToAnchor:m.trailingAnchor],
        [row.topAnchor constraintEqualToAnchor:c.contentView.topAnchor], [row.bottomAnchor constraintEqualToAnchor:c.contentView.bottomAnchor],
        [c.contentView.heightAnchor constraintGreaterThanOrEqualToConstant:44],
    ]];
    return c;
}

- (BOOL)textFieldShouldReturn:(UITextField *)tf { [tf resignFirstResponder]; return NO; }
- (void)cancel { [self dismissViewControllerAnimated:YES completion:nil]; }

- (void)save {
    [self.view endEditing:YES];
    MPMediaItem *item = self.item;
    SEL withBlock = NSSelectorFromString(@"setValue:forProperty:withCompletionBlock:");
    SEL plain = NSSelectorFromString(@"setValue:forProperty:");
    NSMutableDictionary *changed = [NSMutableDictionary dictionary];
    for (NSArray *f in MSEditFields()) {
        NSString *now = self.values[f[0]] ?: @"";
        NSString *was = [item valueForProperty:f[0]] ?: @"";
        if (![now isEqualToString:was]) changed[f[0]] = now;
    }
    NSString *lyricsNow = self.values[MPMediaItemPropertyLyrics] ?: @"", *lyricsWas = [item valueForProperty:MPMediaItemPropertyLyrics] ?: @"";
    if (![lyricsNow isEqualToString:lyricsWas]) changed[MPMediaItemPropertyLyrics] = lyricsNow;
    if (!changed.count) { [self cancel]; return; }

    BOOL attempted = NO;
    for (NSString *prop in changed) {
        // Private MPMediaEntity setters (the same ones Music uses for play counts and ratings).
        if ([item respondsToSelector:withBlock]) {
            void (^done)(void) = ^{};
            ((void (*)(id, SEL, id, id, id))objc_msgSend)(item, withBlock, changed[prop], prop, done);
            attempted = YES;
        } else if ([item respondsToSelector:plain]) {
            ((void (*)(id, SEL, id, id))objc_msgSend)(item, plain, changed[prop], prop);
            attempted = YES;
        }
    }
    [self dismissViewControllerAnimated:YES completion:nil];
    if (!attempted) {
        MSFeatureReport(@"Edit Song Info", NO, @"This iOS version has no library setter");
        [MSToast show:@"Editing isn't supported on this iOS version" symbol:@"exclamationmark.triangle.fill"];
        return;
    }

    // Read the song back from the library to confirm the change stuck.
    MPMediaEntityPersistentID pid = item.persistentID;
    NSString *checkProp = changed.allKeys.firstObject, *checkValue = changed[checkProp];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)), dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        MPMediaQuery *q = [MPMediaQuery songsQuery];
        [q addFilterPredicate:[MPMediaPropertyPredicate predicateWithValue:@(pid) forProperty:MPMediaItemPropertyPersistentID]];
        NSString *stored = [q.items.firstObject valueForProperty:checkProp] ?: @"";
        BOOL ok = [stored isEqualToString:checkValue];
        dispatch_async(dispatch_get_main_queue(), ^{
            MSFeatureReport(@"Edit Song Info", ok, ok ? @"Library accepted the change" : @"Music didn't keep the change");
            [MSToast show:ok ? @"Song info saved" : @"Music didn't keep the change" symbol:ok ? @"checkmark.circle.fill" : @"exclamationmark.triangle.fill"];
        });
    });
}

@end

@implementation MSLibraryTools

+ (void)editCurrentSongFrom:(UIViewController *)vc {
    MPMediaItem *item = [MSNowPlaying currentLibraryItem];
    if (!item) {
        [MSToast show:@"Play a song from your library first" symbol:@"music.note"];
        return;
    }
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:[[MSSongEditViewController alloc] initWithItem:item]];
    nav.modalPresentationStyle = UIModalPresentationFormSheet;
    UIViewController *host = vc ?: [MSToast topViewController];
    while (host.presentedViewController) host = host.presentedViewController;
    [host presentViewController:nav animated:YES completion:nil];
}

#pragma mark - Smart shuffle

static NSMutableArray *MSShuffled(NSArray *a) {
    NSMutableArray *m = [a mutableCopy];
    for (NSUInteger i = m.count; i > 1; i--) [m exchangeObjectAtIndex:i - 1 withObjectAtIndex:arc4random_uniform((uint32_t)i)];
    return m;
}

// Shuffle, then fix any back-to-back same-artist pairs by swapping in a later song by someone else.
static NSArray *MSSpreadArtists(NSArray<MPMediaItem *> *items) {
    NSMutableArray<MPMediaItem *> *m = MSShuffled(items);
    for (NSUInteger i = 1; i < m.count; i++) {
        NSString *prev = m[i - 1].artist ?: @"", *cur = m[i].artist ?: @"";
        if (!prev.length || ![prev isEqualToString:cur]) continue;
        for (NSUInteger j = i + 1; j < m.count; j++) {
            if (![(m[j].artist ?: @"") isEqualToString:prev]) { [m exchangeObjectAtIndex:i withObjectAtIndex:j]; break; }
        }
    }
    return m;
}

static NSArray *MSAlbumOrder(NSArray<MPMediaItem *> *tracks) {
    return [tracks sortedArrayUsingComparator:^NSComparisonResult(MPMediaItem *a, MPMediaItem *b) {
        if (a.discNumber != b.discNumber) return a.discNumber < b.discNumber ? NSOrderedAscending : NSOrderedDescending;
        if (a.albumTrackNumber != b.albumTrackNumber) return a.albumTrackNumber < b.albumTrackNumber ? NSOrderedAscending : NSOrderedDescending;
        return NSOrderedSame;
    }];
}

+ (void)smartShuffle:(NSString *)mode {
    [MSToast show:@"Building your queue…" symbol:@"shuffle"];
    // MPMusicPlayerController must never be used on Music's main thread (it calls back into Music
    // synchronously and freezes it), so all of this runs on a background queue.
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSArray<MPMediaItem *> *songs = [MPMediaQuery songsQuery].items ?: @[];
        NSMutableArray *queue = [NSMutableArray array];
        if ([mode isEqualToString:@"spread"]) {
            [queue addObjectsFromArray:MSSpreadArtists(songs)];
        } else {
            NSArray<MPMediaItemCollection *> *albums = [MPMediaQuery albumsQuery].collections ?: @[];
            NSArray *order = MSShuffled(albums);
            if ([mode isEqualToString:@"randomAlbum"] && order.count) order = @[order.firstObject];
            for (MPMediaItemCollection *album in order) [queue addObjectsFromArray:MSAlbumOrder(album.items)];
        }
        if (!queue.count) {
            dispatch_async(dispatch_get_main_queue(), ^{ [MSToast show:@"No songs in your library" symbol:@"music.note"]; });
            return;
        }

        __block BOOL finished = NO;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (!finished) MSFeatureReport(@"Smart Shuffle", NO, @"Music didn't respond to the new queue");
        });
        MPMusicPlayerController *player = [MPMusicPlayerController systemMusicPlayer];
        player.shuffleMode = MPMusicShuffleModeOff;   // keep our order
        [player setQueueWithItemCollection:[MPMediaItemCollection collectionWithItems:queue]];
        [player play];
        finished = YES;
        NSString *first = ((MPMediaItem *)queue.firstObject).albumTitle;
        dispatch_async(dispatch_get_main_queue(), ^{
            MSFeatureReport(@"Smart Shuffle", YES, [NSString stringWithFormat:@"Queued %lu songs", (unsigned long)queue.count]);
            NSString *msg = [mode isEqualToString:@"randomAlbum"] ? [NSString stringWithFormat:@"Playing %@", first ?: @"a random album"]
                                                                  : [NSString stringWithFormat:@"Shuffling %lu songs", (unsigned long)queue.count];
            [MSToast show:msg symbol:@"shuffle"];
        });
    });
}

+ (UIMenu *)smartShuffleMenu {
    return [UIMenu menuWithTitle:@"Smart Shuffle" image:[UIImage systemImageNamed:@"shuffle"] identifier:nil options:0 children:@[
        [UIAction actionWithTitle:@"Shuffle All (mix artists)" image:[UIImage systemImageNamed:@"person.2.wave.2"] identifier:nil handler:^(UIAction *a) { [self smartShuffle:@"spread"]; }],
        [UIAction actionWithTitle:@"Shuffle Albums" image:[UIImage systemImageNamed:@"square.stack"] identifier:nil handler:^(UIAction *a) { [self smartShuffle:@"albums"]; }],
        [UIAction actionWithTitle:@"Play a Random Album" image:[UIImage systemImageNamed:@"die.face.5"] identifier:nil handler:^(UIAction *a) { [self smartShuffle:@"randomAlbum"]; }],
    ]];
}

#pragma mark - Mini player menu

+ (void)showMiniPlayerMenuFrom:(UIView *)view {
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:nil message:nil preferredStyle:UIAlertControllerStyleActionSheet];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Playback Speed…" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
        UIAlertController *s = [UIAlertController alertControllerWithTitle:@"Playback Speed" message:nil preferredStyle:UIAlertControllerStyleActionSheet];
        for (NSNumber *n in @[@0.75, @1.0, @1.25, @1.5, @2.0]) {
            [s addAction:[UIAlertAction actionWithTitle:[NSString stringWithFormat:@"%@×%@", n, fabsf(n.floatValue - gMSSpeed) < 0.01f ? @"  ✓" : @""]
                                                  style:UIAlertActionStyleDefault handler:^(UIAlertAction *y) { [MSNowPlaying setSpeed:n.floatValue]; }]];
        }
        [s addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
        [self present:s from:view];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Sleep Timer…" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
        UIAlertController *s = [UIAlertController alertControllerWithTitle:@"Sleep Timer" message:nil preferredStyle:UIAlertControllerStyleActionSheet];
        for (NSNumber *m in @[@15, @30, @45, @60]) {
            [s addAction:[UIAlertAction actionWithTitle:[NSString stringWithFormat:@"%@ minutes", m] style:UIAlertActionStyleDefault
                                                handler:^(UIAlertAction *y) { [MSNowPlaying startSleepTimer:m.doubleValue * 60]; }]];
        }
        [s addAction:[UIAlertAction actionWithTitle:@"End of Current Song" style:UIAlertActionStyleDefault handler:^(UIAlertAction *y) { [MSNowPlaying sleepAtEndOfSong]; }]];
        [s addAction:[UIAlertAction actionWithTitle:@"Turn Off" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *y) { [MSNowPlaying cancelSleep]; }]];
        [s addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
        [self present:s from:view];
    }]];
    if (MSP.editSongInfo) {
        [sheet addAction:[UIAlertAction actionWithTitle:@"Edit Song Info…" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
            [self editCurrentSongFrom:nil];
        }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [self present:sheet from:view];
}

+ (void)present:(UIAlertController *)a from:(UIView *)view {
    a.popoverPresentationController.sourceView = view;
    a.popoverPresentationController.sourceRect = view.bounds;
    UIViewController *host = [MSToast topViewController];
    [host presentViewController:a animated:YES completion:nil];
}

@end
