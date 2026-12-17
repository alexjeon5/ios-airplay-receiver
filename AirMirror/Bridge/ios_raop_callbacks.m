#import "ios_raop_callbacks.h"
#import "AMAirPlayServer.h"
#import "AMVideoRenderer.h"
#import "AMAudioRenderer.h"
#import "AMLog.h"

#define CTX(cls) ((ios_callback_ctx_t *)(cls))
#define SERVER(cls) ((__bridge AMAirPlayServer *)CTX(cls)->server)
#define VIDEO(cls) ((__bridge AMVideoRenderer *)CTX(cls)->video)
#define AUDIO(cls) ((__bridge AMAudioRenderer *)CTX(cls)->audio)

static NSString *str_or_empty(const char *s) {
    return s ? ([NSString stringWithUTF8String:s] ?: @"") : @"";
}

/* ---- media ---- */

static void _audio_process(void *cls, raop_ntp_t *ntp, audio_decode_struct *data) {
    if (!data || !data->data || data->data_len <= 0) return;
    @autoreleasepool {
        if (data->ct == 8) {
            /* mirroring: delay sound and picture alike (each side keeps adapting to its
               own needs; both use the larger of the two) */
            [AUDIO(cls) setMinimumTargetMs:[VIDEO(cls) ownLatencyMs]];
            [VIDEO(cls) setMinimumLatencyMs:[AUDIO(cls) ownTargetMs]];
        }
        [AUDIO(cls) decode:data->data length:(size_t)data->data_len ct:data->ct ntpLocal:data->ntp_time_local];
    }
}

static void _video_process(void *cls, raop_ntp_t *ntp, video_decode_struct *data) {
    if (!data || !data->data || data->data_len <= 0) return;
    /* raop_rtp_mirror.c marks a packet that failed decryption by setting byte 0
       (first byte of the start code) to 1 */
    if (data->data[0]) {
        am_log(AMLogLevelWarning, "video packet decryption failed, dropping %d bytes", data->data_len);
        return;
    }
    @autoreleasepool {
        [VIDEO(cls) processAnnexB:data->data length:(size_t)data->data_len h265:data->is_h265
                         ntpLocal:data->ntp_time_local ntpRemote:data->ntp_time_remote];
    }
}

static int _video_set_codec_and_size(void *cls, video_codec_t codec, unsigned short width_source,
                                     unsigned short height_source, unsigned short x_offset,
                                     unsigned short y_offset, unsigned short width, unsigned short height) {
    if (codec == VIDEO_CODEC_H265 && !CTX(cls)->h265_enabled) {
        am_log(AMLogLevelError, "client sent H.265 but H.265 support is off");
        return -1;
    }
    [VIDEO(cls) setCodecH265:(codec == VIDEO_CODEC_H265) sourceWidth:width_source sourceHeight:height_source];
    return 0;
}

static void _video_pause(void *cls) { [VIDEO(cls) setPaused:YES]; }
static void _video_resume(void *cls) { [VIDEO(cls) setPaused:NO]; }
static void _video_flush(void *cls) { [VIDEO(cls) flush]; }

static void _video_reset(void *cls, reset_type_t type) {
    am_log(AMLogLevelInfo, "video_reset type %d", (int)type);
    [VIDEO(cls) reset];
}

static void _mirror_video_running(void *cls, bool running) {
    am_log(AMLogLevelInfo, "mirror video %s", running ? "started" : "stopped");
    if (!running) [VIDEO(cls) reset];
    [SERVER(cls) cb_mirroring:running];
}

static void _audio_get_format(void *cls, unsigned char *ct, unsigned short *spf, bool *usingScreen,
                              bool *isMedia, uint64_t *audioFormat) {
    am_log(AMLogLevelInfo, "audio_get_format ct=%d spf=%d usingScreen=%d isMedia=%d audioFormat=0x%llx",
           *ct, *spf, *usingScreen, *isMedia, (unsigned long long)*audioFormat);
    [AUDIO(cls) configureCodec:*ct framesPerPacket:*spf usingScreen:*usingScreen];
}

static void _audio_flush(void *cls) { [AUDIO(cls) flush]; }
static void _audio_set_volume(void *cls, float volume) { [AUDIO(cls) setVolumeDB:volume]; }
/* initialVolume reported to the client in /info (dB): full volume */
static double _audio_set_client_volume(void *cls) { return 0.0; }

static void _audio_set_coverart(void *cls, const void *buffer, int buflen) {
    if (!buffer || buflen <= 0) return;
    [SERVER(cls) cb_coverArt:[NSData dataWithBytes:buffer length:(NSUInteger)buflen]];
}
static void _audio_stop_coverart_rendering(void *cls) { [SERVER(cls) cb_coverArt:nil]; }
static void _audio_set_metadata(void *cls, const void *buffer, int buflen) {}
static void _audio_set_progress(void *cls, uint32_t *start, uint32_t *curr, uint32_t *end) {}
static void _audio_remote_control_id(void *cls, const char *dacp_id, const char *active_remote_header) {}
static void _export_dacp(void *cls, const char *active_remote, const char *dacp_id) {}

