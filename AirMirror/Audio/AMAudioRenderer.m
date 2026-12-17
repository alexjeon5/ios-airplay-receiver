#import "AMAudioRenderer.h"
#import "AMAudioDecoder.h"
#import "AMLog.h"
#import <AVFoundation/AVFoundation.h>
#import <os/lock.h>
#import <stdatomic.h>

// Adaptive jitter buffer (see README "A/V sync").
// Wi-Fi delivers the ~11 ms AirPlay audio packets in bursts, especially while video is
// streaming on the same link. Playback starts once `target` ms are queued. If the
// queue runs dry the player is paused and refilled to the target (one short pause
// instead of a crackle of tiny gaps), and the target grows; after a stable minute it
// shrinks again to keep latency low. A queue far above the target (clock drift) is
// trimmed by dropping packets.
typedef struct {
    double base, max, step;   // target ms: start value, ceiling, increase per underrun
    double headroom;          // queue may exceed the target by this much before dropping
} am_jitter_profile_t;
// Mirroring headroom is small: the queue settles near the target instead of keeping a
// start-up backlog (packets that pile up while the audio session starts) as extra delay.
static const am_jitter_profile_t kMirrorProfile = { 100, 300, 40, 60 };    // AAC-ELD with video
static const am_jitter_profile_t kAudioProfile  = { 300, 1000, 100, 500 }; // ALAC audio-only
static const double kShrinkAfterSec = 60, kShrinkStepMs = 20;
// While mirroring, the iPhone sends no audio packets at all while nothing plays.
// A queue that ran dry across a gap this long is a pause in the sound, not network
// jitter: refill, but don't count an underrun or grow the target.
static const double kSilenceGapSec = 0.5;
// An A/V coupling value older than this is ignored (the other stream stopped).
static const double kCouplingFreshSec = 1.0;

@implementation AMAudioStats
@end

@implementation AMAudioRenderer {
    os_unfair_lock _lock;
    AVAudioEngine *_engine;
    AVAudioPlayerNode *_player;
    NSMutableArray<AVAudioPCMBuffer *> *_pending;   // decoded audio held while (re)filling
    int64_t _pendingFrames;
    NSUInteger _trimmed;            // packets discarded at (re)start to begin at the target
    double _minTargetMs;            // A/V coupling: the video jitter buffer's own latency
    double _minTargetAt;
    _Atomic double _ownTarget;      // own adaptive target (ms), read by the video renderer
    AMAudioDecoder *_decoder;
    int _ct, _spf;
    BOOL _usingScreen;
    BOOL _playing;
    // Touched by AVAudioPlayerNode completion handlers, which may run synchronously
    // inside -[AVAudioPlayerNode stop] while _lock is held: atomics, never the lock.
    _Atomic int64_t _queuedFrames;  // frames scheduled but not yet consumed
    _Atomic uint64_t _epoch;        // bumped on flush; completions from older epochs are ignored
    float _volumeDB;
    float _linearVolume;
    NSUInteger _packets, _errors, _dropped;
    BOOL _sessionActive;
    // set by -stop (last connection closed). raop.c calls conn_destroy before it joins
    // the RTP thread, so a late packet must not re-create the decoder / re-activate the
    // audio session; the next stream's SETUP (audio_get_format) clears it.
    BOOL _closed;
    // adaptive jitter buffer
    double _targetMs;               // 0 = not set for the current stream
    double _effTargetMs;            // target in use (after A/V coupling)
    BOOL _targetIsMirror;
    NSUInteger _underruns;
    CFAbsoluteTime _lastAdjust;     // last underrun or shrink
    CFAbsoluteTime _lastPacket;     // arrival time of the previous packet
    // arrival diagnostics (5 s windows, logged)
    double _diagStart, _diagMaxGap;
    NSUInteger _diagPackets, _diagLongGaps, _diagUnderrunsAtStart, _diagDroppedAtStart;
    BOOL _manualForTesting;
    double _testNow;                // test clock (seconds), used instead of the wall clock
    AVAudioPCMBuffer *_testOutput;
}

