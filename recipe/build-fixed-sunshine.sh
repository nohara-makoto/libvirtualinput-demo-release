#!/bin/bash
# SPDX-License-Identifier: MPL-2.0
# Fixed CPU production build for Sunshine (P13b) from a source dir.
# Usage: build-fixed-sunshine.sh SRC_DIR PATCH [BUILD_DIR] [OUT_MANIFEST]
# Reuses the pinned 30662b32/tree 8c2157f source and the P13b patch; configures
# with the official options matching the retained production CMakeCache
# (CMAKE_BUILD_TYPE=Release, BUILD_TESTING=OFF, CUDA_FAIL_ON_MISSING=ON,
# CUDA_INHERIT_COMPILE_OPTIONS=ON) and builds the `sunshine` target plus
# assets/apps.json. CONFIGURE_ONLY=1 configures without ninja. Source mode may
# differ from the pinned production binary; assembly uses the verified official
# production SHA unless SOURCE_MODE=1. Metadata: assembly-only
# COMMIT/BUILD_VERSION unless this real build is promoted (known limitation).
set -euo pipefail
SRC=${1:?SRC_DIR required}
PATCH=${2:?PATCH required}
BUILD=${3:-${BUILD_DIR:-$SRC/build}}
OUT=${4:-${OUT_MANIFEST:-}}
CONFIGURE_ONLY=${CONFIGURE_ONLY:-0}
PIN=30662b32a06664afcef4a06b81cb0cbc7593e9d7
TREE=8c2157f35962e6037d2a5e0b2c97e453c546581a
PROD=81c32f381206f1b054b94ec454ed4f33d53cb82270020147c6897d2bf2b42923
die() { echo "FAIL: $*" >&2; exit 1; }
[ -d "$SRC" ] || die "missing source dir: $SRC"
[ -f "$PATCH" ] || die "missing patch: $PATCH"
if [ -d "$SRC/.git" ]; then
  git -C "$SRC" apply --reverse --check "$PATCH" >/dev/null 2>&1 || git -C "$SRC" apply "$PATCH"
else
  patch -d "$SRC" -p1 --dry-run -R < "$PATCH" >/dev/null 2>&1 || patch -d "$SRC" -p1 < "$PATCH"
fi
[ -f "$SRC/CMakeLists.txt" ] || die "missing CMakeLists.txt in $SRC"
if [ ! -f "$BUILD/build.ninja" ] || [ "$CONFIGURE_ONLY" = 1 ] || [ "${FORCE_CONFIGURE:-0}" = 1 ]; then
  # Official option names from the retained production CMakeCache / upstream
  # cmake/prep/options.cmake. Do not pass unverified aliases (e.g. CUDA=OFF).
  cmake -S "$SRC" -B "$BUILD" -G Ninja \
    -DCMAKE_BUILD_TYPE=Release \
    -DBUILD_TESTING=OFF \
    -DSUNSHINE_ENABLE_CUDA=OFF \
    -DCUDA_FAIL_ON_MISSING=ON \
    -DCUDA_INHERIT_COMPILE_OPTIONS=ON
  grep -q '^CMAKE_BUILD_TYPE:STRING=Release' "$BUILD/CMakeCache.txt" || die "sunshine cache: BUILD_TYPE != Release"
  grep -q '^BUILD_TESTING:BOOL=OFF' "$BUILD/CMakeCache.txt" || die "sunshine cache: BUILD_TESTING != OFF"
  grep -q '^CUDA_FAIL_ON_MISSING:BOOL=ON' "$BUILD/CMakeCache.txt" || die "sunshine cache: CUDA_FAIL_ON_MISSING != ON"
  grep -q '^SUNSHINE_ENABLE_CUDA:BOOL=OFF' "$BUILD/CMakeCache.txt" || die "sunshine cache: SUNSHINE_ENABLE_CUDA != OFF"
  grep -q '^CUDA_INHERIT_COMPILE_OPTIONS:BOOL=ON' "$BUILD/CMakeCache.txt" || die "sunshine cache: CUDA_INHERIT != ON"
fi
if [ "$CONFIGURE_ONLY" = 1 ]; then
  echo "configure-only sunshine OK ($BUILD)"
  exit 0
fi
ninja -C "$BUILD" sunshine
BIN="$BUILD/sunshine"
[ -x "$BIN" ] || die "sunshine not produced"
ASSETS="$BUILD/assets/apps.json"
[ -f "$ASSETS" ] || die "sunshine assets/apps.json not produced (UI/assets output missing)"
SHA=$(sha256sum "$BIN" | awk '{print $1}')
SIZE=$(stat -c %s "$BIN")
ASSET_SHA=$(sha256sum "$ASSETS" | awk '{print $1}')
ASSET_SIZE=$(stat -c %s "$ASSETS")
echo "sunshine_pin=$PIN tree=$TREE"
echo "sunshine_sha=$SHA size=$SIZE assets=$ASSETS sha=$ASSET_SHA size=$ASSET_SIZE"
if [ -n "$OUT" ]; then
  mkdir -p "$(dirname "$OUT")"
  printf 'source_mode\tSunshine\t%s\t%s\t%s\t%s\t%s\n' "$PIN" "$SHA" "$SIZE" "$PROD" "$BIN" > "$OUT"
  sha256sum "$ASSETS" | awk '{print $1"  assets/apps.json"}' > "${OUT}.assets"
fi
if [ "$SHA" != "$PROD" ]; then
  echo "SOURCE_MODE_DIFF sunshine $SHA (production $PROD); manifest recorded" >&2
fi