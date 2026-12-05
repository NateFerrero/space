#include "gtk_bridge.h"

#include <adwaita.h>
#include <epoxy/gl.h>
#include <gdk/wayland/gdkwayland.h>
#include <gtk/gtk.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <wayland-client.h>

#include "wayland/pointer-constraints-unstable-v1-client-protocol.h"
#include "wayland/relative-pointer-unstable-v1-client-protocol.h"

struct DfHost {
    AdwApplication* app;
    AdwApplicationWindow* window;
    AdwToolbarView* toolbar_view;
    AdwHeaderBar* header_bar;
    AdwWindowTitle* window_title;
    GtkToggleButton* menu_button;
    GtkButton* fullscreen_button;
    GtkOverlay* overlay;
    GtkRevealer* fs_exit_revealer;
    GtkButton* fs_exit_button;
    GtkRevealer* fs_menu_revealer;
    GtkToggleButton* fs_menu_button;
    GtkGLArea* gl_area;
    GSettings* iface_settings;

    struct wl_registry* wl_reg;
    struct zwp_pointer_constraints_v1* wl_constraints;
    struct zwp_relative_pointer_manager_v1* wl_rel_mgr;
    struct wl_pointer* wl_ptr;
    struct zwp_locked_pointer_v1* wl_locked_ptr;
    struct zwp_relative_pointer_v1* wl_rel_ptr;
    bool wl_probed;
    bool pointer_locked;

    DfHostCallbacks cbs;
    bool realized;
    bool is_fullscreen;
    bool top_bar_hover_revealed;
    bool fs_menu_hover_revealed;
    bool pointer_in_header_bar;
    bool pointer_in_fs_exit;
    bool pointer_in_fs_menu;
    bool pointer_y_in_titlebar;
    bool suppress_menu_signal;
    double last_mouse_x;
    double last_mouse_y;
    double frame_cap_sec;
    gint64 last_tick_us;
    guint chrome_idle_id;
    guint cursor_reveal_timer_id;
    DfCursorPolicy cursor_policy;
    GdkCursor* cursor_none;
    GdkCursor* cursor_default;
    bool cursor_state_initialized;
    bool cursor_hidden;
    char* pending_open_path;
};

static void ensure_cursors(DfHost* h) {
    if (!h->cursor_none) {
        h->cursor_none = gdk_cursor_new_from_name("none", NULL);
    }
    if (!h->cursor_default) {
        h->cursor_default = gdk_cursor_new_from_name("default", NULL);
    }
}

static void update_over_titlebar(DfHost* h) {
    if (!h) return;
    bool over = h->pointer_in_header_bar || h->pointer_in_fs_exit || h->pointer_in_fs_menu || h->pointer_y_in_titlebar;
    df_cursor_policy_set_over_titlebar(&h->cursor_policy, over);
}

static void sync_cursor_visibility_ex(DfHost* h, bool force_device) {
    if (!h || !h->window) return;
    ensure_cursors(h);

    gint64 now_us = g_get_monotonic_time();
    bool focused = gtk_window_is_active(GTK_WINDOW(h->window)) != FALSE;
    df_cursor_policy_set_window_focused(&h->cursor_policy, focused, now_us);
    update_over_titlebar(h);
    bool hide = df_cursor_policy_should_hide(&h->cursor_policy, now_us);

    bool state_changed = (!h->cursor_state_initialized || h->cursor_hidden != hide);
    h->cursor_state_initialized = true;
    h->cursor_hidden = hide;

    if (state_changed) {
        GdkCursor* widget_cursor = hide ? h->cursor_none : NULL;
        gtk_widget_set_cursor(GTK_WIDGET(h->window), widget_cursor);
        if (h->toolbar_view) gtk_widget_set_cursor(GTK_WIDGET(h->toolbar_view), widget_cursor);
        // Never hide the cursor over the title bar or fullscreen hover controls.
        if (h->header_bar)        gtk_widget_set_cursor(GTK_WIDGET(h->header_bar), NULL);
        if (h->menu_button)       gtk_widget_set_cursor(GTK_WIDGET(h->menu_button), NULL);
        if (h->fullscreen_button) gtk_widget_set_cursor(GTK_WIDGET(h->fullscreen_button), NULL);
        if (h->fs_exit_button)    gtk_widget_set_cursor(GTK_WIDGET(h->fs_exit_button), NULL);
        if (h->fs_menu_button)    gtk_widget_set_cursor(GTK_WIDGET(h->fs_menu_button), NULL);
        if (h->gl_area)           gtk_widget_set_cursor(GTK_WIDGET(h->gl_area), widget_cursor);
    }

    GdkSurface* gsurf = gtk_native_get_surface(GTK_NATIVE(h->window));
    GdkDisplay* disp = gtk_widget_get_display(GTK_WIDGET(h->window));
    bool need_flush = state_changed;

    if (gsurf && !gdk_surface_is_destroyed(gsurf)) {
        if (state_changed || force_device) {
            gdk_surface_set_cursor(gsurf, hide ? h->cursor_none : NULL);
        }
        GdkSeat* gseat = disp ? gdk_display_get_default_seat(disp) : NULL;
        GdkDevice* ptr = gseat ? gdk_seat_get_pointer(gseat) : NULL;
        if (ptr) {
            GdkCursor* cur = gdk_surface_get_device_cursor(gsurf, ptr);
            if (hide) {
                if (state_changed || force_device || cur != h->cursor_none) {
                    gdk_surface_set_device_cursor(gsurf, ptr, h->cursor_none);
                    need_flush = true;
                }
            } else {
                bool cur_is_none = (cur == h->cursor_none) ||
                    (cur != NULL && g_strcmp0(gdk_cursor_get_name(cur), "none") == 0);
                if (state_changed || force_device || cur_is_none) {
                    gdk_surface_set_device_cursor(gsurf, ptr, h->cursor_default);
                    need_flush = true;
                }
            }
        }
    }

    if (need_flush && disp && !gdk_display_is_closed(disp)) {
        gdk_display_flush(disp);
    }
}

static gboolean on_cursor_reveal_timeout(gpointer user_data) {
    DfHost* h = (DfHost*)user_data;
    h->cursor_reveal_timer_id = 0;

    gint64 now_us = g_get_monotonic_time();
    uint32_t rem_ms = df_cursor_policy_remaining_ms(&h->cursor_policy, now_us);
    if (rem_ms > 0) {
        h->cursor_reveal_timer_id = g_timeout_add(rem_ms, on_cursor_reveal_timeout, h);
        return G_SOURCE_REMOVE;
    }

    sync_cursor_visibility_ex(h, true);
    return G_SOURCE_REMOVE;
}

static void trigger_esc_cursor_reveal(DfHost* h) {
    if (!h) return;
    gint64 now_us = g_get_monotonic_time();
    df_cursor_policy_on_escape(&h->cursor_policy, now_us);

    if (h->cursor_reveal_timer_id != 0) {
        g_source_remove(h->cursor_reveal_timer_id);
        h->cursor_reveal_timer_id = 0;
    }
    uint32_t rem_ms = df_cursor_policy_remaining_ms(&h->cursor_policy, now_us);
    if (rem_ms > 0) {
        h->cursor_reveal_timer_id = g_timeout_add(rem_ms, on_cursor_reveal_timeout, h);
    }

    sync_cursor_visibility_ex(h, true);
}

