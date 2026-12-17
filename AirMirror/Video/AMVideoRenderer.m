#import "AMVideoRenderer.h"
#import "AMLog.h"
#import <AVFoundation/AVFoundation.h>
#import <CoreMedia/CoreMedia.h>
#import <os/lock.h>
#import <stdatomic.h>

@interface AMVideoView : UIView
@end
@implementation AMVideoView
+ (Class)layerClass { return AVSampleBufferDisplayLayer.class; }
@end

@implementation AMVideoStats
@end

typedef struct { const uint8_t *p; size_t n; } am_nal_t;

// Splits Annex-B data into NAL units (start codes 00 00 01 or 00 00 00 01).
static size_t am_split_annexb(const uint8_t *d, size_t len, am_nal_t *out, size_t max) {
    size_t count = 0, i = 0, start = SIZE_MAX;
    while (i + 3 <= len) {
        if (d[i] == 0 && d[i + 1] == 0 && d[i + 2] == 1) {
            if (start != SIZE_MAX && count < max) {
                size_t end = i;
                if (end > start && d[end - 1] == 0) end--;   // 4-byte start code
                out[count++] = (am_nal_t){ d + start, end - start };
            }
            i += 3;
            start = i;
        } else {
            i++;
        }
    }
    if (start != SIZE_MAX && start < len && count < max) out[count++] = (am_nal_t){ d + start, len - start };
    return count;
}

@implementation AMVideoRenderer {
    os_unfair_lock _lock;
    AVSampleBufferDisplayLayer *_layer;
    CMVideoFormatDescriptionRef _format;
    BOOL _formatIsH265;
    NSData *_vps, *_sps, *_pps;          // parameter sets of _format
    BOOL _waitKeyframe;
    CFAbsoluteTime _waitSince;          // set when waiting after a decoder failure, else 0
    BOOL _paused;
    // stats
    NSUInteger _frames, _dropped, _windowFrames;
    uint64_t _windowBytes;
    CFAbsoluteTime _windowStart;
    double _fps, _kbps;
    int _width, _height;
    // smoothing
    BOOL _smoothing;
    double _curMin, _prevMin;           // min(arrival - sender ts) in the current / previous 2 s bucket
    double _bucketStart;
    double _latency;                    // own adaptive latency, seconds
    double _minLatency, _minLatencyAt;  // A/V coupling: audio's own target (s) and when it was set
    _Atomic double _ownLatencyMs;
    double _lastLatencyChange;
    double _effLatency;                 // latency in use (after A/V coupling), seconds
    NSUInteger _late;
    // arrival diagnostics (5 s windows, logged)
    double _lastArrival, _diagStart, _diagMaxGap, _lastMaxGap;
    NSUInteger _diagFrames, _diagLongGaps, _lastLongGaps, _diagLate;
}

static const double kLatencyMin = 0.080, kLatencyMax = 0.300;
static const double kLatencyUp = 0.020, kLatencyDown = 0.010, kLatencyDownAfter = 20.0;

static double am_host_now(void) {
    return CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock()));
}

- (instancetype)init {
    NSAssert(NSThread.isMainThread, @"create AMVideoRenderer on the main thread");
    if ((self = [super init])) {
        _lock = OS_UNFAIR_LOCK_INIT;
        AMVideoView *v = [[AMVideoView alloc] initWithFrame:CGRectZero];
        v.backgroundColor = UIColor.blackColor;
        v.userInteractionEnabled = NO;
        _layer = (AVSampleBufferDisplayLayer *)v.layer;
        _layer.videoGravity = AVLayerVideoGravityResizeAspect;
        _layer.backgroundColor = UIColor.blackColor.CGColor;
        _view = v;
        // host-clock timebase: smoothed frames carry presentation times on this clock
        CMTimebaseRef tb = NULL;
        if (CMTimebaseCreateWithSourceClock(kCFAllocatorDefault, CMClockGetHostTimeClock(), &tb) == noErr) {
            CMTimebaseSetTime(tb, CMClockGetTime(CMClockGetHostTimeClock()));
            CMTimebaseSetRate(tb, 1.0);
            _layer.controlTimebase = tb;
            CFRelease(tb);
        }
        _smoothing = YES;
        [self resetPacingLocked];
        _waitKeyframe = YES;
        _windowStart = CFAbsoluteTimeGetCurrent();
    }
    return self;
}

- (void)dealloc {
    if (_format) CFRelease(_format);
}

- (void)resetPacingLocked {
    _curMin = _prevMin = INFINITY;
    _bucketStart = 0;
    _latency = kLatencyMin;
    _effLatency = kLatencyMin;
    _lastLatencyChange = 0;
    atomic_store(&_ownLatencyMs, 0);
}