- (instancetype)init {
    if ((self = [super init])) {
        _lock = OS_UNFAIR_LOCK_INIT;
        _pending = [NSMutableArray array];
        _volumeDB = 0;
        _linearVolume = 1;
#if TARGET_OS_IOS
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(handleInterruption:)
                                                   name:AVAudioSessionInterruptionNotification object:nil];
#endif
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(handleEngineConfigChange:)
                                                   name:AVAudioEngineConfigurationChangeNotification object:nil];
    }
    return self;
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

#pragma mark - engine (call with _lock held)

- (BOOL)ensureEngineLocked {
#if TARGET_OS_IOS
    if (!_sessionActive) {
        NSError *err = nil;
        AVAudioSession *session = AVAudioSession.sharedInstance;
        [session setCategory:AVAudioSessionCategoryPlayback mode:AVAudioSessionModeMoviePlayback options:0 error:&err];
        if (err) am_log(AMLogLevelWarning, "AVAudioSession setCategory: %s", err.localizedDescription.UTF8String);
        // 20 ms IO buffer: latency comes from the jitter buffer anyway, and a tiny IO
        // buffer risks output glitches while the video decoder is busy
        [session setPreferredIOBufferDuration:0.02 error:nil];
        if (![session setActive:YES error:&err]) {
            am_log(AMLogLevelError, "AVAudioSession setActive failed: %s", err.localizedDescription.UTF8String);
            return NO;
        }
        _sessionActive = YES;
    }
#endif
    if (!_engine) {
        _engine = [AVAudioEngine new];
        _player = [AVAudioPlayerNode new];
        [_engine attachNode:_player];
        AVAudioFormat *fmt = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:44100 channels:2];
        if (_manualForTesting) {
            NSError *err = nil;
            if (![_engine enableManualRenderingMode:AVAudioEngineManualRenderingModeOffline format:fmt
                                  maximumFrameCount:4096 error:&err]) {
                am_log(AMLogLevelError, "manual rendering: %s", err.localizedDescription.UTF8String);
            }
            _testOutput = [[AVAudioPCMBuffer alloc] initWithPCMFormat:fmt frameCapacity:4096];
        }
        [_engine connect:_player to:_engine.mainMixerNode format:fmt];
        _player.volume = _linearVolume;
        [_engine prepare];
    }
    if (!_engine.isRunning) {
        NSError *err = nil;
        if (![_engine startAndReturnError:&err]) {
            am_log(AMLogLevelError, "AVAudioEngine start failed: %s", err.localizedDescription.UTF8String);
            return NO;
        }
        am_log(AMLogLevelInfo, "audio engine started (output %.0f Hz)", [_engine.outputNode outputFormatForBus:0].sampleRate);
    }
    return YES;
}

- (void)resetQueueLocked {
    atomic_fetch_add(&_epoch, 1);
    [_player stop];       // releases every scheduled buffer (handlers see the new epoch)
    atomic_store(&_queuedFrames, 0);
    _playing = NO;
    [_pending removeAllObjects];
    _pendingFrames = 0;
}

- (void)scheduleLocked:(AVAudioPCMBuffer *)pcm {
    int64_t frames = pcm.frameLength;
    atomic_fetch_add(&_queuedFrames, frames);
    uint64_t epoch = atomic_load(&_epoch);
    __weak typeof(self) weakSelf = self;
    [_player scheduleBuffer:pcm completionCallbackType:AVAudioPlayerNodeCompletionDataConsumed
          completionHandler:^(AVAudioPlayerNodeCompletionCallbackType type) {
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        if (atomic_load(&strongSelf->_epoch) == epoch) {
            atomic_fetch_sub(&strongSelf->_queuedFrames, frames);
        }
    }];
}

