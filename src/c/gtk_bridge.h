#ifndef SPACE_GTK_BRIDGE_H
#define SPACE_GTK_BRIDGE_H

#include <stdbool.h>
#include <stdint.h>

typedef struct DfHostStyle {
    bool is_dark;
    float accent_r;
    float accent_g;
    float accent_b;
    float accent_a;
    float text_scale;
} DfHostStyle;

typedef enum DfEventKind {
    DF_EV_KEY_DOWN = 1,
    DF_EV_KEY_UP = 2,
    DF_EV_MOUSE_MOVE = 3,
    DF_EV_MOUSE_DOWN = 4,
    DF_EV_MOUSE_UP = 5,
    DF_EV_SCROLL = 6,
    DF_EV_POINTER_LEAVE = 7,
    DF_EV_MENU_TOGGLE = 8,
    DF_EV_FULLSCREEN_CHANGED = 9,
    DF_EV_REL_MOUSE_MOVE = 10,
    DF_EV_POINTER_LOCK_CHANGED = 11,
} DfEventKind;

enum {
    DF_MOD_SHIFT = 1 << 0,
    DF_MOD_CTRL  = 1 << 1,
    DF_MOD_ALT   = 1 << 2,
    DF_MOD_SUPER = 1 << 3,
};

typedef enum DfKey {
    DF_KEY_UNKNOWN = 0,
    DF_KEY_ESCAPE = 1,
    DF_KEY_TAB = 2,
    DF_KEY_ENTER = 3,
    DF_KEY_SPACE = 4,
    DF_KEY_BACKSPACE = 5,
    DF_KEY_LEFT = 6,
    DF_KEY_RIGHT = 7,
    DF_KEY_UP = 8,
    DF_KEY_DOWN = 9,
    DF_KEY_HOME = 10,
    DF_KEY_END = 11,
    DF_KEY_F1 = 12,
    DF_KEY_F2 = 13,
    DF_KEY_F3 = 14,
    DF_KEY_F4 = 15,
    DF_KEY_F11 = 16,
    DF_KEY_F12 = 17,
    DF_KEY_COMMA = 18,
    DF_KEY_PERIOD = 19,
    DF_KEY_SLASH = 20,
    DF_KEY_MINUS = 21,
    DF_KEY_EQUAL = 22,
    DF_KEY_0 = 30,
    DF_KEY_1 = 31,
    DF_KEY_2 = 32,
    DF_KEY_3 = 33,
    DF_KEY_4 = 34,
    DF_KEY_5 = 35,
    DF_KEY_6 = 36,
    DF_KEY_7 = 37,
    DF_KEY_8 = 38,
    DF_KEY_9 = 39,
    DF_KEY_A = 65,
    DF_KEY_B = 66,
    DF_KEY_C = 67,
    DF_KEY_D = 68,
    DF_KEY_E = 69,
    DF_KEY_F = 70,
    DF_KEY_G = 71,
    DF_KEY_H = 72,
    DF_KEY_I = 73,
    DF_KEY_J = 74,
    DF_KEY_K = 75,
    DF_KEY_L = 76,
    DF_KEY_M = 77,
    DF_KEY_N = 78,
    DF_KEY_O = 79,
    DF_KEY_P = 80,
    DF_KEY_Q = 81,
    DF_KEY_R = 82,
    DF_KEY_S = 83,
    DF_KEY_T = 84,
    DF_KEY_U = 85,
    DF_KEY_V = 86,
    DF_KEY_W = 87,
    DF_KEY_X = 88,
    DF_KEY_Y = 89,
    DF_KEY_Z = 90,
} DfKey;

typedef struct DfEvent {
    int32_t kind;
    int32_t key;
    uint32_t mods;
    uint32_t unicode;
    double x;
    double y;
} DfEvent;

typedef struct DfFrameInfo {
    uint32_t gl_fbo;
    int32_t fb_width;
    int32_t fb_height;
    float logical_width;
    float logical_height;
    float dpi_scale;
    double frame_time_sec;
} DfFrameInfo;

typedef struct DfHostCallbacks {
    void* user_data;
    void (*on_realize)(void* user_data);
    void (*on_unrealize)(void* user_data);
    void (*on_render)(void* user_data, const DfFrameInfo* info);
    void (*on_event)(void* user_data, const DfEvent* ev);
    void (*on_open_file)(void* user_data, const char* path);
    void (*on_style_changed)(void* user_data, const DfHostStyle* style);
} DfHostCallbacks;

typedef struct DfHost DfHost;

typedef struct DfCursorPolicy {
    int64_t reveal_until_us;
    bool window_focused;
    bool reveal_active;
    bool over_titlebar;
    uint8_t _pad[5];
} DfCursorPolicy;

_Static_assert(sizeof(DfCursorPolicy) == 16, "DfCursorPolicy ABI size mismatch");

void df_cursor_policy_init(DfCursorPolicy* policy);
void df_cursor_policy_set_window_focused(DfCursorPolicy* policy, bool focused, int64_t now_us);
void df_cursor_policy_set_over_titlebar(DfCursorPolicy* policy, bool over);
void df_cursor_policy_on_escape(DfCursorPolicy* policy, int64_t now_us);
bool df_cursor_policy_is_force_visible(DfCursorPolicy* policy, int64_t now_us);
bool df_cursor_policy_should_hide(DfCursorPolicy* policy, int64_t now_us);
uint32_t df_cursor_policy_remaining_ms(DfCursorPolicy* policy, int64_t now_us);

int df_host_run(int argc, char** argv, const DfHostCallbacks* cbs, DfHost** out_host_ptr);
void df_host_set_title(DfHost* host, const char* title, const char* subtitle);
void df_host_set_menu_active(DfHost* host, bool active);
void df_host_toggle_fullscreen(DfHost* host);
void df_host_set_fullscreen(DfHost* host, bool fullscreen);
bool df_host_is_fullscreen(DfHost* host);
void df_host_open_file_dialog(DfHost* host);
void df_host_set_cursor_hidden(DfHost* host, bool hidden);
bool df_host_is_cursor_force_visible(DfHost* host);
bool df_host_set_pointer_lock(DfHost* host, bool locked);
bool df_host_is_pointer_locked(DfHost* host);
void df_host_quit(DfHost* host);
void df_host_get_style(DfHost* host, DfHostStyle* out_style);
void df_host_set_frame_cap_sec(DfHost* host, double min_interval_sec);
bool df_host_make_current(DfHost* host);
void df_host_queue_render(DfHost* host);

#endif
