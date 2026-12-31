#!/bin/bash
# SPDX-License-Identifier: MPL-2.0
# Clean rootless production build for the CPU main candidate.
#
# This script does NOT COPY from an old local image, does not use host apt/
# sudo/root, and does not push/publish/start. It stages only explicit new-build
# inputs, installs the signed 20261231 snapshot delta for the pinned base, and
# builds with Containerfile.main. Required inputs are passed via environment;
# there are no internal host paths or review IDs in this file.
#
# Required environment:
#   SUNSHINE_BUILD_DIR  dir containing `sunshine` and `assets/`
#   PUBLIC_CORE_TAR     public core tarball (fixed release asset)
#   BRIDGE              vinput-wayland build output
#   GAMETESTER          gamepad_tester build output
#   INPUTS              dir with gamepad-tester.desktop, asound.conf and the
#                      eight unified scripts
#   BASE_MANIFEST       debian:trixie@sha256:44d30903... (pinned base)
#   BASE_CONFIG_ID      sha256:329938ef... (base config ID)
#   OUT                 fresh staging directory (must not exist)
# Optional:
#   TAG                 default localhost/libvirtualinput-desktop:clean-cpu-20261231
#   CA_BUNDLE           default <recipe>/ca-certificates-canonical.crt
#                      (canonical Debian bundle; host trust store not used)
#   STRIP               default 1 (strip --strip-debug new binaries)
#   BUILD_ID            default clean-20261231
#   SOURCE_DATE_EPOCH   default 2026-12-31T00:00:00Z epoch
#   RECORD              default ${OUT}.build-record.txt
set -euo pipefail

die() { echo "ERROR: $*" >&2; exit 1; }
need_file() { [ -f "$1" ] || die "missing file: $1"; }
need_dir() { [ -d "$1" ] || die "missing dir: $1"; }
sha256() { sha256sum "$1" | awk '{print $1}'; }
size() { stat -c %s "$1"; }

: "${SUNSHINE_BUILD_DIR:?SUNSHINE_BUILD_DIR required}"
: "${PUBLIC_CORE_TAR:?PUBLIC_CORE_TAR required}"
: "${BRIDGE:?BRIDGE required}"
: "${GAMETESTER:?GAMETESTER required}"
: "${INPUTS:?INPUTS required}"
: "${BASE_MANIFEST:?BASE_MANIFEST required}"
: "${BASE_CONFIG_ID:?BASE_CONFIG_ID required}"
: "${OUT:?OUT required (fresh staging directory)}"

TAG=${TAG:-localhost/libvirtualinput-desktop:clean-cpu-20261231}
CA_BUNDLE=${CA_BUNDLE:-}
STRIP=${STRIP:-1}
BUILD_ID=${BUILD_ID:-clean-20261231}
SOURCE_DATE_EPOCH=${SOURCE_DATE_EPOCH:-$(date -u -d '2026-12-31T00:00:00Z' +%s)}
RECORD=${RECORD:-${OUT}.build-record.txt}
SOURCE_MANIFEST=${SOURCE_MANIFEST:-}
SOURCE_MODE=${SOURCE_MODE:-0}
PODMAN=${PODMAN:-podman}
RECIPE_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
CA_BUNDLE=${CA_BUNDLE:-$RECIPE_DIR/ca-certificates-canonical.crt}
MODE=${1:-}
case "$MODE" in
  --check|--build) ;;
  *) die "usage: $0 --check | $0 --build" ;;
esac
WORK=$(mktemp -d "${TMPDIR:-/tmp}/lvi-clean-build.XXXXXX")
cleanup() { if [ "$MODE" != "--build" ]; then rm -rf "$WORK"; fi; }
trap cleanup EXIT
if [ "$MODE" = "--build" ]; then
  [ ! -e "$OUT" ] || die "OUT already exists: $OUT (use a fresh directory)"
  mkdir -p "$OUT"
  BASE_PKGS="$OUT.base-packages.tsv"
  DELTA="$OUT/packages-delta.txt"
else
  BASE_PKGS="$WORK/base-packages.tsv"
  DELTA="$WORK/packages-delta.txt"
fi
LOCK_MAIN="$RECIPE_DIR/packages-main.lock"
LOCK_MWS="$RECIPE_DIR/packages-mws.lock"
SNAPSHOT_SOURCES="$RECIPE_DIR/snapshot.sources"
CONTAINERFILE="$RECIPE_DIR/Containerfile.main"

