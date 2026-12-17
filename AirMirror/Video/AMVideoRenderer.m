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
        _waitKeyframe = YES;
        _windowStart = CFAbsoluteTimeGetCurrent();
    }
    return self;
}

- (void)dealloc {
    if (_format) CFRelease(_format);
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

- (void)processAnnexB:(const uint8_t *)data length:(size_t)length h265:(BOOL)h265 ntpLocal:(uint64_t)ntpLocal {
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

    os_unfair_lock_lock(&_lock);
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

    CMSampleTimingInfo timing = { kCMTimeInvalid, CMTimeMake((int64_t)(ntpLocal / 1000), 1000000), kCMTimeInvalid };
    CMSampleBufferRef sample = NULL;
    size_t sampleSize = payloadBytes;
    st = CMSampleBufferCreateReady(kCFAllocatorDefault, block, _format, 1, 1, &timing, 1, &sampleSize, &sample);
    CFRelease(block);
    if (st != noErr || !sample) { _dropped++; os_unfair_lock_unlock(&_lock); return; }

    CFArrayRef attachments = CMSampleBufferGetSampleAttachmentsArray(sample, YES);
    CFMutableDictionaryRef att = (CFMutableDictionaryRef)CFArrayGetValueAtIndex(attachments, 0);
    // first pass: show frames as soon as they are decoded (lowest latency, see README "A/V sync")
    CFDictionarySetValue(att, kCMSampleAttachmentKey_DisplayImmediately, kCFBooleanTrue);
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
    os_unfair_lock_unlock(&_lock);
    return s;
}

@end
