#import "AMAudioRenderer.h"
#import "AMAudioDecoder.h"
#import "AMLog.h"
#import <AVFoundation/AVFoundation.h>
#import <os/lock.h>
#import <stdatomic.h>

// Jitter buffer (first-pass A/V sync, see README "A/V sync"): playback starts once
// kStartMs of audio is queued; if more than the max piles up (clock drift, a stall
// on our side) packets are dropped so latency stays bounded. Mirroring needs low
// latency to stay close to the immediately-displayed video; audio-only (ALAC) can
// afford a deeper buffer.
static const double kStartMsMirror = 60, kMaxMsMirror = 250;
static const double kStartMsAudio = 250, kMaxMsAudio = 1000;

@implementation AMAudioStats
@end

@implementation AMAudioRenderer {
    os_unfair_lock _lock;
    AVAudioEngine *_engine;
    AVAudioPlayerNode *_player;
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
}

- (instancetype)init {
    if ((self = [super init])) {
        _lock = OS_UNFAIR_LOCK_INIT;
        _volumeDB = 0;
        _linearVolume = 1;
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(handleInterruption:)
                                                   name:AVAudioSessionInterruptionNotification object:nil];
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
    if (!_sessionActive) {
        NSError *err = nil;
        AVAudioSession *session = AVAudioSession.sharedInstance;
        [session setCategory:AVAudioSessionCategoryPlayback mode:AVAudioSessionModeMoviePlayback options:0 error:&err];
        if (err) am_log(AMLogLevelWarning, "AVAudioSession setCategory: %s", err.localizedDescription.UTF8String);
        [session setPreferredIOBufferDuration:0.005 error:nil];
        if (![session setActive:YES error:&err]) {
            am_log(AMLogLevelError, "AVAudioSession setActive failed: %s", err.localizedDescription.UTF8String);
            return NO;
        }
        _sessionActive = YES;
    }
    if (!_engine) {
        _engine = [AVAudioEngine new];
        _player = [AVAudioPlayerNode new];
        [_engine attachNode:_player];
        AVAudioFormat *fmt = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:44100 channels:2];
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
    double startFrames = (mirror ? kStartMsMirror : kStartMsAudio) * 44.1;
    double maxFrames = (mirror ? kMaxMsMirror : kMaxMsAudio) * 44.1;
    double queued = (double)atomic_load(&_queuedFrames);
    if (queued > maxFrames) {
        // too much latency built up: drop this packet (and resync if far behind)
        _dropped++;
        if (queued > 2 * maxFrames) {
            am_log(AMLogLevelInfo, "audio queue %.0f ms, resyncing", queued / 44.1);
            [self resetQueueLocked];
        }
        os_unfair_lock_unlock(&_lock);
        return;
    }

    int64_t frames = pcm.frameLength;
    int64_t nowQueued = atomic_fetch_add(&_queuedFrames, frames) + frames;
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
    if (!_playing && nowQueued >= startFrames) {
        [_player play];
        _playing = YES;
    }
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
    BOOL wasActive = _sessionActive;
    _sessionActive = NO;
    os_unfair_lock_unlock(&_lock);
    if (wasActive) {
        [AVAudioSession.sharedInstance setActive:NO withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation error:nil];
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
    os_unfair_lock_unlock(&_lock);
    return s;
}

#pragma mark - notifications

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
