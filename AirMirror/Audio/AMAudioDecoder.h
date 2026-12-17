// AudioConverter-based decoder for the AirPlay audio formats UxPlay delivers
// (raop_rtp.c: ct=2 ALAC, ct=4 AAC-LC, ct=8 AAC-ELD; 44.1 kHz stereo).
// Output: Float32 non-interleaved PCM, AVAudioEngine's standard format.
#import <AVFoundation/AVFoundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(int, AMAudioCodec) {
    AMAudioCodecALAC = 2,
    AMAudioCodecAAC_LC = 4,
    AMAudioCodecAAC_ELD = 8,
};

@interface AMAudioDecoder : NSObject
- (nullable instancetype)initWithCodec:(AMAudioCodec)codec framesPerPacket:(int)spf;
/// Decodes one access unit; returns nil on error. Not thread-safe (one caller).
- (nullable AVAudioPCMBuffer *)decode:(const uint8_t *)data length:(size_t)length;
@property (readonly) AMAudioCodec codec;
@property (readonly) int framesPerPacket;
@property (readonly) AVAudioFormat *outputFormat;
@property (readonly) NSString *codecName;
+ (NSString *)nameForCodec:(int)codec;
@end

NS_ASSUME_NONNULL_END
