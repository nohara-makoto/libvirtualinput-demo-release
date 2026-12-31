#!/bin/sh
# SPDX-License-Identifier: MPL-2.0
# Download and verify the Moonlight Web Stream v3.1.0 release asset, then
# extract and verify the contained web-server binary. With
# --verify-workdir, verify an existing workdir (archive/ and extracted/);
# with --archive-dir, verify an existing archive directory without extracting.
#
# This helper only downloads/verifies/extracts/verifies. It does not build,
# run, or start any container or service, and it never changes an existing
# image.
#
# Exit codes:
#   0 success; 2 usage/invalid expectation; 3 missing dependency/workdir;
#   4 download; 5 archive size; 6 archive sha256; 7 extraction/content;
#   8 web-server size; 9 web-server sha256.
set -eu

DEFAULT_URL='https://github.com/MrCreativ3001/moonlight-web-stream/releases/download/v3.1.0/moonlight-web-x86_64-unknown-linux-gnu.tar.gz'
DEFAULT_SIZE=10074616
DEFAULT_SHA256='58340917c8741d993421b28f1464be4c55715c06f2f01af79c2bc0267bb0e8aa'
DEFAULT_WEB_SIZE=26617984
DEFAULT_WEB_SHA256='c258062f9963fb6c6f4e5dce6be3043a77b3676f94a92075b2b479ba7a2e146a'

usage() {
    cat <<'EOF'
Usage: verify-mws-release.sh [--workdir DIR] [--verify-workdir DIR]
                           [--archive-dir DIR] [--keep] [--url URL]

Download the MWS v3.1.0 release asset, verify its size and SHA256 before
extraction, extract it, and verify the contained web-server size/SHA256.
Stop with a non-zero exit on any mismatch; never build or start anything.
With --verify-workdir DIR, verify an existing DIR/archive and
DIR/extracted without downloading or extracting. With --archive-dir DIR,
verify exactly one archive in DIR (size/SHA256) without extracting.

Options:
  --workdir DIR           Use DIR as the run directory (must not exist or be
                          empty). Keep archive/ and extracted/ on exit.
  --verify-workdir DIR    Verify an existing DIR/archive/<asset> and
                          DIR/extracted/web-server; no download/extract.
  --archive-dir DIR       Verify exactly one archive in DIR (size/SHA256);
                          no extraction. Used by the archive-based build path.
  --keep                  Keep the default temporary directory on success/failure.
  --url URL               Override the release asset URL (test/emergency use; the
                          expected size/SHA256 must still match the actual artifact).
  -h, --help              Show this help.

Expected values (env overrides for testing/alternate mirrors):
  MWS_RELEASE_SIZE (default 10074616)
  MWS_RELEASE_SHA256 (default 58340917c8741d993421b28f1464be4c55715c06f2f01af79c2bc0267bb0e8aa)
  MWS_WEB_SERVER_SIZE (default 26617984)
  MWS_WEB_SERVER_SHA256 (default c258062f9963fb6c6f4e5dce6be3043a77b3676f94a92075b2b479ba7a2e146a)

Environment:
  MWS_RELEASE_URL  Override the default canonical release URL.
EOF
}

die() {
    rc=$1
    shift
    echo "error: $*" >&2
    exit "$rc"
}

workdir=''
verify_workdir=''
archive_dir=''
keep=0
url=${MWS_RELEASE_URL:-$DEFAULT_URL}
expected_size=${MWS_RELEASE_SIZE:-$DEFAULT_SIZE}
expected_sha=${MWS_RELEASE_SHA256:-$DEFAULT_SHA256}
expected_web_size=${MWS_WEB_SERVER_SIZE:-$DEFAULT_WEB_SIZE}
expected_web_sha=${MWS_WEB_SERVER_SHA256:-$DEFAULT_WEB_SHA256}

while [ $# -gt 0 ]; do
    case "$1" in
        --workdir)
            [ $# -ge 2 ] || die 2 "--workdir requires an argument"
            workdir=$2
            shift 2
            ;;
        --verify-workdir)
            [ $# -ge 2 ] || die 2 "--verify-workdir requires an argument"
            verify_workdir=$2
            shift 2
            ;;
        --archive-dir)
            [ $# -ge 2 ] || die 2 "--archive-dir requires an argument"
            archive_dir=$2
            shift 2
            ;;
        --keep)
            keep=1
            shift
            ;;
        --url)
            [ $# -ge 2 ] || die 2 "--url requires an argument"
            url=$2
            shift 2
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            die 2 "unknown option: $1"
            ;;
    esac
done

case $expected_size in
    ''|*[!0-9]*) die 2 "invalid MWS_RELEASE_SIZE: $expected_size" ;;
esac
case $expected_web_size in
    ''|*[!0-9]*) die 2 "invalid MWS_WEB_SERVER_SIZE: $expected_web_size" ;;
esac
printf '%s' "$expected_sha" | grep -Eq '^[0-9a-fA-F]{64}$' \
    || die 2 "invalid MWS_RELEASE_SHA256"
printf '%s' "$expected_web_sha" | grep -Eq '^[0-9a-fA-F]{64}$' \
    || die 2 "invalid MWS_WEB_SERVER_SHA256"

if [ -n "$workdir" ] && { [ -n "$verify_workdir" ] || [ -n "$archive_dir" ]; }; then
    die 2 "--workdir cannot be combined with --verify-workdir/--archive-dir"