static void wl_reg_global(void* data, struct wl_registry* reg, uint32_t name, const char* iface, uint32_t version) {
    DfHost* h = (DfHost*)data;
    if (strcmp(iface, zwp_pointer_constraints_v1_interface.name) == 0) {
        h->wl_constraints = wl_registry_bind(reg, name, &zwp_pointer_constraints_v1_interface, 1);
    } else if (strcmp(iface, zwp_relative_pointer_manager_v1_interface.name) == 0) {
        h->wl_rel_mgr = wl_registry_bind(reg, name, &zwp_relative_pointer_manager_v1_interface, 1);
    }
    (void)version;
}

static void wl_reg_remove(void* data, struct wl_registry* reg, uint32_t name) {
    (void)data; (void)reg; (void)name;
}

static const struct wl_registry_listener k_wl_reg_listener = {
    .global = wl_reg_global,
    .global_remove = wl_reg_remove,
};

static void wl_rel_motion(
    void* data,
    struct zwp_relative_pointer_v1* rp,
    uint32_t utime_hi,
    uint32_t utime_lo,
    wl_fixed_t dx,
    wl_fixed_t dy,
    wl_fixed_t dx_unaccel,
    wl_fixed_t dy_unaccel
) {
    (void)rp; (void)utime_hi; (void)utime_lo; (void)dx; (void)dy;
    DfHost* h = (DfHost*)data;
    if (!h->pointer_locked || !h->cbs.on_event) return;
    DfEvent ev = {
        .kind = DF_EV_REL_MOUSE_MOVE,
        .x = wl_fixed_to_double(dx_unaccel),
        .y = wl_fixed_to_double(dy_unaccel),
    };
    h->cbs.on_event(h->cbs.user_data, &ev);
}

static const struct zwp_relative_pointer_v1_listener k_wl_rel_listener = {
    .relative_motion = wl_rel_motion,
};

static void wl_locked_cb(void* data, struct zwp_locked_pointer_v1* lp) {
    (void)data; (void)lp;
}

static void wl_unlocked_cb(void* data, struct zwp_locked_pointer_v1* lp) {
    (void)lp;
    DfHost* h = (DfHost*)data;
    if (h->pointer_locked) {
        df_host_set_pointer_lock(h, false);
    }
}

static const struct zwp_locked_pointer_v1_listener k_wl_locked_listener = {
    .locked = wl_locked_cb,
    .unlocked = wl_unlocked_cb,
};

static void probe_wayland_lock(DfHost* h) {
    if (h->wl_probed || !h->window) return;
    h->wl_probed = true;
    GdkDisplay* disp = gtk_widget_get_display(GTK_WIDGET(h->window));
    if (!disp || !GDK_IS_WAYLAND_DISPLAY(disp)) return;
    struct wl_display* wld = gdk_wayland_display_get_wl_display(disp);
    if (!wld) return;
    h->wl_reg = wl_display_get_registry(wld);
    if (!h->wl_reg) return;
    wl_registry_add_listener(h->wl_reg, &k_wl_reg_listener, h);
    wl_display_roundtrip(wld);
}

static void on_window_active_notify(GObject* obj, GParamSpec* pspec, gpointer user_data) {
    (void)pspec;
    DfHost* h = (DfHost*)user_data;
    if (!gtk_window_is_active(GTK_WINDOW(obj)) && h->pointer_locked) {
        df_host_set_pointer_lock(h, false);
    }
    sync_cursor_visibility_ex(h, true);
}

static void on_window_map(GtkWidget* widget, gpointer user_data) {
    (void)widget;
    DfHost* h = (DfHost*)user_data;
    sync_cursor_visibility_ex(h, true);
}

static void on_window_destroy(GtkWidget* widget, gpointer user_data) {
    (void)widget;
    DfHost* h = (DfHost*)user_data;
    if (h->chrome_idle_id != 0) {
        g_source_remove(h->chrome_idle_id);
        h->chrome_idle_id = 0;
    }
    if (h->cursor_reveal_timer_id != 0) {
        g_source_remove(h->cursor_reveal_timer_id);
        h->cursor_reveal_timer_id = 0;
    }
    if (h->pointer_locked) {
        if (h->wl_rel_ptr) { zwp_relative_pointer_v1_destroy(h->wl_rel_ptr); h->wl_rel_ptr = NULL; }
        if (h->wl_locked_ptr) { zwp_locked_pointer_v1_destroy(h->wl_locked_ptr); h->wl_locked_ptr = NULL; }
        if (h->wl_ptr) { wl_pointer_destroy(h->wl_ptr); h->wl_ptr = NULL; }
        h->pointer_locked = false;
    }
    h->window = NULL;
    h->toolbar_view = NULL;
    h->header_bar = NULL;
    h->menu_button = NULL;
    h->fullscreen_button = NULL;
    h->overlay = NULL;
    h->fs_exit_revealer = NULL;
    h->fs_exit_button = NULL;
    h->fs_menu_revealer = NULL;
    h->fs_menu_button = NULL;
    h->gl_area = NULL;
    h->pointer_in_header_bar = false;
    h->pointer_in_fs_exit = false;
    h->pointer_in_fs_menu = false;
    h->pointer_y_in_titlebar = false;
    h->fs_menu_hover_revealed = false;
    h->cursor_state_initialized = false;
}

static bool is_window_y_in_titlebar(DfHost* h, double y) {
    if (!h || h->is_fullscreen || !h->header_bar) return false;
    if (!gtk_widget_get_visible(GTK_WIDGET(h->header_bar))) return false;
    int hh = gtk_widget_get_height(GTK_WIDGET(h->header_bar));
    return (hh > 0 && y >= 0.0 && y <= (double)hh);
}

static void on_window_pointer_enter(GtkEventControllerMotion* ctrl, double x, double y, gpointer user_data) {
    (void)ctrl;
    (void)x;
    DfHost* h = (DfHost*)user_data;
    h->pointer_y_in_titlebar = is_window_y_in_titlebar(h, y);
    sync_cursor_visibility_ex(h, true);
}

static void on_window_pointer_motion(GtkEventControllerMotion* ctrl, double x, double y, gpointer user_data) {
    (void)ctrl;
    (void)x;
    DfHost* h = (DfHost*)user_data;
    bool prev = h->pointer_y_in_titlebar;
    h->pointer_y_in_titlebar = is_window_y_in_titlebar(h, y);
    sync_cursor_visibility_ex(h, prev != h->pointer_y_in_titlebar);
}

static void on_window_pointer_leave(GtkEventControllerMotion* ctrl, gpointer user_data) {
    (void)ctrl;
    DfHost* h = (DfHost*)user_data;
    h->pointer_y_in_titlebar = false;
    h->pointer_in_header_bar = false;
    h->pointer_in_fs_exit = false;
    h->pointer_in_fs_menu = false;
    sync_cursor_visibility_ex(h, true);
}

static void on_header_bar_enter(GtkEventControllerMotion* ctrl, double x, double y, gpointer user_data) {
    (void)ctrl;
    (void)x;
    (void)y;
    DfHost* h = (DfHost*)user_data;
    h->pointer_in_header_bar = true;
    sync_cursor_visibility_ex(h, true);
}

static void on_header_bar_leave(GtkEventControllerMotion* ctrl, gpointer user_data) {
    (void)ctrl;
    DfHost* h = (DfHost*)user_data;
    h->pointer_in_header_bar = false;
    sync_cursor_visibility_ex(h, true);
}

static void update_fullscreen_chrome(DfHost* h);

static void on_fs_exit_enter(GtkEventControllerMotion* ctrl, double x, double y, gpointer user_data) {
    (void)ctrl;
    (void)x;
    (void)y;
    DfHost* h = (DfHost*)user_data;
    h->pointer_in_fs_exit = true;
    sync_cursor_visibility_ex(h, true);
}

