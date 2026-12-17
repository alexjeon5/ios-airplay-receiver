#import "AMAirPlayServer.h"
#import "AMLog.h"
#import "ios_raop_callbacks.h"
#include "raop.h"
#include "dnssd.h"
#include "logger.h"
#include "pairing.h"
#include <dns_sd.h>
#include <ifaddrs.h>
#include <arpa/inet.h>
#include <net/if.h>
#include <signal.h>
#include <stdatomic.h>

/* UxPlay's MISSED_FEEDBACK_LIMIT (uxplay.cpp): the client POSTs /feedback every 2 s */
static const unsigned kMissedFeedbackLimit = 15;

/* AirPlay feature bits exactly as uxplay.cpp start_dnssd() sets them by default
   (copied from UxPlay 90adc43). Bits 0/4 (HLS), 27 (legacy pairing) and 42 (H.265)
   are then set from the configuration, as uxplay does from its options. */
static const struct { int bit; int val; } kFeatureBits[] = {
    {0, 0}, // AirPlay video supported 
    {1, 1}, // photo supported 
    {2, 1}, // video protected with FairPlay DRM 
    {3, 0}, // volume control supported for videos
    {4, 0}, // http live streaming (HLS) supported
    {5, 1}, // slideshow supported 
    {6, 1}, // 
    {7, 1}, // mirroring supported
    {8, 0}, // screen rotation  supported 
    {9, 1}, // audio supported 
    {10, 1}, // 
    {11, 1}, // audio packet redundancy supported
    {12, 1}, // FaiPlay secure auth supported 
    {13, 1}, // photo preloading  supported 
    {14, 1}, // Authentication bit 4:  FairPlay authentication
    {15, 1}, // Metadata bit 1 support:   Artwork 
    {16, 1}, // Metadata bit 2 support:  Soundtrack  Progress 
    {17, 1}, // Metadata bit 0 support:  Text (DAACP) "Now Playing" info.
    {18, 1}, // Audio format 1 support:   
    {19, 1}, // Audio format 2 support: must be set for AirPlay 2 multiroom audio 
    {20, 1}, // Audio format 3 support: must be set for AirPlay 2 multiroom audio 
    {21, 1}, // Audio format 4 support:
    {22, 1}, // Authentication type 4: FairPlay authentication
    {23, 0}, // Authentication type 1: RSA Authentication
    {24, 0}, // 
    {25, 1}, // 
    {26, 0}, // Has Unified Advertiser info
    {27, 1}, // Supports Legacy Pairing
    {28, 1}, // 
    {29, 0}, // 
    {30, 1}, // RAOP support: with this bit set, the AirTunes service is not required. 
    {31, 0}, // 
    {32, 0}, // isCarPlay when ON,; Supports InitialVolume when OFF
    {33, 0}, // Supports Air Play Video Play Queue
    {34, 0}, // Supports Air Play from cloud (requires that bit 6 is ON)
    {35, 0}, // Supports TLS_PSK
    {36, 0}, // 
    {37, 0}, // 
    {38, 0}, // Supports Unified Media Control (CoreUtils Pairing and Encryption)
    {39, 0}, // 
    {40, 0}, // Supports Buffered Audio
    {41, 0}, // Supports PTP
    {42, 0}, // Supports Screen Multi Codec (allows h265 video)
    {43, 0}, // Supports System Pairing
    {44, 0}, // is AP Valeria Screen Sender
    {45, 0}, // 
    {46, 0}, // Supports HomeKit Pairing and Access Control
    {47, 0}, // 
    {48, 0}, // Supports CoreUtils Pairing and Encryption
    {49, 0}, // 
    {50, 0}, // Metadata bit 3: "Now Playing" info sent by bplist not DAACP test
    {51, 0}, // Supports Unified Pair Setup and MFi Authentication
    {52, 0}, // Supports Set Peers Extended Message
    {53, 0}, // 
    {54, 0}, // Supports AP Sync
    {55, 0}, // Supports WoL
    {56, 0}, // Supports Wol
    {57, 0}, // 
    {58, 0}, // Supports Hangdog Remote Control
    {59, 0}, // Supports AudioStreamConnection setup
    {60, 0}, // Supports Audo Media Data Control         
    {61, 0}, // Supports RFC2198 redundancy
};

