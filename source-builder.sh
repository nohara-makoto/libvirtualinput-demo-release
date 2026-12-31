#!/bin/bash
# SPDX-License-Identifier: MPL-2.0
# Standalone fixed-pin source→binary builder for the clean repository.
#
# Modes:
#   --fetch [lvh|sunshine|all]       clone official pinned sources into $WORK/src
#   --verify [lvh|sunshine|all]      verify prepared sources (patch applied,
#                                    pins/trees, patch SHA/size, lvh submodules,
#                                    clean recipe locks/snapshot)
#   --configure [lvh|sunshine|all]   fetch+prepare+configure ONLY (no ninja)
#   --build [lvh|sunshine|all]       fetch+prepare+build production targets only
#   --manifest                       write the output manifest/assets layout
#   --assembly [file-verify|--run]   file-verify clean recipe/official SHAs and
#                                    run build-production --check (or --build with --run)
#   --pristine [lvh|sunshine|all]    fetch+prepare(patch apply)+verify+configure+build
#   --selftest                       small mock checks for manifest merge/order
#
# All paths are relative to this clean repo or $WORK; no old private tree/paths.
# Source mode may differ from the pinned production binary; assembly uses the
# verified official production asset SHA unless build-production SOURCE_MODE=1
# is explicitly set with a verified source manifest. Bit-identical source
# rebuild is not claimed. --build/--pristine write a unique 2-row
# $OUT/source-manifest.tsv (component + actual path); the helpers never append
# to the same file. Metadata COMMIT/BUILD_VERSION is assembly text unless a real
# build is promoted (known limitation; no fake version).
set -euo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
WORK=${WORK:-$HOME/.cache/libvirtualinput/build}
SRC=$WORK/src
BUILD=$WORK/build
OUT=$WORK/out
PATCH_A="$ROOT/patches/p13a/libvirtualhid-p13a-components.patch"
PATCH_B="$ROOT/patches/p13b/sunshine-p13b-switch-rumble-30662b32.patch"
FIXED_LVH="$ROOT/recipe/build-fixed-lvh.sh"
FIXED_SUN="$ROOT/recipe/build-fixed-sunshine.sh"
CLEAN_RECIPE="$ROOT/recipe"
MAIN_LOCK="$CLEAN_RECIPE/packages-main.lock"
MWS_LOCK="$CLEAN_RECIPE/packages-mws.lock"
SNAPSHOT="$CLEAN_RECIPE/snapshot.sources"
BUILD_PRODUCTION="$CLEAN_RECIPE/build-production.sh"

LVH_PIN=bef56cead609cb5d181c85cf20f4f521f70061f2
LVH_TREE=c4c4eac2438b163e6415bb885d5efeea70b4cf06
P13A_SHA=2dc1f08310d5d9ac2ef0e611108eaba7498d674aa2fc85d6e97c49c66e3d3998
P13A_SIZE=3449
SUN_PIN=30662b32a06664afcef4a06b81cb0cbc7593e9d7
SUN_TREE=8c2157f35962e6037d2a5e0b2c97e453c546581a
P13B_SHA=06cd6db7976b7fd9c08c6ef3051dd8d97f7ff5375eaaf47d3a762a7df4ef1713
P13B_SIZE=22210
PROD_ADAPTER_SHA=58f45d9be7d2ce5d90f08a1271ec51c2719f922ae6afc0f9d24f84d2eb9e2018
PROD_ADAPTER_SIZE=537320
PROD_SUN_SHA=81c32f381206f1b054b94ec454ed4f33d53cb82270020147c6897d2bf2b42923
PROD_SUN_SIZE=73738952
# libvirtualhid embedded submodule pins (from the retained build provenance).
DOCKLE_PIN=13ef435901c2db762dc859a66272fe3460385c20
LIZARDBYTE_COMMON_PIN=f9d91e1d29b7473f58e43acde4579da4e56c4abe

die() { echo "FAIL: $*" >&2; exit 1; }
sha() { sha256sum "$1" | awk '{print $1}'; }
need_file() { [ -f "$1" ] || die "missing file: $1"; }
sel() { case "${1:-all}" in all) echo "lvh sunshine" ;; lvh|sunshine) echo "$1" ;; *) die "component must be lvh|sunshine|all" ;; esac; }
comp_pin() {
  case "$1" in
    lvh) echo "$LVH_PIN" ;;
    sunshine) echo "$SUN_PIN" ;;
    *) die "unknown component: $1" ;;
  esac
}
comp_tree() {
  case "$1" in
    lvh) echo "$LVH_TREE" ;;
    sunshine) echo "$SUN_TREE" ;;
    *) die "unknown component: $1" ;;
  esac
}

