// SPDX-License-Identifier: MPL-2.0
// vinput-wayland — Wayland input bridge (P17b, hardened in P17d).
//
// Reads the libvirtualinput persistent virtual keyboard / relative mouse /
// absolute mouse devices as a preload consumer and forwards their input
// to the compositor through zwp_virtual_keyboard_v1 and
// zwlr_virtual_pointer_v1. Run it under libvinput-preload (consumer role):
//   LD_PRELOAD=libvinput-preload.so VINPUT_MODE=virtual
//     VINPUT_ROLE=consumer vinput-wayland
//
// Design references (behavioral, no code copied): WayVNC v0.10.2
// (bb837459c75fd3c267d48af170ac7ed2566f67e5) keyboard/pointer/seat handling
// and the wlroots virtual-pointer / virtual-keyboard protocols.
// Input state queries (EVIOCGKEY/EVIOCGABS) go through the preload to the
// broker, the single source of truth (see docs/p15-evdev-state.md).
// On SYN_DROPPED the bridge discards events until the next SYN_REPORT
// and resynchronizes from broker state; the same sync runs at startup
// and after a device fd is reopened (broker/producer restart).
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <linux/input.h>

#include <wayland-client-protocol.h>
#include <wayland-client.h>
#include <xkbcommon/xkbcommon.h>

#include "virtual-keyboard-unstable-v1.h"
#include "wlr-virtual-pointer-unstable-v1.h"

static volatile sig_atomic_t g_stop;
static int g_debug;

#define DBG(...) do { if (g_debug) { fprintf(stderr, "vinput-wayland[dbg] " __VA_ARGS__); fflush(stderr); } } while (0)

static void on_signal(int sig) {
    (void)sig;
    g_stop = 1;
}

static uint64_t mono_ns(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint64_t)ts.tv_sec * 1000000000ULL + (uint64_t)ts.tv_nsec;
}

static uint64_t ev_ts_ns(const struct input_event *e) {
    return (uint64_t)e->time.tv_sec * 1000000000ULL + (uint64_t)e->time.tv_usec * 1000ULL;
}

static uint32_t mono_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint32_t)(ts.tv_sec * 1000 + ts.tv_nsec / 1000000);
}

#define MAX_SEATS 8
#define MAX_OUTPUTS 8

struct seat_ent {
    struct wl_seat *seat;
    char *name;
    uint32_t caps;
    uint32_t version;
};

struct output_ent {
    struct wl_output *out;
    char *name;
    uint32_t version;
};

struct app {
    struct wl_display *disp;
    struct seat_ent seats[MAX_SEATS];
    int nseats;
    struct wl_seat *seat;
    struct output_ent outputs[MAX_OUTPUTS];
    int noutputs;
    struct wl_output *sel_output;
    int seat_gone;
    struct zwp_virtual_keyboard_manager_v1 *kbd_mgr;
    uint32_t kbd_mgr_ver;
    struct zwp_virtual_keyboard_v1 *kbd;
    struct zwlr_virtual_pointer_manager_v1 *ptr_mgr;
    uint32_t ptr_mgr_ver;
    struct zwlr_virtual_pointer_v1 *ptr;
    struct xkb_context *xctx;
    struct xkb_keymap *keymap;
    struct xkb_state *xstate;
    /* Local pressed-state tracking. key_valid[] caches xkb validity. */
    unsigned char key_down[KEY_MAX + 1];
    unsigned char key_valid[KEY_MAX + 1];
    unsigned char btn_down_rel[512];
    unsigned char btn_down_abs[512];
    xkb_mod_mask_t last_dep, last_lat, last_lock;
    xkb_layout_index_t last_group;
    int last_group_valid;
    /* Input fds (-1 when unavailable; reopen is attempted periodically). */
    int fd_kbd, fd_rel, fd_abs;
    uint32_t last_open_try[3];
    int abs_min_x, abs_max_x, abs_min_y, abs_max_y;
    int have_abs_range;
    int last_abs_x, last_abs_y;
    /* After a SYN_DROPPED resync, discard events timestamped at or before
     * this monotonic instant (they predate the resync snapshot and were
     * already superseded by broker state; the broker writer thread may
     * still deliver them after the drain). Per input fd (0=kbd,1=rel,2=abs). */
    uint64_t drop_until_ns[3];
    /* Per-device SYN_DROPPED discard state and frame accumulators.
     * These persist across read() batches (and EAGAIN returns) so a
     * frame split across reads is not lost or partially applied. */
    int dropping[3];
    long frame_dx, frame_dy;
    int rel_dirty;
    int abs_dirty, abs_pos_dirty;
    int flush_eagain_logged;
    int compositor_dead;
};

/* ---------- seat/output registry ---------- */

static void seat_caps(void *data, struct wl_seat *seat, uint32_t caps) {
    struct app *a = data;
    for (int i = 0; i < a->nseats; i++)
        if (a->seats[i].seat == seat) a->seats[i].caps = caps;
}
static void seat_name(void *data, struct wl_seat *seat, const char *name) {
    struct app *a = data;
    for (int i = 0; i < a->nseats; i++) {
        if (a->seats[i].seat == seat) {
            free(a->seats[i].name);
            a->seats[i].name = strdup(name);
        }
    }
}
static const struct wl_seat_listener seat_listener = {
    .capabilities = seat_caps,
    .name = seat_name,
};

/* Listener data is the stable struct output_ent inside struct app
 * (lifetime = whole main), never a stack temporary: this listener stays
 * attached for the process lifetime and later compositor events
 * (mode/geometry/name) must not dereference dead stack storage. */