@implementation AMServerConfig
- (instancetype)init {
    if ((self = [super init])) {
        _name = @"AirMirror";
        _h265Enabled = YES;
        _width = 1920; _height = 1080; _refreshRate = 60; _maxFPS = 60;
        _fixedPorts = YES;
        _raopPort = 7000; _mirrorPort = 7100;
        _timingPort = 7011; _controlPort = 6001; _dataPort = 6000;
    }
    return self;
}
- (id)copyWithZone:(NSZone *)zone {
    AMServerConfig *c = [AMServerConfig new];
    c.name = _name; c.pinEnabled = _pinEnabled; c.h265Enabled = _h265Enabled;
    c.width = _width; c.height = _height; c.refreshRate = _refreshRate; c.maxFPS = _maxFPS;
    c.fixedPorts = _fixedPorts; c.raopPort = _raopPort; c.mirrorPort = _mirrorPort;
    c.timingPort = _timingPort; c.controlPort = _controlPort; c.dataPort = _dataPort;
    c.debugLog = _debugLog;
    return c;
}
@end

static void am_raop_log(void *cls, int level, const char *msg) {
    if (!msg) return;
    am_log(level <= LOGGER_ERR ? AMLogLevelError : level == LOGGER_WARNING ? AMLogLevelWarning :
           level >= LOGGER_DEBUG ? AMLogLevelDebug : AMLogLevelInfo, "%s", msg);
}

static NSString *const kHwAddrKey = @"am.hwaddr";
static NSString *const kPairedKey = @"am.pairedClients";

@implementation AMAirPlayServer {
    dispatch_queue_t _queue;          // serializes every raop/dnssd lifecycle call
    dispatch_queue_t _dnsQueue;       // dns_sd socket servicing (see watchDNSServices)
    dispatch_group_t _dnsGroup;       // outstanding dns_sd sources (cancel handlers leave it)
    _Atomic unsigned _generation;     // bumped per server start; stale conn_reset callbacks are ignored
    raop_t *_raop;
    dnssd_t *_dnssd;
    ios_callback_ctx_t _ctx;
    raop_callbacks_t _cbs;
    dispatch_source_t _dnsSources[2];
    dispatch_source_t _watchdog;
    DNSServiceRef _browse;
    dispatch_source_t _browseTimeout;
    AMVideoRenderer *_video;
    AMAudioRenderer *_audio;
    NSMutableSet<NSString *> *_paired;
    unsigned short _port;
}

- (instancetype)initWithVideo:(AMVideoRenderer *)video audio:(AMAudioRenderer *)audio {
    if ((self = [super init])) {
        _queue = dispatch_queue_create("com.hanggok.airmirror.server", DISPATCH_QUEUE_SERIAL);
        _dnsQueue = dispatch_queue_create("com.hanggok.airmirror.dnssd", DISPATCH_QUEUE_SERIAL);
        _dnsGroup = dispatch_group_create();
        /* httpd.c writes responses with plain send(): a client that resets its socket
           would otherwise kill the app with SIGPIPE */
        signal(SIGPIPE, SIG_IGN);
        _video = video;
        _audio = audio;
        _paired = [NSMutableSet setWithArray:[NSUserDefaults.standardUserDefaults stringArrayForKey:kPairedKey] ?: @[]];
        ntp_global_init();
    }
    return self;
}

- (unsigned short)boundPort { return _port; }

#pragma mark - identity

- (NSData *)hardwareAddress {
    NSData *hw = [NSUserDefaults.standardUserDefaults dataForKey:kHwAddrKey];
    if (hw.length != 6) {
        // iOS doesn't expose the Wi-Fi MAC: use a random, locally administered unicast
        // address, kept so the iPhone recognises this receiver across launches
        uint8_t b[6];
        arc4random_buf(b, sizeof(b));
        b[0] = (uint8_t)((b[0] & 0xFE) | 0x02);
        hw = [NSData dataWithBytes:b length:6];
        [NSUserDefaults.standardUserDefaults setObject:hw forKey:kHwAddrKey];
    }
    return hw;
}

- (NSString *)keyFilePath {
    NSURL *dir = [[NSFileManager.defaultManager URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask].firstObject
                  URLByAppendingPathComponent:@"AirMirror" isDirectory:YES];
    [NSFileManager.defaultManager createDirectoryAtURL:dir withIntermediateDirectories:YES attributes:nil error:nil];
    return [dir URLByAppendingPathComponent:@"pairing_key.pem"].path;
}