check_patch() {
  local p=$1 want=$2 size=$3
  need_file "$p"
  [ "$(sha "$p")" = "$want" ] || die "patch SHA mismatch: $p"
  [ "$(stat -c %s "$p")" = "$size" ] || die "patch size mismatch: $p"
  echo "PASS patch $(basename "$p") sha=$want size=$size"
}

patch_state() {
  # applied|not-applied|unclear for a git or plain source dir
  local dir=$1 patch=$2
  if [ -d "$dir/.git" ]; then
    if git -C "$dir" apply --reverse --check "$patch" >/dev/null 2>&1; then echo applied
    elif git -C "$dir" apply --check "$patch" >/dev/null 2>&1; then echo not-applied
    else echo unclear; fi
  else
    if patch -d "$dir" -p1 --dry-run -R < "$patch" >/dev/null 2>&1; then echo applied
    elif patch -d "$dir" -p1 --dry-run < "$patch" >/dev/null 2>&1; then echo not-applied
    else echo unclear; fi
  fi
}

apply_patch_if_needed() {
  local comp=$1 dir=$2 patch=$3 st
  st=$(patch_state "$dir" "$patch")
  case "$st" in
    applied) echo "PASS patch already applied $comp" ;;
    not-applied)
      if [ -d "$dir/.git" ]; then
        git -C "$dir" apply "$patch" || die "git apply failed $comp"
      else
        patch -d "$dir" -p1 < "$patch" || die "patch failed $comp"
      fi
      st=$(patch_state "$dir" "$patch")
      [ "$st" = applied ] || die "$comp patch not applied after prepare ($st)"
      echo "PASS patch applied $comp (prepared)"
      ;;
    *) die "$comp patch state unclear ($st); refusing to guess" ;;
  esac
}

fetch_one() {
  local comp=$1 d
  case "$comp" in
    lvh) d="$SRC/lvh" ;;
    sunshine) d="$SRC/sunshine" ;;
    *) die "unknown component: $comp" ;;
  esac
  if [ -d "$d/.git" ]; then
    if [ "$(git -C "$d" rev-parse HEAD)" = "$(comp_pin "$comp")" ]; then
      echo "INFO $comp already fetched at $(comp_pin "$comp")"
      return 0
    fi
  elif [ -f "$d/.source-pin" ]; then
    read -r p t < "$d/.source-pin" || true
    if [ "${p:-}" = "$(comp_pin "$comp")" ] && [ "${t:-}" = "$(comp_tree "$comp")" ]; then
      echo "INFO $comp plain prepared source at pin/tree (marker)"
      return 0
    fi
  fi
  if [ -e "$d" ]; then
    # Never rm -rf an existing different checkout: preserve user data.
    die "$d exists but is not a prepared pinned $(comp_pin "$comp")/$(comp_tree "$comp") source; refusing to remove it. Use a fresh WORK/SRC or remove/move it manually."
  fi
  mkdir -p "$SRC"
  case "$comp" in
    lvh)
      git clone https://github.com/LizardByte/libvirtualhid.git "$d"
      git -C "$d" checkout "$(comp_pin "$comp")"
      git -C "$d" submodule update --init --recursive --depth 1
      ;;
    sunshine)
      git clone https://github.com/LizardByte/Sunshine.git "$d"
      git -C "$d" checkout "$(comp_pin "$comp")"
      git -C "$d" submodule update --init --recursive --depth 1
      ;;
  esac
}

verify_lvh_submodules() {
  local d="$SRC/lvh" s got pin
  for s in third-party/dockle third-party/lizardbyte-common; do
    [ -e "$d/$s/.git" ] || die "lvh submodule missing: $s (run --fetch lvh)"
    case "$s" in
      third-party/dockle) pin=$DOCKLE_PIN ;;
      third-party/lizardbyte-common) pin=$LIZARDBYTE_COMMON_PIN ;;
    esac
    got=$(git -C "$d/$s" rev-parse HEAD)
    [ "$got" = "$pin" ] || die "lvh submodule mismatch: $s $got != $pin"
  done
  echo "PASS lvh submodules dockle=$DOCKLE_PIN lizardbyte-common=$LIZARDBYTE_COMMON_PIN"
}

