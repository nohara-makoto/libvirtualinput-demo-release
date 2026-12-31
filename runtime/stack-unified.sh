#!/bin/sh
# SPDX-License-Identifier: MPL-2.0
# stack-unified — one startup attempt for entrypoint-unified.
#
# Runs as a child of PID 1 in its own session/process group.  Starts the
# unified Wayland session, PipeWire/null sink, and Sunshine, performs the
# mode-specific post-check, writes /tmp/state/ready on success or
# /tmp/state/failure on failure, and cleans up its children on exit.
#
# The entrypoint owns mode selection/fallback and process-group cleanup.
# This script does not assume cgroup creation privileges.
set -u

MODE="${LVI_MODE:-cpu}"
ENCODER="${LVI_ENCODER:-libx264}"
STATE="${XDG_STATE_HOME:-/tmp/state}"
RUNTIME="${XDG_RUNTIME_DIR:-/tmp/wlhome/xdg}"
LOG="${LVI_STACK_LOG:-${XDG_STATE_HOME:-/tmp/state}/rootful.log}"
VINPUT_SOCKET="${VINPUT_SOCKET:-$RUNTIME/control.sock}"
export VINPUT_SOCKET
READY_FILE="$STATE/ready"
FAIL_FILE="$STATE/failure"
mkdir -p "$STATE" "$RUNTIME" /tmp/.X11-unix
chmod 1777 /tmp/.X11-unix 2>/dev/null || true

log() { echo "[stack-unified $MODE/$ENCODER] $*" | tee -a "$LOG"; }
fail() {
    _stage="${1:-unknown}"; _reason="${2:-unknown}"
    echo "FAIL stage=$_stage reason=$_reason" | tee "$FAIL_FILE" >>"$LOG"
    exit 1
}
cleanup_children() {
    for pid in ${SESSION_PID:-} ${SUNSHINE_PID:-} ${PW_PID:-} ${WP_PID:-} ${PULSE_PID:-}; do
        kill -TERM "$pid" 2>/dev/null || true
    done
    sleep 1
    for pid in ${SESSION_PID:-} ${SUNSHINE_PID:-} ${PW_PID:-} ${WP_PID:-} ${PULSE_PID:-}; do
        kill -KILL "$pid" 2>/dev/null || true
    done
}
trap 'cleanup_children; exit 1' TERM INT