static void out_name(void *data, struct wl_output *out, const char *name) {
    (void)out;
    struct output_ent *e = data;
    free(e->name);
    e->name = strdup(name);
}
static void out_geom(void *d, struct wl_output *o, int32_t x, int32_t y, int32_t pw, int32_t ph,
                     int32_t sub, const char *make, const char *model, int32_t tf) {
    (void)d; (void)o; (void)x; (void)y; (void)pw; (void)ph; (void)sub; (void)make; (void)model; (void)tf;
}
static void out_mode(void *d, struct wl_output *o, uint32_t f, int32_t w, int32_t h, int32_t r) {
    (void)d; (void)o; (void)f; (void)w; (void)h; (void)r;
}
static void out_done(void *d, struct wl_output *o) { (void)d; (void)o; }
static void out_scale(void *d, struct wl_output *o, int32_t s) { (void)d; (void)o; (void)s; }
static void out_description(void *d, struct wl_output *o, const char *s) { (void)d; (void)o; (void)s; }
static const struct wl_output_listener out_listener = {
    .geometry = out_geom, .mode = out_mode, .done = out_done, .scale = out_scale,
    .name = out_name, .description = out_description,
};

static void registry_global(void *data, struct wl_registry *reg, uint32_t name,
                            const char *iface, uint32_t version) {
    struct app *a = data;
    if (strcmp(iface, wl_seat_interface.name) == 0) {
        if (a->nseats >= MAX_SEATS) return;
        uint32_t want = version < 9 ? version : 9;
        struct wl_seat *seat = wl_registry_bind(reg, name, &wl_seat_interface, want);
        struct seat_ent *e = &a->seats[a->nseats++];
        memset(e, 0, sizeof(*e));
        e->seat = seat;
        e->version = want;
        wl_seat_add_listener(seat, &seat_listener, a);
    } else if (strcmp(iface, wl_output_interface.name) == 0) {
        if (a->noutputs >= MAX_OUTPUTS) return;
        uint32_t want = version < 4 ? version : 4;
        struct output_ent *e = &a->outputs[a->noutputs++];
        memset(e, 0, sizeof(*e));
        e->out = wl_registry_bind(reg, name, &wl_output_interface, want);
        e->version = want;
        /* Attach now, at bind time: the compositor sends the initial
         * geometry/mode/name burst right after bind, so a listener added
         * later (at selection time) would miss the name event forever.
         * Listener data is the stable entry itself. */
        wl_output_add_listener(e->out, &out_listener, e);
    } else if (strcmp(iface, zwp_virtual_keyboard_manager_v1_interface.name) == 0) {
        if (!a->kbd_mgr) {
            a->kbd_mgr = wl_registry_bind(reg, name, &zwp_virtual_keyboard_manager_v1_interface, 1);
            a->kbd_mgr_ver = version;
        }
    } else if (strcmp(iface, zwlr_virtual_pointer_manager_v1_interface.name) == 0) {
        if (!a->ptr_mgr) {
            /* Bind at v2 when advertised: create_virtual_pointer_with_output
             * (method 2) is only valid on a v2+ bound object, even though
             * plain create_virtual_pointer works at v1. */
            uint32_t want = version < 2 ? version : 2;
            a->ptr_mgr = wl_registry_bind(reg, name, &zwlr_virtual_pointer_manager_v1_interface, want);
            a->ptr_mgr_ver = version;
        }
    }
}
static void registry_remove(void *data, struct wl_registry *reg, uint32_t name) {
    struct app *a = data;
    (void)reg; (void)name;
    /* Outputs/seats are matched by proxy identity via global_remove only
     * by name id, which we do not retain per entry; removal is handled by
     * the compositor disconnect path (dispatch error). Log for diagnosis. */
    fprintf(stderr, "vinput-wayland: registry global removed (name=%u)\n", name);
    (void)a;
}
static const struct wl_registry_listener registry_listener = {
    .global = registry_global,
    .global_remove = registry_remove,
};

/* Flush helper: hard errors (not EAGAIN) mean the compositor is gone.
 * EAGAIN means the output socket is full (compositor stalled): requests
 * stay queued in libwayland and the next loop iteration retries the
 * flush, so input processing must not block or drop state on it. The
 * first EAGAIN is logged (debug builds) to make stalls observable. */
static int flush_display(struct app *a) {
    if (wl_display_flush(a->disp) < 0) {
        if (errno == EAGAIN) {
            if (g_debug && !a->flush_eagain_logged) {
                a->flush_eagain_logged = 1;
                fprintf(stderr, "vinput-wayland[dbg] wl flush EAGAIN (output stalled), will retry\n");
            }
            return 0;
        }
        a->compositor_dead = 1;
        return -1;
    }
    return 0;
}

struct sync_ctx { int done; };
static void sync_done(void *data, struct wl_callback *cb, uint32_t time) {
    (void)cb; (void)time;
    ((struct sync_ctx *)data)->done = 1;
}
static const struct wl_callback_listener sync_listener = { .done = sync_done };

/* Bounded wl_display_sync: waits at most timeout_ms for the compositor
 * to answer. wl_display_roundtrip() would block forever against a
 * stopped (SIGSTOP) or wedged compositor, which previously hung both
 * startup and shutdown cleanup. Returns 0 on completion, -2 on timeout
 * (compositor alive but unresponsive), -1 on hard disconnect. */