static void on_fs_exit_leave(GtkEventControllerMotion* ctrl, gpointer user_data) {
    (void)ctrl;
    DfHost* h = (DfHost*)user_data;
    h->pointer_in_fs_exit = false;
    if (h->is_fullscreen) {
        double w = h->gl_area ? (double)gtk_widget_get_width(GTK_WIDGET(h->gl_area)) : 0.0;
        bool in_mid = (h->last_mouse_y <= 88.0 && fabs(h->last_mouse_x - w * 0.5) <= 130.0);
        if (!in_mid) {
            h->top_bar_hover_revealed = false;
            update_fullscreen_chrome(h);
        }
    }
    sync_cursor_visibility_ex(h, true);
}

static void on_fs_menu_enter(GtkEventControllerMotion* ctrl, double x, double y, gpointer user_data) {
    (void)ctrl;
    (void)x;
    (void)y;
    DfHost* h = (DfHost*)user_data;
    h->pointer_in_fs_menu = true;
    sync_cursor_visibility_ex(h, true);
}

static void on_fs_menu_leave(GtkEventControllerMotion* ctrl, gpointer user_data) {
    (void)ctrl;
    DfHost* h = (DfHost*)user_data;
    h->pointer_in_fs_menu = false;
    if (h->is_fullscreen) {
        bool in_left = (h->last_mouse_y <= 88.0 && h->last_mouse_x <= 130.0);
        if (!in_left) {
            h->fs_menu_hover_revealed = false;
            update_fullscreen_chrome(h);
        }
    }
    sync_cursor_visibility_ex(h, true);
}

static uint32_t translate_mods(GdkModifierType state) {
    uint32_t m = 0;
    if (state & GDK_SHIFT_MASK)   m |= DF_MOD_SHIFT;
    if (state & GDK_CONTROL_MASK) m |= DF_MOD_CTRL;
    if (state & GDK_ALT_MASK)     m |= DF_MOD_ALT;
    if (state & GDK_SUPER_MASK)   m |= DF_MOD_SUPER;
    return m;
}

static DfKey translate_keyval(guint kv) {
    switch (kv) {
        case GDK_KEY_Escape:    return DF_KEY_ESCAPE;
        case GDK_KEY_Tab:
        case GDK_KEY_ISO_Left_Tab: return DF_KEY_TAB;
        case GDK_KEY_Return:
        case GDK_KEY_KP_Enter:  return DF_KEY_ENTER;
        case GDK_KEY_space:     return DF_KEY_SPACE;
        case GDK_KEY_BackSpace: return DF_KEY_BACKSPACE;
        case GDK_KEY_Left:      return DF_KEY_LEFT;
        case GDK_KEY_Right:     return DF_KEY_RIGHT;
        case GDK_KEY_Up:        return DF_KEY_UP;
        case GDK_KEY_Down:      return DF_KEY_DOWN;
        case GDK_KEY_Home:      return DF_KEY_HOME;
        case GDK_KEY_End:       return DF_KEY_END;
        case GDK_KEY_F1:        return DF_KEY_F1;
        case GDK_KEY_F2:        return DF_KEY_F2;
        case GDK_KEY_F3:        return DF_KEY_F3;
        case GDK_KEY_F4:        return DF_KEY_F4;
        case GDK_KEY_F11:       return DF_KEY_F11;
        case GDK_KEY_F12:       return DF_KEY_F12;
        case GDK_KEY_comma:     return DF_KEY_COMMA;
        case GDK_KEY_period:    return DF_KEY_PERIOD;
        case GDK_KEY_slash:
        case GDK_KEY_question:  return DF_KEY_SLASH;
        case GDK_KEY_minus:
        case GDK_KEY_KP_Subtract: return DF_KEY_MINUS;
        case GDK_KEY_equal:
        case GDK_KEY_plus:
        case GDK_KEY_KP_Add:    return DF_KEY_EQUAL;
        case GDK_KEY_0: case GDK_KEY_KP_0: return DF_KEY_0;
        case GDK_KEY_1: case GDK_KEY_KP_1: return DF_KEY_1;
        case GDK_KEY_2: case GDK_KEY_KP_2: return DF_KEY_2;
        case GDK_KEY_3: case GDK_KEY_KP_3: return DF_KEY_3;
        case GDK_KEY_4: case GDK_KEY_KP_4: return DF_KEY_4;
        case GDK_KEY_5: case GDK_KEY_KP_5: return DF_KEY_5;
        case GDK_KEY_6: case GDK_KEY_KP_6: return DF_KEY_6;
        case GDK_KEY_7: case GDK_KEY_KP_7: return DF_KEY_7;
        case GDK_KEY_8: case GDK_KEY_KP_8: return DF_KEY_8;
        case GDK_KEY_9: case GDK_KEY_KP_9: return DF_KEY_9;
        default: break;
    }
    guint lower = gdk_keyval_to_lower(kv);
    if (lower >= GDK_KEY_a && lower <= GDK_KEY_z) {
        return (DfKey)(DF_KEY_A + (lower - GDK_KEY_a));
    }
    return DF_KEY_UNKNOWN;
}

static void read_host_style(DfHost* h, DfHostStyle* out) {
    AdwStyleManager* sm = adw_style_manager_get_default();
    out->is_dark = adw_style_manager_get_dark(sm);
    GdkRGBA* rgba = adw_style_manager_get_accent_color_rgba(sm);
    if (rgba) {
        out->accent_r = rgba->red;
        out->accent_g = rgba->green;
        out->accent_b = rgba->blue;
        out->accent_a = rgba->alpha;
        gdk_rgba_free(rgba);
    } else {
        out->accent_r = 0.89f;
        out->accent_g = 0.58f;
        out->accent_b = 0.22f;
        out->accent_a = 1.0f;
    }
    out->text_scale = 1.0f;
    if (h->iface_settings) {
        double ts = g_settings_get_double(h->iface_settings, "text-scaling-factor");
        if (ts >= 0.5 && ts <= 3.0) {
            out->text_scale = (float)ts;
        }
    }
}

static void emit_style(DfHost* h) {
    if (!h->cbs.on_style_changed) return;
    DfHostStyle st;
    read_host_style(h, &st);
    h->cbs.on_style_changed(h->cbs.user_data, &st);
}

static void on_style_notify(GObject* obj, GParamSpec* pspec, gpointer user_data) {
    (void)obj;
    (void)pspec;
    emit_style((DfHost*)user_data);
}

static void on_text_scale_changed(GSettings* s, gchar* key, gpointer user_data) {
    (void)s;
    (void)key;
    emit_style((DfHost*)user_data);
}

static void on_menu_toggled(GtkToggleButton* btn, gpointer user_data) {
    DfHost* h = (DfHost*)user_data;
    if (h->suppress_menu_signal) return;
    if (h->cbs.on_event) {
        DfEvent ev = {
            .kind = DF_EV_MENU_TOGGLE,
            .key = gtk_toggle_button_get_active(btn) ? 1 : 0,
        };
        h->cbs.on_event(h->cbs.user_data, &ev);
    }
}

static void on_fullscreen_button_clicked(GtkButton* btn, gpointer user_data) {
    (void)btn;
    DfHost* h = (DfHost*)user_data;
    df_host_set_fullscreen(h, true);
}

static void on_fs_exit_button_clicked(GtkButton* btn, gpointer user_data) {
    (void)btn;
    DfHost* h = (DfHost*)user_data;
    df_host_set_fullscreen(h, false);
}