- (void)setMinimumLatencyMs:(double)ms {
    double now = am_host_now();
    os_unfair_lock_lock(&_lock);
    _minLatency = ms / 1000.0;
    _minLatencyAt = now;
    os_unfair_lock_unlock(&_lock);
}

- (double)ownLatencyMs {
    return atomic_load(&_ownLatencyMs);
}

- (BOOL)smoothing {
    os_unfair_lock_lock(&_lock);
    BOOL v = _smoothing;
    os_unfair_lock_unlock(&_lock);
    return v;
}

- (void)setSmoothing:(BOOL)smoothing {
    os_unfair_lock_lock(&_lock);
    if (_smoothing != smoothing) {
        _smoothing = smoothing;
        [self resetPacingLocked];
        am_log(AMLogLevelInfo, "video smoothing %s", smoothing ? "on" : "off");
    }
    os_unfair_lock_unlock(&_lock);
}

// Presentation time (host clock, s) for a frame that arrived at `now`. _lock held.
- (double)paceFrameAt:(double)now senderTime:(double)sender {
    double off = now - sender;
    if (_bucketStart == 0 || fabs(off - fmin(_curMin, _prevMin)) > 5.0) {
        // first frame or sender clock jump: restart the estimate
        _curMin = _prevMin = off;
        _bucketStart = now;
        _lastLatencyChange = now;
    } else if (now - _bucketStart > 2.0) {
        _prevMin = _curMin;
        _curMin = off;
        _bucketStart = now;
    } else if (off < _curMin) {
        _curMin = off;
    }
    double latency = _latency;
    if (now - _minLatencyAt < 1.0 && _minLatency > latency) latency = fmin(_minLatency, kLatencyMax);
    _effLatency = latency;
    double pts = sender + fmin(_curMin, _prevMin) + latency;
    if (pts < now) {
        // arrived after its slot: show it now and give the buffer more room
        _late++;
        _diagLate++;
        if (now - _lastLatencyChange > 0.5 && _latency < kLatencyMax) {
            _latency = fmin(kLatencyMax, _latency + kLatencyUp);
            _lastLatencyChange = now;
        }
        pts = now;
    } else if (now - _lastLatencyChange > kLatencyDownAfter && _latency > kLatencyMin) {
        _latency = fmax(kLatencyMin, _latency - kLatencyDown);
        _lastLatencyChange = now;
    }
    atomic_store(&_ownLatencyMs, _latency * 1000);
    return pts;
}

// Arrival-gap diagnostics, logged every 5 s while frames flow. _lock held.
- (void)noteArrivalAt:(double)now {
    if (_lastArrival > 0) {
        double gap = now - _lastArrival;
        if (gap > _diagMaxGap) _diagMaxGap = gap;
        if (gap > 0.100) _diagLongGaps++;
    }
    _lastArrival = now;
    _diagFrames++;
    if (_diagStart == 0) _diagStart = now;
    if (now - _diagStart >= 5.0) {
        am_log(AMLogLevelInfo, "video 5s: %lu frames (%.1f fps), max gap %.0f ms, gaps>100ms %lu, late %lu, smoothing %s%.0f ms",
               (unsigned long)_diagFrames, _diagFrames / (now - _diagStart), _diagMaxGap * 1000,
               (unsigned long)_diagLongGaps, (unsigned long)_diagLate, _smoothing ? "" : "off/",
               _smoothing ? _effLatency * 1000 : 0);
        _lastMaxGap = _diagMaxGap; _lastLongGaps = _diagLongGaps;
        _diagStart = now; _diagFrames = 0; _diagMaxGap = 0; _diagLongGaps = 0; _diagLate = 0;
    }
}

- (void)setCodecH265:(BOOL)h265 sourceWidth:(int)w sourceHeight:(int)h {
    am_log(AMLogLevelInfo, "video codec %s, source %dx%d", h265 ? "H.265" : "H.264", w, h);
}