- (void)setMinimumTargetMs:(double)ms {
    os_unfair_lock_lock(&_lock);
    _minTargetMs = ms;
    _minTargetAt = _manualForTesting ? _testNow : CFAbsoluteTimeGetCurrent();
    os_unfair_lock_unlock(&_lock);
}

- (double)ownTargetMs {
    return atomic_load(&_ownTarget);
}

#pragma mark - public

- (void)configureCodec:(int)ct framesPerPacket:(int)spf usingScreen:(BOOL)usingScreen {
    os_unfair_lock_lock(&_lock);
    _closed = NO;
    _usingScreen = usingScreen;
    if (!_decoder || _ct != ct || _spf != spf) {
        _ct = ct; _spf = spf;
        _decoder = [[AMAudioDecoder alloc] initWithCodec:(AMAudioCodec)ct framesPerPacket:spf];
        am_log(_decoder ? AMLogLevelInfo : AMLogLevelError, "audio format: %s spf=%d usingScreen=%d%s",
               [AMAudioDecoder nameForCodec:ct].UTF8String, spf, usingScreen, _decoder ? "" : " (decoder init FAILED)");
        if (_player) [self resetQueueLocked];
        _targetMs = 0;
    }
    os_unfair_lock_unlock(&_lock);
}

- (void)decode:(const uint8_t *)data length:(size_t)length ct:(int)ct ntpLocal:(uint64_t)ntpLocal {
    os_unfair_lock_lock(&_lock);
    if (_closed) {
        os_unfair_lock_unlock(&_lock);
        return;
    }
    if (!_decoder || _decoder.codec != ct) {
        // audio_get_format is optional on the client side; fall back to the stream's ct
        _ct = ct;
        _decoder = [[AMAudioDecoder alloc] initWithCodec:(AMAudioCodec)ct framesPerPacket:_spf];
        am_log(AMLogLevelInfo, "audio decoder created from stream: %s", [AMAudioDecoder nameForCodec:ct].UTF8String);
        if (_player) [self resetQueueLocked];
    }
    AMAudioDecoder *decoder = _decoder;
    _packets++;
    AVAudioPCMBuffer *pcm = [decoder decode:data length:length];
    if (!pcm) {
        if (_errors++ % 100 == 0) am_log(AMLogLevelWarning, "audio decode error (%lu so far)", (unsigned long)_errors);
        os_unfair_lock_unlock(&_lock);
        return;
    }
    if (![self ensureEngineLocked]) {
        os_unfair_lock_unlock(&_lock);
        return;
    }

    BOOL mirror = (ct == AMAudioCodecAAC_ELD) || _usingScreen;
    const am_jitter_profile_t *prof = mirror ? &kMirrorProfile : &kAudioProfile;
    CFAbsoluteTime now = _manualForTesting ? _testNow : CFAbsoluteTimeGetCurrent();
    if (_targetMs <= 0 || _targetIsMirror != mirror) {
        _targetMs = prof->base;
        _targetIsMirror = mirror;
        _lastAdjust = now;
    }
    double queued = (double)atomic_load(&_queuedFrames);
    double gap = _lastPacket > 0 ? now - _lastPacket : 0;
    _lastPacket = now;
    // diagnostics: arrival gaps that are not pauses in the sound
    if (gap <= kSilenceGapSec) {
        if (gap > _diagMaxGap) _diagMaxGap = gap;
        if (gap > 0.100) _diagLongGaps++;
    }
    _diagPackets++;
    if (_diagStart == 0) {
        _diagStart = now;
        _diagUnderrunsAtStart = _underruns;
        _diagDroppedAtStart = _dropped;
    }
    if (now - _diagStart >= 5.0) {
        am_log(AMLogLevelInfo, "audio 5s: %lu packets, max gap %.0f ms, gaps>100ms %lu, queue %.0f ms, target %.0f ms (own %.0f), underruns +%lu, dropped +%lu, trimmed %lu%s",
               (unsigned long)_diagPackets, _diagMaxGap * 1000, (unsigned long)_diagLongGaps,
               (double)atomic_load(&_queuedFrames) / 44.1, _effTargetMs, _targetMs,
               (unsigned long)(_underruns - _diagUnderrunsAtStart), (unsigned long)(_dropped - _diagDroppedAtStart),
               (unsigned long)_trimmed, "");
        _diagStart = now; _diagPackets = 0; _diagMaxGap = 0; _diagLongGaps = 0;
        _diagUnderrunsAtStart = _underruns; _diagDroppedAtStart = _dropped;
    }
    if (_playing && queued <= 0 && gap > kSilenceGapSec) {
        // sound resumed after a pause in the stream: refill quietly
        [_player pause];
        _playing = NO;
        am_log(AMLogLevelDebug, "audio resumed after %.1f s without packets", gap);
    } else if (_playing && queued <= 0) {
        // ran dry: pause and refill instead of playing every packet the moment it lands
        [_player pause];
        _playing = NO;
        _underruns++;
        double old = _targetMs;
        _targetMs = fmin(prof->max, _targetMs + prof->step);
        _lastAdjust = now;
        am_log(AMLogLevelInfo, "audio underrun #%lu: refilling, jitter buffer %.0f -> %.0f ms",
               (unsigned long)_underruns, old, _targetMs);
    } else if (_playing && now - _lastAdjust > kShrinkAfterSec && _targetMs > prof->base) {
        _targetMs = fmax(prof->base, _targetMs - kShrinkStepMs);
        _lastAdjust = now;
        am_log(AMLogLevelDebug, "audio stable, jitter buffer -> %.0f ms", _targetMs);
    }
    atomic_store(&_ownTarget, _targetMs);
    double effTarget = _targetMs;
    if (mirror && now - _minTargetAt < kCouplingFreshSec && _minTargetMs > effTarget) {
        effTarget = fmin(_minTargetMs, prof->max);   // A/V coupling: match the video delay
    }
    _effTargetMs = effTarget;
    double startFrames = effTarget * 44.1;
    double maxFrames = (effTarget + prof->headroom) * 44.1;

    if (!_playing) {
        // (re)filling: hold the decoded audio here so that a backlog (e.g. packets that
        // piled up while the audio session started) can be cut to the target before
        // playback begins, instead of adding its length to the latency for good
        [_pending addObject:pcm];
        _pendingFrames += pcm.frameLength;
        if (queued + _pendingFrames >= startFrames) {
            while (_pending.count > 1 && queued + _pendingFrames - _pending[0].frameLength >= startFrames) {
                _pendingFrames -= _pending[0].frameLength;
                [_pending removeObjectAtIndex:0];
                _trimmed++;
            }
            for (AVAudioPCMBuffer *b in _pending) [self scheduleLocked:b];
            [_pending removeAllObjects];
            _pendingFrames = 0;
            [_player play];
            _playing = YES;
        }
        os_unfair_lock_unlock(&_lock);
        return;
    }

    if (queued > maxFrames) {
        // more than target + headroom queued (start-up backlog, clock drift): drop this
        // packet so the delay stays near the target (and resync if far behind)
        _dropped++;
        if (queued > 2 * maxFrames) {
            am_log(AMLogLevelInfo, "audio queue %.0f ms, resyncing", queued / 44.1);
            [self resetQueueLocked];
        }
        os_unfair_lock_unlock(&_lock);
        return;
    }

    [self scheduleLocked:pcm];
    os_unfair_lock_unlock(&_lock);
}

