// Mova's glue to UxPlay's receiver library. Mirrors what uxplay.cpp does in start_dnssd(),
// start_raop_server() and register_dnssd(), without GStreamer: video and audio go to Swift.
// UxPlay is GPL-3.0; see Vendor/UxPlay/LICENSE.

#include "MovaAirPlay.h"
#include <stdlib.h>
#include <string.h>
#include <stdio.h>
#include <stdarg.h>
#include <dispatch/dispatch.h>
#include "raop.h"
#include "dnssd.h"
#include "stream.h"
#include "logger.h"

static raop_t *g_raop = NULL;
static dnssd_t *g_dnssd = NULL;
static mova_airplay_callbacks g_cb;
static dispatch_source_t g_dnssd_sources[2] = { NULL, NULL };
static dispatch_queue_t g_dnssd_queue = NULL;

static void log_message(int level, const char *format, ...) __attribute__((format(printf, 2, 3)));
static void log_message(int level, const char *format, ...) {
    if (!g_cb.log) return;
    char buffer[512];
    va_list args;
    va_start(args, format);
    vsnprintf(buffer, sizeof buffer, format, args);
    va_end(args);
    g_cb.log(g_cb.context, level, buffer);
}

// MARK: raop callbacks

static void cb_conn_init(void *cls) { if (g_cb.connected) g_cb.connected(g_cb.context); }
static void cb_conn_destroy(void *cls) { if (g_cb.disconnected) g_cb.disconnected(g_cb.context); }
static void cb_conn_reset(void *cls, int reason) {
    log_message(LOGGER_INFO, "connection reset (%d)", reason);
    if (g_cb.reset) g_cb.reset(g_cb.context);
}
static void cb_conn_feedback(void *cls) {}

static void cb_video_process(void *cls, raop_ntp_t *ntp, video_decode_struct *data) {
    // UxPlay marks frames it couldn't decrypt by overwriting the first start-code byte.
    if (!g_cb.video || !data || data->data_len < 5 || data->data[0] != 0) return;
    g_cb.video(g_cb.context, data->data, data->data_len, data->is_h265, data->ntp_time_local);
}

static void cb_audio_process(void *cls, raop_ntp_t *ntp, audio_decode_struct *data) {
    if (!g_cb.audio || !data || data->data_len <= 0) return;
    g_cb.audio(g_cb.context, data->data, data->data_len, data->ct, data->ntp_time_local);
}

static void cb_audio_get_format(void *cls, unsigned char *ct, unsigned short *spf, bool *usingScreen,
                                bool *isMedia, uint64_t *audioFormat) {
    log_message(LOGGER_INFO, "audio format ct=%d spf=%d screen=%d", *ct, *spf, *usingScreen);
    if (g_cb.audio_format) g_cb.audio_format(g_cb.context, *ct, *spf);
}

static void cb_audio_flush(void *cls) {}
static void cb_video_flush(void *cls) {}
static void cb_video_pause(void *cls) {}
static void cb_video_resume(void *cls) {}
static double cb_audio_set_client_volume(void *cls) { return 0.0; }
static void cb_audio_set_volume(void *cls, float volume) { if (g_cb.volume) g_cb.volume(g_cb.context, volume); }

static void cb_report_client_request(void *cls, char *deviceid, char *model, char *name, bool *admit) {
    log_message(LOGGER_INFO, "connection request from %s (%s)", name ? name : "?", model ? model : "?");
    *admit = true;
    if (g_cb.client) g_cb.client(g_cb.context, name ? name : "", model ? model : "");
}

static void cb_display_pin(void *cls, char *pin) {}
static void cb_register_client(void *cls, const char *device_id, const char *pk_str, const char *name) {}
static bool cb_check_register(void *cls, const char *pk_str) { return true; }
static const char *cb_passwd(void *cls, int *len) { *len = 0; return NULL; }
static void cb_export_dacp(void *cls, const char *active_remote, const char *dacp_id) {}
static void cb_video_reset(void *cls, reset_type_t type) { log_message(LOGGER_INFO, "video reset (%d)", (int) type); }
static int cb_video_set_codec_and_size(void *cls, video_codec_t codec, unsigned short width_source,
                                       unsigned short height_source, unsigned short x_offset,
                                       unsigned short y_offset, unsigned short width, unsigned short height) {
    if (g_cb.video_size) g_cb.video_size(g_cb.context, width_source, height_source);
    return 0;
}
static void cb_get_custom_profile(void *cls, const char **custom_profile) { *custom_profile = NULL; }

static void cb_log(void *cls, int level, const char *msg) {
    if (g_cb.log) g_cb.log(g_cb.context, level, msg);
}

// MARK: Bonjour

static void service_dnssd(int service) {
    if (!g_dnssd) return;
    int fd = dnssd_get_service_fd(g_dnssd, service);
    if (fd < 0) return;
    dispatch_source_t source = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, (uintptr_t) fd, 0, g_dnssd_queue);
    dispatch_source_set_event_handler(source, ^{
        if (g_dnssd && dnssd_process_service(g_dnssd, service) != 0) {
            log_message(LOGGER_ERR, "stopped servicing Bonjour socket %d", fd);
            dispatch_source_cancel(source);
        }
    });
    dispatch_resume(source);
    g_dnssd_sources[service] = source;
}

static int parse_mac(const char *mac, char out[6]) {
    unsigned int b[6];
    if (sscanf(mac, "%2x:%2x:%2x:%2x:%2x:%2x", &b[0], &b[1], &b[2], &b[3], &b[4], &b[5]) != 6) return -1;
    for (int i = 0; i < 6; i++) out[i] = (char) b[i];
    return 0;
}

