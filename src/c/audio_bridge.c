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
static _Atomic int g_thr_main_milli = 0;
static _Atomic int g_thr_rcs_milli = 0;
static _Atomic int g_thr_pop_milli = 0;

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
    uint32_t noise_rng = 0x9E3779B9u;
    float cur_main = 0.0f;
    float cur_rcs = 0.0f;
    float lp_rumble1 = 0.0f;
    float lp_rumble2 = 0.0f;
    float sub_phase = 0.0f;
    float rcs_lp = 0.0f;
    float rcs_hp_prev = 0.0f;
    float rcs_hp_out = 0.0f;
    float pop_env = 0.0f;
    float pop_phase = 0.0f;
    int16_t buf[CHUNK_FRAMES];

    while (atomic_load(&g_running)) {
        float vol = (float)atomic_load(&g_vol_milli) / 1000.0f;
        if (vol < 0.0f) vol = 0.0f;
        if (vol > 1.0f) vol = 1.0f;

        float tgt_main = (float)atomic_load(&g_thr_main_milli) / 1000.0f;
        float tgt_rcs = (float)atomic_load(&g_thr_rcs_milli) / 1000.0f;
        if (tgt_main < 0.0f) tgt_main = 0.0f;
        if (tgt_main > 1.0f) tgt_main = 1.0f;
        if (tgt_rcs < 0.0f) tgt_rcs = 0.0f;
        if (tgt_rcs > 1.0f) tgt_rcs = 1.0f;

        int pop_req = atomic_exchange(&g_thr_pop_milli, 0);
        if (pop_req > 0) {
            float p = (float)pop_req / 1000.0f;
            if (p > 1.0f) p = 1.0f;
            if (p > pop_env) pop_env = p;
        }

        bool any_sound = false;
        for (int i = 0; i < CHUNK_FRAMES; i++) {
            cur_main += (tgt_main - cur_main) * 0.0035f;
            cur_rcs += (tgt_rcs - cur_rcs) * 0.0065f;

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

            float v = 0.0f;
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

                v += s * env * vol * 0.22f;
                cur_pos++;
            } else {
                if (cur.total_samples > 0) cur_pos++;
            }

            if ((cur_main > 0.0015f || cur_rcs > 0.0015f || pop_env > 0.002f) && vol > 0.001f) {
                any_sound = true;
                noise_rng ^= noise_rng << 13;
                noise_rng ^= noise_rng >> 17;
                noise_rng ^= noise_rng << 5;
                float wn = ((float)(int32_t)noise_rng) * (1.0f / 2147483648.0f);

                // Deep hull-conducted plasma/retro engine rumble
                float a_lp = 0.024f + 0.018f * cur_main;
                lp_rumble1 += a_lp * (wn - lp_rumble1);
                lp_rumble2 += a_lp * (lp_rumble1 - lp_rumble2);
                sub_phase += (56.0f + 26.0f * cur_main) / (float)SAMPLE_RATE;
                if (sub_phase >= 1.0f) sub_phase -= 1.0f;
                float sub_tri = 4.0f * fabsf(sub_phase - 0.5f) - 1.0f;
                float main_sig = (lp_rumble2 * 2.2f + sub_tri * 0.26f) * cur_main * 0.24f;

                // Crisp pressurized cold-gas / bipropellant RCS thruster hiss
                rcs_hp_out = 0.86f * (rcs_hp_out + wn - rcs_hp_prev);
                rcs_hp_prev = wn;
                rcs_lp += 0.36f * (rcs_hp_out - rcs_lp);
                float rcs_sig = rcs_lp * cur_rcs * 0.20f;

                // Solenoid valve snap right at RCS thruster ignition
                float pop_sig = 0.0f;
                if (pop_env > 0.001f) {
                    pop_phase += 1380.0f / (float)SAMPLE_RATE;
                    if (pop_phase >= 1.0f) pop_phase -= 1.0f;
                    float p_tone = (pop_phase < 0.5f) ? 0.65f : -0.65f;
                    pop_sig = (p_tone + rcs_lp * 0.7f) * pop_env * 0.22f;
                    pop_env *= 0.9945f;
                }

                v += (main_sig + rcs_sig + pop_sig) * vol;
            } else {
                pop_env *= 0.90f;
            }

            if (any_sound) {
                if (v > 0.95f) v = 0.95f;
                if (v < -0.95f) v = -0.95f;
                buf[i] = (int16_t)(v * 32767.0f);
            } else {
                buf[i] = 0;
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

void df_audio_set_thrusters(float main_level, float rcs_level) {
    if (main_level < 0.0f) main_level = 0.0f;
    if (main_level > 1.0f) main_level = 1.0f;
    if (rcs_level < 0.0f) rcs_level = 0.0f;
    if (rcs_level > 1.0f) rcs_level = 1.0f;
    atomic_store(&g_thr_main_milli, (int)(main_level * 1000.0f + 0.5f));
    atomic_store(&g_thr_rcs_milli, (int)(rcs_level * 1000.0f + 0.5f));
}

void df_audio_rcs_valve_pop(float strength) {
    if (strength <= 0.0f) return;
    if (strength > 1.0f) strength = 1.0f;
    atomic_store(&g_thr_pop_milli, (int)(strength * 1000.0f + 0.5f));
}
