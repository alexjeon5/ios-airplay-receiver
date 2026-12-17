#import "AMVideoSelfTest.h"
#import "AMLog.h"
#import <VideoToolbox/VideoToolbox.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreGraphics/CoreGraphics.h>

// Frames carry their real capture time as the sender timestamp (as an iPhone does), and
// every 1.5 s the frames of a 150 ms window are held back and delivered in one burst,
// like Wi-Fi does under load, to exercise the smoothing jitter buffer.
typedef struct { int w, h; BOOL hevc; int frames; } am_phase_t;

@implementation AMVideoSelfTest {
    AMVideoRenderer *_renderer;
    dispatch_queue_t _queue;
    volatile BOOL _cancelled;
    NSUInteger _fed, _encodeErrors;
    NSMutableArray *_held;   // frames held back during a simulated Wi-Fi stall
    double _phaseStart;
}

- (instancetype)initWithRenderer:(AMVideoRenderer *)renderer {
    if ((self = [super init])) {
        _renderer = renderer;
        _queue = dispatch_queue_create("com.hanggok.airmirror.selftest", DISPATCH_QUEUE_SERIAL);
        _held = [NSMutableArray array];
    }
    return self;
}

- (void)cancel { _cancelled = YES; }

static void am_append_startcode(NSMutableData *d) {
    static const uint8_t sc[4] = {0, 0, 0, 1};
    [d appendBytes:sc length:4];
}

// CMSampleBuffer (AVCC) -> UxPlay-style Annex-B, parameter sets first when asked
static NSData *am_annexb(CMSampleBufferRef sb, BOOL hevc, BOOL withParams) {
    NSMutableData *out = [NSMutableData data];
    CMFormatDescriptionRef fmt = CMSampleBufferGetFormatDescription(sb);
    if (withParams && fmt) {
        size_t count = 0;
        int nalLen = 0;
        if (hevc) CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(fmt, 0, NULL, NULL, &count, &nalLen);
        else CMVideoFormatDescriptionGetH264ParameterSetAtIndex(fmt, 0, NULL, NULL, &count, &nalLen);
        for (size_t i = 0; i < count; i++) {
            const uint8_t *p = NULL; size_t n = 0;
            OSStatus st = hevc ? CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(fmt, i, &p, &n, NULL, NULL)
                               : CMVideoFormatDescriptionGetH264ParameterSetAtIndex(fmt, i, &p, &n, NULL, NULL);
            if (st == noErr && p) { am_append_startcode(out); [out appendBytes:p length:n]; }
        }
    }
    CMBlockBufferRef bb = CMSampleBufferGetDataBuffer(sb);
    size_t total = 0; char *ptr = NULL;
    if (!bb || CMBlockBufferGetDataPointer(bb, 0, NULL, &total, &ptr) != noErr) return out;
    size_t off = 0;
    while (off + 4 <= total) {
        uint32_t len = CFSwapInt32BigToHost(*(uint32_t *)(ptr + off));
        off += 4;
        if (off + len > total) break;
        am_append_startcode(out);
        [out appendBytes:ptr + off length:len];
        off += len;
    }
    return out;
}

