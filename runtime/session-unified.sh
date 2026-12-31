#!/bin/sh
# SPDX-License-Identifier: MPL-2.0
# Unified Wayland-native Labwc session (P21 unified-rc1).
#
# Broker -> persistent virtual input -> Labwc (headless) ->
# vinput-wayland bridge -> Wayland-native terminal/menu.
#
# This script does NOT start Sunshine and does not use Xwayland.  The
# entrypoint/stack starts Sunshine after this reports READY_OK.  Environment:
#   VINPUT_PREFIX, VINPUT_SOCKET, XDG_RUNTIME_DIR, HOME,
#   WLR_RENDERER (pixman for CPU; unset/default for GPU),
#   LABWC_OUTPUT_MODE, READY_TIMEOUT.
set -u

export HOME="${HOME:-/tmp/wlhome}"
export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/tmp/wlhome/xdg}"
export VINPUT_PREFIX="${VINPUT_PREFIX:-/opt/libvirtualinput}"
export VINPUT_SOCKET="${VINPUT_SOCKET:-$XDG_RUNTIME_DIR/control.sock}"
export VINPUT_MODE=virtual VINPUT_REAL_INPUT=deny
export LANG=C.UTF-8
export XKB_DEFAULT_LAYOUT=us
export WLR_BACKENDS=headless
export WLR_LIBINPUT_NO_EVENTS=1
# Do not export DISPLAY: Wayland-native is the standard path and Xwayland
# is not a required or implicit fallback.  The terminal wrapper also
# unsets DISPLAY and forces GDK_BACKEND=wayland.
unset DISPLAY WAYLAND_DISPLAY WAYLAND_SOCKET

RUN_SECS="${1:-0}"
READY_TIMEOUT="${READY_TIMEOUT:-30}"
V="$VINPUT_PREFIX/current"
[ -x "$V/bin/vinputd" ] || V="$VINPUT_PREFIX"
mkdir -p -m700 "$HOME" "$XDG_RUNTIME_DIR" /tmp/.X11-unix
chmod 1777 /tmp/.X11-unix 2>/dev/null || true

CHILDREN=""
cleanup() {
    for pid in $CHILDREN; do kill "$pid" 2>/dev/null || true; done
    if [ -n "${DBUS_PID:-}" ]; then kill "$DBUS_PID" 2>/dev/null || true; fi
}
trap cleanup EXIT INT TERM
fail() { echo "READY_FAIL reason=$1 stage=$2"; exit 1; }
wait_until() {
    _t=0
    while [ "$_t" -lt "$READY_TIMEOUT" ]; do
        "$@" >/dev/null 2>&1 && return 0
        sleep 0.25; _t=$((_t + 1))
    done
    return 1
}

CFG="$HOME/.config/labwc"
mkdir -p "$CFG"

TERM_BIN=""
for cand in xfce4-terminal weston-terminal; do
    if command -v "$cand" >/dev/null 2>&1; then TERM_BIN="$cand"; break; fi
done

terminal_cmd() {
    _t="$1"
    shift
    case "$_t" in
        xfce4-terminal)
            printf 'env -u DISPLAY GDK_BACKEND=wayland %s --disable-server' "$_t"
            ;;
        *)
            printf 'env -u DISPLAY GDK_BACKEND=wayland %s' "$_t"
            ;;
    esac
    if [ "$#" -gt 0 ]; then
        printf ' %s' "$*"
    fi
}

_TERM_LAUNCH="$(terminal_cmd "${TERM_BIN:-true}")"

_write_rc_xml() {
    cat > "$CFG/rc.xml" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<labwc_config>
  <core>
  </core>
  <keyboard>
    <default />
    <keybind key="A-Return">
      <action name="Execute"><command>$_TERM_LAUNCH</command></action>
    </keybind>
    <keybind key="C-A-Space">
      <action name="ShowMenu"><menu>root-menu</menu></action>
    </keybind>
  </keyboard>
  <mouse>
    <default />
    <context name="Root">
      <mousebind button="Right" action="Press">
        <action name="ShowMenu"><menu>root-menu</menu></action>
      </mousebind>
    </context>
  </mouse>
</labwc_config>
EOF
}

# Test/generate-only path: write the same rc.xml without starting the
# broker/compositor.  The production path below is unchanged.
if [ "${LVI_RC_GENERATE_ONLY:-0}" = 1 ]; then
    _write_rc_xml
    exit 0
fi

