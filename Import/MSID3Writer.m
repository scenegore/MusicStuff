#import "MSID3Writer.h"

static void appendBE32(NSMutableData *d, uint32_t v) {
    uint8_t b[4] = {(uint8_t)(v >> 24), (uint8_t)(v >> 16), (uint8_t)(v >> 8), (uint8_t)v};
    [d appendBytes:b length:4];
}

static void appendSyncsafe(NSMutableData *d, uint32_t v) {
    uint8_t b[4] = {(uint8_t)((v >> 21) & 0x7F), (uint8_t)((v >> 14) & 0x7F), (uint8_t)((v >> 7) & 0x7F), (uint8_t)(v & 0x7F)};
    [d appendBytes:b length:4];
}

static void appendFrame(NSMutableData *tag, const char *frameID, NSData *body) {
    if (!body.length) return;
    [tag appendBytes:frameID length:4];
    appendBE32(tag, (uint32_t)body.length);
    uint8_t flags[2] = {0, 0};
    [tag appendBytes:flags length:2];
    [tag appendData:body];
}

// Text frame body: encoding 0x01 (UTF-16 with BOM).
static NSData *textBody(NSString *s) {
    if (!s.length) return nil;
    NSMutableData *d = [NSMutableData data];
    uint8_t enc = 0x01, bom[2] = {0xFF, 0xFE};
    [d appendBytes:&enc length:1];
    [d appendBytes:bom length:2];
    [d appendData:[s dataUsingEncoding:NSUTF16LittleEndianStringEncoding]];
    return d;
}

@implementation MSID3Writer

+ (BOOL)writeTags:(NSDictionary *)meta artwork:(UIImage *)artwork
           toMP3:(NSString *)inPath output:(NSString *)outPath error:(NSError **)error {
    NSData *file = [NSData dataWithContentsOfFile:inPath options:NSDataReadingMappedIfSafe error:error];
    if (!file) return NO;

    // Skip an existing ID3v2 tag.
    NSUInteger audioStart = 0;
    const uint8_t *b = file.bytes;
    if (file.length > 10 && b[0] == 'I' && b[1] == 'D' && b[2] == '3') {
        uint32_t size = ((b[6] & 0x7F) << 21) | ((b[7] & 0x7F) << 14) | ((b[8] & 0x7F) << 7) | (b[9] & 0x7F);
        audioStart = 10 + size + ((b[5] & 0x10) ? 10 : 0);
        if (audioStart > file.length) audioStart = 0;
    }

    NSMutableData *frames = [NSMutableData data];
    appendFrame(frames, "TIT2", textBody(meta[@"title"]));
    appendFrame(frames, "TPE1", textBody(meta[@"artist"]));
    appendFrame(frames, "TALB", textBody(meta[@"album"]));
    appendFrame(frames, "TPE2", textBody(meta[@"albumArtist"]));
    appendFrame(frames, "TCON", textBody(meta[@"genre"]));
    appendFrame(frames, "TYER", textBody([meta[@"year"] description]));
    appendFrame(frames, "TRCK", textBody([meta[@"track"] description]));

    NSData *jpeg = artwork ? UIImageJPEGRepresentation(artwork, 0.9) : nil;
    if (jpeg.length) {
        NSMutableData *apic = [NSMutableData data];
        uint8_t enc = 0x00;
        [apic appendBytes:&enc length:1];
        const char *mime = "image/jpeg";
        [apic appendBytes:mime length:strlen(mime) + 1];
        uint8_t picType = 0x03;   // front cover
        [apic appendBytes:&picType length:1];
        uint8_t emptyDesc = 0x00;
        [apic appendBytes:&emptyDesc length:1];
        [apic appendData:jpeg];
        appendFrame(frames, "APIC", apic);
    }

    NSMutableData *out = [NSMutableData dataWithCapacity:frames.length + file.length + 10];
    const uint8_t header[6] = {'I', 'D', '3', 0x03, 0x00, 0x00};
    [out appendBytes:header length:6];
    appendSyncsafe(out, (uint32_t)frames.length);
    [out appendData:frames];
    [out appendData:[file subdataWithRange:NSMakeRange(audioStart, file.length - audioStart)]];
    return [out writeToFile:outPath options:NSDataWritingAtomic error:error];
}

@end
