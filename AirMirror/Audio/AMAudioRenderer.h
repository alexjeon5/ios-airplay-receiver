// Plays AirPlay audio: AMAudioDecoder (AudioConverter) -> AVAudioPlayerNode -> AVAudioEngine.
// Called from UxPlay threads (audio_get_format on the RTSP thread, audio_process on the
// RTP thread); all state is guarded by one lock.
#import <Foundation/Foundation.h>
#import <AVFoundation/AVFoundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface AMAudioStats : NSObject
@property (copy) NSString *codec;          // "ALAC", "AAC-ELD", "—"
@property double bufferedMs;               // audio queued in the player
@property NSUInteger packets;
@property NSUInteger decodeErrors;
@property NSUInteger dropped;              // packets dropped to bound latency
@property float volumeDB;
@property double targetMs;                 // current adaptive jitter-buffer target
@property NSUInteger underruns;            // times the queue ran dry (each = one short pause)
@end

@interface AMAudioRenderer : NSObject
/// From raop audio_get_format: ct 2 = ALAC, 4 = AAC-LC, 8 = AAC-ELD.
- (void)configureCodec:(int)ct framesPerPacket:(int)spf usingScreen:(BOOL)usingScreen;
/// From raop audio_process. ntpLocal: local CLOCK_REALTIME ns at which the client wants it played.
- (void)decode:(const uint8_t *)data length:(size_t)length ct:(int)ct ntpLocal:(uint64_t)ntpLocal;
/// AirPlay volume in dB: -144 = mute, otherwise -30 ... 0.
- (void)setVolumeDB:(float)db;
/// Drops queued audio (pause / seek / audio_flush).
- (void)flush;
/// Stops playback and releases the decoder (connection closed).
- (void)stop;
- (AMAudioStats *)stats;

/// A/V coupling (mirroring): the video jitter buffer's own latency. The audio target
/// becomes max(own target, this) so sound and picture are delayed alike.
- (void)setMinimumTargetMs:(double)ms;
/// The audio jitter buffer's own adaptive target (ms), for the video side of the coupling.
- (double)ownTargetMs;

/// Tests only (tests/audio_jitter_test.m): run the engine in offline manual-rendering
/// mode so a test drives the output clock itself. Call before the first packet.
- (void)enableManualRenderingForTesting;
/// Tests only: the clock the jitter buffer uses in manual-rendering mode (seconds).
- (void)setTestTime:(double)seconds;
/// Tests only: renders `frames` of output (44.1 kHz) in manual-rendering mode.
- (BOOL)renderForTesting:(AVAudioFrameCount)frames;
@end

NS_ASSUME_NONNULL_END
