// Feeds AMVideoRenderer a synthetic stream in exactly the form UxPlay's
// raop_rtp_mirror.c produces (Annex-B, 4-byte start codes, parameter sets prepended
// to the first frame after a format change), encoded with VideoToolbox. It switches
// landscape <-> portrait like an iPhone rotation and runs H.264 and then H.265, so
// the decode / format-change path can be checked without an AirPlay client.
#import <Foundation/Foundation.h>
#import "AMVideoRenderer.h"

NS_ASSUME_NONNULL_BEGIN

@interface AMVideoSelfTest : NSObject
- (instancetype)initWithRenderer:(AMVideoRenderer *)renderer;
/// Runs asynchronously; completion (main thread) gets a one-line summary.
- (void)runWithCompletion:(void (^)(BOOL ok, NSString *summary))completion;
- (void)cancel;
@end

NS_ASSUME_NONNULL_END
