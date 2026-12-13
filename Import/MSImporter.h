#import <UIKit/UIKit.h>

// Metadata dictionary keys: title, artist, album, albumArtist, genre, year (NSNumber), track (NSNumber), durationMs (NSNumber)

@interface MSImporter : NSObject
+ (NSArray<NSString *> *)supportedExtensions;
+ (BOOL)backendAvailable;

// Reads tags + embedded artwork with AVFoundation.
+ (void)readMetadataFromURL:(NSURL *)url completion:(void (^)(NSMutableDictionary *meta, UIImage *artwork))completion;

// Writes tags into a temp copy and hands it to the system media import queue.
// The original file is never modified.
+ (void)importFileAtURL:(NSURL *)url metadata:(NSDictionary *)meta artwork:(UIImage *)artwork
             completion:(void (^)(NSError *error))completion;
@end

// Shows the Files picker, then the tag editor for each picked file, then imports.
@interface MSImportCoordinator : NSObject
+ (instancetype)shared;
- (void)presentPickerFromViewController:(UIViewController *)vc;
- (void)importURLs:(NSArray<NSURL *> *)urls fromViewController:(UIViewController *)vc;
@end
