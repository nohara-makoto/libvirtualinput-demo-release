#!/bin/sh
# SPDX-License-Identifier: MPL-2.0
# Minimal CPU demo main + MWS web pair definition (static definition; this
# script is not started by the repository/tests).
#
# Main: clean CPU demo candidate (default tag clean-cpu-20261231-ca;
#       digest sha256:da0d56478f26ca079a1cad4c617d1c7e5e9d6b10a23e6f8ab5153661d732b3c0).
# MWS: clean p22-web-stream 3.1.0 (default tag 3.1.0-clean-8226545049;
#      digest sha256:01f17d146cf2f6745bd4a2b77d7fa2db33126180de51f42f740525841ab14e0f).
#
# Podman 5.4.2 compatible: no Podman pod/pause-image dependency.  The main
# and MWS are separate containers; MWS joins the main network namespace with
# `--network container:<main-id>` after the main reaches LVI_READY.  This
# avoids the script's pod-create argument-order limit and the pause-image
# build/infra dependency.
#
# The two containers share new disposable volumes, run as UID 1000 with
# cap-drop ALL/no-new-privileges/CPU-only.  The main owns the shared netns and
# carries both loopback publishes:
#   127.0.0.1:18080 -> 8080/tcp   (MWS web entry in the shared netns, HTTP)
#   127.0.0.1:47990 -> 47990/tcp  (Sunshine admin/setup UI on the main)
# The MWS dependent container has no -p: Podman 5.4.2 discards port mappings
# when a container uses a private netns (--network container:<main-id>), so a
# publish there would not reach the host.  No host network/wide listen/extra
# privilege/separate proxy is used.
# Optional login-only isolation (LOGIN_ONLY=1): requires explicit
# LOGIN_MWS_PORT/LOGIN_SUN_PORT (e.g. 18082/47992).  The main publishes
# 127.0.0.1:$LOGIN_SUN_PORT->47990/tcp and
# 127.0.0.1:$LOGIN_MWS_PORT->8080/tcp; internal 47990/8080 and
# LVI_CSRF_WEB_PORT=47990 stay unchanged, and the public Sunshine origin
# https://127.0.0.1:$LOGIN_SUN_PORT is added via
# SUNSHINE_CSRF_ALLOWED_ORIGINS.  Default LOGIN_ONLY=0 keeps 18080/47990 and
# does not add the extra origin; alternate ports without LOGIN_ONLY=1 are
# refused.  Host binds are 127.0.0.1 only; both host ports are checked with
# ss before container/volume work, and invalid/duplicate/conflicting input
# exits before podman run.  No UDP/stream publishes are added; acceptance is
# login-only.
# It does NOT publish 47989/47984/40000-40100/UDP or native Moonlight ports.
# The main's internal 47989/47990 and the MWS internal 8080 are reachable
# inside the main netns; no host/WAN exposure is created for them.
#
# Read-only rootfs: only /tmp is tmpfs (rw,exec,nosuid,nodev,size=256m).
# The entrypoint creates the private HOME/XDG_RUNTIME_DIR (/tmp/wlhome and
# /tmp/wlhome/xdg) with mode 0700 as the unprivileged user.  /tmp/state is
# the new disposable volume and is mounted after the /tmp tmpfs so it is not
# shadowed.  No uid/gid tmpfs option is used (Podman 5.4.2 rejects it for
# tmpfs); ownership/mode are guaranteed by the entrypoint, not by a
# host mount or a permissive mode.
#
# CPU default: GPU_PROFILE=cpu and no GPU device/params.  Explicit GPU
# profiles (mesa / nvidia-cdi) reuse the existing formal run-gpu.sh argument
# construction (device/runtime/keep-groups) and require an explicit
# GPU_IMAGE plus executable GPU_CRUN.  They keep the same main/web lifecycle,
# isolation, cleanup and MWS contract; the main must reach LVI_READY mode=gpu
# and there is no silent CPU fallback.  CPU rejects GPU_IMAGE/GPU_CRUN to
# preserve CPU/GPU exclusivity.  nvidia-manual remains in the formal
# run-gpu.sh for development/verification only and is not wired into this
# common launcher.
#
# After the main is ready, set the initial demo admin (changeable in the web UI):
#   podman exec <main-name> demo-setup.sh
# The MWS first login creates its own admin in its new volume.  Both volumes
# are new/disposable and are removed on exit/TERM.  The pair lifetime is
# tied to the main; if MWS exits, the watchdog stops the main and the script
# exits non-zero.
#
# WEB_PAIR_ONESHOT=1 is a fixture/test hook (used with a mock podman); it is
# not a real run.  Real use leaves it unset.
set -eu

