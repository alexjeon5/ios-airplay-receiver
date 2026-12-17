// macOS jitter test for AirMirror/Audio/AMAudioRenderer.m. The engine runs in offline
// manual-rendering mode and the test advances a virtual 44.1 kHz output clock itself,
// so the result does not depend on the Mac's audio device (a VM's virtual device does
// not consume audio at a real-time rate).
// Encodes AAC-ELD (AirPlay mirroring audio: 44.1 kHz stereo, 480 frames/packet) with
// Apple's encoder, then feeds AMAudioRenderer the way Wi-Fi delivers it while video
// shares the link: steady 10.9 ms packets, but every 1.5 s a 180 ms stall followed by
// the backlog in one burst. A fixed-size buffer underruns on every stall; the adaptive
// buffer should stop underrunning once its target has grown past the stall length.
// From 7 s to 9 s no packets are sent at all (the iPhone sends nothing while no app
// plays sound): resuming after that must not count as an underrun or grow the target.
// The first 0.6 s of packets arrive together at t = 0.6 s (packets pile up while the
// audio session starts): the backlog must be cut so that the queue settles near the
// target (at most target + the 60 ms mirroring headroom) instead of target + backlog.
//   tests/run_audio_selftest.sh jitter
#import <Foundation/Foundation.h>
#import <AudioToolbox/AudioToolbox.h>
#import "AMAudioRenderer.h"

void am_log(int level, const char *fmt, ...) {
    va_list ap; va_start(ap, fmt);
    printf("    [log] "); vprintf(fmt, ap); printf("\n");
    va_end(ap);
}

typedef struct { const float *pcm; UInt32 frames, pos; } src_t;
static OSStatus enc_input(AudioConverterRef c, UInt32 *n, AudioBufferList *io, AudioStreamPacketDescription **d, void *u) {
    src_t *s = u; UInt32 left = s->frames - s->pos;
    if (!left) { *n = 0; return 'done'; }
    if (*n > left) *n = left;
    io->mNumberBuffers = 1;
    io->mBuffers[0].mData = (void *)(s->pcm + s->pos * 2);
    io->mBuffers[0].mDataByteSize = *n * 8;
    io->mBuffers[0].mNumberChannels = 2;
    s->pos += *n;
    return noErr;
}

int main(void) {
    @autoreleasepool {
        const double seconds = 12;
        const UInt32 frames = (UInt32)(44100 * seconds);
        float *pcm = malloc(frames * 8);
        for (UInt32 i = 0; i < frames; i++) pcm[2*i] = pcm[2*i+1] = 0.4f * sinf(2 * M_PI * 440 * i / 44100.0);
        AudioStreamBasicDescription in = {44100, kAudioFormatLinearPCM, kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked, 8, 1, 8, 2, 32, 0};
        AudioStreamBasicDescription out = {0};
        out.mSampleRate = 44100; out.mFormatID = kAudioFormatMPEG4AAC_ELD; out.mChannelsPerFrame = 2; out.mFramesPerPacket = 480;
        AudioConverterRef enc = NULL;
        if (AudioConverterNew(&in, &out, &enc)) { printf("no AAC-ELD encoder\n"); return 1; }
        src_t s = { pcm, frames, 0 };
        NSMutableArray<NSData *> *packets = [NSMutableArray array];
        uint8_t buf[4096]; AudioStreamPacketDescription pd;
        for (;;) {
            AudioBufferList abl = {1, {{2, sizeof(buf), buf}}}; UInt32 n = 1;
            AudioConverterFillComplexBuffer(enc, enc_input, &s, &n, &abl, &pd);
            if (!n) break;
            [packets addObject:[NSData dataWithBytes:buf length:pd.mDataByteSize]];
        }
        printf("encoded %lu AAC-ELD packets (%.1f s)\n", (unsigned long)packets.count, packets.count * 480 / 44100.0);

        AMAudioRenderer *r = [AMAudioRenderer new];
        [r enableManualRenderingForTesting];
        [r configureCodec:8 framesPerPacket:480 usingScreen:YES];

        // virtual time: 5 ms steps. Packets are due every 480/44100 s, except that every
        // 1.5 s the ones due in a 180 ms window arrive together at its end (Wi-Fi stall).
        const double period = 480.0 / 44100.0, stallEvery = 1.5, stall = 0.180, step = 0.005;
        NSUInteger next = 0, underrunsAt4s = 0; BOOL marked = NO;
        AMAudioStats *late115 = nil;
        double rendered = 0;   // output frames rendered so far (fractional accumulator)
        for (double t = 0; t < seconds + 0.5; t += step) {
            [r setTestTime:t];
            while (next < packets.count) {
                double due = next * period;
                if (due >= 7.0 && due < 9.0) { next++; continue; }   // silence: packets never sent
                if (due < 0.6) due = 0.6;                             // start-up backlog
                double phase = fmod(due, stallEvery);
                if (due > 1.0 && phase < stall) due += stall - phase;
                if (due > t) break;
                NSData *p = packets[next++];
                [r decode:p.bytes length:p.length ct:8 ntpLocal:0];
            }
            double target = (t + step) * 44100.0;
            AVAudioFrameCount n = (AVAudioFrameCount)(target - rendered);
            if (n && [r renderForTesting:n]) rendered += n;
            usleep(300);   // let the player's completion handlers (queue accounting) run
            if (!marked && t >= 4.0) { underrunsAt4s = [r stats].underruns; marked = YES; }
            if (!late115 && t >= 11.5) late115 = [r stats];   // queue while the stream still flows
        }
        AMAudioStats *st = [r stats];
        NSUInteger late = st.underruns - underrunsAt4s;
        printf("underruns total %lu (first 4 s: %lu, after: %lu), target %.0f ms, dropped %lu, decode errors %lu\n",
               (unsigned long)st.underruns, (unsigned long)underrunsAt4s, (unsigned long)late, st.targetMs,
               (unsigned long)st.dropped, (unsigned long)st.decodeErrors);
        NSUInteger sent = packets.count - (NSUInteger)(2.0 / period);
        double excess = late115.bufferedMs - late115.targetMs;
        printf("queue at 11.5 s: %.0f ms vs target %.0f ms (excess %.0f ms)\n", late115.bufferedMs, late115.targetMs, excess);
        BOOL ok = late == 0 && st.decodeErrors == 0 && st.packets + 2 >= sent && st.packets <= sent + 2 && excess <= 75;
        printf(ok ? "JITTER TEST PASSED\n" : "JITTER TEST FAILED\n");
        [r stop];
        return ok ? 0 : 1;
    }
}