# Refuse a second compositor and stale runtime sockets from a previous
# instance in the container layer.  The entrypoint also cleans these, but
# the session is fail-closed on its own.
if pgrep -x labwc >/dev/null 2>&1; then
    echo "[session-unified] ERROR: labwc already running; refusing to start" >&2
    exit 1
fi
rm -f "$XDG_RUNTIME_DIR"/wayland-* "$XDG_RUNTIME_DIR"/*.lock "$XDG_RUNTIME_DIR/control.sock"
if pgrep -x vinputd >/dev/null 2>&1; then
    kill "$(pgrep -x vinputd | head -1)" 2>/dev/null || true
    sleep 0.5
fi
rm -f "$XDG_RUNTIME_DIR/control.sock"

# D-Bus session
if [ -z "${DBUS_SESSION_BUS_ADDRESS:-}" ] && command -v dbus-launch >/dev/null 2>&1; then
    eval "$(dbus-launch --sh-syntax)"
    DBUS_PID="${DBUS_SESSION_BUS_PID:-}"
fi
echo "dbus=${DBUS_SESSION_BUS_ADDRESS:-none}"

# Broker and persistent input profiles
[ -x "$V/bin/vinputd" ] || fail broker-binary-missing broker
"$V/bin/vinputd" --socket "$VINPUT_SOCKET" >"$HOME/vinputd.log" 2>&1 &
DPID=$!; CHILDREN="$CHILDREN $DPID"
wait_until test -S "$VINPUT_SOCKET" || fail broker-socket broker
for prof in vinput-keyboard-v1 vinput-mouse-rel-v1 vinput-mouse-abs-v1 vinput-gamepad0-v1; do
    "$V/bin/vinputctl" persist create "$prof" >/dev/null 2>&1 || true
done
echo "broker ready pid=$DPID"

# Labwc configuration: minimal Openbox-like desktop, Wayland-native terminal,
# generated menu with Gamepad Test.  Xwayland is intentionally not used.
_write_rc_xml

# Generate the full root menu (static Terminal/File Manager/Gamepad Test
# plus installed application categories).  The generator is the pinned
# labwc-menu-generator; the helper wraps terminal launches Wayland-native.
if ! LANG=C.UTF-8 LABWC_TERMINAL="$TERM_BIN" /usr/bin/python3 \
        /usr/local/bin/labwc-menu-pipe.py full > "$CFG/menu.xml.tmp" \
        2>"$HOME/menu-gen.log"; then
    echo "[session-unified] menu generation failed (see $HOME/menu-gen.log); using fallback menu" >&2
    cat > "$CFG/menu.xml.tmp" <<'XML'
<?xml version="1.0" encoding="UTF-8"?>
<openbox_menu>
  <menu id="root-menu">
    <item label="Terminal">
      <action name="Execute"><command>env -u DISPLAY GDK_BACKEND=wayland xfce4-terminal --disable-server</command></action>
    </item>
    <item label="Gamepad Test">
      <action name="Execute"><command>gamepad_tester</command></action>
    </item>
    <item label="File Manager">
      <action name="Execute"><command>thunar</command></action>
    </item>
  </menu>
</openbox_menu>
XML
else
    mv "$CFG/menu.xml.tmp" "$CFG/menu.xml"
fi
if [ -n "$TERM_BIN" ]; then
    printf '%s\n' "$(terminal_cmd "$TERM_BIN")" > "$CFG/autostart"
else
    printf 'true\n' > "$CFG/autostart"
fi
chmod +x "$CFG/autostart"

# Consumer preload for Labwc and its children.  The bridge forwards only
# keyboard+pointer; SDL/gamepad enumeration uses the udev shim in this
# consumer scope.
VI_LIB="$V/lib"
if [ -e "$VI_LIB/libvinput-preload.so" ] && [ -e "$VI_LIB/i386/libvinput-preload.so" ]; then
    case ":${LD_LIBRARY_PATH:-}:" in
        *":$VI_LIB:"*|*":$VI_LIB/i386:"*) : ;;
        *) export LD_LIBRARY_PATH="$VI_LIB:$VI_LIB/i386${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" ;;
    esac
    case ":${LD_PRELOAD:-}:" in
        *":libvinput-preload.so:"*) : ;;
        *) export LD_PRELOAD="libvinput-preload.so${LD_PRELOAD:+:$LD_PRELOAD}" ;;
    esac
    if [ -e "$VI_LIB/libvinput-udev.so" ] || [ -e "$VI_LIB/i386/libvinput-udev.so" ]; then
        case ":${LD_PRELOAD:-}:" in
            *":libvinput-udev.so:"*) : ;;
            *) export LD_PRELOAD="$LD_PRELOAD:libvinput-udev.so" ;;
        esac
    fi
else
    case ":${LD_PRELOAD:-}:" in
        *":$VI_LIB/libvinput-preload.so:"*) : ;;
        *) export LD_PRELOAD="$VI_LIB/libvinput-preload.so${LD_PRELOAD:+:$LD_PRELOAD}" ;;
    esac
    if [ -e "$VI_LIB/libvinput-udev.so" ]; then
        case ":${LD_PRELOAD:-}:" in
            *":libvinput-udev.so:"*) : ;;
            *) export LD_PRELOAD="$LD_PRELOAD:$VI_LIB/libvinput-udev.so" ;;
        esac
    fi
fi
export VINPUT_MODE=virtual VINPUT_ROLE=consumer VINPUT_REAL_INPUT=deny

# Labwc (headless).  WLR_RENDERER is unset for GPU (default/NVIDIA) and
# pixman for CPU; the entrypoint sets it per mode.
labwc >"$HOME/labwc.log" 2>&1 &
LPID=$!; CHILDREN="$CHILDREN $LPID"

# Detect the actual compositor socket; do not hardcode wayland-0/1.
SOCK=""
_t=0
while [ $_t -lt $((READY_TIMEOUT * 4)) ]; do
    for f in "$XDG_RUNTIME_DIR"/wayland-*; do
        case "$f" in *.lock) continue;; esac
        [ -S "$f" ] && SOCK="${f##*/}" && break
    done
    [ -n "$SOCK" ] && break
    sleep 0.25; _t=$((_t + 1))