MAIN_IMAGE="${MAIN_IMAGE:-localhost/libvirtualinput-desktop:clean-cpu-20261231-ca}"
MWS_IMAGE="${MWS_IMAGE:-localhost/p22-web-stream:3.1.0-clean-8226545049}"
GPU_PROFILE="${GPU_PROFILE:-cpu}"
GPU_IMAGE="${GPU_IMAGE:-}"
GPU_CRUN="${GPU_CRUN:-}"
MWS_TLS="${MWS_TLS:-0}"
MWS_TLS_CERT="${MWS_TLS_CERT:-}"
MWS_TLS_KEY="${MWS_TLS_KEY:-}"
MWS_TLS_CA="${MWS_TLS_CA:-}"
NVIDIA_CDI_DEVICE="${NVIDIA_CDI_DEVICE:-}"
TLS_DIR=""
TLS_CREATED=0
STAMP="${STAMP:-$(date -u +%Y%m%dT%H%M%SZ)}"
PROJECT="${PROJECT:-lvi-cpu-demo-web-$STAMP}"
MAIN_NAME="${PROJECT}-main"
MWS_NAME="${PROJECT}-mws"
MAIN_VOL="${PROJECT}-main-state"
MWS_VOL="${PROJECT}-mws-config"
READY_TIMEOUT="${READY_TIMEOUT:-120}"
HTTP_TIMEOUT="${HTTP_TIMEOUT:-60}"
ONESHOT="${WEB_PAIR_ONESHOT:-0}"
LOGIN_ONLY="${LOGIN_ONLY:-0}"
LOGIN_MWS_PORT="${LOGIN_MWS_PORT:-}"
LOGIN_SUN_PORT="${LOGIN_SUN_PORT:-}"
SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
GPU_LAUNCHER="$SCRIPT_DIR/../gpu/run-gpu.sh"