static int bounded_sync(struct app *a, int timeout_ms) {
    if (a->compositor_dead) return -1;
    struct sync_ctx ctx = {0};
    struct wl_callback *cb = wl_display_sync(a->disp);
    if (!cb) { a->compositor_dead = 1; return -1; }
    wl_callback_add_listener(cb, &sync_listener, &ctx);
    if (flush_display(a) < 0) { wl_callback_destroy(cb); return -1; }
    uint64_t deadline = mono_ns() + (uint64_t)timeout_ms * 1000000ULL;
    int wfd = wl_display_get_fd(a->disp);
    while (!ctx.done) {
        if (wl_display_dispatch_pending(a->disp) < 0) { a->compositor_dead = 1; break; }
        if (ctx.done) break;
        uint64_t now = mono_ns();
        if (now >= deadline) break;
        int remain = (int)((deadline - now) / 1000000ULL);
        struct pollfd p = { .fd = wfd, .events = POLLIN };
        int pr = poll(&p, 1, remain > 50 ? 50 : remain);
        if (pr < 0 && errno == EINTR) continue;
        if (pr < 0) { a->compositor_dead = 1; break; }
        if (pr > 0 && (p.revents & (POLLIN | POLLHUP | POLLERR))) {
            if (wl_display_prepare_read(a->disp) == 0) {
                if (flush_display(a) < 0) break;
                if (wl_display_read_events(a->disp) < 0) { a->compositor_dead = 1; break; }
            } else if (wl_display_dispatch_pending(a->disp) < 0) {
                a->compositor_dead = 1; break;
            }
        }
    }
    int done = ctx.done;
    wl_callback_destroy(cb);
    if (done) return 0;
    if (a->compositor_dead) return -1;
    fprintf(stderr, "vinput-wayland: compositor sync timed out after %d ms (unresponsive?)\n", timeout_ms);
    return -2;
}

/* ---------- keyboard ---------- */

static void send_modifiers(struct app *a, int force) {
    xkb_mod_mask_t dep = xkb_state_serialize_mods(a->xstate, XKB_STATE_MODS_DEPRESSED);
    xkb_mod_mask_t lat = xkb_state_serialize_mods(a->xstate, XKB_STATE_MODS_LATCHED);
    xkb_mod_mask_t lock = xkb_state_serialize_mods(a->xstate, XKB_STATE_MODS_LOCKED);
    xkb_layout_index_t grp = xkb_state_serialize_layout(a->xstate, XKB_STATE_LAYOUT_EFFECTIVE);
    if (!force && a->last_group_valid && dep == a->last_dep && lat == a->last_lat &&
        lock == a->last_lock && grp == a->last_group)
        return;
    a->last_dep = dep; a->last_lat = lat; a->last_lock = lock; a->last_group = grp;
    a->last_group_valid = 1;
    zwp_virtual_keyboard_v1_modifiers(a->kbd, dep, lat, lock, grp);
}

/* Apply one keyboard-device key transition (evdev code). Duplicate
 * notifications are suppressed; codes without an xkb keysym are tracked
 * locally but not forwarded. Modifier/group changes are forwarded. */
static void apply_keyboard_key(struct app *a, unsigned code, int pressed) {
    if (code > KEY_MAX) return;
    if (a->key_down[code] == (pressed ? 1 : 0)) return;
    a->key_down[code] = pressed ? 1 : 0;
    if (!a->key_valid[code]) return;
    zwp_virtual_keyboard_v1_key(a->kbd, mono_ms(), code,
                                pressed ? WL_KEYBOARD_KEY_STATE_PRESSED
                                        : WL_KEYBOARD_KEY_STATE_RELEASED);
    xkb_mod_mask_t dep0 = xkb_state_serialize_mods(a->xstate, XKB_STATE_MODS_DEPRESSED);
    xkb_mod_mask_t lat0 = xkb_state_serialize_mods(a->xstate, XKB_STATE_MODS_LATCHED);
    xkb_mod_mask_t lock0 = xkb_state_serialize_mods(a->xstate, XKB_STATE_MODS_LOCKED);
    xkb_layout_index_t grp0 = xkb_state_serialize_layout(a->xstate, XKB_STATE_LAYOUT_EFFECTIVE);
    xkb_state_update_key(a->xstate, (xkb_keycode_t)(code + 8),
                         pressed ? XKB_KEY_DOWN : XKB_KEY_UP);
    xkb_mod_mask_t dep1 = xkb_state_serialize_mods(a->xstate, XKB_STATE_MODS_DEPRESSED);
    xkb_mod_mask_t lat1 = xkb_state_serialize_mods(a->xstate, XKB_STATE_MODS_LATCHED);
    xkb_mod_mask_t lock1 = xkb_state_serialize_mods(a->xstate, XKB_STATE_MODS_LOCKED);
    xkb_layout_index_t grp1 = xkb_state_serialize_layout(a->xstate, XKB_STATE_LAYOUT_EFFECTIVE);
    if (dep0 != dep1 || lat0 != lat1 || lock0 != lock1 || grp0 != grp1)
        send_modifiers(a, 0);
}

/* Buttons are tracked per physical device (rel/abs) and the compositor
 * only sees transitions of the union. is_abs selects the source set. */
static void apply_button(struct app *a, unsigned code, int pressed, int is_abs) {
    if (code >= 512) return;
    unsigned char *set = is_abs ? a->btn_down_abs : a->btn_down_rel;
    if (set[code] == (pressed ? 1 : 0)) return;
    int before = a->btn_down_rel[code] || a->btn_down_abs[code];
    set[code] = pressed ? 1 : 0;
    int after = a->btn_down_rel[code] || a->btn_down_abs[code];
    if (before == after) return;
    zwlr_virtual_pointer_v1_button(a->ptr, mono_ms(), code,
                                   after ? WL_POINTER_BUTTON_STATE_PRESSED
                                         : WL_POINTER_BUTTON_STATE_RELEASED);
}

