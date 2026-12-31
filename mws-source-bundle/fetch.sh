#!/bin/sh
# Fetch/verify MWS v3.1.0 pinned sources and the fixed release asset.
#
# Usage: fetch.sh OUT_DIR
#
# OUT_DIR must be absent/empty, or a previous bundle carrying .lvi-fetched with
# the same pinned commits. Any other non-empty directory is refused (fail
# closed). This only populates/verifies a local bundle; it does not publish,
# merge, or start anything. The release archive is a binary artifact, not
# source. The old recipe tarball is not a build input and is not downloaded.
set -eu

MWS_REPO="https://github.com/MrCreativ3001/moonlight-web-stream.git"
MCR_REPO="https://github.com/MrCreativ3001/moonlight-common-rust.git"
MWS_COMMIT="a3c4e21b3b90d97890137d27f44be3b49c52e33b"
SERVER_REV="990f6005548300715b5b947c83ce6ea20498a1ee"
FRONTEND_REV="23bbe19d3bb760a5c659bfc9e0db16747beac878"
RELEASE_URL="https://github.com/MrCreativ3001/moonlight-web-stream/releases/download/v3.1.0/moonlight-web-x86_64-unknown-linux-gnu.tar.gz"
RELEASE_SHA="58340917c8741d993421b28f1464be4c55715c06f2f01af79c2bc0267bb0e8aa"
OUT=${1:?usage: fetch.sh OUT_DIR}
MARKER="$OUT/.lvi-fetched"

die() { echo "ERROR: $*" >&2; exit 1; }

[ -n "$OUT" ] || die "OUT_DIR required"
if [ -e "$OUT" ]; then
  [ -d "$OUT" ] || die "$OUT exists and is not a directory"
  if [ -n "$(ls -A "$OUT" 2>/dev/null)" ]; then
    if [ -f "$MARKER" ] \
      && grep -qx "mws_commit=$MWS_COMMIT" "$MARKER" \
      && grep -qx "server_rev=$SERVER_REV" "$MARKER" \
      && grep -qx "frontend_rev=$FRONTEND_REV" "$MARKER"; then
      echo "[fetch] existing bundle marker OK; re-verifying"
    else
      die "refusing non-empty/unmarked $OUT; use a fresh directory or remove it"
    fi
  fi
else
  mkdir -p "$OUT"
fi

fetch_repo() {
  repo=$1; rev=$2; dest=$3
  if [ ! -d "$dest/.git" ]; then
    git init -q "$dest"
    git -C "$dest" remote add origin "$repo"
  else
    origin=$(git -C "$dest" remote get-url origin 2>/dev/null || true)
    [ "$origin" = "$repo" ] || die "origin mismatch in $dest: $origin"
  fi
  git -C "$dest" fetch -q --depth 1 origin "$rev"
  git -C "$dest" checkout -q FETCH_HEAD
  [ "$(git -C "$dest" rev-parse HEAD)" = "$rev" ] || die "HEAD mismatch in $dest"
  tree=$(git -C "$dest" rev-parse 'HEAD^{tree}')
  echo "[fetch] $dest commit=$rev tree=$tree"
  # Init any gitlink submodules recorded in this tree; fail if not pinned.
  if git -C "$dest" submodule status --recursive 2>/dev/null | grep -q '^-'; then
    git -C "$dest" submodule sync -q
    git -C "$dest" submodule update --init --depth 1 --recursive \
      || die "submodule init failed in $dest"
    if git -C "$dest" submodule status --recursive | grep -q '^[+-]'; then
      die "submodule not at pinned commit in $dest"
    fi
  fi
}

fetch_repo "$MWS_REPO" "$MWS_COMMIT" "$OUT/mws-stream"
fetch_repo "$MCR_REPO" "$SERVER_REV" "$OUT/moonlight-common-rust-server"
fetch_repo "$MCR_REPO" "$FRONTEND_REV" "$OUT/moonlight-common-rust-frontend"

# Fixed release archive: binary artifact, explicitly not source.
mkdir -p "$OUT/artifacts"
curl -sS -L --fail --max-time 300 "$RELEASE_URL" \
  -o "$OUT/artifacts/moonlight-web-x86_64-unknown-linux-gnu.tar.gz"
echo "$RELEASE_SHA  $OUT/artifacts/moonlight-web-x86_64-unknown-linux-gnu.tar.gz" | sha256sum -c - \
  || die "release archive SHA256 mismatch"

# Key-file identities for the MWS source commit.
{
  printf 'path\tsha256\tgit_blob\n'
  for f in Cargo.toml Cargo.lock package.json package-lock.json ubrn.config.yaml \
           Cargo.wasm.toml rust-toolchain.toml LICENSE docker/Dockerfile; do
    [ -f "$OUT/mws-stream/$f" ] || die "missing MWS key file: $f"
    printf '%s\t%s\t%s\n' "$f" \
      "$(sha256sum "$OUT/mws-stream/$f" | awk '{print $1}')" \
      "$(git -C "$OUT/mws-stream" hash-object "$OUT/mws-stream/$f")"
  done
} > "$OUT/SOURCE-MANIFEST.tsv"

# Pinned CI/build control from the same commit.
mkdir -p "$OUT/ci"
cp "$OUT/mws-stream/.github/workflows/ci.yml" "$OUT/ci/ci.yml"
cp "$OUT/mws-stream/.github/workflows/prepare-release.yml" "$OUT/ci/prepare-release.yml"

cat > "$OUT/ARTIFACTS.txt" <<EOF
# Fixed release artifact (binary, not source)
archive=artifacts/moonlight-web-x86_64-unknown-linux-gnu.tar.gz
sha256=$RELEASE_SHA
size=$(stat -c %s "$OUT/artifacts/moonlight-web-x86_64-unknown-linux-gnu.tar.gz")
role=official fixed release binary asset; not a source tarball
contents=25 app files (web-server + 24 static); ELF dynamic PIE, BuildID 49ced3a40629d7f00716fd9a4bb3f7c2e92d0802
EOF

cat > "$MARKER" <<EOF
mws_commit=$MWS_COMMIT
server_rev=$SERVER_REV
frontend_rev=$FRONTEND_REV
release_sha256=$RELEASE_SHA
EOF

echo "[fetch] MWS tree=$(git -C "$OUT/mws-stream" rev-parse 'HEAD^{tree}')"
echo "[fetch] server tree=$(git -C "$OUT/moonlight-common-rust-server" rev-parse 'HEAD^{tree}')"
echo "[fetch] frontend tree=$(git -C "$OUT/moonlight-common-rust-frontend" rev-parse 'HEAD^{tree}')"
echo "[fetch] release sha256=$RELEASE_SHA"
echo "[fetch] OK $OUT"