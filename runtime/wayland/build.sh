#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# Local build/check for the minimal public-core + internal-tools Wayland package.
#
# No fetch/pull/install, no existing image overwrite, no publication.  The
# fixed inputs are tracked under ./inputs (see README.md); the optional ABI
# reference image is opt-in via ABI_IMAGE and is never required.
#
# Usage:
#   build.sh --check
#   build.sh --build OUT_DIR
#   ABI_IMAGE=<image> build.sh --build OUT_DIR   # optional ABI comparison
set -euo pipefail

HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd -- "$HERE/../.." && pwd)"
INPUTS="${INPUTS:-$HERE/inputs}"
WORK_DIR="${WORK_DIR:-$HERE/build-work}"
TMP_DIR=""
cleanup() { if [ -n "${TMP_DIR:-}" ]; then rm -rf "$TMP_DIR"; fi; return 0; }
trap cleanup EXIT

PUBLIC_TAR="$INPUTS/libvirtualinput-core-0.1.0-source.tar.gz"
PUBLIC_BIN_TAR="$INPUTS/libvirtualinput-0.1.0-linux-amd64-public-core.tar.gz"
INTERNAL_TAR="$INPUTS/5c8acd8-tools-allowlist.tar.gz"

PUBLIC_TAR_SHA=d69a649f4614bfab11a63c843f3d349c6bc400c9a7b4007e0206407773438175
PUBLIC_BIN_TAR_SHA=0315c2665f381aeddf8ed4e8df04351ae2f5e2c6df2750118b954091a869f14d
INTERNAL_TAR_SHA=e68cdbb7d13b7aed0042309b42ec604bb0da710c768083f3b8e1786232c9c620

ABI_IMAGE="${ABI_IMAGE:-}"
ABI_PATH="/opt/libvirtualinput/0.1.0-5c8acd8-wayland/bin/vinput-wayland"

die() { echo "ERROR: $*" >&2; exit 1; }
sha256() { sha256sum "$1" | awk '{print $1}'; }
blob() { git hash-object "$1"; }

check_inputs() {
  local f
  for f in "$PUBLIC_TAR" "$PUBLIC_BIN_TAR" "$INTERNAL_TAR"; do
    [ -f "$f" ] || die "missing fixed input: $f (place it in $INPUTS; see README.md)"
  done
  [ "$(sha256 "$PUBLIC_TAR")" = "$PUBLIC_TAR_SHA" ] || die "public source tarball sha256 mismatch"
  [ "$(sha256 "$PUBLIC_BIN_TAR")" = "$PUBLIC_BIN_TAR_SHA" ] || die "public binary tarball sha256 mismatch"
  [ "$(sha256 "$INTERNAL_TAR")" = "$INTERNAL_TAR_SHA" ] || die "internal tools tarball sha256 mismatch"
  command -v cmake >/dev/null && command -v ninja >/dev/null && command -v wayland-scanner >/dev/null \
    || die "cmake/ninja/wayland-scanner not found"
  pkg-config --exists wayland-client xkbcommon || die "wayland-client/xkbcommon dev packages not found"
  local free_kb
  mkdir -p "$WORK_DIR"
  free_kb="$(df -Pk "$WORK_DIR" | awk 'NR==2 {print $4}')"
  [ "$free_kb" -gt 2000000 ] || die "insufficient build space in $WORK_DIR (${free_kb} KiB; use WORK_DIR=...)"
  if [ -n "$ABI_IMAGE" ]; then
    podman image exists "$ABI_IMAGE" >/dev/null 2>&1 || die "ABI_IMAGE $ABI_IMAGE not found (set ABI_IMAGE= to skip the ABI reference)"
    podman run --rm --entrypoint sh "$ABI_IMAGE" -c "test -x $ABI_PATH" >/dev/null 2>&1 \
      || die "ABI image lacks $ABI_PATH"
  fi
  echo "inputs OK: public source/bin sha256, internal tools sha256, cmake/ninja/wayland-scanner, wayland-client/xkbcommon${ABI_IMAGE:+ ABI=$ABI_IMAGE}, ${WORK_DIR} free=${free_kb}KiB"
}