fi
if [ -n "$verify_workdir" ] && [ -n "$archive_dir" ]; then
    die 2 "--verify-workdir and --archive-dir are mutually exclusive"
fi

if [ -n "$archive_dir" ] || [ -n "$verify_workdir" ]; then
    for cmd in sha256sum wc find awk head; do
        command -v "$cmd" >/dev/null 2>&1 || die 3 "required command not found: $cmd"
    done
else
    for cmd in curl tar sha256sum mktemp find wc awk head; do
        command -v "$cmd" >/dev/null 2>&1 || die 3 "required command not found: $cmd"
    done
fi

verify_archive() {
    _archive=$1
    _size=$(wc -c < "$_archive" | tr -d ' ')
    if [ "$_size" -ne "$expected_size" ]; then
        echo "error: archive size mismatch: expected $expected_size, got $_size" >&2
        exit 5
    fi
    _sha=$(sha256sum "$_archive" | awk '{print $1}')
    if [ "$_sha" != "$expected_sha" ]; then
        echo "error: archive sha256 mismatch: expected $expected_sha, got $_sha" >&2
        exit 6
    fi
    echo "archive_path=$_archive"
    echo "archive_size=$_size"
    echo "archive_sha256=$_sha"
}

find_one_web() {
    _root=$1
    _count=$(find "$_root" -type f -name web-server | wc -l | tr -d ' ')
    if [ "$_count" -ne 1 ]; then
        echo "error: expected exactly one web-server under $_root, found $_count" >&2
        exit 7
    fi
    find "$_root" -type f -name web-server | head -n 1
}

verify_web() {
    _web=$1
    _size=$(wc -c < "$_web" | tr -d ' ')
    if [ "$_size" -ne "$expected_web_size" ]; then
        echo "error: web-server size mismatch: expected $expected_web_size, got $_size" >&2
        exit 8
    fi
    _sha=$(sha256sum "$_web" | awk '{print $1}')
    if [ "$_sha" != "$expected_web_sha" ]; then
        echo "error: web-server sha256 mismatch: expected $expected_web_sha, got $_sha" >&2
        exit 9
    fi
    echo "web_server_path=$_web"
    echo "web_server_size=$_size"
    echo "web_server_sha256=$_sha"
}

if [ -n "$archive_dir" ]; then
    [ -d "$archive_dir" ] || die 3 "missing archive dir: $archive_dir"
    _archive_count=$(find "$archive_dir" -maxdepth 1 -type f | wc -l | tr -d ' ')
    if [ "$_archive_count" -ne 1 ]; then
        die 3 "expected exactly one archive in $archive_dir, found $_archive_count"
    fi
    archive=$(find "$archive_dir" -maxdepth 1 -type f | head -n 1)
    verify_archive "$archive"
    echo "OK: MWS v3.1.0 archive verified (build path)"
    exit 0
fi

if [ -n "$verify_workdir" ]; then
    [ -d "$verify_workdir/archive" ] \
        || die 3 "missing archive dir: $verify_workdir/archive"
    [ -d "$verify_workdir/extracted" ] \
        || die 3 "missing extracted dir: $verify_workdir/extracted"
    _archive_count=$(find "$verify_workdir/archive" -maxdepth 1 -type f \
        | wc -l | tr -d ' ')
    if [ "$_archive_count" -ne 1 ]; then
        die 3 "expected exactly one archive in $verify_workdir/archive, found $_archive_count"
    fi
    archive=$(find "$verify_workdir/archive" -maxdepth 1 -type f | head -n 1)
    verify_archive "$archive"
    web=$(find_one_web "$verify_workdir/extracted")
    verify_web "$web"
    echo "OK: MWS v3.1.0 workdir archive and web-server verified"
    exit 0
fi

filename=${url##*/}
[ -n "$filename" ] || die 2 "URL has no filename: $url"

tmp=''
if [ -n "$workdir" ]; then
    if [ -e "$workdir" ] && [ -n "$(ls -A "$workdir" 2>/dev/null)" ]; then
        die 2 "workdir not empty: $workdir"
    fi
    mkdir -p "$workdir/archive" "$workdir/extracted" \
        || die 3 "cannot create workdir: $workdir"
    tmp=$workdir
else
    tmp=$(mktemp -d "${TMPDIR:-/tmp}/lvi-mws-verify.XXXXXX") \
        || die 3 "cannot create temporary directory"
fi
archive="$tmp/archive/$filename"
extracted="$tmp/extracted"

cleanup() {
    rc=$?
    if [ -z "$workdir" ]; then
        if [ "$keep" = 1 ]; then
            printf 'kept_workdir=%s\n' "$tmp"
        else
            rm -rf "$tmp"
        fi
    fi
    exit "$rc"
}
trap cleanup EXIT HUP INT TERM

if ! curl --fail --location --proto '=https' --proto-redir '=https' \
        --tlsv1.2 --retry 3 --connect-timeout 20 \
        --silent --show-error --output "$archive" "$url"; then
    echo "error: download failed: $url" >&2
    exit 4
fi

verify_archive "$archive"

if ! tar -xzf "$archive" -C "$extracted"; then
    echo "error: extraction failed: $archive" >&2
    exit 7
fi

web=$(find_one_web "$extracted")
verify_web "$web"

echo "OK: MWS v3.1.0 release asset and web-server verified"