static void update_fullscreen_chrome(DfHost* h) {
    if (!h || !h->toolbar_view) return;
    if (!gtk_widget_get_mapped(GTK_WIDGET(h->toolbar_view))) return;
    // In fullscreen, keep the window titlebar hidden and only reveal the centered circle-X exit button.
    gboolean want_extend = h->is_fullscreen ? TRUE : FALSE;
    gboolean want_reveal_bar = h->is_fullscreen ? FALSE : TRUE;
    if (!h->is_fullscreen) {
        h->top_bar_hover_revealed = false;
        h->fs_menu_hover_revealed = false;
        h->pointer_in_fs_exit = false;
        h->pointer_in_fs_menu = false;
    }

    bool changed = false;
    if (adw_toolbar_view_get_extend_content_to_top_edge(h->toolbar_view) != want_extend) {
        adw_toolbar_view_set_extend_content_to_top_edge(h->toolbar_view, want_extend);
        changed = true;
    }
    if (adw_toolbar_view_get_reveal_top_bars(h->toolbar_view) != want_reveal_bar) {
        adw_toolbar_view_set_reveal_top_bars(h->toolbar_view, want_reveal_bar);
        changed = true;
    }
    if (h->fs_exit_revealer) {
        gboolean want_exit_btn = (h->is_fullscreen && (h->top_bar_hover_revealed || h->pointer_in_fs_exit)) ? TRUE : FALSE;
        gtk_revealer_set_reveal_child(h->fs_exit_revealer, want_exit_btn);
    }
    if (h->fs_menu_revealer) {
        gboolean want_menu_btn = (h->is_fullscreen && (h->fs_menu_hover_revealed || h->pointer_in_fs_menu)) ? TRUE : FALSE;
        gtk_revealer_set_reveal_child(h->fs_menu_revealer, want_menu_btn);
    }
    if (changed) {
        gtk_widget_queue_allocate(GTK_WIDGET(h->toolbar_view));
    }
    sync_cursor_visibility_ex(h, false);
}

static gboolean on_fullscreen_chrome_idle(gpointer user_data) {
    DfHost* h = (DfHost*)user_data;
    h->chrome_idle_id = 0;
    update_fullscreen_chrome(h);
    return G_SOURCE_REMOVE;
}

static void on_fullscreened_notify(GObject* obj, GParamSpec* pspec, gpointer user_data) {
    (void)pspec;
    DfHost* h = (DfHost*)user_data;
    h->is_fullscreen = gtk_window_is_fullscreen(GTK_WINDOW(obj));
    if (!h->is_fullscreen) h->top_bar_hover_revealed = false;
    if (h->chrome_idle_id == 0) {
        h->chrome_idle_id = g_idle_add(on_fullscreen_chrome_idle, h);
    }
    if (h->cbs.on_event) {
        DfEvent ev = {
            .kind = DF_EV_FULLSCREEN_CHANGED,
            .key = h->is_fullscreen ? 1 : 0,
        };
        h->cbs.on_event(h->cbs.user_data, &ev);
    }
}

static gboolean on_key_pressed(
    GtkEventControllerKey* ctrl,
    guint keyval,
    guint keycode,
    GdkModifierType state,
    gpointer user_data
) {
    (void)ctrl;
    (void)keycode;
    DfHost* h = (DfHost*)user_data;
    DfKey k = translate_keyval(keyval);
    uint32_t mods = translate_mods(state);

    if (k == DF_KEY_ESCAPE) {
        trigger_esc_cursor_reveal(h);
        if (h->cbs.on_event) {
            DfEvent ev = {
                .kind = DF_EV_KEY_DOWN,
                .key = (int32_t)k,
                .mods = mods,
                .unicode = gdk_keyval_to_unicode(keyval),
            };
            h->cbs.on_event(h->cbs.user_data, &ev);
        }
        if (h->pointer_locked) {
            df_host_set_pointer_lock(h, false);
        }
        sync_cursor_visibility_ex(h, true);
        return TRUE;
    }

    if (k == DF_KEY_F11) {
        df_host_toggle_fullscreen(h);
        return TRUE;
    }

    if (h->cbs.on_event) {
        DfEvent ev = {
            .kind = DF_EV_KEY_DOWN,
            .key = (int32_t)k,
            .mods = mods,
            .unicode = gdk_keyval_to_unicode(keyval),
        };
        h->cbs.on_event(h->cbs.user_data, &ev);
    }
    return TRUE;
}

static void on_key_released(
    GtkEventControllerKey* ctrl,
    guint keyval,
    guint keycode,
    GdkModifierType state,
    gpointer user_data
) {
    (void)ctrl;
    (void)keycode;
    DfHost* h = (DfHost*)user_data;
    if (h->cbs.on_event) {
        DfEvent ev = {
            .kind = DF_EV_KEY_UP,
            .key = (int32_t)translate_keyval(keyval),
            .mods = translate_mods(state),
            .unicode = gdk_keyval_to_unicode(keyval),
        };
        h->cbs.on_event(h->cbs.user_data, &ev);
    }
}

static void on_motion(GtkEventControllerMotion* ctrl, double x, double y, gpointer user_data) {
    DfHost* h = (DfHost*)user_data;
    h->last_mouse_x = x;
    h->last_mouse_y = y;

    if (h->is_fullscreen) {
        double w = h->gl_area ? (double)gtk_widget_get_width(GTK_WIDGET(h->gl_area)) : 0.0;
        bool near_top_mid = (y <= 22.0 && fabs(x - w * 0.5) <= 110.0);
        bool keep_top_mid = (y <= 88.0 && fabs(x - w * 0.5) <= 130.0);
        bool near_top_left = (y <= 22.0 && x <= 110.0);
        bool keep_top_left = (y <= 88.0 && x <= 130.0);

        bool chrome_dirty = false;
        if (!h->top_bar_hover_revealed && near_top_mid) {
            h->top_bar_hover_revealed = true;
            chrome_dirty = true;
        } else if (h->top_bar_hover_revealed && !keep_top_mid && !h->pointer_in_fs_exit) {
            h->top_bar_hover_revealed = false;
            chrome_dirty = true;
        }
        if (!h->fs_menu_hover_revealed && near_top_left) {
            h->fs_menu_hover_revealed = true;
            chrome_dirty = true;
        } else if (h->fs_menu_hover_revealed && !keep_top_left && !h->pointer_in_fs_menu) {
            h->fs_menu_hover_revealed = false;
            chrome_dirty = true;
        }
        if (chrome_dirty) {
            update_fullscreen_chrome(h);
        }
    } else if (h->pointer_y_in_titlebar || h->pointer_in_header_bar) {
        h->pointer_y_in_titlebar = false;
        h->pointer_in_header_bar = false;
        sync_cursor_visibility_ex(h, true);
    }

    if (h->cbs.on_event) {
        GdkModifierType state = gtk_event_controller_get_current_event_state(GTK_EVENT_CONTROLLER(ctrl));
        DfEvent ev = {
            .kind = DF_EV_MOUSE_MOVE,
            .mods = translate_mods(state),
            .x = x,
            .y = y,
        };
        h->cbs.on_event(h->cbs.user_data, &ev);
    }
}

static void on_motion_leave(GtkEventControllerMotion* ctrl, gpointer user_data) {
    (void)ctrl;
    DfHost* h = (DfHost*)user_data;
    if (h->cbs.on_event) {
        DfEvent ev = { .kind = DF_EV_POINTER_LEAVE };
        h->cbs.on_event(h->cbs.user_data, &ev);
    }
}