static void set_features(dnssd_t *d) {
    // uxplay.cpp's defaults: screen mirroring and audio, FairPlay, no HLS video, H.264 only.
    static const int on[] = { 1, 2, 5, 6, 7, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 25, 28, 30 };
    static const int off[] = { 0, 3, 4, 8, 23, 24, 26, 29, 31, 42 };
    for (size_t i = 0; i < sizeof on / sizeof on[0]; i++) dnssd_set_airplay_features(d, on[i], 1);
    for (size_t i = 0; i < sizeof off / sizeof off[0]; i++) dnssd_set_airplay_features(d, off[i], 0);
    // Bit 27 off: the iPhone uses AirPlay 2 pairing, as UxPlay does by default.
    dnssd_set_airplay_features(d, 27, 0);
}

int mova_airplay_start(const char *name, const char *mac, const char *keyfile,
                       int width, int height, int max_fps, mova_airplay_callbacks callbacks) {
    if (g_raop || g_dnssd) mova_airplay_stop();
    g_cb = callbacks;
    if (!g_dnssd_queue) g_dnssd_queue = dispatch_queue_create("app.mova.airplay.bonjour", DISPATCH_QUEUE_SERIAL);

    char hw[6];
    if (!name || !*name || !mac || parse_mac(mac, hw) != 0) return 10;

    int error = 0;
    g_dnssd = dnssd_init(name, (int) strlen(name), hw, 6, 0, &error);
    if (error || !g_dnssd) { g_dnssd = NULL; log_message(LOGGER_ERR, "dnssd_init failed: %d", error); return 11; }
    dnssd_set_peer_to_peer(g_dnssd, 0);
    set_features(g_dnssd);

    raop_callbacks_t cbs;
    memset(&cbs, 0, sizeof cbs);
    cbs.conn_init = cb_conn_init;
    cbs.conn_destroy = cb_conn_destroy;
    cbs.conn_reset = cb_conn_reset;
    cbs.conn_feedback = cb_conn_feedback;
    cbs.audio_process = cb_audio_process;
    cbs.video_process = cb_video_process;
    cbs.audio_flush = cb_audio_flush;
    cbs.video_flush = cb_video_flush;
    cbs.video_pause = cb_video_pause;
    cbs.video_resume = cb_video_resume;
    cbs.audio_set_client_volume = cb_audio_set_client_volume;
    cbs.audio_set_volume = cb_audio_set_volume;
    cbs.audio_get_format = cb_audio_get_format;
    cbs.report_client_request = cb_report_client_request;
    cbs.display_pin = cb_display_pin;
    cbs.register_client = cb_register_client;
    cbs.check_register = cb_check_register;
    cbs.passwd = cb_passwd;
    cbs.export_dacp = cb_export_dacp;
    cbs.video_reset = cb_video_reset;
    cbs.video_set_codec_and_size = cb_video_set_codec_and_size;
    cbs.get_custom_profile = cb_get_custom_profile;

    g_raop = raop_init(&cbs);
    if (!g_raop) { mova_airplay_stop(); return 12; }
    raop_set_log_callback(g_raop, cb_log, NULL);
    raop_set_log_level(g_raop, LOGGER_INFO);
    // nohold = 1: a new iPhone can take over from the one that's mirroring.
    if (raop_init2(g_raop, 1, mac, keyfile ? keyfile : "")) { free(g_raop); g_raop = NULL; mova_airplay_stop(); return 13; }

    raop_set_plist(g_raop, "width", width > 0 ? width : 1920);
    raop_set_plist(g_raop, "height", height > 0 ? height : 1080);
    raop_set_plist(g_raop, "refreshRate", 60);
    raop_set_plist(g_raop, "maxFPS", max_fps > 0 ? max_fps : 60);

    unsigned short tcp[2] = { 0, 0 };
    unsigned short udp[3] = { 0, 0, 0 };
    raop_set_tcp_ports(g_raop, tcp);
    raop_set_udp_ports(g_raop, udp);
    unsigned short port = raop_get_port(g_raop);
    if (raop_start_httpd(g_raop, &port) < 0) { mova_airplay_stop(); return 14; }
    raop_set_port(g_raop, port);
    raop_set_dnssd(g_raop, g_dnssd);

    if ((error = dnssd_register_raop(g_dnssd, port))) { log_message(LOGGER_ERR, "register raop failed: %d", error); mova_airplay_stop(); return 15; }
    if ((error = dnssd_register_airplay(g_dnssd, port))) { log_message(LOGGER_ERR, "register airplay failed: %d", error); mova_airplay_stop(); return 16; }
    service_dnssd(DNSSD_SERVICE_RAOP);
    service_dnssd(DNSSD_SERVICE_AIRPLAY);
    log_message(LOGGER_INFO, "AirPlay receiver \"%s\" on port %d", name, port);
    return 0;
}

void mova_airplay_stop(void) {
    for (int i = 0; i < 2; i++) {
        if (g_dnssd_sources[i]) { dispatch_source_cancel(g_dnssd_sources[i]); g_dnssd_sources[i] = NULL; }
    }
    if (g_raop) { raop_destroy(g_raop); g_raop = NULL; }
    if (g_dnssd) {
        dnssd_unregister_raop(g_dnssd);
        dnssd_unregister_airplay(g_dnssd);
        dnssd_destroy(g_dnssd);
        g_dnssd = NULL;
    }
}

bool mova_airplay_running(void) { return g_raop != NULL; }
