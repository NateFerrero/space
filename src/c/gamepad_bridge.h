#ifndef SPACE_GAMEPAD_BRIDGE_H
#define SPACE_GAMEPAD_BRIDGE_H

#include <stdbool.h>
#include <stdint.h>

typedef struct DfGamepadState {
    bool connected;
    float lx, ly;
    float rx, ry;
    float lt, rt;
    uint32_t buttons;
    uint32_t buttons_pressed;
} DfGamepadState;

enum DfGamepadBtn {
    DF_GP_A      = 1u << 0,
    DF_GP_B      = 1u << 1,
    DF_GP_X      = 1u << 2,
    DF_GP_Y      = 1u << 3,
    DF_GP_LB     = 1u << 4,
    DF_GP_RB     = 1u << 5,
    DF_GP_START  = 1u << 6,
    DF_GP_SELECT = 1u << 7,
    DF_GP_UP     = 1u << 8,
    DF_GP_DOWN   = 1u << 9,
    DF_GP_LEFT   = 1u << 10,
    DF_GP_RIGHT  = 1u << 11,
};

void df_gamepad_init(void);
void df_gamepad_shutdown(void);
void df_gamepad_poll(DfGamepadState* out);

#endif