static void on_mouse_pressed(GtkGestureClick* gesture, int n_press, double x, double y, gpointer user_data) {
    (void)n_press;
    DfHost* h = (DfHost*)user_data;
    guint btn = gtk_gesture_single_get_current_button(GTK_GESTURE_SINGLE(gesture));
    GdkModifierType state = gtk_event_controller_get_current_event_state(GTK_EVENT_CONTROLLER(gesture));
    if (h->cbs.on_event) {
        DfEvent ev = {
            .kind = DF_EV_MOUSE_DOWN,
            .key = (int32_t)btn,
            .mods = translate_mods(state),
            .x = x,
            .y = y,
        };
        h->cbs.on_event(h->cbs.user_data, &ev);
    }
}

static void on_mouse_released(GtkGestureClick* gesture, int n_press, double x, double y, gpointer user_data) {
    (void)n_press;
    DfHost* h = (DfHost*)user_data;
    guint btn = gtk_gesture_single_get_current_button(GTK_GESTURE_SINGLE(gesture));
    GdkModifierType state = gtk_event_controller_get_current_event_state(GTK_EVENT_CONTROLLER(gesture));
    if (h->cbs.on_event) {
        DfEvent ev = {
            .kind = DF_EV_MOUSE_UP,
            .key = (int32_t)btn,
            .mods = translate_mods(state),
            .x = x,
            .y = y,
        };
        h->cbs.on_event(h->cbs.user_data, &ev);
    }
}

static gboolean on_scroll(GtkEventControllerScroll* ctrl, double dx, double dy, gpointer user_data) {
    DfHost* h = (DfHost*)user_data;
    if (h->cbs.on_event) {
        GdkModifierType state = gtk_event_controller_get_current_event_state(GTK_EVENT_CONTROLLER(ctrl));
        DfEvent ev = {
            .kind = DF_EV_SCROLL,
            .mods = translate_mods(state),
            .x = dx,
            .y = dy,
        };
        h->cbs.on_event(h->cbs.user_data, &ev);
    }
    return TRUE;
}

static void dispatch_open_file(DfHost* h, char* owned_path) {
    if (!h || !owned_path) return;
    if (h->realized && h->gl_area) {
        if (df_host_make_current(h) && h->cbs.on_open_file) {
            h->cbs.on_open_file(h->cbs.user_data, owned_path);
            df_host_queue_render(h);
        }
        g_free(owned_path);
    } else {
        g_free(h->pending_open_path);
        h->pending_open_path = owned_path;
    }
}

static gboolean on_drop(GtkDropTarget* target, const GValue* value, double x, double y, gpointer user_data) {
    (void)target;
    (void)x;
    (void)y;
    DfHost* h = (DfHost*)user_data;
    if (G_VALUE_HOLDS(value, G_TYPE_FILE)) {
        GFile* file = g_value_get_object(value);
        if (file) {
            char* path = g_file_get_path(file);
            if (path) {
                dispatch_open_file(h, path);
                return TRUE;
            }
        }
    }
    return FALSE;
}

static void on_gl_realize(GtkWidget* widget, gpointer user_data) {
    DfHost* h = (DfHost*)user_data;
    GtkGLArea* area = GTK_GL_AREA(widget);
    gtk_gl_area_make_current(area);
    GError* err = gtk_gl_area_get_error(area);
    if (err != NULL) {
        fprintf(stderr, "space: GtkGLArea error: %s\n", err->message);
        return;
    }
    h->realized = true;
    sync_cursor_visibility_ex(h, true);
    emit_style(h);
    gtk_gl_area_make_current(area);
    if (h->cbs.on_realize) {
        h->cbs.on_realize(h->cbs.user_data);
    }
    if (h->pending_open_path) {
        char* pending = h->pending_open_path;
        h->pending_open_path = NULL;
        gtk_gl_area_make_current(area);
        if (h->cbs.on_open_file) {
            h->cbs.on_open_file(h->cbs.user_data, pending);
        }
        g_free(pending);
    }
}

static void on_gl_unrealize(GtkWidget* widget, gpointer user_data) {
    DfHost* h = (DfHost*)user_data;
    GtkGLArea* area = GTK_GL_AREA(widget);
    gtk_gl_area_make_current(area);
    if (gtk_gl_area_get_error(area) == NULL && h->realized) {
        if (h->cbs.on_unrealize) {
            h->cbs.on_unrealize(h->cbs.user_data);
        }
    }
    h->realized = false;
}

static gboolean on_gl_render(GtkGLArea* area, GdkGLContext* ctx, gpointer user_data) {
    (void)ctx;
    DfHost* h = (DfHost*)user_data;
    if (!h->realized || !h->cbs.on_render) return TRUE;

    GLint fbo = 0;
    glGetIntegerv(GL_FRAMEBUFFER_BINDING, &fbo);
    GLint vp[4] = {0, 0, 0, 0};
    glGetIntegerv(GL_VIEWPORT, vp);

    int logical_w = gtk_widget_get_width(GTK_WIDGET(area));
    int logical_h = gtk_widget_get_height(GTK_WIDGET(area));
    if (logical_w < 1) logical_w = 1;
    if (logical_h < 1) logical_h = 1;

    int fb_w = vp[2] > 0 ? vp[2] : logical_w * gtk_widget_get_scale_factor(GTK_WIDGET(area));
    int fb_h = vp[3] > 0 ? vp[3] : logical_h * gtk_widget_get_scale_factor(GTK_WIDGET(area));

    float scale = (float)fb_w / (float)logical_w;
    if (scale < 0.5f) scale = 1.0f;

    GdkFrameClock* clock = gtk_widget_get_frame_clock(GTK_WIDGET(area));
    double frame_sec = clock ? ((double)gdk_frame_clock_get_frame_time(clock) / 1000000.0) : 0.0;

    DfFrameInfo info = {
        .gl_fbo = (uint32_t)fbo,
        .fb_width = fb_w,
        .fb_height = fb_h,
        .logical_width = (float)logical_w,
        .logical_height = (float)logical_h,
        .dpi_scale = scale,
        .frame_time_sec = frame_sec,
    };
    h->cbs.on_render(h->cbs.user_data, &info);
    return TRUE;
}

static gboolean on_tick(GtkWidget* widget, GdkFrameClock* clock, gpointer user_data) {
    DfHost* h = (DfHost*)user_data;
    if (h) {
        sync_cursor_visibility_ex(h, false);
    }
    if (!gtk_widget_get_mapped(widget) || gtk_widget_get_width(widget) <= 0 || gtk_widget_get_height(widget) <= 0) {
        return G_SOURCE_CONTINUE;
    }
    if (h && h->frame_cap_sec > 0.001 && clock) {
        gint64 now_us = gdk_frame_clock_get_frame_time(clock);
        if (h->last_tick_us > 0) {
            double elapsed = (double)(now_us - h->last_tick_us) / 1000000.0;
            if (elapsed + 0.0015 < h->frame_cap_sec) {
                return G_SOURCE_CONTINUE;
            }
        }
        h->last_tick_us = now_us;
    }
    gtk_gl_area_queue_render(GTK_GL_AREA(widget));
    return G_SOURCE_CONTINUE;
}

