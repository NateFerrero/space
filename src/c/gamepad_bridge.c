#include "gamepad_bridge.h"

#include <libmanette.h>
#include <linux/input-event-codes.h>
#include <math.h>
#include <string.h>

static ManetteMonitor* g_monitor = NULL;
static DfGamepadState g_state = {0};
static int g_device_count = 0;

static uint32_t map_button_bit(guint16 btn) {
    switch (btn) {
        case BTN_SOUTH:  return DF_GP_A;
        case BTN_EAST:   return DF_GP_B;
        case BTN_WEST:   return DF_GP_X;
        case BTN_NORTH:  return DF_GP_Y;
        case BTN_TL:     return DF_GP_LB;
        case BTN_TR:     return DF_GP_RB;
        case BTN_START:  return DF_GP_START;
        case BTN_SELECT: return DF_GP_SELECT;
        case BTN_DPAD_UP:    return DF_GP_UP;
        case BTN_DPAD_DOWN:  return DF_GP_DOWN;
        case BTN_DPAD_LEFT:  return DF_GP_LEFT;
        case BTN_DPAD_RIGHT: return DF_GP_RIGHT;
        default: return 0;
    }
}

static void on_button_press(ManetteDevice* dev, ManetteEvent* ev, gpointer ud) {
    (void)dev; (void)ud;
    guint16 btn = 0;
    if (manette_event_get_button(ev, &btn)) {
        uint32_t bit = map_button_bit(btn);
        if (bit) {
            if ((g_state.buttons & bit) == 0) g_state.buttons_pressed |= bit;
            g_state.buttons |= bit;
        }
    }
}

static void on_button_release(ManetteDevice* dev, ManetteEvent* ev, gpointer ud) {
    (void)dev; (void)ud;
    guint16 btn = 0;
    if (manette_event_get_button(ev, &btn)) {
        uint32_t bit = map_button_bit(btn);
        g_state.buttons &= ~bit;
    }
}

static void on_axis(ManetteDevice* dev, ManetteEvent* ev, gpointer ud) {
    (void)dev; (void)ud;
    guint16 axis = 0;
    gdouble val = 0.0;
    if (!manette_event_get_absolute(ev, &axis, &val)) return;
    float f = (float)val;
    switch (axis) {
        case ABS_X:  g_state.lx = f; break;
        case ABS_Y:  g_state.ly = f; break;
        case ABS_RX: g_state.rx = f; break;
        case ABS_RY: g_state.ry = f; break;
        case ABS_Z:  g_state.lt = fmaxf(0.0f, fminf(1.0f, (f + 1.0f) * 0.5f)); break;
        case ABS_RZ: g_state.rt = fmaxf(0.0f, fminf(1.0f, (f + 1.0f) * 0.5f)); break;
        default: break;
    }
}

static void on_hat(ManetteDevice* dev, ManetteEvent* ev, gpointer ud) {
    (void)dev; (void)ud;
    guint16 axis = 0;
    gint8 val = 0;
    if (!manette_event_get_hat(ev, &axis, &val)) return;
    if (axis == ABS_HAT0X) {
        uint32_t prev = g_state.buttons;
        g_state.buttons &= ~(DF_GP_LEFT | DF_GP_RIGHT);
        if (val < 0) {
            g_state.buttons |= DF_GP_LEFT;
            if ((prev & DF_GP_LEFT) == 0) g_state.buttons_pressed |= DF_GP_LEFT;
        } else if (val > 0) {
            g_state.buttons |= DF_GP_RIGHT;
            if ((prev & DF_GP_RIGHT) == 0) g_state.buttons_pressed |= DF_GP_RIGHT;
        }
    } else if (axis == ABS_HAT0Y) {
        uint32_t prev = g_state.buttons;
        g_state.buttons &= ~(DF_GP_UP | DF_GP_DOWN);
        if (val < 0) {
            g_state.buttons |= DF_GP_UP;
            if ((prev & DF_GP_UP) == 0) g_state.buttons_pressed |= DF_GP_UP;
        } else if (val > 0) {
            g_state.buttons |= DF_GP_DOWN;
            if ((prev & DF_GP_DOWN) == 0) g_state.buttons_pressed |= DF_GP_DOWN;
        }
    }
}

static void attach_device(ManetteDevice* dev) {
    g_device_count++;
    g_state.connected = true;
    g_signal_connect(dev, "button-press-event", G_CALLBACK(on_button_press), NULL);
    g_signal_connect(dev, "button-release-event", G_CALLBACK(on_button_release), NULL);
    g_signal_connect(dev, "absolute-axis-event", G_CALLBACK(on_axis), NULL);
    g_signal_connect(dev, "hat-axis-event", G_CALLBACK(on_hat), NULL);
}

static void on_connected(ManetteMonitor* mon, ManetteDevice* dev, gpointer ud) {
    (void)mon; (void)ud;
    attach_device(dev);
}

static void on_disconnected(ManetteMonitor* mon, ManetteDevice* dev, gpointer ud) {
    (void)mon; (void)dev; (void)ud;
    if (g_device_count > 0) g_device_count--;
    if (g_device_count == 0) {
        memset(&g_state, 0, sizeof(g_state));
    }
}

void df_gamepad_init(void) {
    if (g_monitor) return;
    memset(&g_state, 0, sizeof(g_state));
    g_device_count = 0;

    g_monitor = manette_monitor_new();
    if (!g_monitor) return;

    g_signal_connect(g_monitor, "device-connected", G_CALLBACK(on_connected), NULL);
    g_signal_connect(g_monitor, "device-disconnected", G_CALLBACK(on_disconnected), NULL);

    ManetteMonitorIter* iter = manette_monitor_iterate(g_monitor);
    if (iter) {
        ManetteDevice* dev = NULL;
        while (manette_monitor_iter_next(iter, &dev)) {
            if (dev) attach_device(dev);
        }
        manette_monitor_iter_free(iter);
    }
}

void df_gamepad_shutdown(void) {
    if (g_monitor) {
        g_object_unref(g_monitor);
        g_monitor = NULL;
    }
    memset(&g_state, 0, sizeof(g_state));
    g_device_count = 0;
}

void df_gamepad_poll(DfGamepadState* out) {
    if (!out) return;
    *out = g_state;
    g_state.buttons_pressed = 0;
}
