#!/bin/sh
# SPDX-License-Identifier: MPL-2.0
# entrypoint-unified — PID 1 for the unified CPU/GPU image.
#
# Mode selection: LVI_ACCELERATION=auto|cpu|gpu.
#   auto: GPU attempt if all GPU device nodes exist; the stack verifies the
#         actual EGL/GL renderer and NVENC H.264/HEVC.  GPU-related failure
#         cleans up and re-executes the same stack as CPU.  Common-base
#         failures (broker/PipeWire/input/certs) are not masked by fallback.
#   cpu:  Pixman/SHM/libx264, GPU devices ignored, no fallback.
#   gpu:  GPU required; fail-fast on GPU-related failure.  No fallback
#         override is provided.
#
# READY is a live state written to /tmp/state/ready, not a process exit
# code.  Cleanup uses the stack's process group/session (TERM -> wait ->
# KILL); no cgroup creation inside the container is assumed.
set -u

MODE_REQ="${LVI_ACCELERATION:-auto}"
ENCODER_REQ="${LVI_ENCODER:-${SUNSHINE_ENCODER:-auto}}"
STATE="${XDG_STATE_HOME:-/tmp/state}"
RUNTIME="${XDG_RUNTIME_DIR:-/tmp/wlhome/xdg}"
LOG="${LVI_ENTRYPOINT_LOG:-${XDG_STATE_HOME:-/tmp/state}/entrypoint.log}"
STACK_LOG="${LVI_STACK_LOG:-/tmp/rootful.log}"
export HOME="${HOME:-/tmp/wlhome}"
export XDG_RUNTIME_DIR="$RUNTIME"
export XDG_STATE_HOME="$STATE"
export VINPUT_PREFIX="${VINPUT_PREFIX:-/opt/libvirtualinput}"
export PATH="/usr/local/bin:/usr/bin:/bin"