build() {
  local out="$1"
  check_inputs
  [ -n "$out" ] || die "OUT_DIR required for --build"
  [ ! -e "$out" ] || die "refusing to overwrite existing output: $out"
  mkdir -p "$out"
  local tmp
  tmp="$(mktemp -d "$WORK_DIR/wayland-public-core.XXXXXX")"
  TMP_DIR="$tmp"
  mkdir -p "$tmp/public" "$tmp/internal" "$tmp/ref"
  tar -xzf "$PUBLIC_TAR" -C "$tmp/public"
  tar -xzf "$INTERNAL_TAR" -C "$tmp/internal"
  local public_root="$tmp/public"
  [ -f "$public_root/CMakeLists.txt" ] || public_root="$(find "$tmp/public" -maxdepth 2 -name CMakeLists.txt | head -1 | xargs dirname)"
  # The internal candidate top-level tools/ are the missing public inputs.
  cp -a "$tmp/internal/5c8acd8-source/tools" "$public_root/tools"
  # Verify the fixed tool blobs after copying.
  local rel b
  for rel in vinput_wayland.c wl_test_client.c x11_test_client.c vinput-diagnose.sh \
             wayland-protocols/virtual-keyboard-unstable-v1.xml \
             wayland-protocols/wlr-virtual-pointer-unstable-v1.xml; do
    b="$(blob "$public_root/tools/$rel")"
    case "$rel" in
      vinput_wayland.c) [ "$b" = "6c1884dc8cab735c413347e4308524c0ec1785dc" ] || die "blob mismatch $rel" ;;
      wl_test_client.c) [ "$b" = "6140c41689229245ebb4972dbc652eae94c634da" ] || die "blob mismatch $rel" ;;
      x11_test_client.c) [ "$b" = "c7d50c8bd9244ef9404c00c8bf0d7f135b1fdb7d" ] || die "blob mismatch $rel" ;;
      vinput-diagnose.sh) [ "$b" = "d789f9b4d16ca5d5ade98909b6a4ce333254b2ae" ] || die "blob mismatch $rel" ;;
      wayland-protocols/virtual-keyboard-unstable-v1.xml) [ "$b" = "5095c91b817b820edda92f0f5f8d8d0aebd0a22e" ] || die "blob mismatch $rel" ;;
      wayland-protocols/wlr-virtual-pointer-unstable-v1.xml) [ "$b" = "ea243e7c80e4e19f3a19bf35f0c4b1e8ddee8471" ] || die "blob mismatch $rel" ;;
    esac
  done
  cmake -S "$public_root" -B "$tmp/build" -G Ninja \
    -DCMAKE_BUILD_TYPE=Release -DVINPUT_WAYLAND=ON >/tmp/wayland-public-core-cmake.log
  cmake --build "$tmp/build" --target vinput-wayland >/tmp/wayland-public-core-build.log
  # Test clients are separate, build/test-only targets (not bundled).
  cmake --build "$tmp/build" --target wl_test_client x11_test_client \
    >/tmp/wayland-public-core-testers.log 2>&1 || echo "note: optional test clients not built (test-only)" >&2
  install -m 0755 "$tmp/build/vinput-wayland" "$out/vinput-wayland"
  # Runtime package: binary + MPL-2.0 text + the public core notices/licenses.
  cp "$REPO/licenses/MPL-2.0.txt" "$out/LICENSE" 2>/dev/null || true
  rm -rf "$tmp/ref"
  mkdir -p "$tmp/ref"
  tar -xzf "$PUBLIC_BIN_TAR" -C "$tmp/ref"
  local P="$tmp/ref/libvirtualinput-0.1.0-linux-amd64-public-core"
  if [ -d "$P/licenses" ]; then
    mkdir -p "$out/licenses"
    cp -a "$P/licenses/." "$out/licenses/"
  fi
  [ -f "$P/THIRD-PARTY-NOTICES.md" ] \
    && cp "$P/THIRD-PARTY-NOTICES.md" "$out/THIRD-PARTY-NOTICES.md" || true
  [ -f "$P/LICENSE" ] \
    && cp "$P/LICENSE" "$out/LICENSE.upstream" || true
  # ABI/layout checks (no identical-binary claim).
  {
    echo "=== new binary sha256 ==="
    sha256sum "$out/vinput-wayland"
    echo "=== new binary file ==="
    file "$out/vinput-wayland"
  } > "$out/ABI.txt"
  {
    echo "source_commit=68dbd1becbe327afe64faa9445730a69ecdddad4"
    echo "internal_tools=5c8acd87036849615d207d8df8c5c974186cc03e"
    echo "variant=public-core-wayland-runtime"
    echo "runtime_bin=vinput-wayland"
    echo "test_targets=wl_test_client,x11_test_client (not bundled)"
    echo "public_source_tar_sha256=$PUBLIC_TAR_SHA"
    echo "public_binary_tar_sha256=$PUBLIC_BIN_TAR_SHA"
    echo "internal_tools_tar_sha256=$INTERNAL_TAR_SHA"
  } > "$out/BUILD-INFO.txt"
  ldd "$out/vinput-wayland" >> "$out/ABI.txt" 2>&1 || true
  {
    echo "=== exported dynamic symbols (vinput-wayland) ==="
    nm -D --defined-only "$out/vinput-wayland" 2>/dev/null | head -100 || true
    echo "=== needed ==="
    readelf -d "$out/vinput-wayland" 2>/dev/null | grep -E 'NEEDED|SONAME' || true
  } >> "$out/ABI.txt"
  # Optional ABI reference image (opt-in; not required by default).
  if [ -n "$ABI_IMAGE" ]; then
    local ref="$tmp/ref-vinput-wayland" cid
    cid="$(podman create "$ABI_IMAGE")"
    podman cp "$cid:$ABI_PATH" "$ref" >/dev/null 2>&1 || true
    podman rm "$cid" >/dev/null 2>&1 || true
    if [ -f "$ref" ]; then
      {
        echo "=== existing ABI reference image: $ABI_IMAGE ==="
        file "$ref"
        sha256sum "$ref"
        ldd "$ref" 2>&1 || true
      } >> "$out/ABI.txt"
    fi
  fi
  echo "built: $out/vinput-wayland"
  echo "ABI: $out/ABI.txt"
  echo "note: this target's binary may be bit-identical to a reference build; ABI.txt records the SHA comparison. Full public-core reproducibility is not asserted."
}

case "${1:-}" in
  --check) check_inputs ;;
  --build) build "${2:-}" ;;
  *) die "usage: $0 --check | --build OUT_DIR [-- ABI_IMAGE=<image>]" ;;
esac