#!/bin/bash
# SPDX-License-Identifier: MPL-2.0
# Fixed CPU production build for libvirtualhid (P13a) from a source dir.
# Usage: build-fixed-lvh.sh SRC_DIR PATCH [BUILD_DIR] [OUT_MANIFEST]
# Reuses the pinned bef56ce/tree c4c4eac source and the P13a patch; builds the
# production target gamepad_adapter and writes a 7-column manifest row
# (kind/name/pin/sha/size/production_sha/path). CONFIGURE_ONLY=1 configures
# without ninja (for --configure). Not bit-identical claiming; assembly uses
# the verified official production adapter SHA unless SOURCE_MODE=1.
set -euo pipefail
SRC=${1:?SRC_DIR required}
PATCH=${2:?PATCH required}
BUILD=${3:-${BUILD_DIR:-$SRC/build}}
OUT=${4:-${OUT_MANIFEST:-}}
CONFIGURE_ONLY=${CONFIGURE_ONLY:-0}
PIN=bef56cead609cb5d181c85cf20f4f521f70061f2
TREE=c4c4eac2438b163e6415bb885d5efeea70b4cf06
EXPECT=58f45d9be7d2ce5d90f08a1271ec51c2719f922ae6afc0f9d24f84d2eb9e2018
die() { echo "FAIL: $*" >&2; exit 1; }
[ -d "$SRC" ] || die "missing source dir: $SRC"
[ -f "$PATCH" ] || die "missing patch: $PATCH"
# Apply the patch if not already applied (git or plain tree).
if [ -d "$SRC/.git" ]; then
  git -C "$SRC" apply --reverse --check "$PATCH" >/dev/null 2>&1 || git -C "$SRC" apply "$PATCH"
else
  patch -d "$SRC" -p1 --dry-run -R < "$PATCH" >/dev/null 2>&1 || patch -d "$SRC" -p1 < "$PATCH"
fi
[ -f "$SRC/CMakeLists.txt" ] || die "missing CMakeLists.txt in $SRC"
if [ ! -f "$BUILD/build.ninja" ] || [ "$CONFIGURE_ONLY" = 1 ] || [ "${FORCE_CONFIGURE:-0}" = 1 ]; then
  cmake -S "$SRC" -B "$BUILD" -G Ninja -DCMAKE_BUILD_TYPE=Release \
    -DBUILD_TESTING=OFF -DCMAKE_CXX_STANDARD=23
  # The lvh project may not use BUILD_TESTING; require the C++ standard actually used.
  grep -q '^CMAKE_CXX_STANDARD:[A-Za-z]*=23' "$BUILD/CMakeCache.txt" || die "lvh cache: CMAKE_CXX_STANDARD != 23"
fi
if [ "$CONFIGURE_ONLY" = 1 ]; then
  echo "configure-only lvh OK ($BUILD)"
  exit 0
fi
ninja -C "$BUILD" gamepad_adapter
OUT_BIN="$BUILD/examples/gamepad_adapter"
[ -x "$OUT_BIN" ] || die "gamepad_adapter not produced"
SHA=$(sha256sum "$OUT_BIN" | awk '{print $1}')
SIZE=$(stat -c %s "$OUT_BIN")
echo "lvh_pin=$PIN tree=$TREE"
echo "adapter_sha=$SHA size=$SIZE"
if [ -n "$OUT" ]; then
  mkdir -p "$(dirname "$OUT")"
  printf 'source_mode\tlibvirtualhid\t%s\t%s\t%s\t%s\t%s\n' "$PIN" "$SHA" "$SIZE" "$EXPECT" "$OUT_BIN" > "$OUT"
fi
if [ "$SHA" != "$EXPECT" ]; then
  echo "SOURCE_MODE_DIFF adapter $SHA (production $EXPECT); manifest recorded" >&2
fi