// Rebuilds the format description if the parameter sets changed. _lock held.
- (BOOL)updateFormatH265:(BOOL)h265 vps:(NSData *)vps sps:(NSData *)sps pps:(NSData *)pps {
    if (!sps || !pps || (h265 && !vps)) return _format != NULL;
    if (_format && _formatIsH265 == h265 && [_sps isEqualToData:sps] && [_pps isEqualToData:pps] &&
        (!h265 || [_vps isEqualToData:vps])) {
        return YES;
    }
    CMVideoFormatDescriptionRef fmt = NULL;
    OSStatus st;
    if (h265) {
        const uint8_t *ptrs[3] = { vps.bytes, sps.bytes, pps.bytes };
        size_t sizes[3] = { vps.length, sps.length, pps.length };
        st = CMVideoFormatDescriptionCreateFromHEVCParameterSets(kCFAllocatorDefault, 3, ptrs, sizes, 4, NULL, &fmt);
    } else {
        const uint8_t *ptrs[2] = { sps.bytes, pps.bytes };
        size_t sizes[2] = { sps.length, pps.length };
        st = CMVideoFormatDescriptionCreateFromH264ParameterSets(kCFAllocatorDefault, 2, ptrs, sizes, 4, &fmt);
    }
    if (st != noErr || !fmt) {
        am_log(AMLogLevelError, "video: cannot create %s format description (%d)", h265 ? "HEVC" : "H.264", (int)st);
        return _format != NULL;
    }
    CMVideoDimensions dim = CMVideoFormatDescriptionGetDimensions(fmt);
    am_log(AMLogLevelInfo, "video format %s %dx%d%s", h265 ? "H.265" : "H.264", dim.width, dim.height,
           _format ? " (changed)" : "");
    if (_format) CFRelease(_format);
    _format = fmt;
    _formatIsH265 = h265;
    _vps = vps; _sps = sps; _pps = pps;
    _width = dim.width; _height = dim.height;
    return YES;
}

- (void)processAnnexB:(const uint8_t *)data length:(size_t)length h265:(BOOL)h265
             ntpLocal:(uint64_t)ntpLocal ntpRemote:(uint64_t)ntpRemote {
    if (!data || length < 5) return;
    am_nal_t nals[64];
    size_t n = am_split_annexb(data, length, nals, 64);
    if (n == 0) return;

    NSData *vps = nil, *sps = nil, *pps = nil;
    BOOL keyframe = NO, hasVCL = NO;
    size_t payloadBytes = 0;
    for (size_t i = 0; i < n; i++) {
        if (nals[i].n == 0) continue;
        uint8_t b0 = nals[i].p[0];
        if (h265) {
            int t = (b0 >> 1) & 0x3f;
            if (t == 32) { vps = [NSData dataWithBytes:nals[i].p length:nals[i].n]; nals[i].n = 0; continue; }
            if (t == 33) { sps = [NSData dataWithBytes:nals[i].p length:nals[i].n]; nals[i].n = 0; continue; }
            if (t == 34) { pps = [NSData dataWithBytes:nals[i].p length:nals[i].n]; nals[i].n = 0; continue; }
            if (t == 35) { nals[i].n = 0; continue; }                 // access unit delimiter
            if (t < 32) { hasVCL = YES; if (t >= 16 && t <= 21) keyframe = YES; }
        } else {
            int t = b0 & 0x1f;
            if (t == 7) { sps = [NSData dataWithBytes:nals[i].p length:nals[i].n]; nals[i].n = 0; continue; }
            if (t == 8) { pps = [NSData dataWithBytes:nals[i].p length:nals[i].n]; nals[i].n = 0; continue; }
            if (t == 9) { nals[i].n = 0; continue; }                  // access unit delimiter
            if (t >= 1 && t <= 5) { hasVCL = YES; if (t == 5) keyframe = YES; }
        }
        payloadBytes += 4 + nals[i].n;
    }

    double arrival = am_host_now();
    os_unfair_lock_lock(&_lock);
    if (hasVCL) [self noteArrivalAt:arrival];
    BOOL haveFormat = [self updateFormatH265:h265 vps:vps sps:sps pps:pps];
    if (!haveFormat || !hasVCL || payloadBytes == 0) {
        if (hasVCL) _dropped++;
        os_unfair_lock_unlock(&_lock);
        return;
    }
    if (_formatIsH265 != h265) { _dropped++; os_unfair_lock_unlock(&_lock); return; }

    AVSampleBufferVideoRenderer *renderer = _layer.sampleBufferRenderer;
    if (renderer.status == AVQueuedSampleBufferRenderingStatusFailed || renderer.requiresFlushToResumeDecoding) {
        am_log(AMLogLevelWarning, "video renderer %s (%s), flushing",
               renderer.status == AVQueuedSampleBufferRenderingStatusFailed ? "failed" : "needs flush",
               renderer.error.localizedDescription.UTF8String ?: "-");
        [renderer flush];
        _waitKeyframe = YES;
        _waitSince = CFAbsoluteTimeGetCurrent();
    }
    if (_waitKeyframe && !keyframe) {
        // A new stream always starts with an IDR, but after a mid-stream decoder failure
        // the iPhone may not send one until it rotates (UxPlay cannot request one):
        // after 2 s resume with the next frames and let the picture heal.
        if (!(_waitSince > 0 && CFAbsoluteTimeGetCurrent() - _waitSince > 2.0)) {
            _dropped++;
            os_unfair_lock_unlock(&_lock);
            return;
        }
        am_log(AMLogLevelWarning, "video: no keyframe 2 s after a decoder reset, resuming without one");
    }
    _waitKeyframe = NO;
    _waitSince = 0;

    // AVCC: 4-byte big-endian length + NAL, parameter sets / AUDs removed
    uint8_t *buf = malloc(payloadBytes);
    if (!buf) { os_unfair_lock_unlock(&_lock); return; }
    size_t off = 0;
    for (size_t i = 0; i < n; i++) {
        if (nals[i].n == 0) continue;
        uint32_t be = CFSwapInt32HostToBig((uint32_t)nals[i].n);
        memcpy(buf + off, &be, 4);
        memcpy(buf + off + 4, nals[i].p, nals[i].n);
        off += 4 + nals[i].n;
    }
    CMBlockBufferRef block = NULL;
    OSStatus st = CMBlockBufferCreateWithMemoryBlock(kCFAllocatorDefault, buf, payloadBytes, kCFAllocatorMalloc,
                                                     NULL, 0, payloadBytes, 0, &block);
    if (st != noErr) { free(buf); _dropped++; os_unfair_lock_unlock(&_lock); return; }

    BOOL paced = _smoothing && ntpRemote != 0;
    double pts = paced ? [self paceFrameAt:arrival senderTime:ntpRemote / 1e9] : arrival;
    CMSampleTimingInfo timing = { kCMTimeInvalid, CMTimeMakeWithSeconds(pts, 1000000000), kCMTimeInvalid };
    CMSampleBufferRef sample = NULL;
    size_t sampleSize = payloadBytes;
    st = CMSampleBufferCreateReady(kCFAllocatorDefault, block, _format, 1, 1, &timing, 1, &sampleSize, &sample);
    CFRelease(block);
    if (st != noErr || !sample) { _dropped++; os_unfair_lock_unlock(&_lock); return; }

    CFArrayRef attachments = CMSampleBufferGetSampleAttachmentsArray(sample, YES);
    CFMutableDictionaryRef att = (CFMutableDictionaryRef)CFArrayGetValueAtIndex(attachments, 0);
    // unpaced: show frames as soon as they are decoded (lowest latency, most judder)
    if (!paced) CFDictionarySetValue(att, kCMSampleAttachmentKey_DisplayImmediately, kCFBooleanTrue);
    if (!keyframe) CFDictionarySetValue(att, kCMSampleAttachmentKey_NotSync, kCFBooleanTrue);

    [renderer enqueueSampleBuffer:sample];
    CFRelease(sample);

    _frames++;
    _windowFrames++;
    _windowBytes += length;
    os_unfair_lock_unlock(&_lock);
}