# Auto GPU fallback: clean this attempt's children/sockets, record the
# reason, and re-exec the same stack process as a CPU attempt.  The
# process group/session and PID 1 ownership are preserved; no cgroup
# creation is used.
fallback_cpu() {
    _reason="$1"
    log "AUTO GPU fallback -> CPU: $_reason"
    printf '%s AUTO_FALLBACK reason=%s\n' "$(date -u +%FT%TZ)" "$_reason" >> /tmp/fallback.log
    printf 'AUTO_FALLBACK reason=%s\n' "$_reason" > "$STATE/fallback"
    cleanup_children
    sleep 1
    rm -f "$RUNTIME"/wayland-* "$RUNTIME"/*.lock "$RUNTIME/control.sock" \
          "$RUNTIME"/pipewire-0* "$RUNTIME"/pulse 2>/dev/null || true
    rm -f "$READY_FILE" "$FAIL_FILE"
    exec env LVI_MODE=cpu LVI_ENCODER=libx264 LVI_FINAL_MODE=cpu \
        /usr/local/bin/stack-unified.sh
}

# Clean stale runtime sockets/locks from a previous attempt in this
# container layer.  State/certs are preserved.
rm -f "$RUNTIME"/wayland-* "$RUNTIME"/*.lock "$RUNTIME/control.sock" \
      "$RUNTIME/pipewire-0*" "$RUNTIME/pulse" 2>/dev/null || true
rm -rf "$RUNTIME/dbus-1" 2>/dev/null || true
rm -f /tmp/.X11-unix/X0 /tmp/.X11-unix/X0-lock 2>/dev/null || true
rm -f "$READY_FILE" "$FAIL_FILE"
: > "$LOG"

V="${VINPUT_PREFIX:-/opt/libvirtualinput}/current"
[ -x "$V/bin/vinputd" ] || V="${VINPUT_PREFIX:-/opt/libvirtualinput}"

# Session (broker + Labwc + bridge + terminal/menu).  It prints READY_OK
# with the actual Wayland socket.
log "starting session (mode=$MODE encoder=$ENCODER)"
"/usr/local/bin/session-unified.sh" >>"$LOG" 2>&1 &
SESSION_PID=$!
SESSION_READY=0
_i=0
while [ "$_i" -lt 240 ]; do
    if grep -q '^READY_OK ' "$LOG" 2>/dev/null; then SESSION_READY=1; break; fi
    if ! kill -0 "$SESSION_PID" 2>/dev/null; then
        fail session-exit "session-unified exited before READY_OK"
    fi
    sleep 0.5; _i=$((_i + 1))
done
[ "$SESSION_READY" = 1 ] || fail session-ready-timeout "session-unified did not report READY_OK"
SOCK="$(grep '^READY_OK ' "$LOG" | tail -1 | sed -n 's/.*socket=\([^ ]*\).*/\1/p')"
[ -n "${SOCK:-}" ] || fail session-socket-unknown "READY_OK lacks socket"
export WAYLAND_DISPLAY="$SOCK"
export XDG_RUNTIME_DIR="$RUNTIME"
log "session READY socket=$SOCK"

# For a GPU attempt, verify the compositor's actual renderer before
# starting Sunshine.  If it is software and the final mode is auto, exit
# 10 so the entrypoint can clean up and retry CPU.  For explicit gpu, a
# software/no-GPU result is fail-fast.  CPU attempts skip this check.
ATTEMPT="${LVI_MODE:-cpu}"
FINAL="${LVI_FINAL_MODE:-$ATTEMPT}"
if [ "$ATTEMPT" = gpu ]; then
    if /usr/local/bin/gpu-preflight --wayland >"$STATE/preflight.txt" 2>&1; then
        :
    else
        _rc=$?
        if [ "$_rc" = 1 ]; then
            _info="$(tr '\n' ' ' < "$STATE/preflight.txt" 2>/dev/null)"
            if [ "$FINAL" = auto ]; then
                fallback_cpu "gpu-preflight CPU/software: $_info"
            fi
            fail gpu-preflight "gpu-preflight reports CPU/software: $_info"
        fi
        # inconclusive: continue; the encoder post-check and diagnostics
        # will report the actual result.
    fi
fi

# PipeWire/WirePlumber/Pulse and a null sink for Sunshine.  This is common
# infrastructure: failure here is NOT a GPU fallback reason.
log "starting PipeWire/WirePlumber/pipewire-pulse"
command -v pipewire >/dev/null 2>&1 && pipewire >>"$LOG" 2>&1 &
PW_PID=$!
command -v wireplumber >/dev/null 2>&1 && wireplumber >>"$LOG" 2>&1 &
WP_PID=$!
command -v pipewire-pulse >/dev/null 2>&1 && pipewire-pulse >>"$LOG" 2>&1 &
PULSE_PID=$!
_pi=0
while [ "$_pi" -lt 40 ]; do
    if pactl info >/dev/null 2>&1; then break; fi
    sleep 0.25; _pi=$((_pi + 1))
done
if ! pactl info >/dev/null 2>&1; then
    fail pipewire-unavailable "pactl/pipewire did not become ready"
fi
if ! pactl load-module module-null-sink sink_name=vinput \
        sink_properties=device.description=VirtualInput >/dev/null 2>&1; then
    # An existing vinput sink is acceptable on retry/restart.
    pactl list short sinks 2>/dev/null | grep -q 'vinput' \
        || fail pipewire-sink-failed "could not create/verify null sink vinput"
fi
pactl set-default-sink vinput >/dev/null 2>&1 || true
log "PipeWire ready; null sink vinput"

# Certificates (persisted in STATE; generated once).
if [ ! -f "$STATE/pkey" ] || [ ! -f "$STATE/cert" ]; then
    openssl req -x509 -newkey rsa:2048 -nodes -keyout "$STATE/pkey" \
        -out "$STATE/cert" -days 3650 -subj /CN=localhost >/dev/null 2>&1 \
        || fail cert-generation "openssl failed"
    chmod 600 "$STATE/pkey"
fi

# Sunshine config: Wayland wlr capture, explicit encoder, standard ports,
# no ICC/custom capture, no audio_sink (Sunshine creates its own sinks).
# CSRF allowlist is generated/validated by csrf-origins.sh from explicit
# publish hosts and/or SUNSHINE_CSRF_ALLOWED_ORIGINS; invalid/missing input
# fails closed rather than weakening CSRF.
CONF="$STATE/sunshine.conf"
CSRF_WEB_PORT=$(( ${PORT:-47989} + 1 ))
if ! CSRF_ORIGINS="$(/usr/local/bin/csrf-origins.sh --web-port "$CSRF_WEB_PORT")"; then
    fail csrf-origins-invalid "could not generate/validate CSRF allowlist; set SUNSHINE_CSRF_ALLOWED_ORIGINS or LVI_CSRF_PUBLISH_HOSTS"
fi
log "CSRF allowlist origins=$(printf '%s' "$CSRF_ORIGINS" | tr ',' ',' | awk -F, '{print NF}')"
{
    echo "capture = wlr"
    echo "encoder = $ENCODER"
    echo "gamepad = ${GAMEPAD:-switch}"
    echo "controller = enabled"
    echo "keyboard = enabled"
    echo "mouse = enabled"
    echo "system_tray = disabled"
    echo "upnp = disabled"
    echo "global_prepared = true"
    echo "file_state = $STATE/sunshine-state.json"
    echo "log_path = $STATE/sunshine.log"
    echo "pkey = $STATE/pkey"
    echo "cert = $STATE/cert"
    echo "port = ${PORT:-47989}"
    [ -n "${SUNSHINE_SWITCH_RUMBLE_MODE:-}" ] && echo "switch_rumble_mode = $SUNSHINE_SWITCH_RUMBLE_MODE"
    echo "csrf_allowed_origins = $CSRF_ORIGINS"
} > "$CONF"
log "Sunshine config: encoder=$ENCODER capture=wlr port=${PORT:-47989} icc_buffer=unset"

# Start Sunshine as a producer with the libvirtualinput preload.  The udev
# shim is for consumers; Sunshine is the producer.  Do not set
# SUNSHINE_ICC_BUFFER: the 30662b32 build uses upstream SHM/DMA-BUF.
unset SUNSHINE_ICC_BUFFER
log "starting Sunshine"
env VINPUT_MODE=virtual VINPUT_ROLE=producer VINPUT_REAL_INPUT=deny \
    VINPUT_PERSIST=1 VINPUT_SOCKET="$VINPUT_SOCKET" \
    LD_PRELOAD="$V/lib/libvinput-preload.so" \
    WAYLAND_DISPLAY="$SOCK" XDG_RUNTIME_DIR="$RUNTIME" \
    /usr/bin/sunshine "$CONF" >>"$LOG" 2>&1 &
SUNSHINE_PID=$!

# Wait for encoder/capture readiness.  GPU mode requires NVIDIA H.264/HEVC;
# CPU mode requires libx264 software.  AV1 is not required.
_si=0
ENCODER_LINE=""
while [ "$_si" -lt 240 ]; do
    ENCODER_LINE="$(grep -E 'Found (H\.264|HEVC) encoder:' "$LOG" 2>/dev/null | tail -1 || true)"
    case "$MODE/$ENCODER" in
        cpu/libx264)
            printf '%s' "$ENCODER_LINE" | grep -q 'Found H.264 encoder: libx264 \[software\]' && break
            ;;
        gpu/nvenc)
            if printf '%s' "$ENCODER_LINE" | grep -qE 'Found (H\.264|HEVC) encoder: .*nvenc \[nvenc\]'; then
                break
            fi
            ;;
        gpu/libx264)
            # Explicit mixed diagnostic: GPU rendering + CPU encoding.
            printf '%s' "$ENCODER_LINE" | grep -q 'Found H.264 encoder: libx264 \[software\]' && break
            ;;
        *)
            fail bad-mode "unhandled mode/encoder $MODE/$ENCODER"
            ;;
    esac
    if ! kill -0 "$SUNSHINE_PID" 2>/dev/null; then
        if [ "$ATTEMPT" = gpu ] && [ "$FINAL" = auto ] && [ "$ENCODER" = nvenc ]; then
            fallback_cpu "Sunshine exited before NVENC readiness"
        fi
        fail sunshine-exit "Sunshine exited before encoder readiness"
    fi
    sleep 0.5; _si=$((_si + 1))
