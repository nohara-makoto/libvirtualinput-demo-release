#!/bin/sh
# Regenerate the canonical CA bundle from the signed Debian ca-certificates .deb.
# Usage: fetch-ca-certificates.sh OUT.crt
#
# Only /usr/share/ca-certificates/mozilla/*.crt from the pinned signed .deb are
# concatenated (sorted). No host/local/enterprise CA or private key is used.
# The .deb SHA and the canonical bundle SHA/148-cert count are pinned.
set -eu

DEB_URL="https://snapshot.debian.org/archive/debian/20261231T000000Z/pool/main/c/ca-certificates/ca-certificates_20250419+deb13u1_all.deb"
DEB_SHA="c10585ac22c7f617a73d394eea29ba71d0356f350ae973b19043d1b017f80f54"
CANON_SHA="e9c7b63ee2623386e9b0a3ee32f499d01a8ea23dc83b8383ddff9f8e749543b7"
OUT=${1:?usage: fetch-ca-certificates.sh OUT.crt}
TMP=$(mktemp -d "${TMPDIR:-/tmp}/lvi-ca.XXXXXX")
trap 'rm -rf "$TMP"' EXIT HUP INT TERM

command -v curl >/dev/null 2>&1 || { echo "ERROR: curl not found" >&2; exit 1; }
command -v dpkg-deb >/dev/null 2>&1 || { echo "ERROR: dpkg-deb not found" >&2; exit 1; }

curl -sS -L --fail --max-time 120 "$DEB_URL" -o "$TMP/ca-certificates.deb"
echo "$DEB_SHA  $TMP/ca-certificates.deb" | sha256sum -c - \
  || { echo "ERROR: ca-certificates .deb SHA mismatch" >&2; exit 1; }
dpkg-deb -x "$TMP/ca-certificates.deb" "$TMP/root"
find "$TMP/root/usr/share/ca-certificates/mozilla" -name '*.crt' -type f | sort \
  | while IFS= read -r f; do cat "$f"; done > "$OUT"

certs=$(grep -c 'BEGIN CERTIFICATE' "$OUT")
[ "$certs" -eq 148 ] || { echo "ERROR: expected 148 certs, got $certs" >&2; exit 1; }
actual=$(sha256sum "$OUT" | awk '{print $1}')
[ "$actual" = "$CANON_SHA" ] || {
  echo "ERROR: canonical bundle SHA mismatch: $actual != $CANON_SHA" >&2
  exit 1
}
echo "CA_BUNDLE=$OUT"
echo "CA_DEB_SHA=$DEB_SHA"
echo "CA_COUNT=$certs"
echo "CA_SHA256=$actual"