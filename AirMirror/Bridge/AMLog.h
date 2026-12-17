// In-app log collector. iPadOS 27 devices can't be debugged from Xcode 26.5,
// so every UxPlay / app log line is kept in a ring buffer (shown in the app's
// log view) and appended to Documents/airmirror.log (visible in the Files app).
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, AMLogLevel) {
    AMLogLevelError = 3,
    AMLogLevelWarning = 4,
    AMLogLevelInfo = 6,
    AMLogLevelDebug = 7,
};

@interface AMLog : NSObject
@property (class, readonly) AMLog *shared;
/// Monotonic counter, bumped on every new line (cheap change detection for the UI).
@property (readonly) NSUInteger generation;
- (void)log:(NSString *)message level:(AMLogLevel)level;
- (NSArray<NSString *> *)snapshot;
- (void)clear;
/// Plain-text export of the current ring buffer.
- (NSString *)exportText;
@property (readonly) NSURL *fileURL;
@end

#ifdef __cplusplus
extern "C" {
#endif
/// printf-style logging usable from C callbacks.
void am_log(int level, const char *fmt, ...) __attribute__((format(printf, 2, 3)));
#ifdef __cplusplus
}
#endif

NS_ASSUME_NONNULL_END