#pragma mark - lifecycle

- (void)setState:(AMServerState)state message:(NSString *)message {
    _state = state;
    if (message) am_log(state == AMServerStateFailed ? AMLogLevelError : AMLogLevelInfo, "%s", message.UTF8String);
    dispatch_async(dispatch_get_main_queue(), ^{
        [self.delegate server:self stateChanged:state message:message];
    });
}

- (void)startWithConfig:(AMServerConfig *)config {
    AMServerConfig *cfg = [config copy];
    dispatch_async(_queue, ^{
        if (self->_raop) [self stopOnQueue];
        [self startOnQueue:cfg];
    });
}

- (void)stop {
    dispatch_async(_queue, ^{ [self stopOnQueue]; });
}

- (void)startOnQueue:(AMServerConfig *)cfg {
    _config = cfg;
    atomic_fetch_add(&_generation, 1);
    [_video reset];   // also clears a display layer interrupted while the app was in the background
    [self logInterfaces];
    [self setState:AMServerStateStarting message:[NSString stringWithFormat:@"starting AirPlay receiver \"%@\"", cfg.name]];

    memset(&_ctx, 0, sizeof(_ctx));
    _ctx.server = (__bridge void *)self;
    _ctx.video = (__bridge void *)_video;
    _ctx.audio = (__bridge void *)_audio;
    _ctx.pin_enabled = cfg.pinEnabled;
    _ctx.h265_enabled = cfg.h265Enabled;
    ios_callbacks_fill(&_cbs, &_ctx);

    _raop = raop_init(&_cbs);
    if (!_raop) { [self setState:AMServerStateFailed message:@"raop_init failed"]; return; }
    raop_set_log_callback(_raop, am_raop_log, NULL);
    raop_set_log_level(_raop, cfg.debugLog ? LOGGER_DEBUG : LOGGER_INFO);

    NSData *hw = [self hardwareAddress];
    const uint8_t *b = hw.bytes;
    char device_id[18];
    snprintf(device_id, sizeof(device_id), "%02X:%02X:%02X:%02X:%02X:%02X", b[0], b[1], b[2], b[3], b[4], b[5]);
    /* nohold = 0 (uxplay default): with nohold any other device's RTSP request would
       evict the session in progress (raop.c); a stale session from the same client is
       cleared by the feedback watchdog instead */
    if (raop_init2(_raop, 0, device_id, self.keyFilePath.fileSystemRepresentation) != 0) {
        free(_raop); _raop = NULL;
        [self setState:AMServerStateFailed message:@"raop_init2 failed (pairing key)"];
        return;
    }

    raop_set_plist(_raop, "width", cfg.width);
    raop_set_plist(_raop, "height", cfg.height);
    raop_set_plist(_raop, "refreshRate", cfg.refreshRate);
    raop_set_plist(_raop, "maxFPS", cfg.maxFPS);
    if (cfg.pinEnabled) {
        /* one random PIN per server run (as the Android port does), shown when a new
           client pairs; clients that paired once are remembered (check_register) */
        int pin = random_pin();
        if (pin < 0) pin = (int)arc4random_uniform(9000) + 1000;
        raop_set_plist(_raop, "pin", pin % 10000 + 10000);
    }

    if (cfg.fixedPorts) {
        unsigned short tcp[2] = { (unsigned short)cfg.mirrorPort, (unsigned short)cfg.raopPort };
        unsigned short udp[3] = { (unsigned short)cfg.timingPort, (unsigned short)cfg.controlPort, (unsigned short)cfg.dataPort };
        raop_set_tcp_ports(_raop, tcp);
        raop_set_udp_ports(_raop, udp);
    }
    unsigned short port = raop_get_port(_raop);
    if (raop_start_httpd(_raop, &port) < 0) {
        raop_destroy(_raop); _raop = NULL;
        [self setState:AMServerStateFailed message:[NSString stringWithFormat:
            @"could not open TCP port %d (in use? change the ports in Settings)", cfg.fixedPorts ? cfg.raopPort : 0]];
        return;
    }
    raop_set_port(_raop, port);
    _port = port;
    am_log(AMLogLevelInfo, "RAOP/AirPlay server listening on TCP %u%s", port,
           cfg.fixedPorts ? [NSString stringWithFormat:@" (mirror TCP %d, UDP %d/%d/%d)", cfg.mirrorPort,
                             cfg.dataPort, cfg.controlPort, cfg.timingPort].UTF8String : " (dynamic ports)");

    const char *name = cfg.name.length ? cfg.name.UTF8String : "AirMirror";
    int err = 0;
    _dnssd = dnssd_init(name, (int)strlen(name), hw.bytes, 6, cfg.pinEnabled ? 1 : 0, &err);
    if (!_dnssd) {
        raop_destroy(_raop); _raop = NULL;
        [self setState:AMServerStateFailed message:[NSString stringWithFormat:@"dnssd_init failed (%d)", err]];
        return;
    }
    for (size_t i = 0; i < sizeof(kFeatureBits) / sizeof(kFeatureBits[0]); i++) {
        dnssd_set_airplay_features(_dnssd, kFeatureBits[i].bit, kFeatureBits[i].val);
    }
    dnssd_set_airplay_features(_dnssd, 0, 0);                    /* no HLS video */
    dnssd_set_airplay_features(_dnssd, 4, 0);
    dnssd_set_airplay_features(_dnssd, 42, cfg.h265Enabled);     /* SupportsScreenMultiCodec */
    dnssd_set_airplay_features(_dnssd, 27, cfg.pinEnabled);      /* legacy pairing (uxplay -pin) */
    raop_set_dnssd(_raop, _dnssd);

    int e1 = dnssd_register_raop(_dnssd, port);
    int e2 = dnssd_register_airplay(_dnssd, port);
    am_log((e1 || e2) ? AMLogLevelError : AMLogLevelInfo,
           "DNS-SD register _raop._tcp: %d, _airplay._tcp: %d (features 0x%llX)%s", e1, e2,
           (unsigned long long)dnssd_get_airplay_features(_dnssd),
           (e1 == kDNSServiceErr_PolicyDenied || e2 == kDNSServiceErr_PolicyDenied)
               ? " - local network access denied: Settings > Privacy > Local Network" : "");
    [self watchDNSServices];
    [self verifyAdvertisement:cfg.name];
    [self startWatchdog];

    [self setState:(e1 && e2) ? AMServerStateFailed : AMServerStateRunning
           message:(e1 && e2) ? @"service advertisement failed" : @"ready for Screen Mirroring"];
}