done
if [ "$_si" -ge 240 ]; then
    if [ "$ATTEMPT" = gpu ] && [ "$FINAL" = auto ] && [ "$ENCODER" = nvenc ]; then
        fallback_cpu "NVENC H.264/HEVC readiness timeout"
    fi
    if [ "$ATTEMPT" = gpu ] && [ "$FINAL" = gpu ] && [ "$ENCODER" = nvenc ]; then
        fail gpu-encoder "NVENC H.264/HEVC readiness timeout"
    fi
    fail encoder-readiness-timeout "no matching encoder line for $MODE/$ENCODER"
fi

# Give Sunshine a short settle window after the encoder line.  The first
# log line can appear just before a fatal post-initialisation exit; detect
# that here instead of declaring READY for a dead producer.
sleep 2
if ! kill -0 "$SUNSHINE_PID" 2>/dev/null; then
    if [ "$ATTEMPT" = gpu ] && [ "$FINAL" = auto ] && [ "$ENCODER" = nvenc ]; then
        fallback_cpu "Sunshine exited after encoder readiness"
    fi
    fail sunshine-exit "Sunshine exited after encoder readiness"
fi

# Capture/health checks that apply to both modes.
if grep -q 'SHM capture not implemented' "$LOG" 2>/dev/null; then
    if [ "$ATTEMPT" = gpu ] && [ "$FINAL" = auto ]; then
        fallback_cpu "SHM capture not implemented on GPU attempt"
    fi
    fail capture-unsupported "SHM capture not implemented"