# Profile/exclusivity validation before any container/volume work.  GPU
# profiles reuse the formal run-gpu.sh device/runtime/keep-groups
# construction; CPU has no GPU image/crun and no GPU args.
case "$GPU_PROFILE" in
    cpu)
        if [ -n "${GPU_IMAGE:-}" ] || [ -n "${GPU_CRUN:-}" ]; then
            echo "[web-pair] ERROR: CPU profile must not combine GPU_IMAGE/GPU_CRUN (CPU/GPU exclusivity)" >&2
            exit 64
        fi
        EXPECTED_MODE=cpu
        READONLY=1
        GPU_ENCODER=libx264
        GPU_DEVICE_ARGS=""
        GPU_RUNTIME_ARGS=""
        GPU_GROUP_ARGS=""
        GPU_ENV_EXTRA=""
        ;;
    mesa|nvidia-cdi)
        if [ -z "${GPU_IMAGE:-}" ]; then
            echo "[web-pair] ERROR: GPU_PROFILE=$GPU_PROFILE requires explicit GPU_IMAGE" >&2
            exit 64
        fi
        if [ -z "${GPU_CRUN:-}" ] || [ ! -x "$GPU_CRUN" ]; then
            echo "[web-pair] ERROR: GPU_PROFILE=$GPU_PROFILE requires executable GPU_CRUN (crun)" >&2
            exit 64
        fi
        if [ ! -x "$GPU_LAUNCHER" ]; then
            echo "[web-pair] ERROR: formal GPU launcher not found: $GPU_LAUNCHER" >&2
            exit 64
        fi
        MAIN_IMAGE="$GPU_IMAGE"
        EXPECTED_MODE=gpu
        if [ "$GPU_PROFILE" = mesa ]; then
            READONLY=1
            GPU_ENCODER=libx264
            GPU_ENV_EXTRA=""
        else
            READONLY=0
            GPU_ENCODER=nvenc
            GPU_ENV_EXTRA="-e VI_GPU_NVIDIA=1"
        fi
        export GPU_PROFILE GPU_CRUN
        if [ "$GPU_PROFILE" = mesa ]; then
            if [ -n "${NVIDIA_CDI_DEVICE:-}" ]; then
                echo "[web-pair] ERROR: NVIDIA_CDI_DEVICE is only for nvidia-cdi (Mesa uses the render node only)" >&2
                exit 64
            fi
            GPU_DEVICE_ARGS="$("$GPU_LAUNCHER" args device)" || exit 64
        else
            if [ -z "${NVIDIA_CDI_DEVICE:-}" ]; then
                echo "[web-pair] ERROR: nvidia-cdi requires NVIDIA_CDI_DEVICE (single existing CDI identifier; not all/empty/multiple)" >&2
                exit 64
            fi
            case "$NVIDIA_CDI_DEVICE" in
                all|ALL|nvidia.com/gpu=all)
                    echo "[web-pair] ERROR: NVIDIA_CDI_DEVICE=all is too broad; provide a single existing CDI identifier" >&2
                    exit 64 ;;
            esac
            case "$NVIDIA_CDI_DEVICE" in
                *[,[:space:]]*)
                    echo "[web-pair] ERROR: NVIDIA_CDI_DEVICE must be a single identifier, not multiple/comma/space separated" >&2
                    exit 64 ;;
            esac
            GPU_DEVICE_ARGS="--device=$NVIDIA_CDI_DEVICE"
        fi
        GPU_RUNTIME_ARGS="$("$GPU_LAUNCHER" args runtime)" || exit 64
        GPU_GROUP_ARGS="$("$GPU_LAUNCHER" args group)" || exit 64
        ;;
    *)
        echo "[web-pair] ERROR: unknown GPU_PROFILE=$GPU_PROFILE (cpu|mesa|nvidia-cdi)" >&2
        exit 64
        ;;
esac

# Login-only isolation ports (optional).  Default normal mode keeps the
# existing 18080/47990 loopback publishes.  LOGIN_ONLY=1 requires explicit
# alternate host ports and maps them to the unchanged internal 8080/47990
# ports; the public Sunshine origin is added via SUNSHINE_CSRF_ALLOWED_ORIGINS.
# Alternate ports without LOGIN_ONLY=1 are refused to keep the acceptance
# scope login-only.  Invalid/duplicate/conflicting inputs exit before podman.
case "$LOGIN_ONLY" in
    0|1) ;;
    *) echo "[web-pair] ERROR: LOGIN_ONLY must be 0 or 1" >&2; exit 64 ;;
esac
if [ "$LOGIN_ONLY" = 1 ]; then
    if [ -z "$LOGIN_MWS_PORT" ] || [ -z "$LOGIN_SUN_PORT" ]; then
        echo "[web-pair] ERROR: LOGIN_ONLY=1 requires explicit LOGIN_MWS_PORT/LOGIN_SUN_PORT (e.g. 18082/47992)" >&2
        exit 64
    fi
else
    if [ -n "$LOGIN_MWS_PORT" ] || [ -n "$LOGIN_SUN_PORT" ]; then
        echo "[web-pair] ERROR: alternate LOGIN_MWS_PORT/LOGIN_SUN_PORT require LOGIN_ONLY=1" >&2
        exit 64
    fi
    LOGIN_MWS_PORT=18080
    LOGIN_SUN_PORT=47990
fi
is_port() {
    case "$1" in
        ''|*[!0-9]*) return 1 ;;
    esac
    [ "$1" -ge 1 ] && [ "$1" -le 65535 ]
}
if ! is_port "$LOGIN_MWS_PORT" || ! is_port "$LOGIN_SUN_PORT"; then
    echo "[web-pair] ERROR: LOGIN_MWS_PORT/LOGIN_SUN_PORT must be integers 1-65535" >&2
    exit 64
