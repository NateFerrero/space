#define _POSIX_C_SOURCE 200809L
#include "audio_bridge.h"

#include <dlfcn.h>
#include <math.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

typedef struct pa_simple pa_simple;

typedef struct DfPaSampleSpec {
    int format;
    uint32_t rate;
    uint8_t channels;
} DfPaSampleSpec;

typedef struct DfPaBufferAttr {
    uint32_t maxlength;
    uint32_t tlength;
    uint32_t prebuf;
    uint32_t minreq;
    uint32_t fragsize;
} DfPaBufferAttr;

enum {
    DF_PA_STREAM_PLAYBACK = 1,
    DF_PA_SAMPLE_S16LE = 3,
    SAMPLE_RATE = 44100,
    CHUNK_FRAMES = 441,
    QUEUE_CAP = 32,
};

typedef pa_simple* (*pfn_pa_simple_new)(
    const char* server,
    const char* name,
    int dir,
    const char* dev,
    const char* stream_name,
    const DfPaSampleSpec* ss,
    const void* map,
    const DfPaBufferAttr* attr,
    int* error
);
typedef int (*pfn_pa_simple_write)(pa_simple* s, const void* data, size_t bytes, int* error);
typedef void (*pfn_pa_simple_free)(pa_simple* s);

typedef struct PiezoTone {
    float freq_hz;
    int total_samples;
    int waveform;
} PiezoTone;

static void* g_pa_lib = NULL;
static pfn_pa_simple_new g_pa_new = NULL;
static pfn_pa_simple_write g_pa_write = NULL;
static pfn_pa_simple_free g_pa_free = NULL;

static pthread_t g_thread;
static atomic_bool g_running = false;
static bool g_started = false;
static _Atomic int g_vol_milli = 700;

static pthread_mutex_t g_mtx = PTHREAD_MUTEX_INITIALIZER;
static PiezoTone g_queue[QUEUE_CAP];
static int g_q_head = 0;
static int g_q_tail = 0;

static void* audio_worker(void* arg) {
    (void)arg;
    DfPaSampleSpec ss = {
        .format = DF_PA_SAMPLE_S16LE,
        .rate = SAMPLE_RATE,
        .channels = 1,
    };
    DfPaBufferAttr attr = {
        .maxlength = (uint32_t)-1,
        .tlength = CHUNK_FRAMES * sizeof(int16_t) * 4,
        .prebuf = (uint32_t)-1,
        .minreq = (uint32_t)-1,
        .fragsize = (uint32_t)-1,
    };
    int err = 0;
    pa_simple* pa = g_pa_new(NULL, "Space Workstation", DF_PA_STREAM_PLAYBACK, NULL, "Aeries Slate Piezo", &ss, NULL, &attr, &err);
    if (!pa) {
        return NULL;
    }

    PiezoTone cur = {0};
    int cur_pos = 0;
    float phase = 0.0f;
    uint32_t lfsr = 0xACE1u;
    int16_t buf[CHUNK_FRAMES];

    while (atomic_load(&g_running)) {
        float vol = (float)atomic_load(&g_vol_milli) / 1000.0f;
        if (vol < 0.0f) vol = 0.0f;
        if (vol > 1.0f) vol = 1.0f;

        bool any_sound = false;
        for (int i = 0; i < CHUNK_FRAMES; i++) {
            if (cur_pos >= cur.total_samples) {
                pthread_mutex_lock(&g_mtx);
                if (g_q_head != g_q_tail) {
                    cur = g_queue[g_q_head];
                    g_q_head = (g_q_head + 1) % QUEUE_CAP;
                    cur_pos = 0;
                } else {
                    cur.total_samples = 0;
                    cur_pos = 0;
                }
                pthread_mutex_unlock(&g_mtx);
            }

            if (cur.total_samples > 0 && cur_pos < cur.total_samples && cur.freq_hz > 20.0f && vol > 0.001f) {
                any_sound = true;
                float env = 1.0f;
                int atk = 110;
                int rel = 240;
                if (cur_pos < atk) {
                    env = (float)cur_pos / (float)atk;
                } else if (cur.total_samples - cur_pos < rel) {
                    env = (float)(cur.total_samples - cur_pos) / (float)rel;
                }

                phase += cur.freq_hz / (float)SAMPLE_RATE;
                if (phase >= 1.0f) phase -= 1.0f;

                float s = 0.0f;
                if (cur.waveform == 1) {
                    // Triangle wave (mellow chime)
                    s = 4.0f * fabsf(phase - 0.5f) - 1.0f;
                } else if (cur.waveform == 2) {
                    // Tactile stone/key click burst
                    if ((i & 3) == 0) {
                        uint32_t bit = ((lfsr >> 0) ^ (lfsr >> 2) ^ (lfsr >> 3) ^ (lfsr >> 5)) & 1u;
                        lfsr = (lfsr >> 1) | (bit << 15);
                    }
                    float n = ((lfsr & 1u) ? 0.55f : -0.55f);
                    float sq = (phase < 0.5f) ? 0.45f : -0.45f;
                    s = (n + sq) * expf(-4.5f * (float)cur_pos / (float)(cur.total_samples + 1));
                } else {
                    // Softened retro piezo pulse wave
                    s = (phase < 0.35f) ? 0.85f : -0.85f;
                }

                float v = s * env * vol * 0.22f;
                if (v > 0.95f) v = 0.95f;
                if (v < -0.95f) v = -0.95f;
                buf[i] = (int16_t)(v * 32767.0f);
                cur_pos++;
            } else {
                buf[i] = 0;
                if (cur.total_samples > 0) cur_pos++;
            }
        }

        if (any_sound) {
            if (g_pa_write(pa, buf, sizeof(buf), &err) < 0) {
                break;
            }
        } else {
            struct timespec ts = { .tv_sec = 0, .tv_nsec = 8000000L };
            nanosleep(&ts, NULL);
        }
    }

    g_pa_free(pa);
    return NULL;
}