static void ensure_window(DfHost* h) {
    if (h->window) {
        gtk_window_present(GTK_WINDOW(h->window));
        return;
    }

    h->window = ADW_APPLICATION_WINDOW(adw_application_window_new(GTK_APPLICATION(h->app)));
    gtk_window_set_default_size(GTK_WINDOW(h->window), 1360, 840);
    gtk_window_set_title(GTK_WINDOW(h->window), "Space Workstation");

    h->toolbar_view = ADW_TOOLBAR_VIEW(adw_toolbar_view_new());
    adw_toolbar_view_set_top_bar_style(h->toolbar_view, ADW_TOOLBAR_FLAT);

    h->header_bar = ADW_HEADER_BAR(adw_header_bar_new());
    h->window_title = ADW_WINDOW_TITLE(adw_window_title_new("Space", "3D Workstation"));
    adw_header_bar_set_title_widget(h->header_bar, GTK_WIDGET(h->window_title));

    h->menu_button = GTK_TOGGLE_BUTTON(gtk_toggle_button_new());
    gtk_button_set_icon_name(GTK_BUTTON(h->menu_button), "open-menu-symbolic");
    gtk_widget_set_tooltip_text(GTK_WIDGET(h->menu_button), "Toggle Workspace Panel (Esc)");
    gtk_widget_set_focusable(GTK_WIDGET(h->menu_button), FALSE);
    g_signal_connect(h->menu_button, "toggled", G_CALLBACK(on_menu_toggled), h);
    adw_header_bar_pack_start(h->header_bar, GTK_WIDGET(h->menu_button));

    // Fullscreen button packed on the right, immediately to the left of the window close (X) button.
    h->fullscreen_button = GTK_BUTTON(gtk_button_new_from_icon_name("view-fullscreen-symbolic"));
    gtk_widget_set_tooltip_text(GTK_WIDGET(h->fullscreen_button), "Enter Fullscreen (F11)");
    gtk_widget_set_focusable(GTK_WIDGET(h->fullscreen_button), FALSE);
    g_signal_connect(h->fullscreen_button, "clicked", G_CALLBACK(on_fullscreen_button_clicked), h);
    adw_header_bar_pack_end(h->header_bar, GTK_WIDGET(h->fullscreen_button));

    GtkEventController* hdr_motion_ctrl = gtk_event_controller_motion_new();
    g_signal_connect(hdr_motion_ctrl, "enter", G_CALLBACK(on_header_bar_enter), h);
    g_signal_connect(hdr_motion_ctrl, "leave", G_CALLBACK(on_header_bar_leave), h);
    gtk_widget_add_controller(GTK_WIDGET(h->header_bar), hdr_motion_ctrl);

    adw_toolbar_view_add_top_bar(h->toolbar_view, GTK_WIDGET(h->header_bar));

    h->gl_area = GTK_GL_AREA(gtk_gl_area_new());
    gtk_gl_area_set_allowed_apis(h->gl_area, GDK_GL_API_GL);
    gtk_gl_area_set_required_version(h->gl_area, 4, 3);
    gtk_gl_area_set_has_depth_buffer(h->gl_area, FALSE);
    gtk_gl_area_set_has_stencil_buffer(h->gl_area, FALSE);
    gtk_gl_area_set_auto_render(h->gl_area, FALSE);
    gtk_widget_set_hexpand(GTK_WIDGET(h->gl_area), TRUE);
    gtk_widget_set_vexpand(GTK_WIDGET(h->gl_area), TRUE);
    gtk_widget_set_focusable(GTK_WIDGET(h->gl_area), TRUE);

    g_signal_connect(h->gl_area, "realize", G_CALLBACK(on_gl_realize), h);
    g_signal_connect(h->gl_area, "unrealize", G_CALLBACK(on_gl_unrealize), h);
    g_signal_connect(h->gl_area, "render", G_CALLBACK(on_gl_render), h);

    gtk_widget_add_tick_callback(GTK_WIDGET(h->gl_area), on_tick, h, NULL);

    GtkEventController* key_ctrl = gtk_event_controller_key_new();
    gtk_event_controller_set_propagation_phase(key_ctrl, GTK_PHASE_CAPTURE);
    g_signal_connect(key_ctrl, "key-pressed", G_CALLBACK(on_key_pressed), h);
    g_signal_connect(key_ctrl, "key-released", G_CALLBACK(on_key_released), h);
    gtk_widget_add_controller(GTK_WIDGET(h->window), key_ctrl);

    GtkEventController* motion_ctrl = gtk_event_controller_motion_new();
    g_signal_connect(motion_ctrl, "motion", G_CALLBACK(on_motion), h);
    g_signal_connect(motion_ctrl, "leave", G_CALLBACK(on_motion_leave), h);
    gtk_widget_add_controller(GTK_WIDGET(h->gl_area), motion_ctrl);

    GtkGesture* click_ctrl = gtk_gesture_click_new();
    gtk_gesture_single_set_button(GTK_GESTURE_SINGLE(click_ctrl), 0);
    g_signal_connect(click_ctrl, "pressed", G_CALLBACK(on_mouse_pressed), h);
    g_signal_connect(click_ctrl, "released", G_CALLBACK(on_mouse_released), h);
    gtk_widget_add_controller(GTK_WIDGET(h->gl_area), GTK_EVENT_CONTROLLER(click_ctrl));

    GtkEventController* scroll_ctrl = gtk_event_controller_scroll_new(GTK_EVENT_CONTROLLER_SCROLL_BOTH_AXES);
    g_signal_connect(scroll_ctrl, "scroll", G_CALLBACK(on_scroll), h);
    gtk_widget_add_controller(GTK_WIDGET(h->gl_area), scroll_ctrl);

    GtkDropTarget* drop = gtk_drop_target_new(G_TYPE_FILE, GDK_ACTION_COPY);
    g_signal_connect(drop, "drop", G_CALLBACK(on_drop), h);
    gtk_widget_add_controller(GTK_WIDGET(h->gl_area), GTK_EVENT_CONTROLLER(drop));

    h->overlay = GTK_OVERLAY(gtk_overlay_new());
    gtk_overlay_set_child(h->overlay, GTK_WIDGET(h->gl_area));

    // Fullscreen-only centered circular X button (no text) at the top middle to exit fullscreen
    // before restoring the window titlebar.
    h->fs_exit_revealer = GTK_REVEALER(gtk_revealer_new());
    gtk_widget_set_halign(GTK_WIDGET(h->fs_exit_revealer), GTK_ALIGN_CENTER);
    gtk_widget_set_valign(GTK_WIDGET(h->fs_exit_revealer), GTK_ALIGN_START);
    gtk_widget_set_margin_top(GTK_WIDGET(h->fs_exit_revealer), 14);
    gtk_revealer_set_transition_type(h->fs_exit_revealer, GTK_REVEALER_TRANSITION_TYPE_SLIDE_DOWN);
    gtk_revealer_set_transition_duration(h->fs_exit_revealer, 160);
    gtk_revealer_set_reveal_child(h->fs_exit_revealer, FALSE);

    h->fs_exit_button = GTK_BUTTON(gtk_button_new_from_icon_name("window-close-symbolic"));
    gtk_widget_add_css_class(GTK_WIDGET(h->fs_exit_button), "circular");
    gtk_widget_add_css_class(GTK_WIDGET(h->fs_exit_button), "osd");
    gtk_widget_set_size_request(GTK_WIDGET(h->fs_exit_button), 40, 40);
    gtk_widget_set_focusable(GTK_WIDGET(h->fs_exit_button), FALSE);
    g_signal_connect(h->fs_exit_button, "clicked", G_CALLBACK(on_fs_exit_button_clicked), h);

    GtkEventController* fs_exit_motion = gtk_event_controller_motion_new();
    g_signal_connect(fs_exit_motion, "enter", G_CALLBACK(on_fs_exit_enter), h);
    g_signal_connect(fs_exit_motion, "leave", G_CALLBACK(on_fs_exit_leave), h);
    gtk_widget_add_controller(GTK_WIDGET(h->fs_exit_button), fs_exit_motion);

    gtk_revealer_set_child(h->fs_exit_revealer, GTK_WIDGET(h->fs_exit_button));
    gtk_overlay_add_overlay(h->overlay, GTK_WIDGET(h->fs_exit_revealer));

    // Fullscreen-only top-left circular menu button revealed on hover near top-left so the
    // Workspaces / Settings drawer stays reachable in fullscreen.
    h->fs_menu_revealer = GTK_REVEALER(gtk_revealer_new());
    gtk_widget_set_halign(GTK_WIDGET(h->fs_menu_revealer), GTK_ALIGN_START);
    gtk_widget_set_valign(GTK_WIDGET(h->fs_menu_revealer), GTK_ALIGN_START);
    gtk_widget_set_margin_top(GTK_WIDGET(h->fs_menu_revealer), 14);
    gtk_widget_set_margin_start(GTK_WIDGET(h->fs_menu_revealer), 14);
    gtk_revealer_set_transition_type(h->fs_menu_revealer, GTK_REVEALER_TRANSITION_TYPE_SLIDE_DOWN);
    gtk_revealer_set_transition_duration(h->fs_menu_revealer, 160);
    gtk_revealer_set_reveal_child(h->fs_menu_revealer, FALSE);

    h->fs_menu_button = GTK_TOGGLE_BUTTON(gtk_toggle_button_new());
    gtk_button_set_icon_name(GTK_BUTTON(h->fs_menu_button), "open-menu-symbolic");
    gtk_widget_add_css_class(GTK_WIDGET(h->fs_menu_button), "circular");
    gtk_widget_add_css_class(GTK_WIDGET(h->fs_menu_button), "osd");
    gtk_widget_set_size_request(GTK_WIDGET(h->fs_menu_button), 40, 40);
    gtk_widget_set_focusable(GTK_WIDGET(h->fs_menu_button), FALSE);
    g_signal_connect(h->fs_menu_button, "toggled", G_CALLBACK(on_menu_toggled), h);

    GtkEventController* fs_menu_motion = gtk_event_controller_motion_new();
    g_signal_connect(fs_menu_motion, "enter", G_CALLBACK(on_fs_menu_enter), h);
    g_signal_connect(fs_menu_motion, "leave", G_CALLBACK(on_fs_menu_leave), h);
    gtk_widget_add_controller(GTK_WIDGET(h->fs_menu_button), fs_menu_motion);

    gtk_revealer_set_child(h->fs_menu_revealer, GTK_WIDGET(h->fs_menu_button));
    gtk_overlay_add_overlay(h->overlay, GTK_WIDGET(h->fs_menu_revealer));

    adw_toolbar_view_set_content(h->toolbar_view, GTK_WIDGET(h->overlay));
    adw_application_window_set_content(h->window, GTK_WIDGET(h->toolbar_view));

    g_signal_connect(h->window, "notify::fullscreened", G_CALLBACK(on_fullscreened_notify), h);
    g_signal_connect(h->window, "notify::is-active", G_CALLBACK(on_window_active_notify), h);
    g_signal_connect(h->window, "map", G_CALLBACK(on_window_map), h);
    g_signal_connect(h->window, "destroy", G_CALLBACK(on_window_destroy), h);

    GtkEventController* win_motion_ctrl = gtk_event_controller_motion_new();
    g_signal_connect(win_motion_ctrl, "enter", G_CALLBACK(on_window_pointer_enter), h);
    g_signal_connect(win_motion_ctrl, "motion", G_CALLBACK(on_window_pointer_motion), h);
    g_signal_connect(win_motion_ctrl, "leave", G_CALLBACK(on_window_pointer_leave), h);
    gtk_widget_add_controller(GTK_WIDGET(h->window), win_motion_ctrl);

    AdwStyleManager* sm = adw_style_manager_get_default();
    g_signal_connect(sm, "notify::dark", G_CALLBACK(on_style_notify), h);
    g_signal_connect(sm, "notify::accent-color", G_CALLBACK(on_style_notify), h);
    g_signal_connect(sm, "notify::accent-color-rgba", G_CALLBACK(on_style_notify), h);

    GSettingsSchemaSource* src = g_settings_schema_source_get_default();
    if (src) {
        GSettingsSchema* schema = g_settings_schema_source_lookup(src, "org.gnome.desktop.interface", TRUE);
        if (schema) {
            h->iface_settings = g_settings_new("org.gnome.desktop.interface");
            g_signal_connect(h->iface_settings, "changed::text-scaling-factor", G_CALLBACK(on_text_scale_changed), h);
            g_settings_schema_unref(schema);
        }
    }

    gtk_window_present(GTK_WINDOW(h->window));
    gtk_widget_grab_focus(GTK_WIDGET(h->gl_area));
    sync_cursor_visibility_ex(h, true);
}