/* Resync one fd's key/button state from the broker (EVIOCGKEY). For the
 * keyboard fd this covers evdev codes 0..KEY_MAX; for mouse fds the
 * button codes. EVIOCGKEY also prunes this client's queued EV_KEY
 * events (kernel semantics), which is safe during resync. */
static int resync_keys(struct app *a, int fd, int is_keyboard, uint64_t cutoff_in) {
    unsigned char bits[128] = {0};
    /* Cutoff captured BEFORE the snapshot query: broker state at snapshot
     * time covers every event with an earlier timestamp, so discarding
     * events at-or-before the cutoff cannot lose post-snapshot input
     * (those carry later timestamps and are processed normally; the
     * duplicate-suppression in apply_* absorbs any overlap). Callers that
     * snapshot twice (abs keys + position) pass one shared cutoff so the
     * second snapshot cannot widen the discard window past the first. */
    uint64_t cutoff = cutoff_in ? cutoff_in : mono_ns();
    if (ioctl(fd, EVIOCGKEY(sizeof(bits)), bits) < 0) return -1;
    if (is_keyboard) {
        for (unsigned c = 0; c <= KEY_MAX; c++) {
            int broker_down = (bits[c / 8] >> (c % 8)) & 1;
            if (broker_down != a->key_down[c])
                apply_keyboard_key(a, c, broker_down);
        }
    } else {
        int is_abs = (fd == a->fd_abs);
        unsigned char *set = is_abs ? a->btn_down_abs : a->btn_down_rel;
        for (unsigned c = 272; c <= 276; c++) {
            int broker_down = (bits[c / 8] >> (c % 8)) & 1;
            if (broker_down != set[c])
                apply_button(a, c, broker_down, is_abs);
        }
    }
    a->drop_until_ns[is_keyboard ? 0 : (fd == a->fd_abs ? 2 : 1)] = cutoff;
    return 0;
}

static int resync_abs(struct app *a, int fd, uint64_t cutoff_in) {
    struct input_absinfo ai;
    int x = -1, y = -1;
    uint64_t cutoff = cutoff_in ? cutoff_in : mono_ns();
    if (ioctl(fd, EVIOCGABS(ABS_X), &ai) < 0) return -1;
    x = ai.value;
    if (ioctl(fd, EVIOCGABS(ABS_Y), &ai) < 0) return -1;
    y = ai.value;
    if (x >= 0 && a->have_abs_range) a->last_abs_x = x;
    if (y >= 0 && a->have_abs_range) a->last_abs_y = y;
    if (x >= 0 && y >= 0 && a->have_abs_range) {
        zwlr_virtual_pointer_v1_motion_absolute(a->ptr, mono_ms(),
            a->last_abs_x - a->abs_min_x, a->last_abs_y - a->abs_min_y,
            a->abs_max_x - a->abs_min_x, a->abs_max_y - a->abs_min_y);
        zwlr_virtual_pointer_v1_frame(a->ptr);
    }
    a->drop_until_ns[2] = cutoff;
    return 0;
}

/* ---------- per-device event processing ---------- */

/* A failed read() that is not a transient would-block is a hard device
 * error and must be treated like EOF: the preload consumer returns
 * ENODEV when the broker connection is gone (its broker-side socket
 * closed), which is not a 0-byte read. Treating only n==0 as EOF would
 * leave a dead fd in the poll set forever (no release, no reopen). */
static int hard_read_error(void) {
    int e = errno;
    return e != EAGAIN && e != EWOULDBLOCK && e != EINTR;
}

/* Discard everything currently queued on fd (the fd-level analogue of
 * the kernel EVIOCGKEY pruning of this client's pending key events,
 * for packets the broker writer already moved into the socketpair).
 * Returns 1 when EOF/a hard error was hit while draining. */
static int drain_fd(int fd) {
    struct input_event tmp[64];
    ssize_t n;
    while ((n = read(fd, tmp, sizeof(tmp))) > 0) {
    }
    return n == 0 || (n < 0 && hard_read_error());
}

/* Returns 1 when the fd hit EOF (device gone; caller closes/reopens). */
static int process_keyboard_events(struct app *a, int fd) {
    struct input_event ev[64];
    ssize_t n;
    int dropping = a->dropping[0];
    int eof = 0;
    while ((n = read(fd, ev, sizeof(ev))) > 0) {
        for (int i = 0; i < (int)(n / (ssize_t)sizeof(ev[0])); i++) {
            struct input_event *e = &ev[i];
            if (e->type == EV_SYN && e->code == SYN_DROPPED) {
                dropping = 1;
                continue;
            }
            if (a->drop_until_ns[0] && ev_ts_ns(e) <= a->drop_until_ns[0])
                continue;
            if (a->drop_until_ns[0])
                a->drop_until_ns[0] = 0;
            if (dropping) {
                /* Discard uncertain events until the next SYN_REPORT,
                 * then drain queued events and resynchronize. */
                if (e->type == EV_SYN && e->code == SYN_REPORT) {
                    fprintf(stderr, "vinput-wayland: keyboard SYN_DROPPED, resyncing from broker state\n");
                    int deof = drain_fd(fd);
                    if (resync_keys(a, fd, 1, 0) == 0) {
                        dropping = 0;
                        a->dropping[0] = 0;
                        return deof;
                    }
                    fprintf(stderr, "vinput-wayland: keyboard resync failed, will retry at next frame\n");
                    if (deof) { a->dropping[0] = dropping; return 1; }
                }
                continue;
            }
            if (e->type == EV_KEY && e->value != 2) {
                DBG("kbd ev code=%d value=%d\n", e->code, e->value);
                apply_keyboard_key(a, e->code, e->value == 1);
            }
        }
    }
    a->dropping[0] = dropping;
    if (n == 0 || (n < 0 && hard_read_error())) eof = 1;
    return eof;
}

