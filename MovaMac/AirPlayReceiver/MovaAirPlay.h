// A small C interface to UxPlay's AirPlay receiver (Vendor/UxPlay, GPL-3.0).
// Swift sees only this header. One receiver runs at a time.
#ifndef MOVA_AIRPLAY_H
#define MOVA_AIRPLAY_H

#include <stdint.h>
#include <stdbool.h>

typedef struct {
    void *context;
    /// Annex-B H.264 (or H.265) access unit, start codes included. SPS/PPS come with keyframes.
    void (*video)(void *context, const uint8_t *data, int length, bool h265, uint64_t ntp_local_us);
    /// One decrypted audio frame. ct: 2 = ALAC, 4 = AAC-LC, 8 = AAC-ELD.
    void (*audio)(void *context, const uint8_t *data, int length, uint8_t ct, uint64_t ntp_local_us);
    void (*audio_format)(void *context, uint8_t ct, uint16_t samples_per_frame);
    /// AirPlay volume in dB, -144 (mute) or -30…0.
    void (*volume)(void *context, float db);
    void (*video_size)(void *context, int width, int height);
    void (*client)(void *context, const char *name, const char *model);
    /// One HTTP connection from the sender opened or closed. An iPhone keeps several open while
    /// it mirrors, so one closing doesn't mean mirroring stopped.
    void (*connected)(void *context);
    void (*disconnected)(void *context);
    /// The sender's session ended.
    void (*reset)(void *context);
    void (*log)(void *context, int level, const char *message);
} mova_airplay_callbacks;

/// Starts the receiver and advertises it with Bonjour under `name`.
/// `mac` is "xx:xx:xx:xx:xx:xx"; `keyfile` stores the receiver's identity key (may be NULL).
/// Returns 0 on success.
int mova_airplay_start(const char *name, const char *mac, const char *keyfile,
                       int width, int height, int max_fps, mova_airplay_callbacks callbacks);
void mova_airplay_stop(void);
bool mova_airplay_running(void);

#endif