fi
if [ "$LOGIN_MWS_PORT" = "$LOGIN_SUN_PORT" ]; then
    echo "[web-pair] ERROR: LOGIN_MWS_PORT/LOGIN_SUN_PORT must differ" >&2
    exit 64
fi
port_in_use() {
    _pi_port=$1
    command -v ss >/dev/null 2>&1 || return 2
    _pi_out=$(ss -ltn 2>/dev/null) || return 2
    printf '%s\n' "$_pi_out" | awk 'NR>1 {print $4}' | grep -qE "(:|^)$_pi_port$"
}
check_port_free() {
    _cf_port=$1
    if port_in_use "$_cf_port"; then
        echo "[web-pair] ERROR: host port $_cf_port is already in use; refusing to bind" >&2
        exit 1
    else
        _rc=$?
        if [ "$_rc" -ne 1 ]; then
            echo "[web-pair] ERROR: unable to verify host port $_cf_port (ss unavailable/failed); refusing to start" >&2
            exit 1
        fi
    fi
}
check_port_free "$LOGIN_MWS_PORT"
check_port_free "$LOGIN_SUN_PORT"
if [ "$LOGIN_ONLY" = 1 ]; then
    echo "[web-pair] login-only: host 127.0.0.1:$LOGIN_SUN_PORT->47990/tcp, 127.0.0.1:$LOGIN_MWS_PORT->8080/tcp; internal 47990/8080 unchanged; no stream publishes"
fi
SUNSHINE_CSRF_ALLOWED_ORIGINS=""
if [ "$LOGIN_ONLY" = 1 ]; then
    SUNSHINE_CSRF_ALLOWED_ORIGINS="https://127.0.0.1:$LOGIN_SUN_PORT"
fi

MAIN_CREATED=0
MWS_CREATED=0
MAIN_VOL_CREATED=0
MWS_VOL_CREATED=0

cleanup_rm() {
    _name=$1
    if podman rm -f "$_name" 2>&1; then
        echo "[web-pair] cleanup: removed container $_name" >&2
    else
        echo "[web-pair] cleanup: FAILED to remove container $_name" >&2
    fi
}
cleanup_vol() {
    _vol=$1
    if podman volume rm "$_vol" 2>&1; then
        echo "[web-pair] cleanup: removed volume $_vol" >&2
    else
        echo "[web-pair] cleanup: FAILED to remove volume $_vol" >&2
    fi
}
cleanup() {
    rc=$?
    if [ "$TLS_CREATED" = 1 ]; then
        rm -rf "$TLS_DIR" >/dev/null 2>&1 || true
    fi
    # Remove each demo-only resource independently: a combined
    # `podman rm`/`podman volume rm` can fail as a unit when one resource
    # is already gone (e.g. MWS removed first) and leave the other behind.
    # Report per-resource success/failure instead of hiding it.
    # The MWS joins the main netns and is a dependent container of the
    # main; Podman refuses to remove the main while the MWS still exists.
    # Remove the MWS first, then the main, then the volumes.
    if [ "$MWS_CREATED" = 1 ]; then
        echo "[web-pair] cleanup: remove demo MWS container $MWS_NAME" >&2
        cleanup_rm "$MWS_NAME"
    fi
    if [ "$MAIN_CREATED" = 1 ]; then
        echo "[web-pair] cleanup: remove demo main container $MAIN_NAME" >&2
        cleanup_rm "$MAIN_NAME"
    fi
    if [ "$MAIN_VOL_CREATED" = 1 ]; then
        echo "[web-pair] cleanup: remove demo main volume $MAIN_VOL" >&2
        cleanup_vol "$MAIN_VOL"
    fi
    if [ "$MWS_VOL_CREATED" = 1 ]; then
        echo "[web-pair] cleanup: remove demo MWS volume $MWS_VOL" >&2
        cleanup_vol "$MWS_VOL"
    fi
    exit "$rc"
}
trap cleanup EXIT
trap 'exit 143' TERM
trap 'exit 130' INT

