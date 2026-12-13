#import "MSLyricsOnline.h"
#import "MSFeatureCheck.h"

@implementation MSLyricsOnline

static NSString *MSEnc(NSString *s) {
    NSMutableCharacterSet *ok = [NSMutableCharacterSet alphanumericCharacterSet];
    [ok addCharactersInString:@"-._~"];
    return [s stringByAddingPercentEncodingWithAllowedCharacters:ok] ?: @"";
}

// Turn an LRCLIB record (synced or plain) into lines; nil if it has neither.
+ (NSArray<MSLyricLine *> *)parseRecord:(NSDictionary *)rec synced:(BOOL *)synced {
    if (![rec isKindOfClass:NSDictionary.class]) return nil;
    NSString *lrc = rec[@"syncedLyrics"], *plain = rec[@"plainLyrics"];
    if ([lrc isKindOfClass:NSString.class] && lrc.length) {
        BOOL s = NO;
        NSArray *lines = [MSLyrics parseLRC:lrc synced:&s];
        if (lines.count) { if (synced) *synced = s; return lines; }
    }
    if ([plain isKindOfClass:NSString.class] && plain.length) {
        BOOL s = NO;
        NSArray *lines = [MSLyrics parseLRC:plain synced:&s];   // plain text: parses as unsynced
        if (lines.count) { if (synced) *synced = s; return lines; }
    }
    return nil;
}

+ (void)get:(NSURL *)url completion:(void (^)(id json))completion {
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    [req setValue:@"MusicStuff (iOS tweak; https://lrclib.net)" forHTTPHeaderField:@"User-Agent"];
    req.timeoutInterval = 12;
    [[NSURLSession.sharedSession dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *r, NSError *e) {
        id json = data.length ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        completion(json);
    }] resume];
}

+ (void)fetchForTitle:(NSString *)title artist:(NSString *)artist album:(NSString *)album
           durationSec:(double)duration completion:(void (^)(NSArray<MSLyricLine *> *, BOOL))completion {
    void (^finish)(NSArray *, BOOL) = ^(NSArray *l, BOOL s) {
        dispatch_async(dispatch_get_main_queue(), ^{ completion(l.count ? l : nil, s); });
    };
    if (!title.length) { finish(nil, NO); return; }

    // 1. Exact get: title + artist (+ album + duration when known). LRCLIB matches on these.
    NSMutableString *q = [NSMutableString stringWithFormat:@"https://lrclib.net/api/get?track_name=%@&artist_name=%@",
                          MSEnc(title), MSEnc(artist ?: @"")];
    if (album.length) [q appendFormat:@"&album_name=%@", MSEnc(album)];
    if (duration > 0) [q appendFormat:@"&duration=%d", (int)round(duration)];

    [self get:[NSURL URLWithString:q] completion:^(id json) {
        BOOL synced = NO;
        NSArray *lines = [self parseRecord:json synced:&synced];
        if (lines.count) {
            MSFeatureReport(@"Online lyrics (LRCLIB)", YES, synced ? @"Synced lyrics found" : @"Plain lyrics found");
            finish(lines, synced);
            return;
        }
        // 2. Search fallback: the exact match can fail on small tag differences. Pick the closest
        //    result by duration (when known), else the first.
        // Free-text query: works whichever way round title and artist came in.
        NSString *s = [NSString stringWithFormat:@"https://lrclib.net/api/search?q=%@",
                       MSEnc(artist.length ? [NSString stringWithFormat:@"%@ %@", title, artist] : title)];
        [self get:[NSURL URLWithString:s] completion:^(id results) {
            if (![results isKindOfClass:NSArray.class] || ![results count]) {
                MSFeatureReport(@"Online lyrics (LRCLIB)", NO, @"No match on LRCLIB for this song");
                finish(nil, NO);
                return;
            }
            NSDictionary *best = nil;
            double bestDelta = 1e9;
            for (NSDictionary *rec in results) {
                if (![rec isKindOfClass:NSDictionary.class]) continue;
                if (!best) best = rec;
                if (duration > 0 && rec[@"duration"]) {
                    double delta = fabs([rec[@"duration"] doubleValue] - duration);
                    if (delta < bestDelta) { bestDelta = delta; best = rec; }
                }
            }
            // Prefer a result that actually has synced lyrics if the duration is a near-tie.
            if (duration > 0) {
                for (NSDictionary *rec in results) {
                    if (![rec isKindOfClass:NSDictionary.class]) continue;
                    NSString *lrc = rec[@"syncedLyrics"];
                    if ([lrc isKindOfClass:NSString.class] && lrc.length && rec[@"duration"] &&
                        fabs([rec[@"duration"] doubleValue] - duration) <= 2) { best = rec; break; }
                }
            }
            BOOL sy = NO;
            NSArray *lines = [self parseRecord:best synced:&sy];
            MSFeatureReport(@"Online lyrics (LRCLIB)", lines.count > 0, lines.count ? (sy ? @"Synced (via search)" : @"Plain (via search)") : @"Search had no usable lyrics");
            finish(lines, sy);
        }];
    }];
}

@end
