// SPDX-License-Identifier: MPL-2.0
// gamepad_tester — multi-gamepad GUI tester using SDL2 + SDL2_ttf.
//
// Extends the original single-pad tester: every SDL gamepad is kept in a list
// and identified by SDL joystick instance ID, device path, GUID and (when
// exposed by sysfs) uniq.  The user selects one pad; its buttons, axes,
// gyro/accel and rumble are shown.  All pads (selected or not) receive input
// events and update their own counters/last-input time.  Rumble is sent only
// to the selected pad.  ADD/REMOVE and re-enumeration are handled; display
// numbers are stable per instance so enumeration order changes do not rename a
// device.  --probe / VINPUT_TESTER_PAD_INDEX preserve the old probe behavior.
#define _POSIX_C_SOURCE 200809L

#include <SDL2/SDL.h>
#include <SDL2/SDL_ttf.h>
#include <stdio.h>
#include <string.h>
#include <time.h>

#define MAX_PADS 32
#define MAX_ROWS 8

typedef struct {
    int present;                 /* currently opened */
    int removed;                 /* was present, now removed (kept) */
    SDL_GameController *gc;
    SDL_JoystickID instance;
    int sdl_index;               /* SDL joystick index at last open */
    int display_no;              /* stable 1-based label per instance */
    char name[256];
    char path[512];
    char guid[64];
    char uniq[128];
    int has_accel;
    int has_gyro;
    unsigned btn_count;
    unsigned axis_count;
    unsigned hat_count;
    unsigned long long last_input_utc; /* 0 = never */
} Pad;

static Pad pads[MAX_PADS];
static SDL_JoystickID selected_instance = (SDL_JoystickID)-1;
static int next_display_no = 1;
static int probe_mode = 0;
static int forced_index = 0;
static int debug_list = 0;
static Uint32 next_debug_ms = 0;

static SDL_Window *win;
static SDL_Renderer *ren;
static TTF_Font *font;

static int intensity_pct = 50;   /* 0..100 */
static int duration_ms = 500;    /* 0..5000 */
static int rumble_lo = 1, rumble_hi = 1;
static char status[256] = "idle";
static char info[384] = "";
static int rumbling = 0;
static Uint32 rumble_until = 0;

static const char *axis_names[] = {"LeftX","LeftY","RightX","RightY","TriggerLeft","TriggerRight"};
static const char *btn_names[] = {"A","B","X","Y","Back","Guide","Start","LeftStick","RightStick",
    "LeftShoulder","RightShoulder","DPadUp","DPadDown","DPadLeft","DPadRight","Misc"};

/* ---------- time helpers ---------- */

static unsigned long long now_utc_ms(void) {
    struct timespec ts;
    if (clock_gettime(CLOCK_REALTIME, &ts) != 0) return 0;
    return (unsigned long long)ts.tv_sec * 1000ULL + (unsigned long long)(ts.tv_nsec / 1000000);
}

static void format_utc_full(unsigned long long ms, char *buf, size_t n) {
    if (!ms) { snprintf(buf, n, "never"); return; }
    time_t s = (time_t)(ms / 1000ULL);
    struct tm tm;
    gmtime_r(&s, &tm);
    snprintf(buf, n, "%04d-%02d-%02dT%02d:%02d:%02d.%03dZ",
             tm.tm_year + 1900, tm.tm_mon + 1, tm.tm_mday,
             tm.tm_hour, tm.tm_min, tm.tm_sec, (int)(ms % 1000ULL));
}

static void format_utc_time(unsigned long long ms, char *buf, size_t n) {
    if (!ms) { snprintf(buf, n, "never"); return; }
    time_t s = (time_t)(ms / 1000ULL);
    struct tm tm;
    gmtime_r(&s, &tm);
    snprintf(buf, n, "%02d:%02d:%02d.%03dZ",
             tm.tm_hour, tm.tm_min, tm.tm_sec, (int)(ms % 1000ULL));
}