done
[ -n "$SOCK" ] || fail labwc-socket labwc
export WAYLAND_DISPLAY="$SOCK"
echo "labwc ready pid=$LPID socket=$SOCK renderer=${WLR_RENDERER:-default}"

# Input bridge (keyboard/pointer -> Wayland seat).  Fail closed if the
# bridge is missing or not ready; Sunshine must not start without input.
VINPUT_WAYLAND_BIN="${VINPUT_WAYLAND_BIN:-$V/bin/vinput-wayland}"
if [ ! -x "$VINPUT_WAYLAND_BIN" ]; then
    fail vinput-wayland-missing bridge
fi
BRIDGE_LOG="$HOME/bridge.log"
: > "$BRIDGE_LOG" 2>/dev/null || fail bridge-log-unwritable bridge
LD_PRELOAD="$LD_PRELOAD" VINPUT_MODE=virtual VINPUT_ROLE=consumer \
    VINPUT_REAL_INPUT=deny \
    "$VINPUT_WAYLAND_BIN" >"$BRIDGE_LOG" 2>&1 &
BPID=$!; CHILDREN="$CHILDREN $BPID"
bridge_ready=0
_t=0
while [ $_t -lt 40 ]; do
    grep -q "ready (seat=" "$BRIDGE_LOG" 2>/dev/null && { bridge_ready=1; break; }
    kill -0 "$BPID" 2>/dev/null || break
    sleep 0.25; _t=$((_t + 1))
done
if [ "$bridge_ready" != 1 ]; then
    echo "[session-unified] ERROR: vinput-wayland not ready; log follows" >&2
    cat "$BRIDGE_LOG" >&2 || true
    fail bridge-not-ready bridge
fi
echo "bridge ready pid=$BPID bin=$VINPUT_WAYLAND_BIN"

# Terminal autostart (Wayland-native).  The menu also has Gamepad Test.
if [ -n "$TERM_BIN" ]; then
    wait_until pgrep -x "$TERM_BIN" >/dev/null 2>&1 \
        || echo "[session-unified] WARN: $TERM_BIN not yet running (see $HOME/labwc.log)" >&2
fi

# Optional output mode (e.g. 1920x1080 or 1920x1080@120).
if [ -n "${LABWC_OUTPUT_MODE:-}" ]; then
    _attempt=0
    until wlr-randr --output HEADLESS-1 --custom-mode "$LABWC_OUTPUT_MODE" >/dev/null 2>&1; do
        _attempt=$((_attempt + 1))
        if [ "$_attempt" -ge 40 ]; then
            echo "[session-unified] WARN: could not apply output mode $LABWC_OUTPUT_MODE; continuing at default" >&2
            break
        fi
        sleep 0.5
    done
    echo "output mode requested: $LABWC_OUTPUT_MODE"
fi

echo "READY_OK mode=${LVI_MODE:-unknown} display=native-wayland broker=$VINPUT_SOCKET socket=$SOCK"
if [ "$RUN_SECS" != "0" ]; then sleep "$RUN_SECS"; else wait; fi