/* UxPlay logs each client's local address with its zone index ("fe80::...%20"); this
   maps the indices to names, e.g. to tell Wi-Fi (en0) from AWDL (awdl0/llw0). */
- (void)logInterfaces {
    struct if_nameindex *list = if_nameindex();
    if (!list) return;
    NSMutableArray *parts = [NSMutableArray array];
    for (struct if_nameindex *i = list; i->if_index != 0; i++) {
        const char *n = i->if_name;
        if (!strncmp(n, "en", 2) || !strncmp(n, "awdl", 4) || !strncmp(n, "llw", 3) || !strncmp(n, "bridge", 6)) {
            [parts addObject:[NSString stringWithFormat:@"%s=%u", n, i->if_index]];
        }
    }
    if_freenameindex(list);
    am_log(AMLogLevelInfo, "network interfaces: %s", [parts componentsJoinedByString:@" "].UTF8String);
}

- (void)stopOnQueue {
    if (_watchdog) { dispatch_source_cancel(_watchdog); _watchdog = nil; }
    [self stopBrowse];
    for (int i = 0; i < 2; i++) {
        if (_dnsSources[i]) { dispatch_source_cancel(_dnsSources[i]); _dnsSources[i] = nil; }
    }
    /* the registrations' sockets are closed by DNSServiceRefDeallocate (in
       dnssd_unregister_*): wait until every source's cancel handler has run, so no
       kevent stays registered on an fd number the restart may reuse */
    dispatch_group_wait(_dnsGroup, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC));
    if (_dnssd) {
        dnssd_unregister_raop(_dnssd);
        dnssd_unregister_airplay(_dnssd);
    }
    if (_raop) {
        raop_destroy(_raop);      // stops httpd and joins every RAOP thread
        _raop = NULL;
    }
    if (_dnssd) {
        dnssd_destroy(_dnssd);
        _dnssd = NULL;
    }
    [_audio stop];
    [_video reset];
    _port = 0;
    atomic_store(&_ctx.open_connections, 0);
    dispatch_async(dispatch_get_main_queue(), ^{
        [self.delegate server:self connectionsChanged:0];
        [self.delegate server:self mirroringActive:NO];
        [self.delegate server:self showPIN:nil];
    });
    if (_state != AMServerStateStopped) [self setState:AMServerStateStopped message:@"server stopped"];
}