fi
if ! grep -q 'Resolution:' "$LOG" 2>/dev/null; then
    if [ "$ATTEMPT" = gpu ] && [ "$FINAL" = auto ]; then
        fallback_cpu "no Wayland resolution on GPU attempt"
    fi
    fail capture-uninitialized "no Wayland resolution line"
fi
# Avoid a reinit/restart loop at startup.
if [ "$(grep -cE 'REINIT|Restarting|reinitializ' "$LOG" 2>/dev/null || true)" -gt 20 ]; then
    if [ "$ATTEMPT" = gpu ] && [ "$FINAL" = auto ]; then
        fallback_cpu "excessive REINIT/restart lines on GPU attempt"
    fi
    fail capture-reinit-loop "excessive REINIT/restart lines"
fi

# For GPU, positively verify the compositor renderer is NVIDIA before
# declaring READY.  This is the actual GPU usability check; the pre-flight
# alone is not sufficient.
if [ "$MODE" = gpu ] || [ "$MODE" = auto ]; then
    if /usr/local/bin/gpu-preflight --wayland >"$STATE/preflight.txt" 2>&1; then
        :
    else
        _rc=$?
        if [ "$_rc" = 1 ]; then
            if [ "$MODE" = gpu ]; then
                fail gpu-postcheck "gpu-preflight reports CPU/software: $(tr '\n' ' ' < "$STATE/preflight.txt")"
            fi
            # auto: clean up and re-exec as a CPU attempt.
            fallback_cpu "gpu postcheck CPU/software: $(tr '\n' ' ' < "$STATE/preflight.txt")"
        fi
        # inconclusive: continue; the encoder check above is authoritative
        # for NVENC, and the log/renderer will be reported by diagnostics.
    fi
fi

# READY is a live state, not a process exit code.
{
    echo "READY"
    echo "mode=$MODE"
    echo "encoder=$ENCODER"
    echo "socket=$SOCK"
    echo "pid=$$"
} > "$READY_FILE"
echo "LVI_READY mode=$MODE encoder=$ENCODER socket=$SOCK" | tee -a "$LOG"

# Monitor: if the session or Sunshine dies after READY, surface failure.
while :; do
    if ! kill -0 "$SESSION_PID" 2>/dev/null; then
        fail session-died-after-ready "session-unified exited"
    fi
    if ! kill -0 "$SUNSHINE_PID" 2>/dev/null; then
        fail sunshine-died-after-ready "Sunshine exited"
    fi
    sleep 2
done