static int process_rel_events(struct app *a, int fd) {
    struct input_event ev[64];
    ssize_t n;
    int dropping = a->dropping[1];
    int eof = 0;
    while ((n = read(fd, ev, sizeof(ev))) > 0) {
        for (int i = 0; i < (int)(n / (ssize_t)sizeof(ev[0])); i++) {
            struct input_event *e = &ev[i];
            if (e->type == EV_SYN && e->code == SYN_DROPPED) {
                dropping = 1;
                continue;
            }
            if (a->drop_until_ns[1] && ev_ts_ns(e) <= a->drop_until_ns[1])
                continue;
            if (a->drop_until_ns[1])
                a->drop_until_ns[1] = 0;
            if (dropping) {
                if (e->type == EV_SYN && e->code == SYN_REPORT) {
                    a->frame_dx = a->frame_dy = 0;
                    a->rel_dirty = 0;
                    fprintf(stderr, "vinput-wayland: rel-mouse SYN_DROPPED, resyncing buttons\n");
                    int deof = drain_fd(fd);
                    if (resync_keys(a, fd, 0, 0) == 0) {
                        dropping = 0;
                        a->dropping[1] = 0;
                        return deof;
                    }
                    fprintf(stderr, "vinput-wayland: rel-mouse resync failed, will retry at next frame\n");
                    if (deof) { a->dropping[1] = dropping; return 1; }
                }
                continue;
            }
            DBG("rel ev code=%d value=%d\n", e->code, e->value);
            if (e->type == EV_REL && e->code == REL_X) { a->frame_dx += e->value; a->rel_dirty = 1; }
            else if (e->type == EV_REL && e->code == REL_Y) { a->frame_dy += e->value; a->rel_dirty = 1; }
            else if (e->type == EV_REL && e->code == REL_WHEEL) {
                zwlr_virtual_pointer_v1_axis_discrete(a->ptr, mono_ms(), WL_POINTER_AXIS_VERTICAL_SCROLL,
                                                      wl_fixed_from_int(-15 * (int)e->value), -(int)e->value);
                a->rel_dirty = 1;
            } else if (e->type == EV_REL && e->code == REL_HWHEEL) {
                zwlr_virtual_pointer_v1_axis_discrete(a->ptr, mono_ms(), WL_POINTER_AXIS_HORIZONTAL_SCROLL,
                                                      wl_fixed_from_int(15 * (int)e->value), (int)e->value);
                a->rel_dirty = 1;
            } else if (e->type == EV_KEY && e->value != 2) {
                apply_button(a, e->code, e->value == 1, 0);
                a->rel_dirty = 1;
            }
            if (e->type == EV_SYN && e->code == SYN_REPORT && a->rel_dirty) {
                if (a->frame_dx != 0 || a->frame_dy != 0)
                    zwlr_virtual_pointer_v1_motion(a->ptr, mono_ms(),
                                                   wl_fixed_from_int((int)a->frame_dx),
                                                   wl_fixed_from_int((int)a->frame_dy));
                zwlr_virtual_pointer_v1_frame(a->ptr);
                a->frame_dx = a->frame_dy = 0;
                a->rel_dirty = 0;
            }
        }
    }
    a->dropping[1] = dropping;
    if (n == 0 || (n < 0 && hard_read_error())) eof = 1;
    return eof;
}

static int process_abs_events(struct app *a, int fd) {
    struct input_event ev[64];
    ssize_t n;
    int dropping = a->dropping[2];
    int eof = 0;
    while ((n = read(fd, ev, sizeof(ev))) > 0) {
        for (int i = 0; i < (int)(n / (ssize_t)sizeof(ev[0])); i++) {
            struct input_event *e = &ev[i];
            if (e->type == EV_SYN && e->code == SYN_DROPPED) {
                dropping = 1;
                continue;
            }
            if (a->drop_until_ns[2] && ev_ts_ns(e) <= a->drop_until_ns[2])
                continue;
            if (a->drop_until_ns[2])
                a->drop_until_ns[2] = 0;
            if (dropping) {
                if (e->type == EV_SYN && e->code == SYN_REPORT) {
                    a->abs_dirty = 0;
                    a->abs_pos_dirty = 0;
                    fprintf(stderr, "vinput-wayland: abs-mouse SYN_DROPPED, resyncing\n");
                    int deof = drain_fd(fd);
                    uint64_t shared_cutoff = mono_ns();
                    if (resync_keys(a, fd, 0, shared_cutoff) == 0 && resync_abs(a, fd, shared_cutoff) == 0) {
                        dropping = 0;
                        a->dropping[2] = 0;
                        return deof;
                    }
                    fprintf(stderr, "vinput-wayland: abs-mouse resync failed, will retry at next frame\n");
                    if (deof) { a->dropping[2] = dropping; return 1; }
                }
                continue;
            }
            DBG("abs ev code=%d value=%d\n", e->code, e->value);
            if (e->type == EV_ABS && e->code == ABS_X) { a->last_abs_x = e->value; a->abs_pos_dirty = 1; a->abs_dirty = 1; }
            else if (e->type == EV_ABS && e->code == ABS_Y) { a->last_abs_y = e->value; a->abs_pos_dirty = 1; a->abs_dirty = 1; }
            else if (e->type == EV_KEY && e->value != 2) {
                apply_button(a, e->code, e->value == 1, 1);
                a->abs_dirty = 1;
            }
            if (e->type == EV_SYN && e->code == SYN_REPORT && a->abs_dirty) {
                if (a->abs_pos_dirty && a->have_abs_range)
                    zwlr_virtual_pointer_v1_motion_absolute(a->ptr, mono_ms(),
                        a->last_abs_x - a->abs_min_x, a->last_abs_y - a->abs_min_y,
                        a->abs_max_x - a->abs_min_x, a->abs_max_y - a->abs_min_y);
                zwlr_virtual_pointer_v1_frame(a->ptr);
                a->abs_dirty = 0;
                a->abs_pos_dirty = 0;
            }
        }
    }
    a->dropping[2] = dropping;
    if (n == 0 || (n < 0 && hard_read_error())) eof = 1;
    return eof;
}