/* ---- connection ---- */

static void _conn_init(void *cls) {
    int n = atomic_fetch_add(&CTX(cls)->open_connections, 1) + 1;
    atomic_store(&CTX(cls)->missed_feedback, 0);
    am_log(AMLogLevelInfo, "connection opened (%d open)", n);
    [SERVER(cls) cb_connectionsChanged:n];
}

static void _conn_destroy(void *cls) {
    int n = atomic_fetch_sub(&CTX(cls)->open_connections, 1) - 1;
    if (n < 0) { atomic_store(&CTX(cls)->open_connections, 0); n = 0; }
    am_log(AMLogLevelInfo, "connection closed (%d open)", n);
    if (n == 0) {
        [AUDIO(cls) stop];
        [VIDEO(cls) reset];
    }
    [SERVER(cls) cb_connectionsChanged:n];
}

static void _conn_feedback(void *cls) {
    atomic_store(&CTX(cls)->missed_feedback, 0);
}

static void _conn_reset(void *cls, int reason) {
    am_log(AMLogLevelWarning, "conn_reset reason %d%s", reason,
           reason == 1 ? " (lost connection with client)" : reason == 2 ? " (unsupported HLS source)" : "");
    [SERVER(cls) cb_connectionReset:reason];
}

static void _report_client_request(void *cls, char *deviceid, char *model, char *name, bool *admit) {
    am_log(AMLogLevelInfo, "connection request from \"%s\" (%s), deviceID %s",
           name ? name : "?", model ? model : "?", deviceid ? deviceid : "(none)");
    *admit = true;
    [SERVER(cls) cb_clientName:str_or_empty(name) model:str_or_empty(model)];
}

/* ---- access control (PIN) ---- */

static void _display_pin(void *cls, char *pin) {
    if (!CTX(cls)->pin_enabled) return;   /* some senders start pin pairing even when not asked */
    am_log(AMLogLevelInfo, "PIN requested by client: %s", pin);
    [SERVER(cls) cb_showPIN:str_or_empty(pin)];
}

static const char *_passwd(void *cls, int *len) {
    /* uxplay.cpp: -2 = on-screen pin in use, 0 = no access control */
    *len = CTX(cls)->pin_enabled ? -2 : 0;
    return NULL;
}

static void _register_client(void *cls, const char *device_id, const char *pk_str, const char *name) {
    if (!pk_str) return;
    am_log(AMLogLevelInfo, "client \"%s\" paired (deviceID %s)", name ? name : "?", device_id ? device_id : "?");
    [SERVER(cls) cb_registerClient:str_or_empty(pk_str)];
    [SERVER(cls) cb_showPIN:nil];
}

static bool _check_register(void *cls, const char *pk_str) {
    return pk_str && [SERVER(cls) cb_isRegisteredClient:str_or_empty(pk_str)];
}

void ios_callbacks_fill(raop_callbacks_t *cbs, ios_callback_ctx_t *ctx) {
    memset(cbs, 0, sizeof(*cbs));
    cbs->cls = ctx;
    cbs->audio_process = _audio_process;
    cbs->video_process = _video_process;
    cbs->video_pause = _video_pause;
    cbs->video_resume = _video_resume;
    cbs->conn_feedback = _conn_feedback;
    cbs->conn_reset = _conn_reset;
    cbs->video_reset = _video_reset;
    cbs->video_set_codec_and_size = _video_set_codec_and_size;
    cbs->conn_init = _conn_init;
    cbs->conn_destroy = _conn_destroy;
    cbs->audio_flush = _audio_flush;
    cbs->video_flush = _video_flush;
    cbs->audio_set_client_volume = _audio_set_client_volume;
    cbs->audio_set_volume = _audio_set_volume;
    cbs->audio_set_metadata = _audio_set_metadata;
    cbs->audio_set_coverart = _audio_set_coverart;
    cbs->audio_stop_coverart_rendering = _audio_stop_coverart_rendering;
    cbs->audio_remote_control_id = _audio_remote_control_id;
    cbs->audio_set_progress = _audio_set_progress;
    cbs->audio_get_format = _audio_get_format;
    cbs->mirror_video_running = _mirror_video_running;
    cbs->report_client_request = _report_client_request;
    cbs->display_pin = _display_pin;
    cbs->passwd = _passwd;
    cbs->export_dacp = _export_dacp;
    if (ctx->pin_enabled) {
        cbs->register_client = _register_client;
        cbs->check_register = _check_register;
    }
    /* HLS (AirPlay video URL playback) callbacks stay NULL: hls support is off, and
       raop.c rejects _airplay._tcp video-streaming requests without it */
}