for f in "$SUNSHINE_BUILD_DIR/sunshine" "$SUNSHINE_BUILD_DIR/assets/apps.json" \
         "$PUBLIC_CORE_TAR" "$BRIDGE" "$GAMETESTER" \
         "$INPUTS/gamepad-tester.desktop" "$INPUTS/asound.conf" \
         "$INPUTS/entrypoint-unified.sh" "$INPUTS/session-unified.sh" \
         "$INPUTS/stack-unified.sh" "$INPUTS/demo-setup.sh" \
         "$INPUTS/gpu-preflight" "$INPUTS/vinput-diagnostics" \
         "$INPUTS/csrf-origins.sh" "$INPUTS/labwc-menu-pipe.py" \
         "$LOCK_MAIN" "$LOCK_MWS" "$SNAPSHOT_SOURCES" "$CONTAINERFILE" "$CA_BUNDLE"; do
  need_file "$f"
done
if [ "$MODE" = "--check" ]; then
  [ ! -e "$OUT" ] || die "OUT already exists: $OUT (use a fresh directory)"
fi
command -v "$PODMAN" >/dev/null 2>&1 || die "podman not found"
command -v python3 >/dev/null 2>&1 || die "python3 not found"

# Fixed new-build input identities (not old expected SHAs).
SUNSHINE_INPUT_SHA=81c32f381206f1b054b94ec454ed4f33d53cb82270020147c6897d2bf2b42923
SUNSHINE_INPUT_SIZE=73738952
PUBLIC_CORE_SHA=0315c2665f381aeddf8ed4e8df04351ae2f5e2c6df2750118b954091a869f14d
PUBLIC_CORE_SIZE=1012819
BRIDGE_SHA=79243b11bf46c40a9d0c32579a1285f649189be573159a0dc03822778694a30b
BRIDGE_SIZE=40824
GAMETESTER_SHA=370ddf035bda4608781cd9e5c5c2338eebba7078dbf1e8fa923e4170a4d9c8de
GAMETESTER_SIZE=41496
DESKTOP_SHA=64e76794ad2bcc8d4ea51baa917c91e05cc5828ac3955882c0dedb318246722c
DESKTOP_SIZE=266

check_input() {
  f=$1; want_sha=$2; want_size=$3; label=$4
  [ "$(sha256 "$f")" = "$want_sha" ] || die "$label SHA256 mismatch: $(sha256 "$f") != $want_sha"
  [ "$(size "$f")" = "$want_size" ] || die "$label size mismatch: $(size "$f") != $want_size"
  echo "[check] $label OK $want_sha/$want_size"
}
# Explicit source-mode assembly: verify a self-generated manifest against the
# actual files and use those source-built SHA/size for the mapped inputs.
# The fixed-SHA mode (SOURCE_MODE=0) never substitutes source hashes.
if [ "${SOURCE_MODE:-0}" = 1 ]; then
  [ -n "$SOURCE_MANIFEST" ] || die "SOURCE_MODE=1 requires SOURCE_MANIFEST"
  [ -f "$SOURCE_MANIFEST" ] || die "SOURCE_MANIFEST not found: $SOURCE_MANIFEST"
  src_rows=0
  while IFS=$'\t' read -r kind name pin sha size prod path; do
    [ "$kind" = "source_mode" ] || continue
    [ -n "${path:-}" ] || continue
    [ -f "$path" ] || die "SOURCE_MODE manifest file missing: $path ($name)"
    actual_sha=$(sha256 "$path"); actual_size=$(stat -c %s "$path")
    [ "$actual_sha" = "$sha" ] || die "SOURCE_MODE SHA mismatch: $path $actual_sha != $sha"
    [ "$actual_size" = "$size" ] || die "SOURCE_MODE size mismatch: $path $actual_size != $size"
    case "$name" in
      Sunshine|sunshine) SUNSHINE_INPUT_SHA=$sha; SUNSHINE_INPUT_SIZE=$size ;;
      bridge) BRIDGE_SHA=$sha; BRIDGE_SIZE=$size ;;
      gamepad_tester|gamepad) GAMETESTER_SHA=$sha; GAMETESTER_SIZE=$size ;;
      libvirtualhid) : ;;  # not a direct main-image build input; verified below
      *) die "SOURCE_MODE unknown component: $name" ;;
    esac
    src_rows=$((src_rows+1))
    echo "[check] SOURCE_MODE input OK $name $sha/$size ($path)"
  done < "$SOURCE_MANIFEST"
  [ "$src_rows" -ge 1 ] || die "SOURCE_MODE manifest has no source_mode rows with paths"
  echo "[check] SOURCE_MODE enabled: source-built inputs replace fixed SHAs for mapped components (not fixed-SHA/official asset)"
fi