static CVPixelBufferRef am_frame(int w, int h, int i) {
    CVPixelBufferRef pb = NULL;
    NSDictionary *attrs = @{ (id)kCVPixelBufferIOSurfacePropertiesKey: @{} };
    if (CVPixelBufferCreate(kCFAllocatorDefault, w, h, kCVPixelFormatType_32BGRA,
                            (__bridge CFDictionaryRef)attrs, &pb) != kCVReturnSuccess) return NULL;
    CVPixelBufferLockBaseAddress(pb, 0);
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(CVPixelBufferGetBaseAddress(pb), w, h, 8, CVPixelBufferGetBytesPerRow(pb), cs,
                                             (CGBitmapInfo)kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
    // eight colour bars + a box sweeping across: motion and orientation are obvious
    for (int b = 0; b < 8; b++) {
        if (b == 0) CGContextSetRGBFillColor(ctx, 0.5, 0.5, 0.5, 1);   // grey, so the frame edge is visible
        else CGContextSetRGBFillColor(ctx, (b & 1), (b >> 1) & 1, (b >> 2) & 1, 1);
        CGContextFillRect(ctx, CGRectMake(b * w / 8.0, 0, w / 8.0 + 1, h));
    }
    double t = (i % 120) / 120.0;
    CGFloat box = MIN(w, h) / 4.0;
    CGContextSetRGBFillColor(ctx, 1, 1, 1, 1);
    CGContextFillRect(ctx, CGRectMake(t * (w - box), (h - box) / 2, box, box));
    CGContextSetRGBFillColor(ctx, 0, 0, 0, 1);
    CGContextFillRect(ctx, CGRectMake(t * (w - box) + box / 4, (h - box) / 2 + box / 4, box / 2, box / 2));
    CGContextRelease(ctx);
    CGColorSpaceRelease(cs);
    CVPixelBufferUnlockBaseAddress(pb, 0);
    return pb;
}

- (void)runWithCompletion:(void (^)(BOOL, NSString *))completion {
    _cancelled = NO;
    dispatch_async(_queue, ^{
        am_phase_t phases[] = {
            {1280, 720, NO, 90}, {720, 1280, NO, 90},     // H.264 landscape -> portrait (rotation)
            {1280, 720, YES, 90}, {720, 1280, YES, 90},   // H.265 landscape -> portrait
        };
        NSMutableArray *results = [NSMutableArray array];
        BOOL allOK = YES;
        [self->_renderer reset];
        for (size_t p = 0; p < sizeof(phases) / sizeof(phases[0]) && !self->_cancelled; p++) {
            am_phase_t ph = phases[p];
            if (p == 2) [self->_renderer reset];   // codec switch = new session, like UxPlay
            AMVideoStats *before = [self->_renderer stats];
            self->_fed = 0; self->_encodeErrors = 0;
            [self->_held removeAllObjects];
            NSString *r = [self runPhase:ph];
            AMVideoStats *after = [self->_renderer stats];
            NSUInteger shown = after.frames - before.frames;
            BOOL ok = r == nil && shown >= (NSUInteger)(ph.frames * 0.9) && after.width == ph.w && after.height == ph.h;
            allOK &= ok;
            NSString *line = [NSString stringWithFormat:@"%@ %dx%d: %lu/%d frames (encoded %lu, encoder errors %lu, dropped %lu, late %lu, smoothing %.0f ms), renderer %ldx%ld %@%@",
                              ph.hevc ? @"H.265" : @"H.264", ph.w, ph.h, (unsigned long)shown, ph.frames,
                              (unsigned long)self->_fed, (unsigned long)self->_encodeErrors,
                              (unsigned long)(after.dropped - before.dropped),
                              (unsigned long)(after.late - before.late), after.latencyMs,
                              (long)after.width, (long)after.height, ok ? @"OK" : @"FAIL", r ? [@" " stringByAppendingString:r] : @""];
            am_log(ok ? AMLogLevelInfo : AMLogLevelError, "video self-test: %s", line.UTF8String);
            [results addObject:line];
        }
        NSString *summary = [results componentsJoinedByString:@"\n"];
        dispatch_async(dispatch_get_main_queue(), ^{ completion(allOK && !self->_cancelled, summary); });
    });
}

// Encodes ph.frames frames and feeds them at ~60 fps. Returns an error string or nil.
- (NSString *)runPhase:(am_phase_t)ph {
    VTCompressionSessionRef session = NULL;
    OSStatus st = VTCompressionSessionCreate(kCFAllocatorDefault, ph.w, ph.h,
                                             ph.hevc ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264,
                                             NULL, NULL, NULL, NULL, NULL, &session);
    if (st != noErr) return [NSString stringWithFormat:@"(encoder unavailable: %d)", (int)st];
    VTSessionSetProperty(session, kVTCompressionPropertyKey_RealTime, kCFBooleanTrue);
    VTSessionSetProperty(session, kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanFalse);
    VTSessionSetProperty(session, kVTCompressionPropertyKey_MaxKeyFrameInterval, (__bridge CFTypeRef)@(600));
    VTSessionSetProperty(session, kVTCompressionPropertyKey_AverageBitRate, (__bridge CFTypeRef)@(4000000));
    VTCompressionSessionPrepareToEncodeFrames(session);

    __block BOOL first = YES;
    NSString *error = nil;
    _phaseStart = CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock()));
    for (int i = 0; i < ph.frames && !_cancelled; i++) {
        CVPixelBufferRef pb = am_frame(ph.w, ph.h, i);
        if (!pb) { error = @"(pixel buffer)"; break; }
        // sender timestamp = real capture time on the host clock (an iPhone stamps frames
        // with its own capture clock the same way)
        CMTime pts = CMClockGetTime(CMClockGetHostTimeClock());
        BOOL hevc = ph.hevc;
        AMVideoRenderer *renderer = _renderer;
        st = VTCompressionSessionEncodeFrameWithOutputHandler(session, pb, pts, kCMTimeInvalid, NULL, NULL,
            ^(OSStatus status, VTEncodeInfoFlags flags, CMSampleBufferRef sb) {
                if (status != noErr || !sb) {
                    if (self->_encodeErrors++ == 0) am_log(AMLogLevelWarning, "self-test encoder error %d", (int)status);
                    return;
                }
                CFArrayRef att = CMSampleBufferGetSampleAttachmentsArray(sb, false);
                // the HEVC encoder writes NotSync = false explicitly on keyframes: test the value
                CFBooleanRef notSync = (att && CFArrayGetCount(att))
                    ? CFDictionaryGetValue(CFArrayGetValueAtIndex(att, 0), kCMSampleAttachmentKey_NotSync) : NULL;
                BOOL key = !(notSync && CFBooleanGetValue(notSync));
                NSData *annexb = am_annexb(sb, hevc, first && key);
                if (key) first = NO;
                struct timespec ts; clock_gettime(CLOCK_REALTIME, &ts);
                uint64_t now = (uint64_t)ts.tv_sec * 1000000000ull + (uint64_t)ts.tv_nsec;
                double capture = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sb));
                uint64_t sender = (uint64_t)(capture * 1e9);
                double rel = capture - self->_phaseStart;
                NSArray *frame = @[annexb, @(sender)];
                if (rel > 0.5 && fmod(rel, 1.5) < 0.150) {
                    [self->_held addObject:frame];          // Wi-Fi stall: hold back
                    return;
                }
                for (NSArray *f in self->_held) {           // burst: the held frames, then this one
                    NSData *d = f[0];
                    [renderer processAnnexB:d.bytes length:d.length h265:hevc ntpLocal:now ntpRemote:[f[1] unsignedLongLongValue]];
                    self->_fed++;
                }
                [self->_held removeAllObjects];
                [renderer processAnnexB:annexb.bytes length:annexb.length h265:hevc ntpLocal:now ntpRemote:sender];
                self->_fed++;
            });
        CVPixelBufferRelease(pb);
        if (st != noErr) { error = [NSString stringWithFormat:@"(encode %d)", (int)st]; break; }
        VTCompressionSessionCompleteFrames(session, pts);
        usleep(16000);
    }
    VTCompressionSessionCompleteFrames(session, kCMTimeInvalid);
    VTCompressionSessionInvalidate(session);
    CFRelease(session);
    return error;
}

@end