static void on_activate(GApplication* app, gpointer user_data) {
    (void)app;
    DfHost* h = (DfHost*)user_data;
    ensure_window(h);
}

static void on_open(GApplication* app, GFile** files, gint n_files, const gchar* hint, gpointer user_data) {
    (void)app;
    (void)hint;
    DfHost* h = (DfHost*)user_data;
    char* path = (n_files > 0 && files[0]) ? g_file_get_path(files[0]) : NULL;
    if (path && !h->realized) {
        g_free(h->pending_open_path);
        h->pending_open_path = path;
        path = NULL;
    }
    ensure_window(h);
    if (path) {
        dispatch_open_file(h, path);
    }
}

int df_host_run(int argc, char** argv, const DfHostCallbacks* cbs, DfHost** out_host_ptr) {
    g_setenv("GSK_RENDERER", "ngl", FALSE);

    DfHost* h = calloc(1, sizeof(DfHost));
    if (!h) return 1;
    df_cursor_policy_init(&h->cursor_policy);
    if (cbs) h->cbs = *cbs;
    if (out_host_ptr) *out_host_ptr = h;

    h->app = adw_application_new("io.nateferrero.space", G_APPLICATION_HANDLES_OPEN | G_APPLICATION_NON_UNIQUE);
    g_signal_connect(h->app, "activate", G_CALLBACK(on_activate), h);
    g_signal_connect(h->app, "open", G_CALLBACK(on_open), h);

    int status = g_application_run(G_APPLICATION(h->app), argc, argv);

    if (h->chrome_idle_id != 0) {
        g_source_remove(h->chrome_idle_id);
        h->chrome_idle_id = 0;
    }
    if (h->cursor_reveal_timer_id != 0) {
        g_source_remove(h->cursor_reveal_timer_id);
        h->cursor_reveal_timer_id = 0;
    }
    df_host_set_pointer_lock(h, false);
    if (h->cursor_none) g_object_unref(h->cursor_none);
    if (h->cursor_default) g_object_unref(h->cursor_default);
    if (h->wl_rel_mgr) zwp_relative_pointer_manager_v1_destroy(h->wl_rel_mgr);
    if (h->wl_constraints) zwp_pointer_constraints_v1_destroy(h->wl_constraints);
    if (h->wl_reg) wl_registry_destroy(h->wl_reg);
    if (h->iface_settings) g_object_unref(h->iface_settings);
    g_free(h->pending_open_path);
    g_object_unref(h->app);
    free(h);
    if (out_host_ptr) *out_host_ptr = NULL;
    return status;
}