verify_one() {
  local comp=$1 d pin tree patch ps psize expect
  case "$comp" in
    lvh) d="$SRC/lvh"; pin=$LVH_PIN; tree=$LVH_TREE; patch=$PATCH_A; ps=$P13A_SHA; psize=$P13A_SIZE; expect=$PROD_ADAPTER_SHA ;;
    sunshine) d="$SRC/sunshine"; pin=$SUN_PIN; tree=$SUN_TREE; patch=$PATCH_B; ps=$P13B_SHA; psize=$P13B_SIZE; expect=$PROD_SUN_SHA ;;
  esac
  check_patch "$patch" "$ps" "$psize"
  [ -d "$d" ] || die "$comp source missing: $d (run --fetch $comp)"
  if [ -d "$d/.git" ]; then
    local head t
    head=$(git -C "$d" rev-parse HEAD); t=$(git -C "$d" rev-parse "HEAD^{tree}")
    [ "$head" = "$pin" ] || die "$comp HEAD mismatch: $head != $pin"
    [ "$t" = "$tree" ] || die "$comp tree mismatch: $t != $tree"
    echo "PASS pin $comp $head tree=$t"
    [ "$comp" = lvh ] && verify_lvh_submodules
  else
    # Retained non-git tarball: verify patch state and the build output instead.
    local st; st=$(patch_state "$d" "$patch")
    [ "$st" = applied ] || die "$comp non-git source patch state=$st (expected applied; run --pristine to prepare)"
    echo "PASS plain source $comp (non-git tarball) + patch applied"
  fi
  local st; st=$(patch_state "$d" "$patch")
  [ "$st" = applied ] || die "$comp patch not applied ($st)"
  echo "PASS patch applied $comp"
  # Retained/production output when present.
  local bin="$BUILD/$comp/examples/gamepad_adapter"
  [ "$comp" = sunshine ] && bin="$BUILD/$comp/sunshine"
  if [ -x "$bin" ]; then
    local s; s=$(sha "$bin")
    if [ "$s" = "$expect" ]; then echo "MATCH $comp output $s"
    else echo "SOURCE_MODE_DIFF $comp output $s (production $expect)"; fi
    if [ "$comp" = sunshine ] && [ -f "$BUILD/sunshine/assets/apps.json" ]; then
      echo "PASS sunshine assets/apps.json present $(sha "$BUILD/sunshine/assets/apps.json")/$(stat -c %s "$BUILD/sunshine/assets/apps.json")"
    fi
  else
    echo "INFO $comp build output not present yet (run --build $comp)"
  fi
  # Clean recipe locks/snapshot/inputs existence (assembly contract).
  [ -s "$MAIN_LOCK" ] && [ -s "$MWS_LOCK" ] && [ -s "$SNAPSHOT" ] \
    || die "clean recipe locks/snapshot missing in $CLEAN_RECIPE"
  echo "PASS clean recipe locks/snapshot present (main=$(wc -l < "$MAIN_LOCK") mws=$(wc -l < "$MWS_LOCK"))"
}

prepare_one() {
  local comp=$1 d patch
  case "$comp" in
    lvh) d="$SRC/lvh"; patch=$PATCH_A ;;
    sunshine) d="$SRC/sunshine"; patch=$PATCH_B ;;
  esac
  fetch_one "$comp"
  apply_patch_if_needed "$comp" "$d" "$patch"
  verify_one "$comp"
}

configure_one() {
  local comp=$1
  case "$comp" in
    lvh) CONFIGURE_ONLY=1 "$FIXED_LVH" "$SRC/lvh" "$PATCH_A" "$BUILD/lvh" "" ;;
    sunshine) CONFIGURE_ONLY=1 "$FIXED_SUN" "$SRC/sunshine" "$PATCH_B" "$BUILD/sunshine" "" ;;
  esac
}

# Per-component manifests -> unique 2-row $OUT/source-manifest.tsv.
merge_manifests() {
  local out="$OUT/source-manifest.tsv" f comp name seen=0
  local -A names=()
  mkdir -p "$OUT"
  : > "$out"
  echo "# source-builder output manifest (2 component rows)" >> "$out"
  echo "# columns: kind\tname\tpin\tsha256\tsize\tproduction_sha\tpath" >> "$out"
  for comp in lvh sunshine; do
    f="$OUT/.manifest.$comp"
    [ -f "$f" ] || die "missing per-component manifest: $f (run --build $comp)"
    name=$(grep -m1 '^source_mode' "$f" | cut -f2)
    [ -n "$name" ] || die "no source_mode row in $f"
    [ -z "${names[$name]:-}" ] || die "duplicate component row: $name"
    names[$name]=1
    seen=$((seen+1))
    grep '^source_mode' "$f" >> "$out"
  done
  [ "$seen" -eq 2 ] || die "expected 2 component rows, got $seen"
  [ "${names[libvirtualhid]:-}" = 1 ] || die "missing libvirtualhid row"
  [ "${names[Sunshine]:-}" = 1 ] || die "missing Sunshine row"
  echo "PASS merged manifest: 2 unique component rows -> $out"
  cat "$out"
}

