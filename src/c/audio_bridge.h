#ifndef SPACE_AUDIO_BRIDGE_H
#define SPACE_AUDIO_BRIDGE_H

#include <stdbool.h>

void df_audio_init(void);
void df_audio_shutdown(void);
void df_audio_set_volume(float vol_0_to_1);
void df_audio_beep(float freq_hz, int duration_ms, int waveform);
void df_audio_set_thrusters(float main_level, float rcs_level);
void df_audio_rcs_valve_pop(float strength);

#endif