/* ---------- device (re)open ---------- */

static const char *dev_paths[3] = {
    "/dev/input/vinput-keyboard",
    "/dev/input/vinput-mouse-rel",
    "/dev/input/vinput-mouse-abs",
};

static int try_open_device(struct app *a, int idx) {
    int fd = open(dev_paths[idx], O_RDONLY | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0) return -1;
    int *slot = idx == 0 ? &a->fd_kbd : idx == 1 ? &a->fd_rel : &a->fd_abs;
    *slot = fd;
    fprintf(stderr, "vinput-wayland: opened %s\n", dev_paths[idx]);
    if (idx == 2) {
        struct input_absinfo ai;
        if (ioctl(fd, EVIOCGABS(ABS_X), &ai) == 0) { a->abs_min_x = ai.minimum; a->abs_max_x = ai.maximum; a->last_abs_x = ai.value; }
        if (ioctl(fd, EVIOCGABS(ABS_Y), &ai) == 0) { a->abs_min_y = ai.minimum; a->abs_max_y = ai.maximum; a->last_abs_y = ai.value; }
        if (a->abs_max_x > a->abs_min_x && a->abs_max_y > a->abs_min_y) a->have_abs_range = 1;
        fprintf(stderr, "vinput-wayland: abs range x=[%d,%d] y=[%d,%d]\n",
                a->abs_min_x, a->abs_max_x, a->abs_min_y, a->abs_max_y);
    }
    /* Synchronize from broker state (startup and after reopen). A
     * failed sync is not success: close and let the reopen loop retry. */
    {
        int rc = 0;
        if (idx == 0) rc = resync_keys(a, fd, 1, 0);
        else if (idx == 1) rc = resync_keys(a, fd, 0, 0);
        else {
            uint64_t shared_cutoff = mono_ns();
            rc = resync_keys(a, fd, 0, shared_cutoff);
            if (rc == 0 && a->have_abs_range) rc = resync_abs(a, fd, shared_cutoff);
        }
        if (rc < 0) {
            fprintf(stderr, "vinput-wayland: initial sync failed for %s, will retry\n", dev_paths[idx]);
            close(fd);
            *slot = -1;
            return -1;
        }
    }
    a->dropping[idx] = 0;
    return 0;
}

static int *fd_slot(struct app *a, int idx) {
    return idx == 0 ? &a->fd_kbd : idx == 1 ? &a->fd_rel : &a->fd_abs;
}

