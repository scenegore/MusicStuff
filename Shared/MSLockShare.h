// Lock screen settings shared between SpringBoard and MediaRemoteUI.
//
// MediaRemoteUI (which draws the lock screen player) is sandboxed: it can't read MusicStuff's settings
// files or write its own report. Darwin notifications still work there, and each one can carry a
// 64-bit "state" value, so SpringBoard packs the few lock screen settings into those values and
// MediaRemoteUI sends a status word back the same way.
#import <Foundation/Foundation.h>
#import <notify.h>
#import <CoreGraphics/CoreGraphics.h>

#define MSLS_FLAGS     "com.musicstuff.ls.flags"     // SpringBoard -> MRUI
#define MSLS_COLORS1   "com.musicstuff.ls.colors1"   // card background RGB | text RGB << 24
#define MSLS_COLORS2   "com.musicstuff.ls.colors2"   // secondary text RGB | accent RGB << 24 | flags << 48
#define MSLS_CHANGED   "com.musicstuff.ls.changed"   // posted after the values above change
#define MSLS_STATUS    "com.musicstuff.mrui.status"  // MRUI -> SpringBoard
// Drag-to-skip: SpringBoard recognizes the drag (it gets the touches first) and streams the finger
// position to MediaRemoteUI, which moves the song name. State = phase | (dx + 32768) << 8.
#define MSLS_DRAG      "com.musicstuff.ls.drag"
#define MSLS_DRAG_POST "com.musicstuff.ls.drag.changed"

enum { MSLSDragMove = 1, MSLSDragCommitNext = 2, MSLSDragCommitPrevious = 3, MSLSDragCancel = 4, MSLSDragHide = 5,
       MSLSDragRelease = 6 /* let go without skipping: the incoming song goes back out */ };

// Where the song name is inside the player (MediaRemoteUI -> SpringBoard), in the player's own
// points: x | y << 16 | w << 32 | h << 48. SpringBoard snapshots that area to drag it with the finger.
#define MSLS_NAMERECT  "com.musicstuff.ls.namerect"
// Where the visualizer icon (top right of the player) is, same packing: the dragged card passes under it.
#define MSLS_VIZRECT   "com.musicstuff.ls.vizrect"
// The title swipe's track (NextUp-style clipped row: leading edge to the visualizer), same packing.
#define MSLS_TRACKRECT "com.musicstuff.ls.trackrect"
// The built-in Up Next row (NUNextUpRowView), same packing: SpringBoard keeps lock screen paging off it.
#define MSLS_ROWRECT   "com.musicstuff.ls.rowrect"
// MediaRemoteUI writes the player's view tree here for the lock screen report (libSandy profile com.musicstuff.mrui).
// The card's height change (MRUI -> SpringBoard): shorter | natural height << 16 | radius*10 << 32 | taller << 48.
#define MSLS_COLLAPSE      "com.musicstuff.ls.collapse"
#define MSLS_COLLAPSE_POST "com.musicstuff.ls.collapse.changed"
#define MSLS_TREE_PATH @"/var/mobile/Library/MusicStuff/mrui-tree.txt"

static inline uint64_t MSLSPackRect(CGRect r) {
    return ((uint64_t)MAX(0, r.origin.x) & 0xFFFF) | (((uint64_t)MAX(0, r.origin.y) & 0xFFFF) << 16) |
           (((uint64_t)MAX(0, r.size.width) & 0xFFFF) << 32) | (((uint64_t)MAX(0, r.size.height) & 0xFFFF) << 48);
}

static inline CGRect MSLSUnpackRect(uint64_t s) {
    return CGRectMake(s & 0xFFFF, (s >> 16) & 0xFFFF, (s >> 32) & 0xFFFF, (s >> 48) & 0xFFFF);
}

enum {
    MSLSFlagEnabled     = 1 << 0,
    MSLSFlagGlass       = 1 << 1,   // 2.0 glass player (was: theme colors)
    MSLSFlagHideAirPlay = 1 << 2,
    MSLSFlagHideVolume  = 1 << 3,
    MSLSFlagHideRoute   = 1 << 4,
    MSLSFlagSwipe       = 1 << 5,
    MSLSFlagHasColors   = 1 << 6,
    MSLSFlagNoBigArt    = 1 << 7,
    // bits 8-15: card opacity 0-100
    MSLSFlagHideTimes      = 1 << 16,
    MSLSFlagHideProgress   = 1 << 17,
    MSLSFlagHideViz        = 1 << 18,   // the waveform visualizer next to the song name
    MSLSFlagHideHeadphones = 1 << 19,   // the output button next to the song name (AirPods, headphones…)
    MSLSFlagHidePrev       = 1 << 20,
    MSLSFlagCompact        = 1 << 21,   // compact layout: no progress / times / previous, buttons move up
    MSLSFlagHideNext       = 1 << 22,
    MSLSFlagHideControls   = 1 << 23,   // no buttons row: a shorter card
    MSLSFlagBig            = 1 << 24,   // big layout: the volume slider gets its own row, the card grows
    MSLSFlagTransparent    = 1 << 25,   // no card background
};

enum {   // in COLORS2 bits 48+
    MSLSColorHasAccent = 1 << 0,
};

enum {   // MRUI status bits
    MSRStatusLoaded       = 1 << 0,
    MSRStatusGotSettings  = 1 << 1,
    MSRStatusCardFound    = 1 << 2,
    MSRStatusTitleFound   = 1 << 3,
    MSRStatusSwipe        = 1 << 4,
    MSRStatusTinted       = 1 << 5,   // glass player drawn
    // bits 8-15 labels, 16-19 route buttons, 20-23 volume controls, 24-27 windows, 32-63 unix time
};

// The registration is kept open: a name's state value only lasts while someone holds it.
static inline void MSLSSetState(const char *name, uint64_t value) {
    static NSMutableDictionary<NSString *, NSNumber *> *tokens;
    if (!tokens) tokens = [NSMutableDictionary dictionary];
    NSString *key = @(name);
    int token = 0;
    if (tokens[key]) token = tokens[key].intValue;
    else if (notify_register_check(name, &token) == NOTIFY_STATUS_OK) tokens[key] = @(token);
    else return;
    notify_set_state(token, value);
}

static inline uint64_t MSLSGetState(const char *name) {
    int token = 0;
    uint64_t value = 0;
    if (notify_register_check(name, &token) == NOTIFY_STATUS_OK) {
        notify_get_state(token, &value);
        notify_cancel(token);
    }
    return value;
}