# TLS validation/private temp copy (MWS_TLS=1).  Default 0 = HTTP for the
# existing CPU demo; 1 requires explicit dedicated cert/key/CA and copies
# them to a 0700 temp dir (key 0600) mounted read-only into MWS.  No key
# content is printed.  The EXIT trap removes the temp dir.
#
# Minimal pre-start TLS validation (local openssl, no secret output): valid
# PEM X.509, not expired, 127.0.0.1 IP SAN, verifies against MWS_TLS_CA,
# unencrypted private key, and certificate/key public-key match.  Failures
# exit 64 before the temp dir, any container, or any volume is created.
# User-provided keys are not inspected in this static unit; the fixture uses
# test-only temporary certs/keys/CA.
tls_validate() {
    _cert=$1
    _key=$2
    _ca=$3
    if ! openssl x509 -in "$_cert" -noout >/dev/null 2>&1; then
        echo "[web-pair] ERROR: TLS certificate is not a valid PEM X.509 certificate: $_cert" >&2
        return 1
    fi
    if ! openssl x509 -in "$_cert" -noout -checkend 0 >/dev/null 2>&1; then
        echo "[web-pair] ERROR: TLS certificate is expired or invalid: $_cert" >&2
        return 1
    fi
    if ! openssl x509 -in "$_cert" -noout -ext subjectAltName 2>/dev/null \
        | grep -q 'IP Address:127\.0\.0\.1'; then
        echo "[web-pair] ERROR: TLS certificate has no 127.0.0.1 IP SAN: $_cert" >&2
        return 1
    fi
    if ! openssl verify -CAfile "$_ca" "$_cert" >/dev/null 2>&1; then
        echo "[web-pair] ERROR: TLS certificate does not verify against MWS_TLS_CA: $_ca" >&2
        return 1
    fi
    if ! openssl pkey -in "$_key" -noout -passin pass: </dev/null >/dev/null 2>&1; then
        echo "[web-pair] ERROR: TLS private key is not an unencrypted PEM key: $_key" >&2
        return 1
    fi
    _cert_pub="$(openssl x509 -in "$_cert" -pubkey -noout 2>/dev/null \
        | openssl pkey -pubin -outform DER 2>/dev/null | sha256sum | awk '{print $1}')" || return 1
    _key_pub="$(openssl pkey -in "$_key" -pubout -outform DER -passin pass: </dev/null 2>/dev/null \
        | sha256sum | awk '{print $1}')" || return 1
    if [ -z "$_cert_pub" ] || [ -z "$_key_pub" ] || [ "$_cert_pub" != "$_key_pub" ]; then
        echo "[web-pair] ERROR: TLS certificate and private key do not match" >&2
        return 1
    fi
    return 0
}

if [ "$MWS_TLS" != 0 ] && [ "$MWS_TLS" != 1 ]; then
    echo "[web-pair] ERROR: MWS_TLS must be 0 (HTTP) or 1 (HTTPS)" >&2
    exit 64
fi
if [ "$MWS_TLS" = 1 ]; then
    if [ -z "$MWS_TLS_CERT" ] || [ -z "$MWS_TLS_KEY" ] || [ -z "$MWS_TLS_CA" ]; then
        echo "[web-pair] ERROR: MWS_TLS=1 requires MWS_TLS_CERT/MWS_TLS_KEY/MWS_TLS_CA (explicit dedicated files)" >&2
        exit 64
    fi
    for f in "$MWS_TLS_CERT" "$MWS_TLS_KEY" "$MWS_TLS_CA"; do
        if [ ! -f "$f" ] || [ ! -r "$f" ]; then
            echo "[web-pair] ERROR: TLS file not found/readable: $f" >&2
            exit 64
        fi
    done
    if ! tls_validate "$MWS_TLS_CERT" "$MWS_TLS_KEY" "$MWS_TLS_CA"; then
        exit 64
    fi
    TLS_DIR="$(mktemp -d "${TMPDIR:-/tmp}/lvi-demo-tls.XXXXXX")" || exit 1
    TLS_CREATED=1
    chmod 0700 "$TLS_DIR" || exit 1
    cp "$MWS_TLS_CERT" "$TLS_DIR/cert.pem" || exit 1
    cp "$MWS_TLS_KEY" "$TLS_DIR/key.pem" || exit 1
    cp "$MWS_TLS_CA" "$TLS_DIR/ca.pem" || exit 1
    chmod 0644 "$TLS_DIR/cert.pem" "$TLS_DIR/ca.pem" || exit 1
    chmod 0600 "$TLS_DIR/key.pem" || exit 1
