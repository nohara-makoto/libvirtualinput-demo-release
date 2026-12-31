#!/bin/sh
# SPDX-License-Identifier: MPL-2.0
# Build the P22f MWS image from the verified archive in a workdir produced by
# verify-mws-release.sh. This script never downloads and never uses an
# unverified/same-name fallback or an old extracted/ directory: it verifies
# the archive, extracts it into a fresh managed stage, and stages only
# app/web-server and app/static/ from that fresh extraction.
#
# Existing tag localhost/p22-web-stream:3.1.0 is never overwritten. --tag is
# required for a new candidate tag. Existing image IDs are not modified by a
# new-tag build.
#
# Formal distribution builds must use --distribution. That mode requires a
# digest-pinned repo@sha256:... or an explicit local sha256: base and passes the
# exact string through to --build-arg BASE=...; a mutable base is rejected
# (exit 2). The default (no --distribution) remains the development path and
# only warns for a mutable base. Archive verification, existing-tag refusal,
# and --pull=never are retained in both modes.
#
# Exit codes:
#   0 success/check; 2 usage/tag guard; 3 missing dependency/workdir/Containerfile;
#   7 staging/content; other codes from podman/verify helper are propagated.
set -eu

HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
CONTAINERFILE="$HERE/Containerfile.mws"
VERIFY="$HERE/verify-mws-release.sh"
EXISTING_TAG='localhost/p22-web-stream:3.1.0'
DEFAULT_BASE='debian:13-slim'

usage() {
    cat <<'EOF'
Usage: build-mws-image.sh --workdir DIR --tag TAG [--base-image IMAGE] [--check]

Build a new MWS candidate tag from the verified archive in DIR/archive.
The helper verifies the archive size/SHA256; this script extracts that
archive into a fresh stage, copies only app/web-server and app/static/ from
the fresh extraction, and runs
  podman build [--network=none in --distribution mode] --pull=never --build-arg BASE=IMAGE -f Containerfile.mws -t TAG STAGE
It does not download, does not use DIR/extracted/, and never overwrites the
existing localhost/p22-web-stream:3.1.0 tag.

Options:
  --workdir DIR           Workdir containing the verified archive/ (extracted/
                          is optional and not used by this build path).
  --tag TAG               Required new candidate tag. Existing 3.1.0 is refused.
  --base-image IMAGE      Base image for the build (default debian:13-slim).
                          Pass a digest-pinned image@sha256:... or an explicit
                          local image ID (sha256:...). With --check, a mutable
                          tag is rejected; without --check the default warns
                          that a mutable tag is not a reproducibility guarantee.
  --distribution       Formal distribution build. Requires --base-image
                          repo@sha256:... or an explicit local sha256: ID and
                          passes that exact string through to
                          --build-arg BASE=... and adds --network=none; a
                          mutable base is rejected (exit 2). Archive
                          verification, existing-tag refusal, and --pull=never
                          are retained. The default (without this flag) remains
                          the development path with a mutable-base warning and
                          no --network=none. Build execution is real unless the
                          caller mocks podman (fixture use).
  --check                 Verify/extract/stage and print the command; do not build.
  --verify-lock IMAGE     Read-only: verify the image's 78 installed packages match packages-mws.lock (diff 0).
                          Requires a digest-pinned registry reference or an
                          explicit local image ID; rejects a mutable tag safely.
  -h, --help              Show this help.
EOF
}

die() {
    rc=$1
    shift
    echo "error: $*" >&2
    exit "$rc"
}

workdir=''
tag=''
base_image=$DEFAULT_BASE
check=0
distribution=0

# Read-only 78-lock verification of an existing MWS image (no build/start).
if [ "${1:-}" = "--verify-lock" ]; then
  shift
  exec "$HERE/verify-mws-lock.sh" "${1:?--verify-lock requires IMAGE}" "$HERE/packages-mws.lock"
fi

while [ $# -gt 0 ]; do
    case "$1" in
        --workdir)
            [ $# -ge 2 ] || die 2 "--workdir requires an argument"
            workdir=$2
            shift 2
            ;;
        --tag)
            [ $# -ge 2 ] || die 2 "--tag requires an argument"
            tag=$2
            shift 2
            ;;
        --base-image)
            [ $# -ge 2 ] || die 2 "--base-image requires an argument"
            base_image=$2
            shift 2
            ;;
        --check)
            check=1
            shift
            ;;
        --distribution)
            distribution=1
            shift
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

[ -n "$workdir" ] || die 2 "--workdir is required (use verify-mws-release.sh --workdir DIR)"
[ -n "$tag" ] || die 2 "--tag is required for a new candidate tag (existing 3.1.0 is never overwritten)"
[ "$tag" = "$EXISTING_TAG" ] && die 2 "refusing to overwrite existing tag $EXISTING_TAG; use a new --tag"
if [ "$distribution" = 1 ]; then
    case "$base_image" in
        *@sha256:*|sha256:*) ;;
        *) die 2 "--distribution requires --base-image repo@sha256:... or an explicit local image ID (sha256:...); mutable tag '$base_image' is not allowed for a formal distribution build" ;;
    esac