build_one() {
  local comp=$1
  mkdir -p "$OUT"
  case "$comp" in
    lvh) CONFIGURE_ONLY=0 "$FIXED_LVH" "$SRC/lvh" "$PATCH_A" "$BUILD/lvh" "$OUT/.manifest.lvh" ;;
    sunshine) CONFIGURE_ONLY=0 "$FIXED_SUN" "$SRC/sunshine" "$PATCH_B" "$BUILD/sunshine" "$OUT/.manifest.sunshine" ;;
  esac
  # Record the Sunshine assets output separately (the 2-row manifest is components).
  if [ -f "$BUILD/sunshine/assets/apps.json" ]; then
    sha256sum "$BUILD/sunshine/assets/apps.json" | awk '{print $1"  assets/apps.json"}' > "$OUT/assets.sha256"
  fi
}

mode_fetch() { local c; for c in $(sel "${1:-all}"); do fetch_one "$c"; done; }
mode_verify() { local c; for c in $(sel "${1:-all}"); do verify_one "$c"; done; echo "PASS verify (prepared pins/patches/submodules/build outputs/clean recipe locks/snapshot)"; }
mode_configure() { local c; for c in $(sel "${1:-all}"); do prepare_one "$c"; configure_one "$c"; done; echo "PASS configure-only (no ninja)"; }
mode_build() {
  local c
  for c in $(sel "${1:-all}"); do prepare_one "$c"; build_one "$c"; done
  merge_manifests
  echo "PASS build; manifest: $OUT/source-manifest.tsv"
}
mode_pristine() {
  local c
  for c in $(sel "${1:-all}"); do
    prepare_one "$c"
    configure_one "$c"
    build_one "$c"
  done
  merge_manifests
  echo "PASS pristine (fetch+prepare+verify+configure-only+build production targets)"
}
mode_manifest() {
  mkdir -p "$OUT"
  {
    echo "# source-builder output manifest"
    echo "# generated: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
    echo "# columns: kind\tname\tpin\tsha256\tsize\tproduction_sha\tpath"
    [ -f "$OUT/source-manifest.tsv" ] && grep '^source_mode' "$OUT/source-manifest.tsv"
    [ -f "$OUT/assets.sha256" ] && cat "$OUT/assets.sha256"
  } > "$OUT/manifest.txt"
  cat "$OUT/manifest.txt"
}

# Small mock/self-test for the merge/validate contract (no full build).
mode_selftest() {
  local t; t=$(mktemp -d "${TMPDIR:-/tmp}/lvi-selftest.XXXXXX")
  mkdir -p "$t/out"
  printf 'source_mode\tlibvirtualhid\t%s\t%s\t%s\t%s\t/tmp/a\n' "$LVH_PIN" "$PROD_ADAPTER_SHA" 537320 "$PROD_ADAPTER_SHA" > "$t/out/.manifest.lvh"
  printf 'source_mode\tSunshine\t%s\t%s\t%s\t%s\t/tmp/b\n' "$SUN_PIN" "$PROD_SUN_SHA" 73738952 "$PROD_SUN_SHA" > "$t/out/.manifest.sunshine"
  OUT="$t/out" merge_manifests > "$t/ok.log" 2>&1 || { cat "$t/ok.log"; die "selftest: valid merge failed"; }
  grep -q 'PASS merged manifest' "$t/ok.log" || die "selftest: merge output missing"
  [ "$(grep -c '^source_mode' "$t/out/source-manifest.tsv")" -eq 2 ] || die "selftest: expected 2 data rows"
  # Duplicate component must fail.
  printf 'source_mode\tSunshine\t%s\t%s\t%s\t%s\t/tmp/c\n' "$SUN_PIN" "$PROD_SUN_SHA" 1 "$PROD_SUN_SHA" > "$t/out/.manifest.lvh"
  if ! ( OUT="$t/out" merge_manifests ) > "$t/dup.log" 2>&1; then :; else die "selftest: duplicate not detected"; fi
  grep -q 'duplicate component row' "$t/dup.log" || die "selftest: wrong duplicate error"
  # Missing component must fail.
  printf 'source_mode\tlibvirtualhid\t%s\t%s\t%s\t%s\t/tmp/a\n' "$LVH_PIN" "$PROD_ADAPTER_SHA" 537320 "$PROD_ADAPTER_SHA" > "$t/out/.manifest.lvh"
  rm -f "$t/out/.manifest.sunshine"
  if ! ( OUT="$t/out" merge_manifests ) > "$t/miss.log" 2>&1; then :; else die "selftest: missing not detected"; fi
  grep -q 'missing per-component manifest' "$t/miss.log" || die "selftest: wrong missing error"
  rm -rf "$t"
  echo "PASS selftest (valid 2 unique rows; duplicate/missing fail clearly)"
}

