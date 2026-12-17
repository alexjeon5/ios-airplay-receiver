#import "AMAudioDecoder.h"
#import <AudioToolbox/AudioToolbox.h>

static const double kSampleRate = 44100.0;   // all AirPlay formats UxPlay supports
static const UInt32 kChannels = 2;
static const OSStatus kNoMoreInput = 'nmin';

typedef struct {
    const uint8_t *data;
    UInt32 length;
    BOOL consumed;
    AudioStreamPacketDescription desc;
} am_input_t;

static OSStatus am_input_proc(AudioConverterRef conv, UInt32 *ioPackets, AudioBufferList *ioData,
                              AudioStreamPacketDescription **outDesc, void *user) {
    am_input_t *in = (am_input_t *)user;
    if (in->consumed) {
        *ioPackets = 0;
        return kNoMoreInput;
    }
    ioData->mNumberBuffers = 1;
    ioData->mBuffers[0].mData = (void *)in->data;
    ioData->mBuffers[0].mDataByteSize = in->length;
    ioData->mBuffers[0].mNumberChannels = kChannels;
    in->desc.mStartOffset = 0;
    in->desc.mVariableFramesInPacket = 0;
    in->desc.mDataByteSize = in->length;
    if (outDesc) *outDesc = &in->desc;
    *ioPackets = 1;
    in->consumed = YES;
    return noErr;
}

// 24-byte big-endian ALACSpecificConfig (same values as the Android port / UxPlay's
// GStreamer caps: 16 bit, pb 40, mb 10, kb 14, maxRun 255)
static NSData *alac_cookie(int spf) {
    uint8_t c[24] = {0};
    c[0] = (spf >> 24) & 0xFF; c[1] = (spf >> 16) & 0xFF; c[2] = (spf >> 8) & 0xFF; c[3] = spf & 0xFF;
    c[4] = 0; c[5] = 16; c[6] = 40; c[7] = 10; c[8] = 14; c[9] = kChannels;
    c[10] = 0; c[11] = 0xFF;
    uint32_t sr = (uint32_t)kSampleRate;
    c[20] = (sr >> 24) & 0xFF; c[21] = (sr >> 16) & 0xFF; c[22] = (sr >> 8) & 0xFF; c[23] = sr & 0xFF;
    return [NSData dataWithBytes:c length:sizeof(c)];
}

// MPEG-4 AudioSpecificConfig (44.1 kHz = index 4, 2 channels)
static NSData *aac_asc(AMAudioCodec codec, int spf) {
    if (codec == AMAudioCodecAAC_ELD) {
        // AOT 39 (escape 31 + 7), freq 4, ch 2, ELDSpecificConfig frameLengthFlag (480 vs 512)
        uint8_t c[4] = {0xF8, 0xE8, (uint8_t)(spf == 512 ? 0x40 : 0x50), 0x00};
        return [NSData dataWithBytes:c length:4];
    }
    uint8_t c[2] = {0x12, (uint8_t)(spf == 960 ? 0x14 : 0x10)};   // AOT 2, freq 4, ch 2
    return [NSData dataWithBytes:c length:2];
}

// Wraps an AudioSpecificConfig in an ES_Descriptor ('esds' payload), the form
// AudioConverter documents for kAudioConverterDecompressionMagicCookie on MPEG-4.
static NSData *esds_wrap(NSData *asc) {
    NSMutableData *d = [NSMutableData data];
    uint8_t ascLen = (uint8_t)asc.length;
    // DecoderSpecificInfo
    uint8_t dsi[] = {0x05, ascLen};
    // DecoderConfigDescriptor: objectType 0x40 (MPEG-4 audio), streamType 0x15, buffer, rates
    uint8_t dcdLen = (uint8_t)(13 + 2 + ascLen);
    uint8_t dcd[] = {0x04, dcdLen, 0x40, 0x15, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0};
    // SLConfigDescriptor
    uint8_t sl[] = {0x06, 0x01, 0x02};
    uint8_t esLen = (uint8_t)(3 + 2 + dcdLen + 3);
    uint8_t es[] = {0x03, esLen, 0x00, 0x00, 0x00};
    [d appendBytes:es length:sizeof(es)];
    [d appendBytes:dcd length:sizeof(dcd)];
    [d appendBytes:dsi length:sizeof(dsi)];
    [d appendData:asc];
    [d appendBytes:sl length:sizeof(sl)];
    return d;
}