check_input "$SUNSHINE_BUILD_DIR/sunshine" "$SUNSHINE_INPUT_SHA" "$SUNSHINE_INPUT_SIZE" sunshine
check_input "$PUBLIC_CORE_TAR" "$PUBLIC_CORE_SHA" "$PUBLIC_CORE_SIZE" public-core
check_input "$BRIDGE" "$BRIDGE_SHA" "$BRIDGE_SIZE" bridge
check_input "$GAMETESTER" "$GAMETESTER_SHA" "$GAMETESTER_SIZE" gamepad_tester
check_input "$INPUTS/gamepad-tester.desktop" "$DESKTOP_SHA" "$DESKTOP_SIZE" desktop

# Optional source-mode input manifest: verify its structure/production mapping
# and pass it to the assembly, but never substitute source-mode hashes for the
# fixed official production SHAs above.  This keeps source mode distinct from
# the distributed fixed-SHA assembly mode.
if [ -n "$SOURCE_MANIFEST" ]; then
  [ -f "$SOURCE_MANIFEST" ] || die "SOURCE_MANIFEST not found: $SOURCE_MANIFEST"
  python3 - "$SOURCE_MANIFEST" <<'PY'
import sys
path = sys.argv[1]
rows = []
with open(path, encoding='utf-8') as f:
    for line in f:
        line = line.rstrip('\n')
        if not line or line.startswith('#'):
            continue
        parts = line.split('\t')
        if len(parts) < 6:
            raise SystemExit(f"SOURCE_MANIFEST malformed row: {line!r}")
        kind, name, pin, sha, size, prod = parts[:6]
        if kind == 'source_mode':
            rows.append((name, pin, sha, size, prod))
if not rows:
    raise SystemExit("SOURCE_MANIFEST has no source_mode rows")
expected = {
    'libvirtualhid': '58f45d9be7d2ce5d90f08a1271ec51c2719f922ae6afc0f9d24f84d2eb9e2018',
    'Sunshine': '81c32f381206f1b054b94ec454ed4f33d53cb82270020147c6897d2bf2b42923',
    'bridge': '79243b11bf46c40a9d0c32579a1285f649189be573159a0dc03822778694a30b',
    'gamepad_tester': '370ddf035bda4608781cd9e5c5c2338eebba7078dbf1e8fa923e4170a4d9c8de',
}
pins = {
    'libvirtualhid': 'bef56cead609cb5d181c85cf20f4f521f70061f2',
    'Sunshine': '30662b32a06664afcef4a06b81cb0cbc7593e9d7',
    'bridge': '-',
    'gamepad_tester': '-',
}
for name, pin, sha, size, prod in rows:
    if name not in expected:
        raise SystemExit(f"SOURCE_MANIFEST unknown component: {name}")
    if pins[name] != '-' and pin != pins[name]:
        raise SystemExit(f"SOURCE_MANIFEST pin mismatch for {name}: {pin} != {pins[name]}")
    if prod != expected[name]:
        raise SystemExit(f"SOURCE_MANIFEST production SHA mismatch for {name}: {prod} != {expected[name]}")
    if len(sha) != 64 or any(c not in '0123456789abcdef' for c in sha):
        raise SystemExit(f"SOURCE_MANIFEST bad source SHA for {name}")
    if not size.isdigit():
        raise SystemExit(f"SOURCE_MANIFEST bad size for {name}")
print(f"[check] SOURCE_MANIFEST OK {len(rows)} source-mode row(s); "
      "assembly uses official production SHAs (not source-mode hashes)")
PY
fi

# Lock shape: 432/78 rows, correct :all/:amd64/:i386 qualifiers, MWS subset.
python3 - "$LOCK_MAIN" "$LOCK_MWS" <<'PY'
import sys
def parse(path):
    rows=[]
    for line in open(path, encoding='utf-8'):
        line=line.strip()
        if not line or line.startswith('#'): continue
        p,v=line.rsplit('=',1)
        if ':' in p:
            pkg,arch=p.rsplit(':',1)
        else:
            pkg,arch=p,'amd64'
        rows.append((pkg,arch,v))
    return rows
main=parse(sys.argv[1]); mws=parse(sys.argv[2])
assert len(main)==432, len(main)
assert len(mws)==78, len(mws)
assert all(a in ('all','amd64','i386') for _,a,_ in main)
assert all(a in ('all','amd64','i386') for _,a,_ in mws)
assert sum(1 for _,a,_ in main if a=='all')==44
assert sum(1 for _,a,_ in mws if a=='all')==9
assert not (set(mws)-set(main)), 'MWS lock is not a subset of main'
print(f'[check] locks: main={len(main)} mws={len(mws)} all=44/9 mws_subset=yes')
PY

