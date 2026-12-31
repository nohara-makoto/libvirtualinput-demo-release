#!/bin/sh
# Verify the MWS source/build-control bundle and, optionally, a fresh fetch dir.
# Usage: verify-bundle.sh [BUNDLE_DIR] [FETCH_DIR]
# BUNDLE_DIR defaults to this directory. FETCH_DIR, if given, must be a fetch.sh
# output with .lvi-fetched and the pinned repos/artifacts.
set -eu

HERE=$(cd "$(dirname "$0")" && pwd)
BUNDLE=${1:-$HERE}
FETCH=${2:-}
fail=0
ok() { echo "PASS $*"; }
bad() { echo "FAIL $*" >&2; fail=1; }
need_file() { [ -f "$1" ] && ok "file $2" || bad "missing $2 ($1)"; }

echo "=== bundle: $BUNDLE ==="
for f in SOURCE-MANIFEST.md fetch.sh BUILD-CONTROL.md ARTIFACTS.txt \
         lock-graph-summary.txt \
         lock-graph-server.tsv lock-graph-server-lock-only.tsv \
         lock-graph-frontend.tsv lock-graph-frontend-lock-only.tsv \
         ci/ci.yml ci/prepare-release.yml; do
  need_file "$BUNDLE/$f" "$f"
done

check_tsv() {
  f=$1; expected=$2; label=$3
  [ -f "$f" ] || { bad "missing $f"; return; }
  header=$(head -1 "$f")
  [ "$header" = "name	version	source	checksum	license	manifest	graph" ] \
    || bad "$label header"
  rows=$(($(wc -l < "$f") - 1))
  [ "$rows" -eq "$expected" ] && ok "$label rows=$rows" || bad "$label rows=$rows expected=$expected"
  badcols=$(awk -F'\t' 'NF!=7{c++} END{print c+0}' "$f")
  [ "$badcols" -eq 0 ] && ok "$label 7 columns" || bad "$label rows with !=7 cols: $badcols"
  if grep -Eq '(^|/| )/(home|tmp)/' "$f"; then
    bad "$label contains absolute /home or /tmp path"
  else
    ok "$label no absolute /home//tmp path"
  fi
}
check_tsv "$BUNDLE/lock-graph-server.tsv" 366 server
check_tsv "$BUNDLE/lock-graph-server-lock-only.tsv" 30 server-lock-only
check_tsv "$BUNDLE/lock-graph-frontend.tsv" 238 frontend
check_tsv "$BUNDLE/lock-graph-frontend-lock-only.tsv" 46 frontend-lock-only

grep -q 'node-version: 26' "$BUNDLE/ci/ci.yml" && ok "ci Node 26" || bad "ci Node 26"
grep -q 'wasm-bindgen-cli@0.2.128' "$BUNDLE/ci/ci.yml" && ok "ci wasm-bindgen 0.2.128" || bad "ci wasm-bindgen pin"
grep -q 'a9301e91f72bba3850460512685f6b16062015ff' "$BUNDLE/ci/ci.yml" && ok "ci cross rev" || bad "ci cross rev"
grep -q 'cargo build --locked --release' "$BUNDLE/ci/ci.yml" && ok "ci cargo locked release" || bad "ci cargo build"
grep -q 'npm ci' "$BUNDLE/ci/ci.yml" && ok "ci npm ci" || bad "ci npm ci"
grep -q 'npm run build' "$BUNDLE/ci/ci.yml" && ok "ci npm run build" || bad "ci npm run build"
grep -q '58340917c8741d993421b28f1464be4c55715c06f2f01af79c2bc0267bb0e8aa' "$BUNDLE/ARTIFACTS.txt" \
  && ok "artifacts release SHA" || bad "artifacts release SHA"
grep -q '49ced3a40629d7f00716fd9a4bb3f7c2e92d0802' "$BUNDLE/ARTIFACTS.txt" \
  && ok "artifacts BuildID" || bad "artifacts BuildID"
grep -q '990f6005548300715b5b947c83ce6ea20498a1ee' "$BUNDLE/lock-graph-summary.txt" \
  && ok "lock graph 990f600 dependency note" || bad "lock graph 990f600 note"

