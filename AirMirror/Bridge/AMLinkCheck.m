#import "AMLinkCheck.h"
#include "raop.h"
#include "dnssd.h"
#include <plist/plist.h>
#include <openssl/opensslv.h>

static void am_audio(void *cls, raop_ntp_t *ntp, audio_decode_struct *d) {}
static void am_video(void *cls, raop_ntp_t *ntp, video_decode_struct *d) {}

NSString *AMUxPlayLinkCheck(void) {
    raop_callbacks_t cbs = {0};
    cbs.audio_process = am_audio;
    cbs.video_process = am_video;
    raop_t *raop = raop_init(&cbs);
    BOOL ok = raop != NULL;
    /* raop_destroy() needs raop_init2() (httpd); not needed for a link check */
    free(raop);
    plist_t dict = plist_new_dict();
    plist_free(dict);
    return [NSString stringWithFormat:@"raop_init=%@, %s, libplist %s",
            ok ? @"ok" : @"fail", OPENSSL_VERSION_TEXT, libplist_version()];
}
