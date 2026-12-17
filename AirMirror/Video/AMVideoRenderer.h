// Mirroring video output.
// UxPlay (raop_rtp_mirror.c) hands video_process() Annex-B data: every NAL is preceded
// by 00 00 00 01, and after each codec packet (type 0x01: start, rotation, resolution
// change) the SPS/PPS (H.264) or VPS/SPS/PPS (H.265) are prepended to the next frame.
// video_set_codec_and_size() is only called once per session, so format changes are
// detected from the in-band parameter sets here and the CMVideoFormatDescription is
// rebuilt whenever they change. Frames are converted to AVCC (4-byte lengths) and
// enqueued on an AVSampleBufferDisplayLayer for hardware decoding.
//
// Smoothing (default on): Wi-Fi delivers mirroring frames in bursts. Instead of showing
// each frame the moment it arrives, frames are presented on the layer's host-clock
// timebase at  sender_timestamp + offset + latency,  where offset is the smallest
// (arrival - sender_timestamp) seen in the last 2-4 s (so the two devices' clocks never
// need to agree) and latency adapts: +20 ms when a frame arrives after its slot (max
// 300 ms), -10 ms after 20 s without late frames (min 80 ms).
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface AMVideoStats : NSObject
@property (copy) NSString *codec;      // "H.264", "H.265", "—"
@property NSInteger width, height;     // decoded picture size (from SPS)
@property double fps;
@property double bitrateKbps;
@property NSUInteger frames;           // total enqueued
@property NSUInteger dropped;          // dropped (no format / waiting for keyframe / errors)
@property BOOL paused;
@property double latencyMs;            // smoothing delay (0 when smoothing is off)
@property NSUInteger late;             // frames that arrived after their presentation slot
@property double maxGapMs;             // largest arrival gap in the last 5 s window
@property NSUInteger longGaps;         // arrival gaps > 100 ms in the last 5 s window
@end

@interface AMVideoRenderer : NSObject
/// Hosts the display layer. Create the renderer on the main thread.
@property (readonly) UIView *view;
/// From video_set_codec_and_size (informational; the stream's SPS is authoritative).
- (void)setCodecH265:(BOOL)h265 sourceWidth:(int)w sourceHeight:(int)h;
/// From video_process. Thread-safe.
/// ntpRemote: the sender's capture timestamp (ns, its own clock) used for smoothing.
- (void)processAnnexB:(const uint8_t *)data length:(size_t)length h265:(BOOL)h265
             ntpLocal:(uint64_t)ntpLocal ntpRemote:(uint64_t)ntpRemote;
/// Present frames paced by their timestamps (YES) or as soon as they arrive (NO).
@property BOOL smoothing;
/// A/V coupling: the audio jitter buffer's own target. The smoothing latency becomes
/// max(own latency, this, capped at 300 ms) while it keeps being refreshed.
- (void)setMinimumLatencyMs:(double)ms;
/// The smoothing latency the video itself needs (ms; 0 when smoothing is off).
- (double)ownLatencyMs;
/// Drops queued frames and waits for the next keyframe (video_flush).
- (void)flush;
/// Forgets the format and clears the picture (session ended / reset).
- (void)reset;
- (void)setPaused:(BOOL)paused;
- (AMVideoStats *)stats;
@end

NS_ASSUME_NONNULL_END
