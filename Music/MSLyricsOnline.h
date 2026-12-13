#import "MSLyrics.h"

// Fetches lyrics from LRCLIB (https://lrclib.net) — a free, open, community lyrics database with a
// public API built for third-party clients. No key, no scraping, no circumvention. Prefers
// time-synced (LRC) lyrics, falls back to plain. Nothing is sent but the song's title/artist/album.
@interface MSLyricsOnline : NSObject
+ (void)fetchForTitle:(NSString *)title artist:(NSString *)artist album:(NSString *)album
           durationSec:(double)duration completion:(void (^)(NSArray<MSLyricLine *> *lines, BOOL synced))completion;
@end