/* Apple's dns_sd hands each registration a socket that must be serviced with
   DNSServiceProcessResult() (see dnssd_get_service_fd in dnssd.h). */
- (void)watchDNSServices {
    const int services[2] = { DNSSD_SERVICE_RAOP, DNSSD_SERVICE_AIRPLAY };
    for (int i = 0; i < 2; i++) {
        int fd = dnssd_get_service_fd(_dnssd, services[i]);
        if (fd < 0) continue;
        dispatch_source_t src = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, (uintptr_t)fd, 0, _dnsQueue);
        dnssd_t *dnssd = _dnssd;
        int service = services[i];
        __weak dispatch_source_t weakSrc = src;
        dispatch_source_set_event_handler(src, ^{
            if (dnssd_process_service(dnssd, service) != 0) {
                am_log(AMLogLevelError, "DNS-SD: stopped servicing service %d", service);
                dispatch_source_t s = weakSrc;
                if (s) dispatch_source_cancel(s);
            }
        });
        dispatch_group_t group = _dnsGroup;
        dispatch_group_enter(group);
        dispatch_source_set_cancel_handler(src, ^{ dispatch_group_leave(group); });
        dispatch_resume(src);
        _dnsSources[i] = src;
    }
}

static void am_browse_reply(DNSServiceRef ref, DNSServiceFlags flags, uint32_t ifIndex, DNSServiceErrorType err,
                            const char *name, const char *type, const char *domain, void *ctx) {
    AMAirPlayServer *self = (__bridge AMAirPlayServer *)ctx;
    if (err != kDNSServiceErr_NoError) {
        am_log(AMLogLevelError, "DNS-SD self-check browse error %d%s", (int)err,
               err == kDNSServiceErr_PolicyDenied ? " (local network access denied)" : "");
        [self stopBrowse];
        return;
    }
    NSString *found = name ? @(name) : @"";
    if ((flags & kDNSServiceFlagsAdd) && [found isEqualToString:self->_config.name]) {
        char ifname[IF_NAMESIZE] = "?";
        if_indextoname(ifIndex, ifname);
        am_log(AMLogLevelInfo, "DNS-SD self-check: \"%s\" is visible as _airplay._tcp on %s", name, ifname);
        [self stopBrowse];
    }
}

/* Diagnostic only: browse for our own _airplay._tcp record to confirm in the log
   that the advertisement really went out (no Xcode console on the test device). */
- (void)verifyAdvertisement:(NSString *)name {
    DNSServiceRef ref = NULL;
    DNSServiceErrorType err = DNSServiceBrowse(&ref, 0, kDNSServiceInterfaceIndexAny, "_airplay._tcp", NULL,
                                               am_browse_reply, (__bridge void *)self);
    if (err != kDNSServiceErr_NoError) {
        am_log(AMLogLevelWarning, "DNS-SD self-check browse failed to start (%d)", (int)err);
        return;
    }
    DNSServiceSetDispatchQueue(ref, _queue);
    _browse = ref;
    _browseTimeout = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, _queue);
    dispatch_source_set_timer(_browseTimeout, dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC), DISPATCH_TIME_FOREVER, 0);
    dispatch_source_set_event_handler(_browseTimeout, ^{
        am_log(AMLogLevelWarning, "DNS-SD self-check: own service not seen within 10 s");
        [self stopBrowse];
    });
    dispatch_resume(_browseTimeout);
}

- (void)stopBrowse {
    if (_browseTimeout) { dispatch_source_cancel(_browseTimeout); _browseTimeout = nil; }
    if (_browse) { DNSServiceRefDeallocate(_browse); _browse = NULL; }
}

/* Same recovery as uxplay.cpp: when the client stops sending /feedback heartbeats
   (or a stream thread reports conn_reset), restart the HTTP server so the iPhone
   can connect again. */