# Pull/verify the pinned base and compute the exact delta vs the lock.
$PODMAN pull "$BASE_MANIFEST" >/dev/null
BASE_ID=$($PODMAN image inspect "$BASE_MANIFEST" --format '{{.Id}}')
[ "$BASE_ID" = "${BASE_CONFIG_ID#sha256:}" ] || die "base config ID $BASE_ID != ${BASE_CONFIG_ID#sha256:}"
$PODMAN run --rm --entrypoint dpkg-query "$BASE_MANIFEST" \
  -W -f='${Package}\t${Version}\t${Architecture}\n' | sort > "$BASE_PKGS"
python3 - "$BASE_PKGS" "$LOCK_MAIN" "$DELTA" <<'PY'
import sys
base={}
for line in open(sys.argv[1], encoding='utf-8'):
    f=line.rstrip('\n').split('\t')
    if len(f)>=3: base[(f[0],f[2])]=f[1]
lock={}
for line in open(sys.argv[2], encoding='utf-8'):
    line=line.strip()
    if not line or line.startswith('#'): continue
    p,v=line.rsplit('=',1)
    pkg,arch=(p.rsplit(':',1)+['amd64'])[:2] if ':' in p else (p,'amd64')
    lock[(pkg,arch)]=v
delta=sorted(f'{pkg}:{arch}={ver}' for (pkg,arch),ver in lock.items() if base.get((pkg,arch))!=ver)
base_only=sorted(k for k in base if k not in lock)
if base_only:
    raise SystemExit(f'base packages not in lock: {base_only[:10]}')
if not delta:
    raise SystemExit('empty delta')
with open(sys.argv[3],'w',encoding='utf-8') as f:
    f.write('\n'.join(delta)+'\n')
print(f'[check] base={len(base)} lock={len(lock)} delta={len(delta)} base_only=0')
PY
DELTA_SHA=$(sha256 "$DELTA")
LOCK_SHA=$(sha256 "$LOCK_MAIN")
SNAPSHOT_SHA=$(sha256 "$SNAPSHOT_SOURCES")

# Assert the Containerfile base equals the pinned BASE_MANIFEST, and use only
# the canonical Debian CA bundle (no host/enterprise/internal trust store).
CONTAINERFILE_BASE=$(awk '$1=="FROM"{print $2; exit}' "$CONTAINERFILE")
[ "$CONTAINERFILE_BASE" = "$BASE_MANIFEST" ] \
  || die "Containerfile base $CONTAINERFILE_BASE != BASE_MANIFEST $BASE_MANIFEST"
CA_SHA=$(sha256 "$CA_BUNDLE")
case "$CA_SHA" in
  e9c7b63ee2623386e9b0a3ee32f499d01a8ea23dc83b8383ddff9f8e749543b7) ;;
  *) die "CA bundle is not the canonical Debian bundle (host/internal CA not allowed): $CA_SHA" ;;
esac
CA_COUNT=$(grep -c 'BEGIN CERTIFICATE' "$CA_BUNDLE")
[ "$CA_COUNT" -eq 148 ] || die "canonical CA count $CA_COUNT != 148"
CA_DEB_SHA=c10585ac22c7f617a73d394eea29ba71d0356f350ae973b19043d1b017f80f54
if [ -n "${CA_DEB:-}" ]; then
  need_file "$CA_DEB"
  [ "$(sha256 "$CA_DEB")" = "$CA_DEB_SHA" ] \
    || die "CA .deb SHA mismatch: $(sha256 "$CA_DEB") != $CA_DEB_SHA"
fi
echo "[check] delta_sha=$DELTA_SHA delta_entries=$(wc -l < "$DELTA")"
echo "[check] lock_sha=$LOCK_SHA snapshot_sha=$SNAPSHOT_SHA ca_sha=$CA_SHA ca_count=$CA_COUNT ca_deb_sha=$CA_DEB_SHA"

if [ "$MODE" = "--check" ]; then
  echo "[check] PLAN tag=$TAG strip=$STRIP build_id=$BUILD_ID source_date_epoch=$SOURCE_DATE_EPOCH"
  echo "[check] inputs/locks/base/delta OK; no build started"
  exit 0
fi

SF="$OUT/sunshine-final"
install -d "$SF/usr/bin" "$SF/usr/local/bin" "$SF/usr/share/applications" "$SF/etc" \
          "$SF/opt/sunshine-patched/assets" "$SF/opt/libvirtualinput/public-core-0.1.0/bin" \
          "$SF/usr/local/share"