/* Best-effort uniq: some HID/input devices expose a sysfs "uniq" attribute. */
static void read_uniq(const char *devpath, char *out, size_t n) {
    out[0] = '\0';
    if (!devpath || !*devpath) { snprintf(out, n, "n/a"); return; }
    const char *base = strrchr(devpath, '/');
    base = base ? base + 1 : devpath;
    char path[600];
    if (strncmp(base, "hidraw", 6) == 0)
        snprintf(path, sizeof(path), "/sys/class/hidraw/%s/device/uniq", base);
    else
        snprintf(path, sizeof(path), "/sys/class/input/%s/device/uniq", base);
    FILE *f = fopen(path, "r");
    if (!f) { snprintf(out, n, "n/a"); return; }
    if (!fgets(out, (int)n, f)) out[0] = '\0';
    fclose(f);
    size_t l = strlen(out);
    while (l && (out[l-1] == '\n' || out[l-1] == '\r')) out[--l] = '\0';
    if (!out[0]) snprintf(out, n, "n/a");
}

/* ---------- pad list ---------- */

static Pad *find_pad_by_instance(SDL_JoystickID inst) {
    for (int i = 0; i < MAX_PADS; i++) {
        if (!pads[i].gc && !pads[i].present && !pads[i].removed)
            continue; /* unused slot; instance may be 0 */
        if (pads[i].instance == inst) return &pads[i];
    }
    return NULL;
}

static Pad *selected_pad(void) {
    Pad *p = find_pad_by_instance(selected_instance);
    return (p && p->present) ? p : NULL;
}

static int pad_slot(const Pad *p) {
    if (!p) return -1;
    for (int i = 0; i < MAX_PADS; i++) if (&pads[i] == p) return i;
    return -1;
}

static int alloc_entry(void) {
    for (int i = 0; i < MAX_PADS; i++)
        if (!pads[i].present && !pads[i].removed && !pads[i].gc && !pads[i].name[0])
            return i;
    for (int i = 0; i < MAX_PADS; i++)
        if (!pads[i].present && pads[i].removed && !pads[i].gc)
            return i;
    return -1;
}

static void fill_pad_info(Pad *p, SDL_GameController *gc, SDL_Joystick *js, int idx) {
    p->sdl_index = idx;
    const char *name = SDL_GameControllerName(gc);
    if (!name) name = SDL_JoystickName(js);
    snprintf(p->name, sizeof(p->name), "%s", name ? name : "");
    const char *path = SDL_JoystickPathForIndex(idx);
    snprintf(p->path, sizeof(p->path), "%s", path ? path : "");
    SDL_JoystickGetGUIDString(SDL_JoystickGetGUID(js), p->guid, (int)sizeof(p->guid));
    read_uniq(p->path, p->uniq, sizeof(p->uniq));
    p->has_accel = SDL_GameControllerHasSensor(gc, SDL_SENSOR_ACCEL) ? 1 : 0;
    p->has_gyro = SDL_GameControllerHasSensor(gc, SDL_SENSOR_GYRO) ? 1 : 0;
    if (p->has_accel) SDL_GameControllerSetSensorEnabled(gc, SDL_SENSOR_ACCEL, SDL_TRUE);
    if (p->has_gyro) SDL_GameControllerSetSensorEnabled(gc, SDL_SENSOR_GYRO, SDL_TRUE);
}

static int add_controller_by_index(int idx) {
    if (idx < 0) return -1;
    SDL_GameController *gc = SDL_GameControllerOpen(idx);
    if (!gc) return -1;
    SDL_Joystick *js = SDL_GameControllerGetJoystick(gc);
    if (!js) { SDL_GameControllerClose(gc); return -1; }
    SDL_JoystickID inst = SDL_JoystickInstanceID(js);
    Pad *existing = find_pad_by_instance(inst);
    if (existing) {
        if (existing->present) { SDL_GameControllerClose(gc); return -1; }
        /* Re-attach to a previously removed entry (same instance). */
        existing->gc = gc;
        existing->present = 1;
        existing->removed = 0;
        fill_pad_info(existing, gc, js, idx);
        return pad_slot(existing);
    }
    int slot = alloc_entry();
    if (slot < 0) { SDL_GameControllerClose(gc); return -1; }
    Pad *p = &pads[slot];
    memset(p, 0, sizeof(*p));
    p->gc = gc;
    p->present = 1;
    p->instance = inst;
    p->display_no = next_display_no;
    next_display_no++;
    fill_pad_info(p, gc, js, idx);
    return slot;
}