if [ -n "$FETCH" ]; then
  echo "=== fetch: $FETCH ==="
  [ -f "$FETCH/.lvi-fetched" ] && ok "fetch marker" || bad "missing .lvi-fetched"
  grep -qx 'mws_commit=a3c4e21b3b90d97890137d27f44be3b49c52e33b' "$FETCH/.lvi-fetched" && ok "fetch MWS commit" || bad "fetch MWS commit"
  grep -qx 'server_rev=990f6005548300715b5b947c83ce6ea20498a1ee' "$FETCH/.lvi-fetched" && ok "fetch server rev" || bad "fetch server rev"
  grep -qx 'frontend_rev=23bbe19d3bb760a5c659bfc9e0db16747beac878' "$FETCH/.lvi-fetched" && ok "fetch frontend rev" || bad "fetch frontend rev"
  grep -qx 'release_sha256=58340917c8741d993421b28f1464be4c55715c06f2f01af79c2bc0267bb0e8aa' "$FETCH/.lvi-fetched" && ok "fetch release SHA" || bad "fetch release SHA"

  check_repo() {
    d=$1; rev=$2; tree=$3; label=$4
    [ -d "$d/.git" ] || { bad "$label missing git dir"; return; }
    head=$(git -C "$d" rev-parse HEAD 2>/dev/null || true)
    t=$(git -C "$d" rev-parse 'HEAD^{tree}' 2>/dev/null || true)
    [ "$head" = "$rev" ] && ok "$label HEAD" || bad "$label HEAD $head != $rev"
    [ "$t" = "$tree" ] && ok "$label tree" || bad "$label tree $t != $tree"
    if git -C "$d" submodule status --recursive 2>/dev/null | grep -q '^[+-]'; then
      bad "$label submodule not pinned"
    else
      ok "$label submodules pinned"
    fi
  }
  check_repo "$FETCH/mws-stream" a3c4e21b3b90d97890137d27f44be3b49c52e33b b67fae739d10313460d3202346a403fbf108f380 MWS
  check_repo "$FETCH/moonlight-common-rust-server" 990f6005548300715b5b947c83ce6ea20498a1ee ff996887ad363aacf73e39ca8e7f1a7b77e52817 MCR-server
  check_repo "$FETCH/moonlight-common-rust-frontend" 23bbe19d3bb760a5c659bfc9e0db16747beac878 0868910c12c8eb239f8b113bd09b275b1627f9f0 MCR-frontend

  # Key blobs from the fresh fetch.
  expected_blobs='cee527dac1ba9a5584ea5c0da9364264294801d8 ac9a4e9f28dae7e0091ff55938248fdd285f37cd baee237d43f079ec9ee9454ff5119a025775e77c 7c9db37be9867c8d90cd12d1de3452767b77d128 df43aacdba7fb9e967cfd30edb324a09a7e4303b dfb8bc9ff8db1d8f2250832fa00352559165c346 28d5617f605b740a794ffdcb25201def3cca5261 e72bfddabc15be5718a7cc061ac10e47741d8219 54736c0ab6756aebaa6a73328877de8ca2808d63'
  for f in Cargo.toml Cargo.lock package.json package-lock.json ubrn.config.yaml Cargo.wasm.toml rust-toolchain.toml LICENSE docker/Dockerfile; do
    b=$(git -C "$FETCH/mws-stream" hash-object "$FETCH/mws-stream/$f" 2>/dev/null || true)
    printf '%s\n' $expected_blobs | grep -qx "$b" && ok "MWS blob $f" || bad "MWS blob $f ($b)"
  done

  art="$FETCH/artifacts/moonlight-web-x86_64-unknown-linux-gnu.tar.gz"
  [ -f "$art" ] && ok "release archive present" || bad "release archive missing"
  if [ -f "$art" ]; then
    echo "58340917c8741d993421b28f1464be4c55715c06f2f01af79c2bc0267bb0e8aa  $art" | sha256sum -c - >/dev/null \
      && ok "release archive SHA" || bad "release archive SHA"
    [ "$(stat -c %s "$art")" -eq 10074616 ] && ok "release archive size" || bad "release archive size"
    entries=$(tar tzf "$art" | wc -l)
    [ "$entries" -eq 27 ] && ok "archive entries 27 (1 dir + web-server + 24 static)" || bad "archive entries $entries"
    static=$(tar tzf "$art" | grep -v '/web-server$' | grep -v '/$' | wc -l)
    [ "$static" -eq 24 ] && ok "archive static 24" || bad "archive static $static"
  fi

  # Build a temporary web-server and check BuildID.
  tmp=$(mktemp -d)
  trap 'rm -rf "$tmp"' EXIT
  # Extract to a directory (tar -O truncates large members in this tar).
  mkdir -p "$tmp/archive"
  tar xzf "$art" -C "$tmp/archive" package/web-server
  web="$tmp/archive/package/web-server"
  bid=$(file "$web" | sed -n 's/.*BuildID\[sha1\]=\([0-9a-f]*\).*/\1/p' | head -1)
  [ "$bid" = "49ced3a40629d7f00716fd9a4bb3f7c2e92d0802" ] && ok "web-server BuildID" || bad "web-server BuildID $bid"
  file "$web" | grep -q 'ELF 64-bit LSB pie executable' && ok "web-server ELF PIE" || bad "web-server ELF"
fi

echo "=== result ==="
if [ "$fail" -eq 0 ]; then echo "VERIFY_PASS"; exit 0; fi
echo "VERIFY_FAIL"; exit 1