# Stage new-build Sunshine binary/assets (replace build-time shaders symlink).
cp "$SUNSHINE_BUILD_DIR/sunshine" "$SF/usr/bin/sunshine"
cp -a "$SUNSHINE_BUILD_DIR/assets/." "$SF/opt/sunshine-patched/assets/"
if [ -L "$SF/opt/sunshine-patched/assets/shaders" ]; then
  shader_target=$(readlink -f "$SF/opt/sunshine-patched/assets/shaders")
  [ -d "$shader_target" ] || die "shaders symlink target missing: $shader_target"
  rm "$SF/opt/sunshine-patched/assets/shaders"
  cp -a "$shader_target" "$SF/opt/sunshine-patched/assets/shaders"
fi

# Stage public core + exact new bridge + current symlink.
tar -xzf "$PUBLIC_CORE_TAR" -C "$SF/opt/libvirtualinput/public-core-0.1.0" --strip-components=1
cp "$BRIDGE" "$SF/opt/libvirtualinput/public-core-0.1.0/bin/vinput-wayland"
ln -s public-core-0.1.0 "$SF/opt/libvirtualinput/current"

# Stage runtime scripts/desktop/asound.
cp "$GAMETESTER" "$SF/usr/local/bin/gamepad_tester"
cp "$INPUTS/gamepad-tester.desktop" "$SF/usr/share/applications/"
cp "$INPUTS/asound.conf" "$SF/etc/"
for f in entrypoint-unified.sh session-unified.sh stack-unified.sh demo-setup.sh \
         gpu-preflight vinput-diagnostics csrf-origins.sh labwc-menu-pipe.py; do
  cp "$INPUTS/$f" "$SF/usr/local/bin/"
done

# Optional strip of new-build binaries; record input and final SHAs.
strip_bin() {
  f=$1; label=$2
  if [ "$STRIP" = "1" ]; then
    strip --strip-debug "$f"
    echo "[build] stripped $label" >&2
  fi
  printf '%s %s\n' "$(sha256 "$f")" "$(size "$f")"
}
read SUNSHINE_FINAL_SHA SUNSHINE_FINAL_SIZE <<< "$(strip_bin "$SF/usr/bin/sunshine" sunshine)"
read GAMETESTER_FINAL_SHA GAMETESTER_FINAL_SIZE <<< "$(strip_bin "$SF/usr/local/bin/gamepad_tester" gamepad_tester)"
read BRIDGE_FINAL_SHA BRIDGE_FINAL_SIZE <<< "$(strip_bin "$SF/opt/libvirtualinput/public-core-0.1.0/bin/vinput-wayland" bridge)"

# Assets/public-core manifests (install map is generated after provenance).
( cd "$SF/opt/sunshine-patched/assets" && find . -type f -print0 | sort -z | xargs -0 sha256sum > "$SF/opt/sunshine-patched/assets-manifest.txt" )
ASSETS_MANIFEST_SHA=$(sha256 "$SF/opt/sunshine-patched/assets-manifest.txt")
( cd "$SF/opt/libvirtualinput/public-core-0.1.0" && find . -type f -print0 | sort -z | xargs -0 sha256sum > "$SF/opt/libvirtualinput/public-core-manifest.txt" )
PUBLIC_CORE_MANIFEST_SHA=$(sha256 "$SF/opt/libvirtualinput/public-core-manifest.txt")