void df_audio_init(void) {
    if (g_started) return;
    g_pa_lib = dlopen("libpulse-simple.so.0", RTLD_LAZY);
    if (!g_pa_lib) return;

    *(void**)(&g_pa_new) = dlsym(g_pa_lib, "pa_simple_new");
    *(void**)(&g_pa_write) = dlsym(g_pa_lib, "pa_simple_write");
    *(void**)(&g_pa_free) = dlsym(g_pa_lib, "pa_simple_free");
    if (!g_pa_new || !g_pa_write || !g_pa_free) {
        dlclose(g_pa_lib);
        g_pa_lib = NULL;
        return;
    }

    atomic_store(&g_running, true);
    if (pthread_create(&g_thread, NULL, audio_worker, NULL) == 0) {
        g_started = true;
    } else {
        atomic_store(&g_running, false);
        dlclose(g_pa_lib);
        g_pa_lib = NULL;
    }
}

void df_audio_shutdown(void) {
    if (g_started) {
        atomic_store(&g_running, false);
        pthread_join(g_thread, NULL);
        g_started = false;
    }
    if (g_pa_lib) {
        dlclose(g_pa_lib);
        g_pa_lib = NULL;
    }
}

void df_audio_set_volume(float vol_0_to_1) {
    if (vol_0_to_1 < 0.0f) vol_0_to_1 = 0.0f;
    if (vol_0_to_1 > 1.0f) vol_0_to_1 = 1.0f;
    atomic_store(&g_vol_milli, (int)(vol_0_to_1 * 1000.0f + 0.5f));
}

void df_audio_beep(float freq_hz, int duration_ms, int waveform) {
    if (!g_started || duration_ms <= 0 || freq_hz <= 0.0f) return;
    if (duration_ms > 1200) duration_ms = 1200;
    int samples = (SAMPLE_RATE * duration_ms) / 1000;
    if (samples < 64) samples = 64;

    pthread_mutex_lock(&g_mtx);
    int next_tail = (g_q_tail + 1) % QUEUE_CAP;
    if (next_tail != g_q_head) {
        g_queue[g_q_tail] = (PiezoTone){
            .freq_hz = freq_hz,
            .total_samples = samples,
            .waveform = waveform,
        };
        g_q_tail = next_tail;
    }
    pthread_mutex_unlock(&g_mtx);
}