- (void)flush {
    os_unfair_lock_lock(&_lock);
    [_layer.sampleBufferRenderer flush];
    _waitKeyframe = YES;
    _waitSince = 0;
    os_unfair_lock_unlock(&_lock);
}

- (void)reset {
    os_unfair_lock_lock(&_lock);
    [_layer.sampleBufferRenderer flushWithRemovalOfDisplayedImage:YES completionHandler:nil];
    if (_format) { CFRelease(_format); _format = NULL; }
    _vps = _sps = _pps = nil;
    _waitKeyframe = YES;
    _waitSince = 0;
    _paused = NO;
    [self resetPacingLocked];
    _lastArrival = 0; _diagStart = 0; _diagFrames = 0; _diagMaxGap = 0; _diagLongGaps = 0; _diagLate = 0;
    _width = _height = 0;
    os_unfair_lock_unlock(&_lock);
}

- (void)setPaused:(BOOL)paused {
    os_unfair_lock_lock(&_lock);
    _paused = paused;
    os_unfair_lock_unlock(&_lock);
    am_log(AMLogLevelInfo, "video %s", paused ? "paused by client" : "resumed");
}

- (AMVideoStats *)stats {
    AMVideoStats *s = [AMVideoStats new];
    os_unfair_lock_lock(&_lock);
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    double dt = now - _windowStart;
    if (dt >= 0.5) {
        _fps = _windowFrames / dt;
        _kbps = _windowBytes * 8.0 / 1000.0 / dt;
        _windowFrames = 0; _windowBytes = 0; _windowStart = now;
    }
    s.codec = _format ? (_formatIsH265 ? @"H.265" : @"H.264") : @"—";
    s.width = _width; s.height = _height;
    s.fps = _fps; s.bitrateKbps = _kbps;
    s.frames = _frames; s.dropped = _dropped;
    s.paused = _paused;
    s.latencyMs = _smoothing ? _effLatency * 1000 : 0;
    s.late = _late;
    s.maxGapMs = _lastMaxGap * 1000;
    s.longGaps = _lastLongGaps;
    os_unfair_lock_unlock(&_lock);
    return s;
}

@end
