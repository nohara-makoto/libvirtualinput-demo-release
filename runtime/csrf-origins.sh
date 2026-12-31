#!/bin/sh
# SPDX-License-Identifier: MPL-2.0
# csrf-origins.sh — build/deduplicate/validate Sunshine CSRF allowed origins.
#
# Emits a single comma-separated list of HTTPS origins (no paths, no
# wildcards, no duplicate entries).  The caller writes it as the single
# `csrf_allowed_origins` line in sunshine.conf.
#
# Usage:
#   csrf-origins.sh --web-port PORT [--publish-host HOST]... [--extra ORIGIN]...
#
# Inputs:
#   --publish-host HOST   explicit LAN/Tailnet publish target.  May be a
#                         host, host:port, or full https origin.  A missing
#                         port defaults to --web-port; a mismatched explicit
#                         port is rejected.
#   --extra ORIGIN        explicit additional full origin (any valid port).
#   Environment:
#     LVI_CSRF_PUBLISH_HOSTS   comma/space-separated publish hosts (same rules)
#     SUNSHINE_CSRF_ALLOWED_ORIGINS  comma/space-separated explicit origins
#     LVI_CSRF_WEB_PORT        default web port if --web-port is omitted
#
# Exit 0: one line on stdout.
# Exit 2: invalid input (fail closed; no partial output).
# Exit 3: no origins configured (caller must fail closed).
#
# No host-specific addresses are baked into this script.  WAN exposure is
# never inferred; only explicitly supplied publish hosts/extras are emitted.

set -u

WEB_PORT=""
PUBLISH_HOSTS=""
EXTRA_ORIGINS=""
ERROR=""

die() {
    echo "csrf-origins: ERROR: $*" >&2
    exit 2
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --web-port)
            [ "$#" -ge 2 ] || die "--web-port requires a value"
            WEB_PORT="$2"; shift 2 ;;
        --publish-host)
            [ "$#" -ge 2 ] || die "--publish-host requires a value"
            PUBLISH_HOSTS="${PUBLISH_HOSTS:+$PUBLISH_HOSTS,}$2"; shift 2 ;;
        --extra)
            [ "$#" -ge 2 ] || die "--extra requires a value"
            EXTRA_ORIGINS="${EXTRA_ORIGINS:+$EXTRA_ORIGINS,}$2"; shift 2 ;;
        --help|-h)
            sed -n '2,40p' "$0"
            exit 0 ;;
        *)
            die "unknown argument: $1" ;;
    esac
done

if [ -z "$WEB_PORT" ]; then
    WEB_PORT="${LVI_CSRF_WEB_PORT:-}"
fi
case "${WEB_PORT:-}" in
    ''|*[!0-9]*) die "web port is required and must be numeric" ;;
esac
[ "$WEB_PORT" -ge 1 ] && [ "$WEB_PORT" -le 65535 ] || die "web port out of range: $WEB_PORT"

# Split a comma/space-separated environment value into separate words.
split_list() {
    # $1 = value; prints comma-separated items for IFS=', ' splitting
    printf '%s\n' "$1" | tr ', ' '\n\n' | awk 'NF { print }' | tr '\n' ',' | sed 's/,$//'
}

normalize_host() {
    # $1 = publish host (host, host:port, or https origin).  Prints a
    # canonical https origin whose port is WEB_PORT (or rejects a mismatch).
    _raw="$1"
    [ -n "$_raw" ] || return 1
    case "$_raw" in
        *[[:space:]]*|*\\*) return 1 ;;
    esac
    case "$_raw" in
        *://*) _rest="${_raw#*://}" ;;
        *) _rest="$_raw" ;;
    esac
    case "$_rest" in
        *[/?#]*) return 1 ;;
    esac
    _authority="$_rest"
    case "$_authority" in
        *@*) return 1 ;;
    esac
    _hostpart="$_authority"
    _port=""
    case "$_authority" in
        \[*\]:*)
            _hostpart=${_authority%%]*}
            _hostpart=${_hostpart#[}
            _port=${_authority##*]:} ;;
        \[*])
            _hostpart=${_authority#[}
            _hostpart=${_hostpart%]} ;;
        *:[0-9]*)
            _hostpart=${_authority%:*}
            _port=${_authority##*:} ;;
    esac
    case "$_hostpart" in
        ""|"*"|*\\*|*[[:space:]]*) return 1 ;;
        0.0.0.0|::|\[::\]) return 1 ;;
    esac
    case "$_hostpart" in
        \[*\]) ;;
        *[!A-Za-z0-9.-]*) return 1 ;;
    esac
    if [ -n "$_port" ]; then
        case "$_port" in
            *[!0-9]*) return 1 ;;
        esac
        [ "$_port" -ge 1 ] && [ "$_port" -le 65535 ] || return 1
        [ "$_port" -eq "$WEB_PORT" ] || return 1
    else
        _port="$WEB_PORT"
    fi
    printf 'https://%s:%s' "$_hostpart" "$_port"
}

