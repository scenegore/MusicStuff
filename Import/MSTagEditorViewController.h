#import <UIKit/UIKit.h>

typedef NS_ENUM(NSInteger, MSTagEditorResult) {
    MSTagEditorResultImport,
    MSTagEditorResultImportAll,   // import this one and the rest without showing the editor
    MSTagEditorResultSkip,
    MSTagEditorResultCancel,
};

@interface MSTagEditorViewController : UITableViewController
- (instancetype)initWithURL:(NSURL *)url metadata:(NSMutableDictionary *)meta artwork:(UIImage *)art remaining:(NSUInteger)remaining;
@property (nonatomic, copy) void (^onFinish)(MSTagEditorResult result, NSDictionary *meta, UIImage *artwork);
@end