static int remove_controller_by_instance(SDL_JoystickID inst) {
    Pad *p = find_pad_by_instance(inst);
    if (!p || !p->present) return 0;
    if (p->gc) {
        SDL_GameControllerRumble(p->gc, 0, 0, 0);
        SDL_GameControllerClose(p->gc);
    }
    p->gc = NULL;
    p->present = 0;
    p->removed = 1;
    if (selected_instance == inst) {
        selected_instance = (SDL_JoystickID)-1;
        rumbling = 0;
        rumble_until = 0;
        snprintf(info, sizeof(info),
                 "Gamepad %d removed (inst %lld); select another pad",
                 p->display_no, (long long)inst);
    } else {
        snprintf(info, sizeof(info), "Gamepad %d removed (inst %lld)",
                 p->display_no, (long long)inst);
    }
    return 1;
}

static int collect_present(Pad **out, int max) {
    int n = 0;
    for (int i = 0; i < MAX_PADS; i++)
        if (pads[i].present && n < max) out[n++] = &pads[i];
    for (int i = 1; i < n; i++) {
        Pad *key = out[i];
        int j = i - 1;
        while (j >= 0 && out[j]->display_no > key->display_no) {
            out[j + 1] = out[j];
            j--;
        }
        out[j + 1] = key;
    }
    return n;
}

static int present_count(void) {
    int n = 0;
    for (int i = 0; i < MAX_PADS; i++) if (pads[i].present) n++;
    return n;
}

static void stop_all_rumble(void);

static int select_instance(SDL_JoystickID inst) {
    Pad *p = find_pad_by_instance(inst);
    if (!p || !p->present) return 0;
    if (selected_instance != inst) {
        stop_all_rumble();
        selected_instance = inst;
        snprintf(info, sizeof(info), "Gamepad %d selected (%s, inst %lld)",
                 p->display_no, p->name, (long long)inst);
    }
    return 1;
}

static void select_next(int step) {
    Pad *list[MAX_PADS];
    int n = collect_present(list, MAX_PADS);
    if (n == 0) { snprintf(info, sizeof(info), "no gamepad detected"); return; }
    int cur = -1;
    for (int i = 0; i < n; i++)
        if (list[i]->instance == selected_instance) { cur = i; break; }
    int next = (cur < 0) ? 0 : ((cur + step) % n + n) % n;
    select_instance(list[next]->instance);
}

static void stop_all_rumble(void) {
    for (int i = 0; i < MAX_PADS; i++)
        if (pads[i].present && pads[i].gc)
            SDL_GameControllerRumble(pads[i].gc, 0, 0, 0);
    rumbling = 0;
    rumble_until = 0;
}

/* ---------- rumble (selected pad only) ---------- */

static void do_rumble(int pct, int dur) {
    Pad *p = selected_pad();
    if (!p) {
        snprintf(status, sizeof(status), "no controller selected");
        rumbling = 0;
        rumble_until = 0;
        return;
    }
    if (dur > 5000) dur = 5000;
    if (dur < 0) dur = 0;
    /* Never leave rumble running on a non-selected pad. */
    for (int i = 0; i < MAX_PADS; i++)
        if (pads[i].present && pads[i].gc && &pads[i] != p)
            SDL_GameControllerRumble(pads[i].gc, 0, 0, 0);
    Uint16 val = (Uint16)(pct * 65535 / 100);
    int r = SDL_GameControllerRumble(p->gc, rumble_lo ? val : 0, rumble_hi ? val : 0, (Uint32)dur);
    if (pct == 0 || r < 0) {
        rumbling = 0;
        rumble_until = 0;
    } else {
        rumbling = 1;
        rumble_until = SDL_GetTicks() + (Uint32)dur;
    }
    const char *motor = (rumble_lo && rumble_hi) ? "both" : (rumble_lo ? "low" : "high");
    if (r < 0)
        snprintf(status, sizeof(status), "Gamepad %d rumble FAILED: %s",
                 p->display_no, SDL_GetError());
    else
        snprintf(status, sizeof(status),
                 "Gamepad %d req pct=%d%% val=%u dur=%dms motor=%s -> %s",
                 p->display_no, pct, val, dur, motor,
                 (pct == 0 || r < 0) ? "stopped" : "accepted");
}