- (void)startWatchdog {
    _watchdog = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, _queue);
    dispatch_source_set_timer(_watchdog, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), NSEC_PER_SEC, NSEC_PER_SEC / 10);
    dispatch_source_set_event_handler(_watchdog, ^{
        if (atomic_load(&self->_ctx.open_connections) <= 0) {
            atomic_store(&self->_ctx.missed_feedback, 0);
            return;
        }
        unsigned missed = atomic_fetch_add(&self->_ctx.missed_feedback, 1) + 1;
        if (missed == 5) am_log(AMLogLevelWarning, "no client heartbeat for %u s", missed);
        if (missed > kMissedFeedbackLimit) {
            am_log(AMLogLevelError, "lost connection with client (no heartbeat for %u s), resetting", missed);
            [self resetConnectionsOnQueue];
        }
    });
    dispatch_resume(_watchdog);
}

- (void)resetConnectionsOnQueue {
    if (!_raop || !_config) return;
    /* uxplay.cpp only stops/starts httpd here, but if httpd's thread already died on
       a select()/accept() error, httpd_start() returns 0 without listening (httpd.c:
       "running || !joined"). A full stop + start (re-registering DNS-SD) always
       leaves a listening server. */
    am_log(AMLogLevelInfo, "resetting the receiver");
    AMServerConfig *cfg = _config;
    [self stopOnQueue];
    [self startOnQueue:cfg];
}

#pragma mark - callbacks (any thread)

- (void)cb_connectionsChanged:(int)count {
    dispatch_async(dispatch_get_main_queue(), ^{ [self.delegate server:self connectionsChanged:count]; });
}

- (void)cb_connectionReset:(int)reason {
    // called on a RAOP thread that raop_stop_httpd would join: hop to the server queue,
    // and ignore it if the server was restarted in the meantime
    unsigned gen = atomic_load(&_generation);
    dispatch_async(_queue, ^{
        if (atomic_load(&self->_generation) == gen) [self resetConnectionsOnQueue];
    });
}

- (void)cb_clientName:(NSString *)name model:(NSString *)model {
    dispatch_async(dispatch_get_main_queue(), ^{ [self.delegate server:self clientConnected:name model:model]; });
}

- (void)cb_mirroring:(BOOL)active {
    dispatch_async(dispatch_get_main_queue(), ^{ [self.delegate server:self mirroringActive:active]; });
}

- (void)cb_showPIN:(NSString *)pin {
    dispatch_async(dispatch_get_main_queue(), ^{ [self.delegate server:self showPIN:pin]; });
}

- (void)cb_coverArt:(NSData *)data {
    UIImage *img = data ? [UIImage imageWithData:data] : nil;
    dispatch_async(dispatch_get_main_queue(), ^{ [self.delegate server:self coverArt:img]; });
}

- (void)cb_registerClient:(NSString *)pk {
    @synchronized (_paired) {
        [_paired addObject:pk];
        [NSUserDefaults.standardUserDefaults setObject:_paired.allObjects forKey:kPairedKey];
    }
}

- (BOOL)cb_isRegisteredClient:(NSString *)pk {
    @synchronized (_paired) { return [_paired containsObject:pk]; }
}

- (void)forgetPairedClients {
    @synchronized (_paired) {
        [_paired removeAllObjects];
        [NSUserDefaults.standardUserDefaults removeObjectForKey:kPairedKey];
    }
    am_log(AMLogLevelInfo, "forgot all paired clients");
}

+ (NSArray<NSString *> *)localIPv4Addresses {
    NSMutableArray *out = [NSMutableArray array];
    struct ifaddrs *list = NULL;
    if (getifaddrs(&list) != 0) return out;
    for (struct ifaddrs *i = list; i; i = i->ifa_next) {
        if (!i->ifa_addr || i->ifa_addr->sa_family != AF_INET) continue;
        if ((i->ifa_flags & IFF_LOOPBACK) || !(i->ifa_flags & IFF_UP)) continue;
        if (strncmp(i->ifa_name, "en", 2) != 0) continue;   // Wi-Fi / Ethernet only
        char buf[INET_ADDRSTRLEN];
        inet_ntop(AF_INET, &((struct sockaddr_in *)i->ifa_addr)->sin_addr, buf, sizeof(buf));
        [out addObject:@(buf)];
    }
    freeifaddrs(list);
    return out;
}

@end