int main(int argc, char **argv) {
    (void)argc; (void)argv;
    struct app a;
    memset(&a, 0, sizeof(a));
    a.fd_kbd = a.fd_rel = a.fd_abs = -1;
    a.last_group_valid = 0;
    g_debug = getenv("VINPUT_WAYLAND_DEBUG") != NULL;
    signal(SIGINT, on_signal);
    signal(SIGTERM, on_signal);
    signal(SIGHUP, on_signal);

    a.disp = wl_display_connect(NULL);
    if (!a.disp) {
        fprintf(stderr, "vinput-wayland: cannot connect to Wayland display (WAYLAND_DISPLAY unset or compositor unreachable)\n");
        return 2;
    }
    struct wl_registry *reg = wl_display_get_registry(a.disp);
    wl_registry_add_listener(reg, &registry_listener, &a);
    if (bounded_sync(&a, 2000) == -1) return 1;
    if (bounded_sync(&a, 2000) == -1) return 1; /* seat/output names arrive async */

    /* Seat selection. */
    const char *want_seat = getenv("VINPUT_WAYLAND_SEAT");
    struct seat_ent *sel_seat = NULL;
    for (int i = 0; i < a.nseats; i++) {
        if (want_seat) {
            if (a.seats[i].name && strcmp(a.seats[i].name, want_seat) == 0) sel_seat = &a.seats[i];
        } else if (!sel_seat) {
            sel_seat = &a.seats[i];
        }
    }
    if (!sel_seat) {
        fprintf(stderr, "vinput-wayland: no wl_seat matching '%s' (available:",
                want_seat ? want_seat : "?");
        for (int i = 0; i < a.nseats; i++)
            fprintf(stderr, " %s", a.seats[i].name ? a.seats[i].name : "?");
        fprintf(stderr, ")\n");
        return 2;
    }
    a.seat = sel_seat->seat;
    if (!a.kbd_mgr || !a.ptr_mgr) {
        fprintf(stderr, "vinput-wayland: compositor lacks virtual-keyboard / virtual-pointer managers\n");
        return 2;
    }

    /* Output selection (only when requested; name requires wl_output v4). */
    const char *want_out = getenv("VINPUT_WAYLAND_OUTPUT");
    if (want_out) {
        /* Listeners were attached at bind time; sync so any pending
         * name events land in outputs[i].name before scanning. */
        bounded_sync(&a, 2000);
        int found = 0;
        for (int i = 0; i < a.noutputs; i++)
            if (a.outputs[i].name && strcmp(a.outputs[i].name, want_out) == 0) {
                a.sel_output = a.outputs[i].out;
                found = 1;
            }
        if (!found) {
            fprintf(stderr, "vinput-wayland: output '%s' not found (available:", want_out);
            for (int i = 0; i < a.noutputs; i++)
                fprintf(stderr, " %s", a.outputs[i].name ? a.outputs[i].name : "?");
            fprintf(stderr, ")\n");
            return 2;
        }
        if (a.ptr_mgr_ver < 2) {
            fprintf(stderr, "vinput-wayland: create_virtual_pointer_with_output needs virtual-pointer v2+ (have v%u)\n",
                    a.ptr_mgr_ver);
            return 2;
        }
    }

    /* Keyboard: build keymap (layout selectable via VINPUT_WAYLAND_LAYOUT). */
    a.xctx = xkb_context_new(XKB_CONTEXT_NO_FLAGS);
    if (!a.xctx) { fprintf(stderr, "vinput-wayland: xkb_context_new failed\n"); return 2; }
    const char *layout = getenv("VINPUT_WAYLAND_LAYOUT");
    struct xkb_rule_names rules = {0};
    rules.layout = layout ? layout : "us";
    a.keymap = xkb_keymap_new_from_names(a.xctx, &rules, XKB_KEYMAP_COMPILE_NO_FLAGS);
    if (!a.keymap) {
        fprintf(stderr, "vinput-wayland: xkb_keymap_new_from_names(layout=%s) failed\n", rules.layout);
        return 2;
    }
    a.xstate = xkb_state_new(a.keymap);
    if (!a.xstate) { fprintf(stderr, "vinput-wayland: xkb_state_new failed\n"); return 2; }
    for (unsigned c = 0; c <= KEY_MAX; c++) {
        const xkb_keysym_t *syms = NULL;
        int n = xkb_keymap_key_get_syms_by_level(a.keymap, (xkb_keycode_t)(c + 8), 0, 0, &syms);
        a.key_valid[c] = n > 0;
    }
    a.kbd = zwp_virtual_keyboard_manager_v1_create_virtual_keyboard(a.kbd_mgr, a.seat);
    {
        char *mapstr = xkb_keymap_get_as_string(a.keymap, XKB_KEYMAP_FORMAT_TEXT_V1);
        if (!mapstr) { fprintf(stderr, "vinput-wayland: keymap serialize failed\n"); return 2; }
        size_t mapsz = strlen(mapstr) + 1;
        int mfd = memfd_create("vinput-wayland-keymap", MFD_CLOEXEC);
        if (mfd < 0) { free(mapstr); fprintf(stderr, "vinput-wayland: memfd_create failed\n"); return 2; }
        ssize_t wr = write(mfd, mapstr, mapsz);
        free(mapstr);
        if (wr != (ssize_t)mapsz) { close(mfd); fprintf(stderr, "vinput-wayland: keymap write failed\n"); return 2; }
        zwp_virtual_keyboard_v1_keymap(a.kbd, WL_KEYBOARD_KEYMAP_FORMAT_XKB_V1, mfd, (uint32_t)mapsz);
        if (flush_display(&a) < 0) return 1;
        if (bounded_sync(&a, 2000) < 0) return 1;
        close(mfd);
    }
    send_modifiers(&a, 1);

    /* Pointer. */
    if (a.sel_output)
        a.ptr = zwlr_virtual_pointer_manager_v1_create_virtual_pointer_with_output(a.ptr_mgr, a.seat, a.sel_output);
    else
        a.ptr = zwlr_virtual_pointer_manager_v1_create_virtual_pointer(a.ptr_mgr, a.seat);
    zwlr_virtual_pointer_v1_axis_source(a.ptr, WL_POINTER_AXIS_SOURCE_WHEEL);

    /* Input devices. At least one must open now; missing ones are
     * retried periodically (broker/producer restart continuity). */
    int opened = 0;
    for (int i = 0; i < 3; i++) {
        a.last_open_try[i] = mono_ms();
        if (try_open_device(&a, i) == 0) opened++;
        else fprintf(stderr, "vinput-wayland: %s unavailable (%s) — will keep retrying\n",
                     dev_paths[i], strerror(errno));
    }
    if (opened == 0) {
        fprintf(stderr, "vinput-wayland: no persistent input devices available (run under libvinput-preload with devices created)\n");
        return 2;
    }
    fprintf(stderr, "vinput-wayland: ready (seat=%s)\n",
            sel_seat->name ? sel_seat->name : "?");
    fflush(stderr);

    int abnormal = 0;
    int wfd = wl_display_get_fd(a.disp);
    while (!g_stop && !a.compositor_dead) {
        /* Retry missing devices at ~1s cadence (broker restart). */
        uint32_t now = mono_ms();
        for (int i = 0; i < 3; i++) {
            int *slot = fd_slot(&a, i);
            if (*slot < 0 && now - a.last_open_try[i] >= 1000) {
                a.last_open_try[i] = now;
                try_open_device(&a, i);
            }
        }
        struct pollfd pfds[4];
        nfds_t np = 0;
        int kfd_ix = -1, rfd_ix = -1, afd_ix = -1;
        pfds[np].fd = wfd; pfds[np].events = POLLIN; np++;
        if (a.fd_kbd >= 0) { kfd_ix = (int)np; pfds[np].fd = a.fd_kbd; pfds[np].events = POLLIN; np++; }
        if (a.fd_rel >= 0) { rfd_ix = (int)np; pfds[np].fd = a.fd_rel; pfds[np].events = POLLIN; np++; }
        if (a.fd_abs >= 0) { afd_ix = (int)np; pfds[np].fd = a.fd_abs; pfds[np].events = POLLIN; np++; }
        int pr = poll(pfds, np, 100);
        if (pr < 0 && errno == EINTR) continue;
        if (pr < 0) { abnormal = 1; break; }
        if (pr > 0 && (pfds[0].revents & (POLLIN | POLLHUP | POLLERR))) {
            if (wl_display_prepare_read(a.disp) != 0) {
                if (wl_display_dispatch_pending(a.disp) < 0) { abnormal = 1; break; }
            } else {
                if (flush_display(&a) < 0) { abnormal = 1; break; }
                if (wl_display_read_events(a.disp) < 0) { abnormal = 1; break; }
                if (wl_display_dispatch_pending(a.disp) < 0) { abnormal = 1; break; }
            }
        }
        if (a.compositor_dead) { abnormal = 1; break; }
        if (kfd_ix >= 0 && (pfds[kfd_ix].revents & (POLLIN | POLLHUP | POLLERR))) {
            if (process_keyboard_events(&a, a.fd_kbd)) {
                fprintf(stderr, "vinput-wayland: keyboard device lost (broker gone?); releasing keys, will reopen\n");
                for (unsigned c = 0; c <= KEY_MAX; c++)
                    if (a.key_down[c]) apply_keyboard_key(&a, c, 0);
                close(a.fd_kbd); a.fd_kbd = -1; a.last_open_try[0] = mono_ms();
            }
        }
        if (rfd_ix >= 0 && (pfds[rfd_ix].revents & (POLLIN | POLLHUP | POLLERR))) {
            if (process_rel_events(&a, a.fd_rel)) {
                fprintf(stderr, "vinput-wayland: rel-mouse device lost; releasing its buttons, will reopen\n");
                for (unsigned c = 272; c <= 276; c++)
                    if (a.btn_down_rel[c]) apply_button(&a, c, 0, 0);
                close(a.fd_rel); a.fd_rel = -1; a.last_open_try[1] = mono_ms();
            }
        }
        if (afd_ix >= 0 && (pfds[afd_ix].revents & (POLLIN | POLLHUP | POLLERR))) {
            if (process_abs_events(&a, a.fd_abs)) {
                fprintf(stderr, "vinput-wayland: abs-mouse device lost; releasing its buttons, will reopen\n");
                for (unsigned c = 272; c <= 276; c++)
                    if (a.btn_down_abs[c]) apply_button(&a, c, 0, 1);
                close(a.fd_abs); a.fd_abs = -1; a.last_open_try[2] = mono_ms();
            }
        }
        if (flush_display(&a) < 0) { abnormal = 1; break; }
    }
    if (a.seat_gone) abnormal = 1;

    /* Cleanup: release everything still pressed, reset modifiers. */
    fprintf(stderr, "vinput-wayland: shutting down, releasing pressed keys/buttons\n");
    for (unsigned c = 0; c <= KEY_MAX; c++)
        if (a.key_down[c]) apply_keyboard_key(&a, c, 0);
    for (unsigned c = 272; c <= 276; c++) {
        if (a.btn_down_rel[c] || a.btn_down_abs[c]) {
            a.btn_down_rel[c] = 0;
            a.btn_down_abs[c] = 0;
            zwlr_virtual_pointer_v1_button(a.ptr, mono_ms(), c, WL_POINTER_BUTTON_STATE_RELEASED);
        }
    }
    send_modifiers(&a, 1);
    zwlr_virtual_pointer_v1_frame(a.ptr);
    if (!a.compositor_dead) {
        flush_display(&a);
        /* Bounded: a stopped/wedged compositor must not hang shutdown. */
        bounded_sync(&a, 1000);
    }

    if (a.fd_kbd >= 0) close(a.fd_kbd);
    if (a.fd_rel >= 0) close(a.fd_rel);
    if (a.fd_abs >= 0) close(a.fd_abs);
    if (!a.compositor_dead) {
        zwlr_virtual_pointer_v1_destroy(a.ptr);
        zwp_virtual_keyboard_v1_destroy(a.kbd);
        wl_display_flush(a.disp);
    }
    for (int i = 0; i < a.noutputs; i++) {
        free(a.outputs[i].name);
        if (!a.compositor_dead) wl_output_destroy(a.outputs[i].out);
    }
    for (int i = 0; i < a.nseats; i++) {
        free(a.seats[i].name);
        if (!a.compositor_dead) wl_seat_destroy(a.seats[i].seat);
    }
    xkb_state_unref(a.xstate);
    xkb_keymap_unref(a.keymap);
    xkb_context_unref(a.xctx);
    wl_display_disconnect(a.disp);
    return abnormal ? 1 : 0;
}