# Build info/provenance: COMMIT/BUILD_VERSION/SOURCE_DATE_EPOCH and actual
# input/final SHAs. No review ID, no old expected SHA, no push metadata.
cat > "$SF/usr/local/share/sunshine-build-info.txt" <<EOF
sunshine_source=30662b32a06664afcef4a06b81cb0cbc7593e9d7
sunshine_tree=8c2157f35962e6037d2a5e0b2c97e453c546581a
sunshine_production_patch=06cd6db7976b7fd9c08c6ef3051dd8d97f7ff5375eaaf47d3a762a7df4ef1713
libvirtualhid_source=bef56cead609cb5d181c85cf20f4f521f70061f2
libvirtualhid_tree=c4c4eac2438b163e6415bb885d5efeea70b4cf06
libvirtualhid_p13a_patch=2dc1f08310d5d9ac2ef0e611108eaba7498d674aa2fc85d6e97c49c66e3d3998
sunshine_input_sha=$SUNSHINE_INPUT_SHA
sunshine_input_size=$SUNSHINE_INPUT_SIZE
sunshine_binary_sha=$SUNSHINE_FINAL_SHA
sunshine_binary_size=$SUNSHINE_FINAL_SIZE
gamepad_input_sha=$GAMETESTER_SHA
gamepad_input_size=$GAMETESTER_SIZE
gamepad_binary_sha=$GAMETESTER_FINAL_SHA
gamepad_binary_size=$GAMETESTER_FINAL_SIZE
bridge_input_sha=$BRIDGE_SHA
bridge_input_size=$BRIDGE_SIZE
bridge_binary_sha=$BRIDGE_FINAL_SHA
bridge_binary_size=$BRIDGE_FINAL_SIZE
build_id=$BUILD_ID
source_date_epoch=$SOURCE_DATE_EPOCH
strip=$STRIP
build_kind=assembly-of-pinned-build
sunshine_source_build=not-run-in-this-unit
known_limitation=COMMIT/BUILD_VERSION are assembly provenance text; the pinned production binary 81c32f38 was not rebuilt with official CMake COMMIT/BUILD_VERSION env in this unit; the old strip result 874d83df is preserved.
ca_deb_sha=$CA_DEB_SHA
ca_bundle_sha=$CA_SHA
ca_count=$CA_COUNT
build=rootless-podman-local-clean-no-push
EOF
cat > "$SF/usr/local/share/final-candidate-provenance.txt" <<EOF
build_id=$BUILD_ID
commit=30662b32a06664afcef4a06b81cb0cbc7593e9d7
build_version=$BUILD_ID
source_date_epoch=$SOURCE_DATE_EPOCH
base_manifest=$BASE_MANIFEST
base_config_id=$BASE_CONFIG_ID
base_image_id=$BASE_ID
delta_sha=$DELTA_SHA
delta_entries=$(wc -l < "$OUT/packages-delta.txt")
lock_main_sha=$LOCK_SHA
lock_main_rows=432
lock_mws_rows=78
snapshot_sources_sha=$SNAPSHOT_SHA
ca_bundle_sha=$CA_SHA
sunshine_input_sha=$SUNSHINE_INPUT_SHA
sunshine_binary_sha=$SUNSHINE_FINAL_SHA
gamepad_input_sha=$GAMETESTER_SHA
gamepad_binary_sha=$GAMETESTER_FINAL_SHA
bridge_input_sha=$BRIDGE_SHA
bridge_binary_sha=$BRIDGE_FINAL_SHA
assets_manifest_sha=$ASSETS_MANIFEST_SHA
public_core_manifest_sha=$PUBLIC_CORE_MANIFEST_SHA
desktop_sha=$DESKTOP_SHA
strip=$STRIP
build_kind=assembly-of-pinned-build
sunshine_source_build=not-run-in-this-unit
known_limitation=COMMIT/BUILD_VERSION are assembly provenance text; the pinned production binary 81c32f38 was not rebuilt with official CMake COMMIT/BUILD_VERSION env in this unit; the old strip result 874d83df is preserved.
ca_deb_sha=$CA_DEB_SHA
ca_bundle_sha=$CA_SHA
ca_count=$CA_COUNT
build=rootless-podman-local-clean-no-push
push=not performed
EOF

# Final staging modes and install map (after build info/provenance; excludes itself).
# The image COPY roots staged files; /tmp/state and /tmp/wlhome are created and
# chown'd to vinput in the Dockerfile. The install map records staged modes/SHAs.
chmod 0755 "$SF/usr/bin/sunshine" "$SF/usr/local/bin/"* "$SF/opt/libvirtualinput/public-core-0.1.0/bin/vinput-wayland"
chmod 0644 "$SF/etc/asound.conf" "$SF/usr/share/applications/gamepad-tester.desktop" "$SF/usr/local/share/"* "$SF/opt/sunshine-patched/assets-manifest.txt" "$SF/opt/libvirtualinput/public-core-manifest.txt"
( cd "$SF" && find . -type f ! -name 'final-candidate-install-map.tsv' -printf '%P\t%m\t%s\n' | sort \
    | while IFS=$'\t' read -r p m s; do
        printf '%s\t%s\t%s\t%s\n' "$p" "$m" "$s" "$(sha256 "$SF/$p" | awk '{print $1}')"
      done > "$SF/usr/local/share/final-candidate-install-map.tsv" )
INSTALL_MAP_SHA=$(sha256 "$SF/usr/local/share/final-candidate-install-map.tsv")

# Lock checker and runtime apt inputs.
cat > "$OUT/check-apt-lock.sh" <<'EOS'
#!/bin/sh
set -eu
lock=$1
tmp=$(mktemp -d) || exit 1
trap 'rm -rf "$tmp"' EXIT HUP INT TERM
dpkg-query -W -f='${Package}\t${Version}\t${Architecture}\n' | sort > "$tmp/actual.tsv"
awk -F'=' '
  /^[[:space:]]*#/ || NF==0 { next }
  {
    line=$0; eq=0
    for (i=length(line); i>=1; i--) if (substr(line,i,1)=="=") { eq=i; break }
    spec=substr(line,1,eq-1); ver=substr(line,eq+1)
    if (spec ~ /:/) { n=split(spec,a,":"); pkg=a[1]; arch=a[2] }
    else { pkg=spec; arch="amd64" }
    print pkg "\t" ver "\t" arch
  }
