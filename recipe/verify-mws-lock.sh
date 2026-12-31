#!/bin/bash
# SPDX-License-Identifier: MPL-2.0
# Read-only verification that an MWS image's installed package set exactly
# matches recipe/packages-mws.lock (78 rows). No build/start/publish.
#
# Usage: verify-mws-lock.sh IMAGE [LOCK]
# Extracts the image rootfs (podman export) and parses /var/lib/dpkg/status for
# installed packages (Status: install ok installed), normalizing
# Package:Architecture=Version, sorting LC_ALL=C, and diffing against the lock
# data rows (comments skipped). Exit 0 on diff 0, non-zero on mismatch.
set -euo pipefail
IMAGE=${1:?IMAGE required}
LOCK=${2:-$(cd "$(dirname -- "$0")" && pwd)/packages-mws.lock}
die() { echo "FAIL: $*" >&2; exit 1; }
command -v podman >/dev/null 2>&1 || die "podman not found"
[ -f "$LOCK" ] || die "missing lock: $LOCK"
TMP=$(mktemp -d "${TMPDIR:-/tmp}/mws-lock.XXXXXX")
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT
cid=$(podman create "$IMAGE") || die "podman create failed: $IMAGE"
trap 'podman rm "$cid" >/dev/null 2>&1 || true; rm -rf "$TMP"' EXIT
podman export "$cid" 2>/dev/null | tar -x -C "$TMP" var/lib/dpkg/status 2>/dev/null || true
podman rm "$cid" >/dev/null 2>&1 || true
trap cleanup EXIT
STATUS="$TMP/var/lib/dpkg/status"
[ -f "$STATUS" ] || die "dpkg status not found in $IMAGE (not a dpkg-based image?)"
python3 - "$STATUS" "$TMP/actual.txt" <<'PY'
import sys
status, out = sys.argv[1], sys.argv[2]
pkgs = []
for stanza in open(status, encoding='utf-8', errors='replace').read().split('\n\n'):
    d = {}
    for line in stanza.splitlines():
        if ':' in line:
            k, v = line.split(':', 1)
            d[k.strip()] = v.strip()
    if d.get('Status') == 'install ok installed' and d.get('Package'):
        pkgs.append(f"{d['Package']}:{d.get('Architecture','all')}={d.get('Version','')}")
open(out, 'w', encoding='utf-8').write('\n'.join(sorted(pkgs, key=lambda s: s.encode())) + '\n')
PY
grep -v '^#' "$LOCK" | sed '/^$/d' | LC_ALL=C sort > "$TMP/lock.txt"
A=$(wc -l < "$TMP/actual.txt"); L=$(wc -l < "$TMP/lock.txt")
echo "image=$IMAGE actual=$A lock=$L"
if diff -u "$TMP/lock.txt" "$TMP/actual.txt" > "$TMP/diff.txt"; then
  echo "PASS MWS 78 lock exact diff0 ($A packages)"
else
  echo "FAIL MWS 78 lock mismatch:" >&2
  head -40 "$TMP/diff.txt" >&2
  exit 1
fi