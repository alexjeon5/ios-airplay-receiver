// macOS self-test for AirMirror/Audio/AMAudioDecoder.m.
// Encodes a 1 kHz sine with Apple's own AAC-ELD / AAC-LC / ALAC encoders using the
// AirPlay parameters (44.1 kHz stereo; 480 / 1024 / 352 frames per packet), then
// decodes every packet with AMAudioDecoder (which builds its own magic cookie, as it
// must for AirPlay where no cookie is sent) and checks the decoded signal.
//   tests/run_audio_selftest.sh
#import <Foundation/Foundation.h>
#import <AudioToolbox/AudioToolbox.h>
#import "AMAudioDecoder.h"

typedef struct { const void *pcm; UInt32 frames; UInt32 pos; UInt32 bpf; } src_t;  // bpf: bytes per frame

static OSStatus enc_input(AudioConverterRef c, UInt32 *n, AudioBufferList *io, AudioStreamPacketDescription **d, void *u) {
    src_t *s = u;
    UInt32 left = s->frames - s->pos;
    if (!left) { *n = 0; return 'done'; }
    if (*n > left) *n = left;
    io->mNumberBuffers = 1;
    io->mBuffers[0].mData = (void *)((const uint8_t *)s->pcm + (size_t)s->pos * s->bpf);
    io->mBuffers[0].mDataByteSize = *n * s->bpf;
    io->mBuffers[0].mNumberChannels = 2;
    s->pos += *n;
    return noErr;
}

static int run(AMAudioCodec codec, AudioFormatID fmt, UInt32 spf, UInt32 flags) {
    const UInt32 frames = 44100;  // 1 s
    float *pcm = malloc(frames * 2 * sizeof(float));
    for (UInt32 i = 0; i < frames; i++) pcm[2*i] = pcm[2*i+1] = 0.5f * sinf(2 * M_PI * 1000 * i / 44100.0);

    AudioStreamBasicDescription in = {44100, kAudioFormatLinearPCM,
        kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked, 8, 1, 8, 2, 32, 0};
    if (fmt == kAudioFormatAppleLossless) {  // ALAC encoder wants integer input
        in.mFormatFlags = kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked;
        in.mBitsPerChannel = 16; in.mBytesPerFrame = in.mBytesPerPacket = 4;
        int16_t *p16 = malloc(frames * 4);
        for (UInt32 i = 0; i < frames * 2; i++) p16[i] = (int16_t)(pcm[i] * 32767);
        free(pcm); pcm = (float *)p16;
    }
    AudioStreamBasicDescription out = {0};
    out.mSampleRate = 44100; out.mFormatID = fmt; out.mChannelsPerFrame = 2;
    out.mFramesPerPacket = spf; out.mFormatFlags = flags;
    AudioConverterRef enc = NULL;
    OSStatus st = AudioConverterNew(&in, &out, &enc);
    if (st) { printf("  encoder unavailable (%d)\n", (int)st); return 1; }
    UInt32 sz = sizeof(out);
    AudioConverterGetProperty(enc, kAudioConverterCurrentOutputStreamDescription, &sz, &out);
    UInt32 csz = 0; AudioConverterGetPropertyInfo(enc, kAudioConverterCompressionMagicCookie, &csz, NULL);
    uint8_t cookie[256] = {0}; if (csz && csz <= sizeof(cookie)) AudioConverterGetProperty(enc, kAudioConverterCompressionMagicCookie, &csz, cookie);
    printf("  encoder: %u frames/packet, cookie %u bytes:", (unsigned)out.mFramesPerPacket, (unsigned)csz);
    for (UInt32 i = 0; i < csz && i < 48; i++) printf(" %02x", cookie[i]);
    printf("\n");

    src_t s = { pcm, frames, 0, in.mBytesPerFrame };
    AMAudioDecoder *dec = [[AMAudioDecoder alloc] initWithCodec:codec framesPerPacket:(int)out.mFramesPerPacket];
    if (!dec) { printf("  FAIL: decoder init\n"); return 1; }
    uint8_t buf[8192]; AudioStreamPacketDescription pd;
    int packets = 0, decoded = 0; double energy = 0; UInt32 total = 0; float peak = 0;
    for (;;) {
        AudioBufferList abl = {1, {{2, sizeof(buf), buf}}};
        UInt32 n = 1;
        st = AudioConverterFillComplexBuffer(enc, enc_input, &s, &n, &abl, &pd);
        if (n == 0) break;
        packets++;
        AVAudioPCMBuffer *b = [dec decode:buf length:pd.mDataByteSize];
        if (b) {
            decoded++; total += b.frameLength;
            for (UInt32 i = 0; i < b.frameLength; i++) { float v = b.floatChannelData[0][i]; energy += v * v; if (fabsf(v) > peak) peak = fabsf(v); }
        }
    }
    double rms = total ? sqrt(energy / total) : 0;
    BOOL ok = packets > 10 && decoded >= packets - 2 && rms > 0.2 && rms < 0.5;
    printf("  packets %d, decoded %d, frames %u, rms %.3f (expect ~0.354), peak %.3f -> %s\n",
           packets, decoded, (unsigned)total, rms, peak, ok ? "PASS" : "FAIL");
    AudioConverterDispose(enc); free(pcm);
    return ok ? 0 : 1;
}

int main(void) {
    @autoreleasepool {
        int fails = 0;
        printf("AAC-ELD (mirroring audio, ct=8, spf 480)\n"); fails += run(AMAudioCodecAAC_ELD, kAudioFormatMPEG4AAC_ELD, 480, 0);
        printf("AAC-LC (ct=4, spf 1024)\n"); fails += run(AMAudioCodecAAC_LC, kAudioFormatMPEG4AAC, 1024, kMPEG4Object_AAC_LC);
        printf("ALAC (audio-only AirPlay, ct=2, spf 352)\n"); fails += run(AMAudioCodecALAC, kAudioFormatAppleLossless, 352, kAppleLosslessFormatFlag_16BitSourceData);
        printf(fails ? "SELFTEST FAILED\n" : "SELFTEST PASSED\n");
        return fails;
    }
}