void df_host_set_title(DfHost* host, const char* title, const char* subtitle) {
    if (!host || !host->window_title) return;
    adw_window_title_set_title(host->window_title, title ? title : "Space");
    adw_window_title_set_subtitle(host->window_title, subtitle ? subtitle : "");
    if (host->window) {
        gtk_window_set_title(GTK_WINDOW(host->window), title ? title : "Space");
    }
}

void df_host_set_menu_active(DfHost* host, bool active) {
    if (!host) return;
    host->suppress_menu_signal = true;
    if (host->menu_button) {
        gtk_toggle_button_set_active(host->menu_button, active ? TRUE : FALSE);
    }
    if (host->fs_menu_button) {
        gtk_toggle_button_set_active(host->fs_menu_button, active ? TRUE : FALSE);
    }
    host->suppress_menu_signal = false;
}

void df_host_toggle_fullscreen(DfHost* host) {
    if (!host || !host->window) return;
    df_host_set_fullscreen(host, !host->is_fullscreen);
}

void df_host_set_fullscreen(DfHost* host, bool fullscreen) {
    if (!host || !host->window) return;
    if (fullscreen) {
        gtk_window_fullscreen(GTK_WINDOW(host->window));
    } else {
        gtk_window_unfullscreen(GTK_WINDOW(host->window));
    }
}

bool df_host_is_fullscreen(DfHost* host) {
    return host ? host->is_fullscreen : false;
}

static void on_file_dialog_ready(GObject* source, GAsyncResult* res, gpointer user_data) {
    DfHost* h = (DfHost*)user_data;
    GError* err = NULL;
    GFile* file = gtk_file_dialog_open_finish(GTK_FILE_DIALOG(source), res, &err);
    if (file) {
        char* path = g_file_get_path(file);
        if (path) {
            dispatch_open_file(h, path);
        }
        g_object_unref(file);
    }
    if (err) {
        g_error_free(err);
    }
}

void df_host_open_file_dialog(DfHost* host) {
    if (!host || !host->window) return;
    GtkFileDialog* dlg = gtk_file_dialog_new();
    gtk_file_dialog_set_title(dlg, "Open Space Workspace");

    GListStore* filters = g_list_store_new(GTK_TYPE_FILE_FILTER);

    GtkFileFilter* dfs_filter = gtk_file_filter_new();
    gtk_file_filter_set_name(dfs_filter, "Space Workspaces (*.dfs)");
    gtk_file_filter_add_pattern(dfs_filter, "*.dfs");
    g_list_store_append(filters, dfs_filter);
    g_object_unref(dfs_filter);

    GtkFileFilter* all_filter = gtk_file_filter_new();
    gtk_file_filter_set_name(all_filter, "All Files");
    gtk_file_filter_add_pattern(all_filter, "*");
    g_list_store_append(filters, all_filter);
    g_object_unref(all_filter);

    gtk_file_dialog_set_filters(dlg, G_LIST_MODEL(filters));
    g_object_unref(filters);

    gtk_file_dialog_open(dlg, GTK_WINDOW(host->window), NULL, on_file_dialog_ready, host);
    g_object_unref(dlg);
}

void df_host_set_cursor_hidden(DfHost* host, bool hidden) {
    (void)hidden;
    if (!host) return;
    sync_cursor_visibility_ex(host, true);
}

bool df_host_is_cursor_force_visible(DfHost* host) {
    if (!host) return false;
    return df_cursor_policy_is_force_visible(&host->cursor_policy, g_get_monotonic_time());
}

bool df_host_set_pointer_lock(DfHost* host, bool locked) {
    if (!host) return false;
    if (locked == host->pointer_locked) return host->pointer_locked;

    if (!locked) {
        if (host->wl_rel_ptr) { zwp_relative_pointer_v1_destroy(host->wl_rel_ptr); host->wl_rel_ptr = NULL; }
        if (host->wl_locked_ptr) { zwp_locked_pointer_v1_destroy(host->wl_locked_ptr); host->wl_locked_ptr = NULL; }
        if (host->wl_ptr) { wl_pointer_destroy(host->wl_ptr); host->wl_ptr = NULL; }
        host->pointer_locked = false;
        sync_cursor_visibility_ex(host, true);
        if (host->cbs.on_event) {
            DfEvent ev = { .kind = DF_EV_POINTER_LOCK_CHANGED, .key = 0 };
            host->cbs.on_event(host->cbs.user_data, &ev);
        }
        return false;
    }

    if (!host->window || !gtk_window_is_active(GTK_WINDOW(host->window))) {
        sync_cursor_visibility_ex(host, true);
        return false;
    }
    if (df_cursor_policy_is_force_visible(&host->cursor_policy, g_get_monotonic_time())) {
        sync_cursor_visibility_ex(host, true);
        return false;
    }

    probe_wayland_lock(host);
    if (!host->wl_constraints || !host->wl_rel_mgr) return false;

    GdkDisplay* disp = gtk_widget_get_display(GTK_WIDGET(host->window));
    GdkSurface* gsurf = gtk_native_get_surface(GTK_NATIVE(host->window));
    GdkSeat* gseat = disp ? gdk_display_get_default_seat(disp) : NULL;
    if (!gsurf || !gseat || !GDK_IS_WAYLAND_SURFACE(gsurf)) return false;

    struct wl_surface* wlsurf = gdk_wayland_surface_get_wl_surface(gsurf);
    struct wl_seat* wlseat = gdk_wayland_seat_get_wl_seat(gseat);
    if (!wlsurf || !wlseat) return false;

    host->wl_ptr = wl_seat_get_pointer(wlseat);
    if (!host->wl_ptr) return false;

    host->wl_locked_ptr = zwp_pointer_constraints_v1_lock_pointer(
        host->wl_constraints,
        wlsurf,
        host->wl_ptr,
        NULL,
        ZWP_POINTER_CONSTRAINTS_V1_LIFETIME_PERSISTENT
    );
    zwp_locked_pointer_v1_add_listener(host->wl_locked_ptr, &k_wl_locked_listener, host);

    host->wl_rel_ptr = zwp_relative_pointer_manager_v1_get_relative_pointer(host->wl_rel_mgr, host->wl_ptr);
    zwp_relative_pointer_v1_add_listener(host->wl_rel_ptr, &k_wl_rel_listener, host);

    host->pointer_locked = true;
    sync_cursor_visibility_ex(host, true);
    if (host->cbs.on_event) {
        DfEvent ev = { .kind = DF_EV_POINTER_LOCK_CHANGED, .key = 1 };
        host->cbs.on_event(host->cbs.user_data, &ev);
    }
    return true;
}

bool df_host_is_pointer_locked(DfHost* host) {
    return host ? host->pointer_locked : false;
}

void df_host_quit(DfHost* host) {
    if (!host || !host->app) return;
    g_application_quit(G_APPLICATION(host->app));
}

void df_host_get_style(DfHost* host, DfHostStyle* out_style) {
    if (!host || !out_style) return;
    read_host_style(host, out_style);
}

void df_host_set_frame_cap_sec(DfHost* host, double min_interval_sec) {
    if (!host) return;
    host->frame_cap_sec = (min_interval_sec > 0.0) ? min_interval_sec : 0.0;
}

bool df_host_make_current(DfHost* host) {
    if (!host || !host->realized || !host->gl_area) return false;
    gtk_gl_area_make_current(host->gl_area);
    return gtk_gl_area_get_error(host->gl_area) == NULL;
}

void df_host_queue_render(DfHost* host) {
    if (!host || !host->realized || !host->gl_area) return;
    gtk_gl_area_queue_render(GTK_GL_AREA(host->gl_area));
}