- (void)setVolumeDB:(float)db {
    os_unfair_lock_lock(&_lock);
    _volumeDB = db;
    // AirPlay sends -144 for mute and -30 ... 0 dB otherwise
    _linearVolume = (db <= -144.0f) ? 0.0f : fminf(1.0f, powf(10.0f, db / 20.0f));
    _player.volume = _linearVolume;
    os_unfair_lock_unlock(&_lock);
    am_log(AMLogLevelDebug, "volume %.1f dB -> %.3f", db, _linearVolume);
}

- (void)flush {
    os_unfair_lock_lock(&_lock);
    if (_player) [self resetQueueLocked];
    os_unfair_lock_unlock(&_lock);
    am_log(AMLogLevelInfo, "audio flush (client FLUSH)");
}

- (void)stop {
    os_unfair_lock_lock(&_lock);
    if (_player) [self resetQueueLocked];
    [_engine stop];
    _engine = nil;
    _player = nil;
    _decoder = nil;
    _ct = 0; _spf = 0;
    _closed = YES;
    _targetMs = 0;
    _effTargetMs = 0;
    atomic_store(&_ownTarget, 0);
    _lastPacket = 0;
    _diagStart = 0; _diagPackets = 0; _diagMaxGap = 0; _diagLongGaps = 0;
    BOOL wasActive = _sessionActive;
    _sessionActive = NO;
    os_unfair_lock_unlock(&_lock);
    if (wasActive) {
#if TARGET_OS_IOS
        [AVAudioSession.sharedInstance setActive:NO withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation error:nil];
#endif
        am_log(AMLogLevelInfo, "audio stopped");
    }
}

