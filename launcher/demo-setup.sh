#!/bin/sh
# SPDX-License-Identifier: MPL-2.0
# Create/verify the demo admin account (default demo/demo) on a fresh demo
# volume.  The values are intentionally fixed demo defaults; the Sunshine web
# UI allows changing them afterwards.  Do not reuse the production/current
# credentials, keys, pairing, or state.
set -eu

BASE="${SUNSHINE_URL:-https://localhost:47990}"
CERT="${SUNSHINE_CERT:-/tmp/state/cert}"
DEMO_USER="${DEMO_USER:-demo}"
DEMO_PASSWORD="${DEMO_PASSWORD:-demo}"

payload=$(printf '{"currentUsername":"","currentPassword":"","newUsername":"%s","newPassword":"%s","confirmNewPassword":"%s"}' \
    "$DEMO_USER" "$DEMO_PASSWORD" "$DEMO_PASSWORD")

if curl -fsS --cacert "$CERT" -X POST "$BASE/api/password" \
        -H 'Content-Type: application/json' -d "$payload" >/dev/null; then
    echo "[demo] admin credentials set: $DEMO_USER (change via the web UI)"
else
    echo "[demo] credentials already exist or setup failed; inspect the web UI/state" >&2
    exit 1
fi