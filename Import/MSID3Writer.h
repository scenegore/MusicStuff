#import <UIKit/UIKit.h>

// Writes an ID3v2.3 tag into an MP3 without re-encoding.
// Any existing ID3v2 tag at the start of the file is replaced; the audio frames are copied byte for byte.
@interface MSID3Writer : NSObject
+ (BOOL)writeTags:(NSDictionary *)meta artwork:(UIImage *)artwork
           toMP3:(NSString *)inPath output:(NSString *)outPath error:(NSError **)error;
@end
