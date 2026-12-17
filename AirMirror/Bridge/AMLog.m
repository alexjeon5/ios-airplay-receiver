#import "AMLog.h"
#import <os/lock.h>
#import <os/log.h>

static const NSUInteger kMaxLines = 3000;
static const unsigned long long kMaxFileBytes = 4ull * 1024 * 1024;

@implementation AMLog {
    os_unfair_lock _lock;
    NSMutableArray<NSString *> *_lines;
    NSUInteger _generation;
    NSFileHandle *_file;
    os_log_t _oslog;
    NSDateFormatter *_fmt;
}

+ (AMLog *)shared {
    static AMLog *s; static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [AMLog new]; });
    return s;
}

- (instancetype)init {
    if ((self = [super init])) {
        _lock = OS_UNFAIR_LOCK_INIT;
        _lines = [NSMutableArray arrayWithCapacity:kMaxLines];
        _oslog = os_log_create("com.hanggok.airmirror", "airplay");
        _fmt = [NSDateFormatter new];
        _fmt.dateFormat = @"HH:mm:ss.SSS";
        NSURL *docs = [NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject;
        _fileURL = [docs URLByAppendingPathComponent:@"airmirror.log"];
        NSDictionary *attrs = [NSFileManager.defaultManager attributesOfItemAtPath:_fileURL.path error:nil];
        if (attrs.fileSize > kMaxFileBytes) {
            NSURL *old = [docs URLByAppendingPathComponent:@"airmirror.old.log"];
            [NSFileManager.defaultManager removeItemAtURL:old error:nil];
            [NSFileManager.defaultManager moveItemAtURL:_fileURL toURL:old error:nil];
        }
        if (![NSFileManager.defaultManager fileExistsAtPath:_fileURL.path]) {
            [NSFileManager.defaultManager createFileAtPath:_fileURL.path contents:nil attributes:nil];
        }
        _file = [NSFileHandle fileHandleForWritingAtPath:_fileURL.path];
        [_file seekToEndOfFile];
    }
    return self;
}

- (NSUInteger)generation {
    os_unfair_lock_lock(&_lock);
    NSUInteger g = _generation;
    os_unfair_lock_unlock(&_lock);
    return g;
}

- (void)log:(NSString *)message level:(AMLogLevel)level {
    const char *tag = level <= AMLogLevelError ? "E" : level == AMLogLevelWarning ? "W" : level >= AMLogLevelDebug ? "D" : "I";
    os_log_type_t type = level <= AMLogLevelError ? OS_LOG_TYPE_ERROR : level >= AMLogLevelDebug ? OS_LOG_TYPE_DEBUG : OS_LOG_TYPE_DEFAULT;
    os_log_with_type(_oslog, type, "%{public}@", message);

    // strip trailing newlines that UxPlay messages often carry
    NSString *trimmed = [message stringByTrimmingCharactersInSet:NSCharacterSet.newlineCharacterSet];
    os_unfair_lock_lock(&_lock);
    NSString *line = [NSString stringWithFormat:@"%@ %s %@", [_fmt stringFromDate:[NSDate date]], tag, trimmed];
    if (_lines.count >= kMaxLines) [_lines removeObjectsInRange:NSMakeRange(0, kMaxLines / 10)];
    [_lines addObject:line];
    _generation++;
    NSFileHandle *file = _file;
    os_unfair_lock_unlock(&_lock);
    @try {
        [file writeData:[[line stringByAppendingString:@"\n"] dataUsingEncoding:NSUTF8StringEncoding]];
    } @catch (__unused NSException *e) {
    }
}

- (NSArray<NSString *> *)snapshot {
    os_unfair_lock_lock(&_lock);
    NSArray *copy = [_lines copy];
    os_unfair_lock_unlock(&_lock);
    return copy;
}

- (void)clear {
    os_unfair_lock_lock(&_lock);
    [_lines removeAllObjects];
    _generation++;
    os_unfair_lock_unlock(&_lock);
}

- (NSString *)exportText {
    return [[self snapshot] componentsJoinedByString:@"\n"];
}

@end

void am_log(int level, const char *fmt, ...) {
    // vasprintf + UTF-8 decoding: NSString's %s would assume the C-string
    // encoding, which garbles non-ASCII device names
    char *buf = NULL;
    va_list ap;
    va_start(ap, fmt);
    int n = vasprintf(&buf, fmt, ap);
    va_end(ap);
    if (n < 0 || !buf) return;
    NSString *msg = [NSString stringWithUTF8String:buf];
    if (!msg) msg = [[NSString alloc] initWithBytes:buf length:(NSUInteger)n encoding:NSISOLatin1StringEncoding];
    free(buf);
    [AMLog.shared log:msg ?: @"" level:(AMLogLevel)level];
}