fi

# Refuse to reuse/steal pre-existing demo-only names/volumes: a failure
# before any creation must not remove someone else's resources.
for c in "$MAIN_NAME" "$MWS_NAME"; do
    if podman container exists "$c" >/dev/null 2>&1; then
        echo "[web-pair] ERROR: container $c already exists; refusing to reuse/remove it" >&2
        exit 1
    fi
done
for v in "$MAIN_VOL" "$MWS_VOL"; do
    if podman volume exists "$v" >/dev/null 2>&1; then
        echo "[web-pair] ERROR: volume $v already exists; refusing to reuse/remove it" >&2
        exit 1
    fi
done

if ! podman image exists "$MAIN_IMAGE" >/dev/null 2>&1; then
    echo "[web-pair] ERROR: main image $MAIN_IMAGE not found" >&2
    exit 64
fi

MAIN_READONLY_ARGS=""
if [ "$READONLY" = 1 ]; then
    MAIN_READONLY_ARGS="--read-only"
fi

podman volume create "$MAIN_VOL" >/dev/null
MAIN_VOL_CREATED=1
podman volume create "$MWS_VOL" >/dev/null
MWS_VOL_CREATED=1

# Demo-specific Sunshine end-entity certificate: generate a new CA:FALSE
# serverAuth leaf (SAN localhost/127.0.0.1/<main hostname>) into the fresh
# main state volume as UID 1000 before the first boot.  The demo image e's
# embedded generator is the old CA:TRUE default; the repo-fixed
# examples/oci/demo/demo-cert.sh is used here so the real demo can pair
# without a rebuild or a runtime entrypoint override.  The helper fails
# closed; the main entrypoint then uses the persisted cert/pkey (it does not
# regenerate them when both exist).  No key material is printed; the key
# stays in the demo-only volume.
if ! podman run --rm \
        --user 1000:1000 \
        --hostname "$MAIN_NAME" \
        -v "$MAIN_VOL:/tmp/state:rw" \
        -v "$SCRIPT_DIR/demo-cert.sh:/usr/local/bin/demo-cert.sh:ro" \
        --entrypoint /usr/local/bin/demo-cert.sh \
        "$MAIN_IMAGE" /tmp/state; then
    echo "[web-pair] ERROR: demo certificate pre-seed failed" >&2
    exit 1
fi

wait_ready() {
    _name=$1
    _expected=$2
    _deadline=$(( $(date +%s) + READY_TIMEOUT ))
    while [ "$(date +%s)" -lt "$_deadline" ]; do
        if ! podman inspect -f '{{.State.Running}}' "$_name" 2>/dev/null | grep -qx true; then
            echo "[web-pair] ERROR: $_name exited before READY" >&2
            podman logs --timestamps "$_name" >&2 2>&1 || true
            return 1
        fi
        _ready_line="$(podman logs "$_name" 2>&1 | grep 'LVI_READY' | tail -1 || true)"
        if [ -n "$_ready_line" ]; then
            _ready_mode="$(printf '%s\n' "$_ready_line" | sed -n 's/.*LVI_READY mode=\([^ ]*\).*/\1/p')"
            if [ "$_ready_mode" != "$_expected" ]; then
                echo "[web-pair] ERROR: $_name READY mode=${_ready_mode:-unknown} != expected $_expected (no CPU fallback)" >&2
                podman logs --timestamps "$_name" >&2 2>&1 || true
                return 1
            fi
            return 0
        fi
        sleep 1
    done
    echo "[web-pair] ERROR: $_name did not reach LVI_READY within ${READY_TIMEOUT}s" >&2
    podman logs --timestamps "$_name" >&2 2>&1 || true
    return 1
}