normalize_extra() {
    # $1 = explicit full origin (https only, any valid port).  Prints the
    # canonical origin or fails.
    _raw="$1"
    [ -n "$_raw" ] || return 1
    case "$_raw" in
        *[[:space:]]*|*\\*) return 1 ;;
    esac
    case "$_raw" in
        https://*) : ;;
        http://*) return 1 ;;  # HTTPS only by default
        *) _raw="https://$_raw" ;;
    esac
    _rest=${_raw#https://}
    case "$_rest" in
        *[/?#]*) return 1 ;;
    esac
    _authority=$_rest
    case "$_authority" in
        *@*) return 1 ;;
    esac
    _hostpart=$_authority
    _port=""
    case "$_authority" in
        \[*\]:*)
            _hostpart=${_authority%%]*}
            _hostpart=${_hostpart#[}
            _port=${_authority##*]:} ;;
        \[*])
            _hostpart=${_authority#[}
            _hostpart=${_hostpart%]} ;;
        *:[0-9]*)
            _hostpart=${_authority%:*}
            _port=${_authority##*:} ;;
    esac
    case "$_hostpart" in
        ""|"*"|*\\*|*[[:space:]]*) return 1 ;;
        0.0.0.0|::|\[::\]) return 1 ;;
    esac
    case "$_hostpart" in
        \[*\]) ;;
        *[!A-Za-z0-9.-]*) return 1 ;;
    esac
    if [ -n "$_port" ]; then
        case "$_port" in
            *[!0-9]*) return 1 ;;
        esac
        [ "$_port" -ge 1 ] && [ "$_port" -le 65535 ] || return 1
    fi
    if [ -n "$_port" ]; then
        printf 'https://%s:%s' "$_hostpart" "$_port"
    else
        printf 'https://%s' "$_hostpart"
    fi
}

# Collect candidates in order: generated publish hosts first, then explicit
# extras.  Duplicates are removed after validation while preserving order.
CANDIDATES=""

_add_candidate() {
    _c="$1"
    [ -n "$_c" ] || return 0
    case ",${CANDIDATES}," in
        *",$_c,"*) return 0 ;;
    esac
    CANDIDATES="${CANDIDATES:+$CANDIDATES,}$_c"
}

# CLI publish hosts.
_old_ifs=$IFS
IFS=,
for _h in $PUBLISH_HOSTS; do
    IFS=$_old_ifs
    _o=$(normalize_host "$_h") || die "invalid publish host: $_h"
    _add_candidate "$_o"
    IFS=,
done
IFS=$_old_ifs

# LVI_CSRF_PUBLISH_HOSTS environment fallback.
if [ -n "${LVI_CSRF_PUBLISH_HOSTS:-}" ]; then
    _old_ifs=$IFS
    IFS=', '
    for _h in $LVI_CSRF_PUBLISH_HOSTS; do
        IFS=$_old_ifs
        _o=$(normalize_host "$_h") || die "invalid LVI_CSRF_PUBLISH_HOSTS entry: $_h"
        _add_candidate "$_o"
        IFS=', '
    done
    IFS=$_old_ifs
fi

# SUNSHINE_CSRF_ALLOWED_ORIGINS explicit additions (existing env).
if [ -n "${SUNSHINE_CSRF_ALLOWED_ORIGINS:-}" ]; then
    _old_ifs=$IFS
    IFS=', '
    for _o in $(split_list "$SUNSHINE_CSRF_ALLOWED_ORIGINS"); do
        IFS=$_old_ifs
        _n=$(normalize_extra "$_o") || die "invalid SUNSHINE_CSRF_ALLOWED_ORIGINS entry: $_o"
        _add_candidate "$_n"
        IFS=', '
    done
    IFS=$_old_ifs
fi

# CLI extras.
_old_ifs=$IFS
IFS=,
for _o in $EXTRA_ORIGINS; do
    IFS=$_old_ifs
    _n=$(normalize_extra "$_o") || die "invalid --extra origin: $_o"
    _add_candidate "$_n"
    IFS=,
done
IFS=$_old_ifs

if [ -z "$CANDIDATES" ]; then
    echo "csrf-origins: ERROR: no CSRF origins configured (set LVI_CSRF_PUBLISH_HOSTS or SUNSHINE_CSRF_ALLOWED_ORIGINS)" >&2
    exit 3
fi

printf '%s\n' "$CANDIDATES"