mkdir -p -m700 "$HOME" "$RUNTIME" "$STATE" /tmp/.X11-unix
chmod 1777 /tmp/.X11-unix 2>/dev/null || true
# Do not clear state/certs; clear only readiness/failure markers and stale
# runtime sockets from a previous container instance.
rm -f "$STATE/ready" "$STATE/failure" "$STATE/fallback" "$STATE/preflight.txt"
rm -f "$RUNTIME"/wayland-* "$RUNTIME"/*.lock "$RUNTIME/control.sock" \
      "$RUNTIME"/pipewire-0* "$RUNTIME"/pulse 2>/dev/null || true
rm -rf "$RUNTIME/dbus-1" 2>/dev/null || true
rm -f /tmp/.X11-unix/X0 /tmp/.X11-unix/X0-lock 2>/dev/null || true
: > "$LOG"

log() { echo "[entrypoint] $*" | tee -a "$LOG"; }
die() { log "ERROR: $*"; exit "${2:-1}"; }

case "$MODE_REQ" in
    auto|cpu|gpu) ;;
    *) die "invalid LVI_ACCELERATION=$MODE_REQ (expected auto|cpu|gpu)" 64 ;;
esac
case "$ENCODER_REQ" in
    auto|nvenc|libx264) ;;
    *) die "invalid LVI_ENCODER=$ENCODER_REQ (expected auto|nvenc|libx264)" 64 ;;
esac

have_gpu_devices() {
    for d in /dev/nvidia0 /dev/nvidiactl /dev/nvidia-uvm /dev/dri/card0 /dev/dri/renderD128; do
        [ -e "$d" ] || return 1
    done
    return 0
}

if [ "$MODE_REQ" = cpu ]; then
    FINAL=cpu
    ATTEMPT=cpu
    ENCODER=libx264
    if [ "$ENCODER_REQ" = nvenc ]; then
        log "WARN: cpu mode forces libx264 (ignoring LVI_ENCODER/SUNSHINE_ENCODER=nvenc)"
    fi
elif [ "$MODE_REQ" = gpu ]; then
    FINAL=gpu
    ATTEMPT=gpu
    if [ "$ENCODER_REQ" = auto ]; then ENCODER=nvenc; else ENCODER="$ENCODER_REQ"; fi
    if ! have_gpu_devices; then
        die "explicit gpu requested but required GPU device nodes are missing" 2
    fi
    log "explicit gpu: attempt=$ATTEMPT encoder=$ENCODER (fail-fast; no CPU fallback)"
else
    FINAL=auto
    if have_gpu_devices; then
        ATTEMPT=gpu
        ENCODER=nvenc
        log "auto: GPU devices present; attempting GPU/NVENC (stack will fall back to CPU only on GPU-related failure)"
    else
        ATTEMPT=cpu
        ENCODER=libx264
        log "auto: no GPU device nodes; selecting CPU/Pixman/libx264"
    fi
    if [ "$ENCODER_REQ" != auto ]; then
        log "NOTE: auto uses the mode pair (GPU/NVENC or CPU/libx264); for mixed GPU+libx264 use explicit gpu + LVI_ENCODER=libx264"
    fi
fi

if [ "$ATTEMPT" = cpu ]; then
    export WLR_RENDERER=pixman
else
    unset WLR_RENDERER
fi

log "mode request=$MODE_REQ encoder request=$ENCODER_REQ => attempt=$ATTEMPT encoder=$ENCODER final=$FINAL"

STACK_PGID=""
cleanup_stack() {
    if [ -n "${STACK_PGID:-}" ]; then
        kill -TERM -"$STACK_PGID" 2>/dev/null || true
        _i=0
        while [ "$_i" -lt 50 ]; do
            kill -0 "$STACK_PGID" 2>/dev/null || break
            sleep 0.1; _i=$((_i + 1))
        done
        kill -KILL -"$STACK_PGID" 2>/dev/null || true
    fi
}

on_term() {
    log "received SIGTERM/SIGINT; shutting down stack process group"
    cleanup_stack
    exit 0
}
trap on_term TERM INT

start_stack() {
    rm -f /tmp/stack.pgid "$STATE/ready" "$STATE/failure" "$STATE/fallback"
    log "starting stack (attempt=$ATTEMPT encoder=$ENCODER final=$FINAL)"
    setsid env LVI_MODE="$ATTEMPT" LVI_ENCODER="$ENCODER" LVI_FINAL_MODE="$FINAL" \
        sh -c 'echo $$ > /tmp/stack.pgid; exec /usr/local/bin/stack-unified.sh' \
        >>"$STACK_LOG" 2>&1 &
    _i=0
    while [ "$_i" -lt 100 ]; do
        [ -s /tmp/stack.pgid ] && break
        sleep 0.05; _i=$((_i + 1))
    done
    if [ ! -s /tmp/stack.pgid ]; then
        log "ERROR: stack did not create its process-group marker"
        return 3
    fi
    STACK_PGID="$(cat /tmp/stack.pgid)"
    log "stack pgid=$STACK_PGID"
    _i=0
    while [ "$_i" -lt 420 ]; do  # ~3.5 min
        [ -s "$STATE/ready" ] && return 0
        [ -s "$STATE/failure" ] && return 2
        kill -0 "$STACK_PGID" 2>/dev/null || return 3
        sleep 0.5; _i=$((_i + 1))
    done
    log "ERROR: stack readiness timeout"
    return 4
}

start_stack
_rc=$?
if [ "$_rc" -ne 0 ]; then
    if [ -s "$STATE/failure" ]; then
        log "stack failure:"
        sed 's/^/  /' "$STATE/failure" | tee -a "$LOG"
    fi
    # Determine the exit status.  Explicit gpu fails fast (2) for
    # GPU-related failures; common-base/startup failures are 4.  Auto
    # should have fallen back inside the stack; a residual GPU failure is
    # logged but does not silently switch without READY.
    if [ "$FINAL" = gpu ]; then
        if [ -s "$STATE/failure" ] && grep -qiE 'gpu|nvenc|egl|dma|capture|nvidia' "$STATE/failure"; then
            rc=2
        else
            rc=4
        fi
    else
        rc=4
    fi
    log "startup failed (rc=$_rc final=$FINAL); exiting $rc"
    cleanup_stack
    exit "$rc"
fi

READY_MODE="$(sed -n 's/^mode=//p' "$STATE/ready" 2>/dev/null | head -1)"
READY_ENCODER="$(sed -n 's/^encoder=//p' "$STATE/ready" 2>/dev/null | head -1)"
FALLBACK=no
[ -s "$STATE/fallback" ] && FALLBACK=yes
case "$FINAL" in
    cpu) [ "$READY_MODE" = cpu ] || { log "ERROR: expected cpu READY, got ${READY_MODE:-unknown}"; cleanup_stack; exit 2; } ;;
    gpu) [ "$READY_MODE" = gpu ] || { log "ERROR: expected gpu READY, got ${READY_MODE:-unknown}"; cleanup_stack; exit 2; } ;;
    auto) case "$READY_MODE" in cpu|gpu) ;; *) log "ERROR: invalid READY mode '${READY_MODE:-none}'"; cleanup_stack; exit 4;; esac ;;
esac
log "LVI_READY mode=$READY_MODE encoder=$READY_ENCODER final=$FINAL fallback=$FALLBACK socket=$(sed -n 's/^socket=//p' "$STATE/ready" | head -1)"
# Also make the live readiness marker explicit for hosts that watch stdout.
echo "LVI_READY mode=$READY_MODE encoder=$READY_ENCODER final=$FINAL fallback=$FALLBACK"

# Monitor the stack after READY.  If it exits, the container should stop;
# the entrypoint does not silently restart into another mode.
while kill -0 "$STACK_PGID" 2>/dev/null; do
    sleep 2
done
if [ -s "$STATE/ready" ]; then
    log "ERROR: stack exited after READY (unexpected)"
else
    log "ERROR: stack exited unexpectedly"
fi
cleanup_stack
exit 1