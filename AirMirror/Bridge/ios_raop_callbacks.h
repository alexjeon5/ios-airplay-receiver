// raop_callbacks_t implementation for iOS (counterpart of the Android port's
// android_raop_callbacks.c). Every callback runs on a UxPlay pthread; they forward
// to the Objective-C renderers and to the server object, which hops to the main
// thread for UI updates.
#ifndef IOS_RAOP_CALLBACKS_H
#define IOS_RAOP_CALLBACKS_H

#include <stdbool.h>
#include <stdatomic.h>
#include "raop.h"

#ifdef __cplusplus
extern "C" {
#endif

typedef struct ios_callback_ctx_s {
    void *server;   /* (__bridge) AMAirPlayServer *, outlives raop_t */
    void *video;    /* (__bridge) AMVideoRenderer * */
    void *audio;    /* (__bridge) AMAudioRenderer * */
    bool pin_enabled;
    bool h265_enabled;
    _Atomic int open_connections;
    _Atomic unsigned missed_feedback;   /* seconds since the last client heartbeat */
} ios_callback_ctx_t;

void ios_callbacks_fill(raop_callbacks_t *cbs, ios_callback_ctx_t *ctx);

#ifdef __cplusplus
}
#endif

#endif