@implementation AMAudioDecoder {
    AudioConverterRef _converter;
    AudioStreamBasicDescription _in;
    AudioStreamBasicDescription _out;
}

+ (NSString *)nameForCodec:(int)codec {
    switch (codec) {
        case AMAudioCodecALAC: return @"ALAC";
        case AMAudioCodecAAC_LC: return @"AAC-LC";
        case AMAudioCodecAAC_ELD: return @"AAC-ELD";
        default: return [NSString stringWithFormat:@"ct=%d", codec];
    }
}

- (nullable instancetype)initWithCodec:(AMAudioCodec)codec framesPerPacket:(int)spf {
    if (!(self = [super init])) return nil;
    _codec = codec;
    if (spf <= 0) spf = (codec == AMAudioCodecALAC) ? 352 : (codec == AMAudioCodecAAC_ELD) ? 480 : 1024;
    _framesPerPacket = spf;

    memset(&_in, 0, sizeof(_in));
    _in.mSampleRate = kSampleRate;
    _in.mChannelsPerFrame = kChannels;
    _in.mFramesPerPacket = (UInt32)spf;
    NSArray<NSData *> *cookies;
    switch (codec) {
        case AMAudioCodecALAC:
            _in.mFormatID = kAudioFormatAppleLossless;
            _in.mFormatFlags = kAppleLosslessFormatFlag_16BitSourceData;
            cookies = @[alac_cookie(spf)];
            break;
        case AMAudioCodecAAC_ELD:
            _in.mFormatID = kAudioFormatMPEG4AAC_ELD;
            cookies = @[esds_wrap(aac_asc(codec, spf)), aac_asc(codec, spf)];
            break;
        case AMAudioCodecAAC_LC:
            _in.mFormatID = kAudioFormatMPEG4AAC;
            _in.mFormatFlags = kMPEG4Object_AAC_LC;
            cookies = @[esds_wrap(aac_asc(codec, spf)), aac_asc(codec, spf)];
            break;
        default:
            return nil;
    }

    _outputFormat = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:kSampleRate channels:kChannels];
    _out = *_outputFormat.streamDescription;

    OSStatus st = AudioConverterNew(&_in, &_out, &_converter);
    if (st != noErr) {
        NSLog(@"AudioConverterNew(%@) failed: %d", [AMAudioDecoder nameForCodec:codec], (int)st);
        return nil;
    }
    // try the cookie forms in order until the decoder accepts one
    BOOL cookieSet = NO;
    for (NSData *cookie in cookies) {
        st = AudioConverterSetProperty(_converter, kAudioConverterDecompressionMagicCookie,
                                       (UInt32)cookie.length, cookie.bytes);
        if (st == noErr) { cookieSet = YES; break; }
    }
    if (!cookieSet) NSLog(@"magic cookie rejected for %@ (%d)", [AMAudioDecoder nameForCodec:codec], (int)st);
    return self;
}

- (void)dealloc {
    if (_converter) AudioConverterDispose(_converter);
}

- (NSString *)codecName { return [AMAudioDecoder nameForCodec:_codec]; }

- (nullable AVAudioPCMBuffer *)decode:(const uint8_t *)data length:(size_t)length {
    if (!_converter || !data || length == 0) return nil;
    AVAudioPCMBuffer *pcm = [[AVAudioPCMBuffer alloc] initWithPCMFormat:_outputFormat
                                                          frameCapacity:(AVAudioFrameCount)_framesPerPacket];
    if (!pcm) return nil;
    am_input_t in = { data, (UInt32)length, NO, {0} };
    UInt32 frames = (UInt32)_framesPerPacket;
    AudioBufferList *abl = pcm.mutableAudioBufferList;
    for (UInt32 i = 0; i < abl->mNumberBuffers; i++) {
        abl->mBuffers[i].mDataByteSize = frames * sizeof(float);
    }
    OSStatus st = AudioConverterFillComplexBuffer(_converter, am_input_proc, &in, &frames, abl, NULL);
    if (st != noErr && st != kNoMoreInput) {
        return nil;
    }
    if (frames == 0) return nil;
    pcm.frameLength = frames;
    return pcm;
}

@end
