// MediaRemote (private framework) — the system's now-playing info and remote commands.
#pragma once
#import "MSCommon.h"

typedef NS_ENUM(int, MSMRCommand) {
    MSMRPlay = 0, MSMRPause = 1, MSMRTogglePlayPause = 2, MSMRStop = 3,
    MSMRNextTrack = 4, MSMRPreviousTrack = 5,
};

extern NSString *const MSNowPlayingChanged;   // NSNotification posted (main thread) after the snapshot below updates

@interface MSNowPlayingInfo : NSObject
+ (instancetype)shared;
+ (void)start;                     // registers for MediaRemote notifications, fetches once

@property (nonatomic, readonly, copy) NSDictionary *raw;
@property (nonatomic, readonly, copy) NSString *title;
@property (nonatomic, readonly, copy) NSString *artist;
@property (nonatomic, readonly, copy) NSString *album;
@property (nonatomic, readonly) double duration;
@property (nonatomic, readonly) double elapsed;   // extrapolated to "now"
@property (nonatomic, readonly) BOOL playing;
@property (nonatomic, readonly, strong) UIImage *artwork;
@property (nonatomic, readonly, copy) NSString *trackKey;    // title|artist|album
@property (nonatomic, readonly, copy) NSString *artworkKey;  // changes when the artwork changes

- (void)refresh;
@end

void MSMRSend(MSMRCommand cmd);
void MSMRSeek(double seconds);
void MSMRSetShuffle(int mode);
void MSMRSetRepeat(int mode);