fi
[ -x "$VERIFY" ] || die 3 "verify helper not executable: $VERIFY"
[ -f "$CONTAINERFILE" ] || die 3 "Containerfile not found: $CONTAINERFILE"
[ -d "$workdir/archive" ] || die 3 "missing archive dir: $workdir/archive (extracted/ is not used by this build path)"

if [ "$check" = 1 ]; then
    case "$base_image" in
        *@sha256:*|sha256:*) ;;
        *)
            die 2 "--check requires --base-image repo@sha256:... or an explicit local image ID (sha256:...); mutable tag '$base_image' is not a reproducibility guarantee"
            ;;
    esac
fi

# Verify the archive only. This does not read DIR/extracted/.
"$VERIFY" --archive-dir "$workdir/archive" || exit $?

archive=$(find "$workdir/archive" -maxdepth 1 -type f | head -n 1)
for cmd in tar podman sha256sum wc find awk head sort xargs; do
    command -v "$cmd" >/dev/null 2>&1 || die 3 "required command not found: $cmd"
done

case "$base_image" in
    *@sha256:*) ;;
    *) echo "warning: base image '$base_image' is not digest-pinned; pass --base-image repo@sha256:... when available" >&2 ;;
esac

stage=$(mktemp -d "${TMPDIR:-/tmp}/lvi-mws-build.XXXXXX") \
    || die 3 "cannot create staging directory"
cleanup() {
    rc=$?
    [ -n "$stage" ] && rm -rf "$stage"
    exit "$rc"
}
trap cleanup EXIT HUP INT TERM

mkdir -p "$stage/extract" "$stage/ctx/app"
if ! tar -xzf "$archive" -C "$stage/extract"; then
    die 7 "extraction failed: $archive"
fi

web_count=$(find "$stage/extract" -type f -name web-server | wc -l | tr -d ' ')
if [ "$web_count" -ne 1 ]; then
    die 7 "expected exactly one web-server in the fresh extraction, found $web_count"
fi
web=$(find "$stage/extract" -type f -name web-server | head -n 1)

static_count=$(find "$stage/extract" -type d -name static | wc -l | tr -d ' ')
if [ "$static_count" -ne 1 ]; then
    die 7 "expected exactly one static directory in the fresh extraction, found $static_count"
fi
static=$(find "$stage/extract" -type d -name static | head -n 1)

cp -p "$web" "$stage/ctx/app/web-server"
cp -a "$static/." "$stage/ctx/app/static/"

[ -f "$stage/ctx/app/web-server" ] || die 7 "staged web-server missing"
[ -d "$stage/ctx/app/static" ] || die 7 "staged static directory missing"
unexpected=$(find "$stage/ctx/app" -mindepth 1 -maxdepth 1 \
    ! -name web-server ! -name static | wc -l | tr -d ' ')
if [ "$unexpected" -ne 0 ]; then
    die 7 "staged app context contains unexpected entries: $unexpected"
fi
cmp -s "$web" "$stage/ctx/app/web-server" \
    || die 7 "staged web-server differs from the fresh archive extraction"

app_file_count=$(find "$stage/ctx/app" -type f | wc -l | tr -d ' ')
app_manifest=$(cd "$stage/ctx" && find app -type f -print0 | sort -z \
    | xargs -0 sha256sum | sha256sum | awk '{print $1}')

# Formal distribution builds are offline-only; keep the development path
# unchanged so a general dev build that needs network is not broken.
network_arg=''
if [ "$distribution" = 1 ]; then
    network_arg='--network=none'
fi

if [ "$check" = 1 ]; then
    echo "workdir=$workdir"
    echo "archive=$archive"
    echo "containerfile=$CONTAINERFILE"
    echo "tag=$tag"
    echo "base_image=$base_image"
    if [ "$distribution" = 1 ]; then
        echo "distribution_mode=1"
        echo "distribution_base=$base_image"
    fi
    echo "app_file_count=$app_file_count"
    echo "app_manifest_sha256=$app_manifest"
    echo "build_command=podman build ${network_arg:+$network_arg }--pull=never --build-arg BASE=$base_image -f $CONTAINERFILE -t $tag $stage/ctx"
    echo "NOTE: staging directory is temporary and removed on exit; rerun without --check to build."
    echo "OK: build path verified (no build performed)"
    exit 0
fi

if [ "$distribution" = 1 ]; then
    echo "distribution_mode=1"
    echo "distribution_base=$base_image"
    echo "build_base_arg=BASE=$base_image"
fi

podman build $network_arg --pull=never --build-arg "BASE=$base_image" \
    -f "$CONTAINERFILE" -t "$tag" "$stage/ctx"
echo "built_tag=$tag"
echo "build_context=$stage/ctx/app"
echo "app_file_count=$app_file_count"
echo "app_manifest_sha256=$app_manifest"