/* ---------- input accounting (all pads) ---------- */

static void note_input(SDL_JoystickID inst, int kind) {
    Pad *p = find_pad_by_instance(inst);
    if (!p || !p->present) return;
    if (kind == 0) p->btn_count++;
    else if (kind == 1) p->axis_count++;
    else p->hat_count++;
    p->last_input_utc = now_utc_ms();
}

/* ---------- startup ---------- */

static void startup_pads(void) {
    if (probe_mode) {
        int slot = add_controller_by_index(forced_index);
        if (slot >= 0) select_instance(pads[slot].instance);
        return;
    }
    int n = SDL_NumJoysticks();
    for (int i = 0; i < n; i++) {
        int slot = add_controller_by_index(i);
        if (slot >= 0 && selected_instance == (SDL_JoystickID)-1)
            select_instance(pads[slot].instance);
    }
    if (selected_instance == (SDL_JoystickID)-1) {
        int chosen = -1;
        if (forced_index >= 0) {
            for (int i = 0; i < MAX_PADS; i++)
                if (pads[i].present && pads[i].sdl_index == forced_index) {
                    chosen = i;
                    break;
                }
        }
        if (chosen < 0) {
            for (int i = 0; i < MAX_PADS; i++)
                if (pads[i].present) { chosen = i; break; }
        }
        if (chosen >= 0) select_instance(pads[chosen].instance);
    }
}

/* ---------- drawing ---------- */

static void text(int x, int y, const char *s) {
    SDL_Color c = { 230, 230, 230, 255 };
    SDL_Surface *sf = TTF_RenderText_Blended(font, s, c);
    if (!sf) return;
    SDL_Texture *tx = SDL_CreateTextureFromSurface(ren, sf);
    SDL_Rect r = { x, y, sf->w, sf->h };
    SDL_RenderCopy(ren, tx, NULL, &r);
    SDL_DestroyTexture(tx);
    SDL_FreeSurface(sf);
}

static void bar(int x, int y, int w, int h, double frac) {
    if (frac < -1) frac = -1;
    if (frac > 1) frac = 1;
    SDL_Rect bg = { x, y, w, h };
    SDL_SetRenderDrawColor(ren, 50, 50, 50, 255);
    SDL_RenderFillRect(ren, &bg);
    int cx = x + w / 2;
    int len = (int)((w / 2) * (frac < 0 ? -frac : frac));
    SDL_Rect fg = { frac < 0 ? cx - len : cx, y + 1, len, h - 2 };
    SDL_SetRenderDrawColor(ren, 80, 200, 120, 255);
    SDL_RenderFillRect(ren, &fg);
}

static void set_intensity(int p) {
    if (p < 0) p = 0;
    if (p > 100) p = 100;
    intensity_pct = p;
}

/* ---------- probe mode ---------- */

static int probe_prev_btn[4] = { -1, -1, -1, -1 };
static int probe_prev_axis0 = -99999;

static void draw_probe(Pad *p) {
    int y = 10;
    for (int i = 0; i < 4; i++) {
        int d = p && SDL_GameControllerGetButton(p->gc, (SDL_GameControllerButton)i);
        SDL_Rect sq = { 10 + i * 110, y, 40, 24 };
        SDL_SetRenderDrawColor(ren, d ? 255 : 40, 0, 0, 255);
        SDL_RenderFillRect(ren, &sq);
    }
    int cur[4];
    for (int i = 0; i < 4; i++)
        cur[i] = (p && SDL_GameControllerGetButton(p->gc, (SDL_GameControllerButton)i)) ? 1 : 0;
    int a0 = p ? SDL_GameControllerGetAxis(p->gc, SDL_CONTROLLER_AXIS_LEFTX) : 0;
    if (cur[0] != probe_prev_btn[0] || cur[1] != probe_prev_btn[1] ||
        cur[2] != probe_prev_btn[2] || cur[3] != probe_prev_btn[3] ||
        a0 != probe_prev_axis0) {
        printf("PROBE btn_a=%d btn_b=%d btn_x=%d btn_y=%d axis0=%d\n",
               cur[0], cur[1], cur[2], cur[3], a0);
        fflush(stdout);
        memcpy(probe_prev_btn, cur, sizeof(cur));
        probe_prev_axis0 = a0;
    }
    y += 28;
}