' "$lock" | sort > "$tmp/expected.tsv"
if ! diff -u "$tmp/expected.tsv" "$tmp/actual.tsv" > "$tmp/lock.diff"; then
  echo "APT LOCK MISMATCH" >&2
  cat "$tmp/lock.diff" >&2
  exit 1
fi
echo "APT LOCK OK $(wc -l < "$tmp/actual.tsv") packages"
EOS
chmod 0755 "$OUT/check-apt-lock.sh"
cp "$LOCK_MAIN" "$OUT/packages-main.lock"
cp "$SNAPSHOT_SOURCES" "$OUT/snapshot.sources"
cp "$CA_BUNDLE" "$OUT/ca-certificates.crt"
chmod 0644 "$OUT/packages-main.lock" "$OUT/snapshot.sources" "$OUT/ca-certificates.crt" "$OUT/packages-delta.txt"
{
  for f in packages-delta.txt packages-main.lock snapshot.sources ca-certificates.crt check-apt-lock.sh; do
    printf '%s\t%s\t%s\t%s\n' "$f" "$(stat -c %a "$OUT/$f")" "$(stat -c %s "$OUT/$f")" "$(sha256 "$OUT/$f")"
  done
} > "$OUT/runtime-inputs.tsv"
RUNTIME_INPUTS_SHA=$(sha256 "$OUT/runtime-inputs.tsv")

# Re-verify staged manifests before building.
( cd "$SF/opt/sunshine-patched/assets" && sha256sum -c ../assets-manifest.txt >/dev/null )
( cd "$SF/opt/libvirtualinput/public-core-0.1.0" && sha256sum -c ../public-core-manifest.txt >/dev/null )
echo "[build] staging=$OUT"
echo "[build] assets_manifest_sha=$ASSETS_MANIFEST_SHA"
echo "[build] public_core_manifest_sha=$PUBLIC_CORE_MANIFEST_SHA"
echo "[build] final sunshime/gamepad/bridge=$SUNSHINE_FINAL_SHA/$GAMETESTER_FINAL_SHA/$BRIDGE_FINAL_SHA"

$PODMAN build --pull=never \
  --build-arg "BUILD_ID=$BUILD_ID" \
  --build-arg "SOURCE_DATE_EPOCH=$SOURCE_DATE_EPOCH" \
  --build-arg "SUNSHINE_BINARY_SHA=$SUNSHINE_FINAL_SHA" \
  --build-arg "GAMETESTER_SHA=$GAMETESTER_FINAL_SHA" \
  --build-arg "BRIDGE_SHA=$BRIDGE_FINAL_SHA" \
  --build-arg "ASSETS_MANIFEST_SHA=$ASSETS_MANIFEST_SHA" \
  --build-arg "PUBLIC_CORE_MANIFEST_SHA=$PUBLIC_CORE_MANIFEST_SHA" \
  --build-arg "DESKTOP_SHA=$DESKTOP_SHA" \
  --build-arg "DELTA_SHA=$DELTA_SHA" \
  --build-arg "LOCK_SHA=$LOCK_SHA" \
  --build-arg "CA_BUNDLE_SHA=$CA_SHA" \
  --build-arg "CA_COUNT=$CA_COUNT" \
  -f "$CONTAINERFILE" -t "$TAG" "$OUT"

IMAGE_ID=$($PODMAN image inspect "$TAG" --format '{{.Id}}')
IMAGE_SIZE=$($PODMAN image inspect "$TAG" --format '{{.Size}}')
IMAGE_DIGEST=$($PODMAN image inspect "$TAG" --format '{{.Digest}}' 2>/dev/null || true)
[ -n "$IMAGE_DIGEST" ] || IMAGE_DIGEST=$($PODMAN image inspect "$TAG" --format '{{json .RepoDigests}}' 2>/dev/null || echo none)

# External package/lock and static checks (no demo start).
$PODMAN run --rm --pull=never --entrypoint sh \
  -e SUNSHINE_FINAL_SHA="$SUNSHINE_FINAL_SHA" \
  -e BUILD_ID="$BUILD_ID" \
  "$TAG" -c '