# MWS web entry: default HTTP 18080 (LOGIN_MWS_PORT; login-only alternate
# host port, internal 8080 unchanged; MWS_TLS=0).  With MWS_TLS=1, loopback
# HTTPS 18080/alternate uses explicit dedicated cert/key/CA copied to a
# private 0700 temp dir (key 0600), mounted read-only, with
# SSL_CERTIFICATE/SSL_PRIVATE_KEY/BIND_ADDRESS and a CA-based curl check
# (no -k/verification skip).
#
# Minimal regular ICE configuration for a new demo volume: the fresh MWS
# volume has no config.json and the launcher passes the formal CLI flag
# --disable-default-webrtc-ice-servers (not the env bool).  With a missing
# config, MWS Config::default() supplies the Google STUN server with
# is_default=true; CliConfig::apply retains only non-default servers and
# extends explicit WEBRTC_ICE_SERVER_* entries, so the flag leaves an empty
# ICE list and no script.  A config.json with explicit ICE/script, or a
# serialized default server (is_default is serde-skipped and deserializes
# false), would not be fully disabled by the flag alone; the launcher uses a
# new volume and refuses pre-existing volumes.  No ICE enable/outbound is
# added.
#
# Known gap (not changed here): the 0700 temp dir/0600 key are owned by the
# invoking host user.  Under rootless Podman the invoking user maps to
# container root (0), while MWS runs as UID/GID 1000 (a subordinate UID), so
# the read-only mount may not be readable by MWS.  The MWS Containerfile uses
# UID/GID 1000; do not loosen the modes or chown the host.  A real TLS test
# must verify the rootless userns/ownership contract and report/apply the
# correct fix (e.g., an explicit userns/keep-id or volume ownership) before
# any TLS start.  The HTTP loopback default is unaffected.
# The Sunshine admin is HTTPS 47990 with its server cert/CA; no TLS
# verification disable is used.
wait_http() {
    _url=$1
    _ca=${2:-}
    _deadline=$(( $(date +%s) + HTTP_TIMEOUT ))
    while [ "$(date +%s)" -lt "$_deadline" ]; do
        if [ -n "$_ca" ]; then
            _code=$(curl -sS -o /dev/null -w '%{http_code}' --cacert "$_ca" --max-time 2 "$_url" 2>/dev/null || true)
        else
            _code=$(curl -sS -o /dev/null -w '%{http_code}' --max-time 2 "$_url" 2>/dev/null || true)
        fi
        if [ "$_code" = 200 ]; then
            return 0
        fi
        sleep 1
    done
    if [ -n "$_ca" ]; then _mode="HTTPS+CA"; else _mode="HTTP"; fi
    echo "[web-pair] ERROR: $_url did not return 200 via $_mode within ${HTTP_TIMEOUT}s (last=${_code:-none})" >&2
    return 1
}

# Main first (detached), wait for READY, then MWS in the main netns.  The
# /tmp tmpfs is mounted before /tmp/state so the state volume is not
# shadowed; the entrypoint creates /tmp/wlhome and /tmp/wlhome/xdg at 0700.
MAIN_CREATED=1
podman run -d \
    --name "$MAIN_NAME" \
    --user 1000:1000 \
    --cap-drop ALL \
    --security-opt no-new-privileges \
    -e LVI_ACCELERATION="$EXPECTED_MODE" \
    -e LVI_ENCODER="$GPU_ENCODER" \
    -e GAMEPAD=switch \
    -e PORT=47989 \
    -e HOME=/tmp/wlhome \
    -e XDG_RUNTIME_DIR=/tmp/wlhome/xdg \
    -e XDG_STATE_HOME=/tmp/state \
    -e LVI_CSRF_PUBLISH_HOSTS=127.0.0.1 \
    -e LVI_CSRF_WEB_PORT=47990 \
    ${SUNSHINE_CSRF_ALLOWED_ORIGINS:+-e SUNSHINE_CSRF_ALLOWED_ORIGINS=$SUNSHINE_CSRF_ALLOWED_ORIGINS} \
    $GPU_ENV_EXTRA \
    ${GPU_DEVICE_ARGS:+$GPU_DEVICE_ARGS } \
    ${GPU_RUNTIME_ARGS:+$GPU_RUNTIME_ARGS } \
    ${GPU_GROUP_ARGS:+$GPU_GROUP_ARGS } \
    $MAIN_READONLY_ARGS \
    --tmpfs /tmp:rw,exec,nosuid,nodev,size=256m \
    -v "$MAIN_VOL:/tmp/state:rw" \
    -p 127.0.0.1:$LOGIN_SUN_PORT:47990/tcp \
    -p 127.0.0.1:$LOGIN_MWS_PORT:8080/tcp \
    "$MAIN_IMAGE" >/dev/null