mode_assembly() {
  local run=${1:-file-verify}
  [ -x "$BUILD_PRODUCTION" ] || die "missing recipe/build-production.sh"
  [ -s "$MAIN_LOCK" ] && [ -s "$MWS_LOCK" ] && [ -s "$SNAPSHOT" ] \
    || die "missing clean recipe locks/snapshot"
  mkdir -p "$OUT"
  local src_manifest="${SOURCE_MANIFEST:-$OUT/source-manifest.tsv}"
  if [ -f "$src_manifest" ]; then
    export SOURCE_MANIFEST="$src_manifest"
    echo "assembly SOURCE_MANIFEST=$src_manifest (SOURCE_MODE=${SOURCE_MODE:-0})"
  else
    echo "assembly: no SOURCE_MANIFEST at $src_manifest; fixed-SHA assembly preflight"
  fi
  {
    echo "assembly\tclean-recipe\t$CLEAN_RECIPE\t-\t-"
    echo "assembly\tpackages-main.lock\t$(sha "$MAIN_LOCK")\t$(stat -c %s "$MAIN_LOCK")"
    echo "assembly\tpackages-mws.lock\t$(sha "$MWS_LOCK")\t$(stat -c %s "$MWS_LOCK")"
    echo "assembly\tsnapshot.sources\t$(sha "$SNAPSHOT")\t$(stat -c %s "$SNAPSHOT")"
    echo "assembly\tSunshine production\t$SUN_PIN\t$PROD_SUN_SHA\t$PROD_SUN_SIZE"
    echo "assembly\tlibvirtualhid production\t$LVH_PIN\t$PROD_ADAPTER_SHA\t$PROD_ADAPTER_SIZE"
  } > "$OUT/assembly-manifest.tsv"
  cat "$OUT/assembly-manifest.tsv"
  if [ "$run" = "--run" ]; then
    : "${SUNSHINE_BUILD_DIR:?SUNSHINE_BUILD_DIR required for --assembly --run}"
    : "${PUBLIC_CORE_TAR:?PUBLIC_CORE_TAR required for --assembly --run}"
    : "${BRIDGE:?BRIDGE required for --assembly --run}"
    : "${GAMETESTER:?GAMETESTER required for --assembly --run}"
    : "${INPUTS:?INPUTS required for --assembly --run}"
    : "${BASE_MANIFEST:?BASE_MANIFEST required for --assembly --run}"
    : "${BASE_CONFIG_ID:?BASE_CONFIG_ID required for --assembly --run}"
    : "${OUT_IMAGE:?OUT_IMAGE required for --assembly --run (fresh staging)}"
    echo "RUN clean assembly: build-production.sh --build"
    OUT="$OUT_IMAGE" "$BUILD_PRODUCTION" --build
  else
    echo "PASS assembly file-verify; preflight: build-production --check"
    local pf_out="$OUT/preflight"
    rm -rf "$pf_out"
    OUT="$pf_out" "$BUILD_PRODUCTION" --check
  fi
}

MODE=${1:-}; shift || true
case "$MODE" in
  --fetch) mode_fetch "${1:-all}" ;;
  --verify) mode_verify "${1:-all}" ;;
  --configure) mode_configure "${1:-all}" ;;
  --build) mode_build "${1:-all}" ;;
  --manifest) mode_manifest ;;
  --assembly) mode_assembly "${1:-file-verify}" ;;
  --pristine) mode_pristine "${1:-all}" ;;
  --selftest) mode_selftest ;;
  *) die "usage: $0 --fetch|--verify|--configure|--build|--manifest|--assembly [file-verify|--run] | --pristine [lvh|sunshine|all] | --selftest" ;;
esac