set -eux
test "$(id -u)" = 1000
test "$(id -un)" = vinput
test "$(readlink /opt/libvirtualinput/current)" = public-core-0.1.0
test -x /usr/bin/sunshine
test -x /usr/local/bin/gamepad_tester
test -x /opt/libvirtualinput/current/bin/vinput-wayland
test ! -e /opt/libvirtualinput/0.1.0-5c8acd8-wayland
test ! -e /opt/libvirtualinput/libvirtualinput-0.1.0-linux-amd64-wayland
if find / -xdev -type l -lname "/work/*" | grep -q .; then echo "build-path symlink" >&2; exit 1; fi
if ldd /usr/bin/sunshine | grep -q "not found"; then echo "missing sunshine libs" >&2; exit 1; fi
if ldd /usr/local/bin/gamepad_tester | grep -q "not found"; then echo "missing gamepad_tester libs" >&2; exit 1; fi
cd /opt/sunshine-patched/assets && sha256sum -c ../assets-manifest.txt >/dev/null
cd /opt/libvirtualinput/public-core-0.1.0 && sha256sum -c ../public-core-manifest.txt >/dev/null
test -s /usr/local/share/final-candidate-packages.tsv
grep -q "sunshine_binary_sha=$SUNSHINE_FINAL_SHA" /usr/local/share/sunshine-build-info.txt
grep -q "build_id=$BUILD_ID" /usr/local/share/final-candidate-provenance.txt
test -f /usr/local/assets/apps.json
test "$(readlink /usr/local/assets)" = /opt/sunshine-patched/assets
/usr/bin/sunshine --version 2>&1 | grep -q "Sunshine version"
/usr/local/bin/check-apt-lock.sh /usr/local/share/packages-main.lock
echo "PASS clean runtime static checks"
'

$PODMAN run --rm --pull=never --user 0 --entrypoint sh "$TAG" -c '
set -eux
if find / -xdev -type l -lname "/work/*" | grep -q .; then echo "build-path symlink" >&2; exit 1; fi
test -f /usr/local/assets/apps.json
test "$(readlink /usr/local/assets)" = /opt/sunshine-patched/assets
cd /opt/sunshine-patched/assets && sha256sum -c ../assets-manifest.txt >/dev/null
cd /opt/libvirtualinput/public-core-0.1.0 && sha256sum -c ../public-core-manifest.txt >/dev/null
test -s /usr/local/share/final-candidate-packages.tsv
echo "PASS clean root static checks"
'

PKG_COUNT=$($PODMAN run --rm --pull=never --entrypoint sh "$TAG" -c "dpkg-query -W -f='\${Package}\t\${Version}\t\${Architecture}\n' | wc -l")
echo "[build] image_id=$IMAGE_ID"
echo "[build] image_digest_or_refs=$IMAGE_DIGEST"
echo "[build] image_size=$IMAGE_SIZE"
echo "[build] package_count=$PKG_COUNT"

cat > "$RECORD" <<EOF
build_id=$BUILD_ID
source_date_epoch=$SOURCE_DATE_EPOCH
base_manifest=$BASE_MANIFEST
base_config_id=$BASE_CONFIG_ID
base_image_id=$BASE_ID
sunshine_input_sha=$SUNSHINE_INPUT_SHA
sunshine_input_size=$SUNSHINE_INPUT_SIZE
sunshine_final_sha=$SUNSHINE_FINAL_SHA
sunshine_final_size=$SUNSHINE_FINAL_SIZE
gamepad_input_sha=$GAMETESTER_SHA
gamepad_final_sha=$GAMETESTER_FINAL_SHA
bridge_input_sha=$BRIDGE_SHA
bridge_final_sha=$BRIDGE_FINAL_SHA
public_core_tar_sha=$PUBLIC_CORE_SHA
public_core_tar_size=$PUBLIC_CORE_SIZE
assets_manifest_sha=$ASSETS_MANIFEST_SHA
public_core_manifest_sha=$PUBLIC_CORE_MANIFEST_SHA
desktop_sha=$DESKTOP_SHA
delta_sha=$DELTA_SHA
delta_entries=$(wc -l < "$OUT/packages-delta.txt")
lock_main_sha=$LOCK_SHA
lock_mws_sha=$(sha256 "$LOCK_MWS")
snapshot_sources_sha=$SNAPSHOT_SHA
ca_bundle_sha=$CA_SHA
ca_deb_sha=$CA_DEB_SHA
ca_count=$CA_COUNT
build_kind=assembly-of-pinned-build
sunshine_source_build=not-run-in-this-unit
known_limitation=COMMIT/BUILD_VERSION are assembly provenance text; the pinned production binary 81c32f38 was not rebuilt with official CMake COMMIT/BUILD_VERSION env in this unit; the old strip result 874d83df is preserved.
install_map_sha=$INSTALL_MAP_SHA
runtime_inputs_sha=$RUNTIME_INPUTS_SHA
strip=$STRIP
image_id=$IMAGE_ID
image_digest_or_refs=$IMAGE_DIGEST
image_size=$IMAGE_SIZE
package_count=$PKG_COUNT
push=not performed
start=not performed
EOF
echo "[build] record=$RECORD"
echo "[build] push/publication/start=not performed"