if ! wait_ready "$MAIN_NAME" "$EXPECTED_MODE"; then
    exit 1
fi

MAIN_ID="$(podman inspect -f '{{.Id}}' "$MAIN_NAME")"
[ -n "$MAIN_ID" ] || { echo "[web-pair] ERROR: could not resolve main ID" >&2; exit 1; }

# MWS joins the main netns after READY and has no -p (Podman 5.4.2 discards
# port mappings under a private netns).  The main above owns both loopback
# publishes into this shared netns; 47989 stays internal/unpublished.
MWS_TLS_ARGS=""
MWS_URL="http://127.0.0.1:$LOGIN_MWS_PORT/"
MWS_CA_ARG=""
MWS_EXTRA_ARGS=""
MWS_USERN_ARGS=""
if [ "$MWS_TLS" = 1 ]; then
    # Podman 5.4.2 keep-id:uid=...,gid=... maps the invoking user to the
    # container UID/GID 1000 while preserving the MWS image USER 1000.
    # Real shared-netns/volume ownership compatibility is NOT VERIFIED.
    MWS_USERN_ARGS="--userns=keep-id:uid=1000,gid=1000"
fi
if [ "$MWS_TLS" = 1 ]; then
    MWS_TLS_ARGS="-v $TLS_DIR:/mnt/demo-tls:ro -e SSL_CERTIFICATE=/mnt/demo-tls/cert.pem -e SSL_PRIVATE_KEY=/mnt/demo-tls/key.pem -e BIND_ADDRESS=0.0.0.0:8080"
    MWS_URL="https://127.0.0.1:$LOGIN_MWS_PORT/"
    MWS_CA_ARG="$TLS_DIR/ca.pem"
fi
MWS_CREATED=1
podman run -d \
    --name "$MWS_NAME" \
    --network "container:$MAIN_ID" \
    --user 1000:1000 \
    $MWS_USERN_ARGS \
    --cap-drop ALL \
    --security-opt no-new-privileges \
    -v "$MWS_VOL:/moonlight-web/server:rw" \
    --read-only \
    --tmpfs /tmp:rw,exec,nosuid,nodev,size=256m \
    $MWS_TLS_ARGS \
    $MWS_EXTRA_ARGS \
    "$MWS_IMAGE" --disable-default-webrtc-ice-servers >/dev/null

if ! wait_http "$MWS_URL" "$MWS_CA_ARG"; then
    exit 1
fi

if [ "$ONESHOT" = 1 ]; then
    echo "[web-pair] one-shot fixture: main/web definitions recorded and readiness/HTTP checks passed; cleanup pending"
    exit 0
fi

# Keep the pair alive.  If MWS exits, stop the main so the pair does not
# continue half-dead; the EXIT trap removes both containers/volumes.
(
    while :; do
        if ! podman inspect -f '{{.State.Running}}' "$MWS_NAME" 2>/dev/null | grep -qx true; then
            podman stop -t 10 "$MAIN_NAME" >/dev/null 2>&1 || true
            exit 0
        fi
        sleep 2
    done
) &
WATCHDOG=$!

podman wait "$MAIN_NAME"
MAIN_RC=$?
kill "$WATCHDOG" 2>/dev/null || true
wait "$WATCHDOG" 2>/dev/null || true
if [ "$MAIN_RC" -ne 0 ]; then
    echo "[web-pair] main exited with $MAIN_RC; cleaning up demo-only resources" >&2
fi
exit "$MAIN_RC"