/* ---------- main ---------- */

int main(int argc, char **argv) {
    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--probe") == 0) probe_mode = 1;
        else if (strncmp(argv[i], "--pad-index=", 12) == 0) forced_index = atoi(argv[i] + 12);
        else if (strcmp(argv[i], "--debug-list") == 0) debug_list = 1;
    }
    if (getenv("VINPUT_TESTER_PROBE")) probe_mode = 1;
    const char *pi = getenv("VINPUT_TESTER_PAD_INDEX");
    if (pi) forced_index = atoi(pi);

    if (SDL_Init(SDL_INIT_VIDEO | SDL_INIT_GAMECONTROLLER) != 0) {
        fprintf(stderr, "SDL_Init: %s\n", SDL_GetError());
        return 1;
    }
    if (TTF_Init() != 0) {
        fprintf(stderr, "TTF_Init: %s\n", TTF_GetError());
        SDL_Quit();
        return 1;
    }
    win = SDL_CreateWindow("libvirtualinput Gamepad Tester",
        probe_mode ? 190 : SDL_WINDOWPOS_CENTERED,
        probe_mode ? 20 : SDL_WINDOWPOS_CENTERED,
        probe_mode ? 190 : 900,
        probe_mode ? 20 : 680, 0);
    if (!win) {
        fprintf(stderr, "window: %s\n", SDL_GetError());
        TTF_Quit(); SDL_Quit();
        return 1;
    }
    ren = SDL_CreateRenderer(win, -1, SDL_RENDERER_SOFTWARE);
    font = TTF_OpenFont("/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf", 14);
    if (!ren || !font) {
        fprintf(stderr, "init: %s\n", SDL_GetError());
        if (win) SDL_DestroyWindow(win);
        TTF_Quit(); SDL_Quit();
        return 1;
    }

    next_display_no = 1; /* stable labels start at Gamepad 1 */
    startup_pads();
    if (probe_mode && !selected_pad())
        snprintf(info, sizeof(info), "probe pad index %d not found", forced_index);

    int running = 1;
    while (running) {
        SDL_Event e;
        while (SDL_PollEvent(&e)) {
            switch (e.type) {
            case SDL_QUIT:
                running = 0;
                break;
            case SDL_KEYDOWN:
                if (e.key.repeat) break;
                switch (e.key.keysym.sym) {
                case SDLK_ESCAPE:
                case SDLK_q:
                    running = 0;
                    break;
                case SDLK_TAB:
                    select_next((e.key.keysym.mod & KMOD_SHIFT) ? -1 : 1);
                    break;
                case SDLK_UP:
                    set_intensity(intensity_pct + 5);
                    break;
                case SDLK_DOWN:
                    set_intensity(intensity_pct - 5);
                    break;
                case SDLK_RIGHT:
                    duration_ms += 100;
                    if (duration_ms > 5000) duration_ms = 5000;
                    break;
                case SDLK_LEFT:
                    duration_ms -= 100;
                    if (duration_ms < 0) duration_ms = 0;
                    break;
                case SDLK_1:
                    rumble_lo = 1; rumble_hi = 0;
                    break;
                case SDLK_2:
                    rumble_lo = 0; rumble_hi = 1;
                    break;
                case SDLK_3:
                    rumble_lo = 1; rumble_hi = 1;
                    break;
                case SDLK_SPACE:
                    do_rumble(intensity_pct, duration_ms);
                    break;
                case SDLK_0:
                    stop_all_rumble();
                    snprintf(status, sizeof(status), "stopped");
                    break;
                case SDLK_F1: do_rumble(0, 3000); break;
                case SDLK_F2: do_rumble(10, 3000); break;
                case SDLK_F3: do_rumble(25, 3000); break;
                case SDLK_F4: do_rumble(50, 3000); break;
                case SDLK_F5: do_rumble(75, 3000); break;
                case SDLK_F6: do_rumble(100, 3000); break;
                default: break;
                }
                break;
            case SDL_CONTROLLERDEVICEADDED:
            case SDL_JOYDEVICEADDED: {
                int idx = (e.type == SDL_CONTROLLERDEVICEADDED)
                    ? e.cdevice.which : e.jdevice.which;
                /* Probe mode must not open/attach non-forced pads, otherwise
                 * already-present devices are picked up by late ADD events
                 * and the single-pad probe E2E sees present=2. */
                if (probe_mode && idx != forced_index)
                    break;
                int slot = add_controller_by_index(idx);
                if (slot >= 0) {
                    if (probe_mode) {
                        if (selected_instance == (SDL_JoystickID)-1 ||
                            pads[slot].sdl_index == forced_index)
                            select_instance(pads[slot].instance);
                    } else if (selected_instance == (SDL_JoystickID)-1) {
                        select_instance(pads[slot].instance);
                    }
                }
                break;
            }
            case SDL_CONTROLLERDEVICEREMOVED:
            case SDL_JOYDEVICEREMOVED: {
                SDL_JoystickID inst = (e.type == SDL_CONTROLLERDEVICEREMOVED)
                    ? e.cdevice.which : e.jdevice.which;
                Pad *removed = find_pad_by_instance(inst);
                if (probe_mode && (!removed || removed->sdl_index != forced_index))
                    break;
                remove_controller_by_instance(inst);
                break;
            }
            case SDL_CONTROLLERBUTTONDOWN:
            case SDL_CONTROLLERBUTTONUP:
                note_input(e.cbutton.which, 0);
                break;
            case SDL_CONTROLLERAXISMOTION:
                note_input(e.caxis.which, 1);
                break;
            case SDL_JOYHATMOTION:
                note_input(e.jhat.which, 2);
                break;
            case SDL_MOUSEBUTTONDOWN: {
                int x = e.button.x, y = e.button.y;
                if (!probe_mode) {
                    Pad *list[MAX_PADS];
                    int n = collect_present(list, MAX_PADS);
                    for (int i = 0; i < n && i < MAX_ROWS; i++) {
                        int ry = 380 + i * 18;
                        if (x >= 10 && x < 890 && y >= ry && y < ry + 16) {
                            select_instance(list[i]->instance);
                            break;
                        }
                    }
                }
                /* Existing rumble controls (selected pad only). */
                int pcts[6] = { 0, 10, 25, 50, 75, 100 };
                for (int i = 0; i < 6; i++) {
                    SDL_Rect b = { 20 + i * 90, 600, 80, 30 };
                    if (x >= b.x && x < b.x + b.w && y >= b.y && y < b.y + b.h)
                        do_rumble(pcts[i], 3000);
                }
                for (int i = 0; i < 3; i++) {
                    SDL_Rect b = { 600 + i * 90, 600, 80, 30 };
                    if (x >= b.x && x < b.x + b.w && y >= b.y && y < b.y + b.h) {
                        rumble_lo = (i != 2);
                        rumble_hi = (i != 0);
                    }
                }
                if (y >= 560 && y < 580 && x >= 20 && x < 820)
                    set_intensity((x - 20) * 100 / 800);
                if (y >= 582 && y < 596 && x >= 20 && x < 820)
                    duration_ms = (x - 20) * 5000 / 800;
                break;
            }
            default:
                break;
            }
        }

        SDL_SetRenderDrawColor(ren, 20, 20, 20, 255);
        SDL_RenderClear(ren);
        Pad *p = selected_pad();
        char line[1024];
        char last_full[64];
        char last_short[40];
        int total_events = p ? (int)(p->btn_count + p->axis_count + p->hat_count) : 0;
        format_utc_full(p ? p->last_input_utc : 0, last_full, sizeof(last_full));
        format_utc_time(p ? p->last_input_utc : 0, last_short, sizeof(last_short));

        if (debug_list && SDL_GetTicks() >= next_debug_ms) {
            next_debug_ms = SDL_GetTicks() + 1000;
            fprintf(stderr, "DEBUG window_id=%u next_display_no=%d\n",
                    SDL_GetWindowID(win), next_display_no);
            Pad *list[MAX_PADS];
            int n = collect_present(list, MAX_PADS);
            fprintf(stderr, "DEBUG present=%d selected=%lld info=%s status=%s\n", n,
                    selected_instance == (SDL_JoystickID)-1
                        ? -1LL : (long long)selected_instance, info, status);
            for (int i = 0; i < n; i++) {
                Pad *q = list[i];
                fprintf(stderr,
                        "DEBUG pad no=%d inst=%lld sdl#%d name=%s path=%s guid=%s uniq=%s B=%u A=%u H=%u last=%s\n",
                        q->display_no, (long long)q->instance, q->sdl_index, q->name,
                        q->path, q->guid, q->uniq, q->btn_count, q->axis_count,
                        q->hat_count, last_short);
            }
        }

        int y = 10;
        text(10, y, "libvirtualinput Gamepad Tester (multi)"); y += 22;
        if (p)
            snprintf(line, sizeof(line),
                     "Selected: Gamepad %d  %s  |  inst %lld  |  sdl#%d  |  connected YES",
                     p->display_no, p->name, (long long)p->instance, p->sdl_index);
        else
            snprintf(line, sizeof(line),
                     "Selected: none  |  present %d  |  plug in a gamepad or press TAB",
                     present_count());
        text(10, y, line); y += 20;
        if (p)
            snprintf(line, sizeof(line), "path=%s  guid=%s  uniq=%s  sensors=%s%s",
                     p->path, p->guid, p->uniq,
                     p->has_accel ? "accel " : "", p->has_gyro ? "gyro" : "");
        else
            snprintf(line, sizeof(line), "path=-  guid=-  uniq=-  sensors=-");
        text(10, y, line); y += 20;
        snprintf(line, sizeof(line),
                 "events: B=%u A=%u H=%u total=%d  last input=%s",
                 p ? p->btn_count : 0u, p ? p->axis_count : 0u,
                 p ? p->hat_count : 0u, total_events, last_full);
        text(10, y, line); y += 22;

        snprintf(line, sizeof(line), "Buttons:"); text(10, y, line); y += 16;
        for (int i = 0; i < 16; i++) {
            int d = p && SDL_GameControllerGetButton(p->gc, (SDL_GameControllerButton)i);
            snprintf(line, sizeof(line), "%s[%s] ", btn_names[i], d ? "X" : " ");
            text(10 + (i % 8) * 110, y + (i / 8) * 16, line);
        }
        y += 32;

        for (int i = 0; i < 6; i++) {
            int v = p ? SDL_GameControllerGetAxis(p->gc, (SDL_GameControllerAxis)i) : 0;
            snprintf(line, sizeof(line), "%s = %d", axis_names[i], v);
            text(10, y, line);
            bar(200, y, 500, 14, v / 32768.0);
            y += 18;
        }
        if (p && p->has_accel) {
            float a[3] = { 0, 0, 0 };
            SDL_GameControllerGetSensorData(p->gc, SDL_SENSOR_ACCEL, a, 3);
            snprintf(line, sizeof(line), "Accel (m/s^2):  X=%.3f  Y=%.3f  Z=%.3f",
                     a[0], a[1], a[2]);
            text(10, y, line); y += 18;
        }
        if (p && p->has_gyro) {
            float g[3] = { 0, 0, 0 };
            SDL_GameControllerGetSensorData(p->gc, SDL_SENSOR_GYRO, g, 3);
            snprintf(line, sizeof(line), "Gyro (rad/s):   X=%.3f  Y=%.3f  Z=%.3f",
                     g[0], g[1], g[2]);
            text(10, y, line); y += 18;
        }

        rumbling = (SDL_GetTicks() < rumble_until);
        snprintf(line, sizeof(line),
                 "Rumble: %s  %d%% (%u/65535)  dur=%dms  motor=%s  %s",
                 p ? "to selected" : "NO SELECTION", intensity_pct,
                 (unsigned)(intensity_pct * 65535 / 100), duration_ms,
                 (rumble_lo && rumble_hi) ? "both" : (rumble_lo ? "low" : "high"),
                 rumbling ? "RUNNING" : "stopped");
        text(10, y, line); y += 18;
        snprintf(line, sizeof(line), "Result: %s", status);
        text(10, y, line); y += 18;
        if (info[0]) {
            snprintf(line, sizeof(line), "Info: %s", info);
            text(10, y, line); y += 18;
        }

        if (probe_mode) {
            draw_probe(p);
        } else {
            /* Gamepad list / selection rows. */
            Pad *list[MAX_PADS];
            int n = collect_present(list, MAX_PADS);
            int gy = 344;
            snprintf(line, sizeof(line), "Gamepads (present %d): click a row or TAB/SHIFT+TAB to switch",
                     present_count());
            text(10, gy, line);
            text(10, gy + 18,
                 "Unselected pads are monitored: B/A/H counts and last input update below.");
            for (int i = 0; i < n && i < MAX_ROWS; i++) {
                Pad *q = list[i];
                int ry = 380 + i * 18;
                SDL_Rect row = { 10, ry, 880, 16 };
                int sel = (q->instance == selected_instance);
                SDL_SetRenderDrawColor(ren, sel ? 40 : 90, sel ? 100 : 90, sel ? 60 : 110, 255);
                SDL_RenderFillRect(ren, &row);
                snprintf(line, sizeof(line),
                         "Gamepad %d  %s  inst=%lld  sdl#%d  B%u A%u H%u  last=%s%s",
                         q->display_no, q->name, (long long)q->instance, q->sdl_index,
                         q->btn_count, q->axis_count, q->hat_count, last_short,
                         sel ? "  [SELECTED]" : "");
                text(16, ry + 1, line);
            }
            if (n > MAX_ROWS) {
                snprintf(line, sizeof(line), "+%d more (TAB to switch)", n - MAX_ROWS);
                text(16, 380 + MAX_ROWS * 18 + 2, line);
            }
            if (info[0]) {
                /* The Info line was drawn above; keep it visible near the list. */
            }
        }

        /* Existing controls/sliders/buttons/keys. */
        bar(20, 560, 800, 16, intensity_pct / 100.0);
        bar(20, 582, 800, 12, duration_ms / 5000.0);
        const char *nm[6] = { "0%", "10%", "25%", "50%", "75%", "100%" };
        for (int i = 0; i < 6; i++) {
            SDL_Rect b = { 20 + i * 90, 600, 80, 30 };
            SDL_SetRenderDrawColor(ren, 70, 120, 180, 255);
            SDL_RenderFillRect(ren, &b);
            char t[16];
            snprintf(t, sizeof(t), "%s", nm[i]);
            text(b.x + 8, b.y + 6, t);
        }
        const char *mn[3] = { "low", "both", "high" };
        for (int i = 0; i < 3; i++) {
            SDL_Rect b = { 600 + i * 90, 600, 80, 30 };
            SDL_SetRenderDrawColor(ren,
                (i == 0 && rumble_lo) || (i == 1 && rumble_lo && rumble_hi) || (i == 2 && rumble_hi) ? 70 : 120,
                (i == 0 && rumble_lo) || (i == 1 && rumble_lo && rumble_hi) || (i == 2 && rumble_hi) ? 180 : 120,
                90, 255);
            SDL_RenderFillRect(ren, &b);
            text(b.x + 8, b.y + 6, mn[i]);
        }
        text(10, 636,
             "TAB/SHIFT+TAB switch  UP/DOWN intensity  LEFT/RIGHT duration  1/2/3 motor");
        text(10, 654,
             "SPACE rumble (selected only)  0 stop  F1-F6 3s tests  ESC quit  click a Gamepad row");
        SDL_RenderPresent(ren);
        SDL_Delay(16);
    }

    stop_all_rumble();
    for (int i = 0; i < MAX_PADS; i++)
        if (pads[i].gc) SDL_GameControllerClose(pads[i].gc);
    TTF_CloseFont(font);
    SDL_DestroyRenderer(ren);
    SDL_DestroyWindow(win);
    TTF_Quit();
    SDL_Quit();
    return 0;
}