- (AMAudioStats *)stats {
    AMAudioStats *s = [AMAudioStats new];
    os_unfair_lock_lock(&_lock);
    s.codec = _decoder ? _decoder.codecName : @"—";
    s.bufferedMs = (double)atomic_load(&_queuedFrames) / 44.1;
    s.packets = _packets;
    s.decodeErrors = _errors;
    s.dropped = _dropped;
    s.volumeDB = _volumeDB;
    s.targetMs = _effTargetMs > 0 ? _effTargetMs : _targetMs;
    s.underruns = _underruns;
    os_unfair_lock_unlock(&_lock);
    return s;
}

#pragma mark - tests

- (void)enableManualRenderingForTesting {
    os_unfair_lock_lock(&_lock);
    _manualForTesting = YES;
    os_unfair_lock_unlock(&_lock);
}

- (void)setTestTime:(double)seconds {
    os_unfair_lock_lock(&_lock);
    _testNow = seconds;
    os_unfair_lock_unlock(&_lock);
}

- (BOOL)renderForTesting:(AVAudioFrameCount)frames {
    os_unfair_lock_lock(&_lock);
    AVAudioEngine *engine = _engine;
    AVAudioPCMBuffer *out = _testOutput;
    os_unfair_lock_unlock(&_lock);
    if (!engine || !out || !engine.isRunning) return NO;
    NSError *err = nil;
    AVAudioEngineManualRenderingStatus st = [engine renderOffline:MIN(frames, out.frameCapacity) toBuffer:out error:&err];
    return st == AVAudioEngineManualRenderingStatusSuccess;
}

#pragma mark - notifications

#if TARGET_OS_IOS
- (void)handleInterruption:(NSNotification *)note {
    NSUInteger type = [note.userInfo[AVAudioSessionInterruptionTypeKey] unsignedIntegerValue];
    am_log(AMLogLevelInfo, "audio session interruption %s", type == AVAudioSessionInterruptionTypeBegan ? "began" : "ended");
    // never take _lock on the posting thread: it may be inside a session/engine call we made under _lock
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        os_unfair_lock_lock(&self->_lock);
        if (self->_player) [self resetQueueLocked];
        if (type == AVAudioSessionInterruptionTypeEnded) self->_sessionActive = NO;  // re-activate on next packet
        os_unfair_lock_unlock(&self->_lock);
    });
}
#endif

- (void)handleEngineConfigChange:(NSNotification *)note {
    // route change (headphones, AirPods ...): the engine stops itself; restart on next packet
    am_log(AMLogLevelInfo, "audio engine configuration changed");
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        os_unfair_lock_lock(&self->_lock);
        if (self->_player) [self resetQueueLocked];
        os_unfair_lock_unlock(&self->_lock);
    });
}

@end
