#!/bin/sh
# SPDX-License-Identifier: MPL-2.0
# Generate a demo-specific Sunshine self-signed end-entity certificate.
# Usage: demo-cert.sh <state-dir>
#
# The certificate is CA:FALSE (a leaf, not a CA), has EKU serverAuth, and
# SAN DNS:localhost, DNS:<container hostname>, IP:127.0.0.1 so the MWS/MCR
# normal TLS verification and local curl --cacert can validate the Sunshine
# admin endpoint.  The key is written 0600 and the cert 0644; both stay in
# the caller-provided demo-only state directory.  No key material is printed.
# The command fails closed if the directory already has a cert/key or the
# generated leaf does not pass the local checks.
set -eu

STATE_DIR=${1:-}
if [ -z "$STATE_DIR" ] || [ ! -d "$STATE_DIR" ]; then
    echo "usage: $0 <state-dir>" >&2
    exit 64
fi
CERT="$STATE_DIR/cert"
KEY="$STATE_DIR/pkey"
if [ -e "$CERT" ] || [ -e "$KEY" ]; then
    echo "ERROR: $CERT or $KEY already exists; refusing to overwrite" >&2
    exit 64
fi

SAN_HOST=$(uname -n 2>/dev/null || true)
SAN="DNS:localhost"
if [ -n "$SAN_HOST" ]; then
    SAN="$SAN,DNS:$SAN_HOST"
fi
SAN="$SAN,IP:127.0.0.1"

umask 077
if ! openssl req -x509 -newkey rsa:2048 -nodes \
        -keyout "$KEY" -out "$CERT" \
        -days 3650 -subj /CN=localhost \
        -addext "basicConstraints=critical,CA:FALSE" \
        -addext "keyUsage=critical,digitalSignature,keyEncipherment" \
        -addext "extendedKeyUsage=serverAuth" \
        -addext "subjectAltName=$SAN" >/dev/null 2>&1; then
    echo "ERROR: openssl certificate generation failed" >&2
    exit 1
fi
chmod 0600 "$KEY"
chmod 0644 "$CERT"

# Fail closed: the generated leaf must be a non-CA server cert with the
# expected SAN/key match and normal trust validation.  The self-signed leaf
# is the trust anchor; -partial_chain is the OpenSSL equivalent of the
# pinned self-signed trust used by the MCR (rustls accepts the CA:FALSE
# leaf, while the old CA:TRUE leaf is rejected as a CA used as end-entity).
openssl x509 -in "$CERT" -noout -ext basicConstraints | grep -q 'CA:FALSE' \
    || { echo "ERROR: generated cert is not CA:FALSE" >&2; exit 1; }
openssl x509 -in "$CERT" -noout -ext extendedKeyUsage \
    | grep -Eq 'serverAuth|TLS Web Server Authentication' \
    || { echo "ERROR: generated cert lacks serverAuth EKU" >&2; exit 1; }
openssl x509 -in "$CERT" -noout -ext subjectAltName \
    | grep -q 'DNS:localhost' \
    || { echo "ERROR: generated cert lacks DNS:localhost SAN" >&2; exit 1; }
openssl x509 -in "$CERT" -noout -ext subjectAltName \
    | grep -q 'IP Address:127.0.0.1' \
    || { echo "ERROR: generated cert lacks 127.0.0.1 IP SAN" >&2; exit 1; }
_cert_pub=$(openssl x509 -in "$CERT" -pubkey -noout 2>/dev/null \
    | openssl pkey -pubin -outform DER 2>/dev/null | sha256sum | awk '{print $1}') || exit 1
_key_pub=$(openssl pkey -in "$KEY" -pubout -outform DER -passin pass: </dev/null 2>/dev/null \
    | sha256sum | awk '{print $1}') || exit 1
if [ -z "$_cert_pub" ] || [ -z "$_key_pub" ] || [ "$_cert_pub" != "$_key_pub" ]; then
    echo "ERROR: certificate/key public key mismatch" >&2
    exit 1
fi
openssl verify -CAfile "$CERT" -partial_chain -verify_hostname localhost "$CERT" >/dev/null 2>&1 \
    || { echo "ERROR: generated cert fails localhost trust verification" >&2; exit 1; }
openssl verify -CAfile "$CERT" -partial_chain -verify_ip 127.0.0.1 "$CERT" >/dev/null 2>&1 \
    || { echo "ERROR: generated cert fails 127.0.0.1 trust verification" >&2; exit 1; }

FP=$(openssl x509 -in "$CERT" -noout -fingerprint -sha256 | sed 's/^.*=//')
printf '[demo-cert] CA:FALSE serverAuth leaf SAN=%s fingerprint=SHA256:%s\n' "$SAN" "$FP"
printf '[demo-cert] cert=%s key=%s (key mode 0600; no key material printed)\n' "$CERT" "$KEY"