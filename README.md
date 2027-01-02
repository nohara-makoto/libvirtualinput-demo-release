# libvirtualinput-demo — clean source/recipe/build staging

> **MIGRATION NOTICE**: The canonical source is
> `nohara-makoto/libvirtualinput-core` main
> `82cad673add33e9540690e05f9ff9231b4e144be`
> (`demos/two-container/` + Core Release / `docs/quick-start.md`).  This
> repository is retained as the legacy 2-container clean source/recipe for
> reproduction and old `FROM` inputs; its recipes/manifests/OCI digests are
> unchanged.  It is archived after migration confirmation (no deletion).

## Current canonical track (not this repo as the primary source)

- Core: public core main `82cad673add33e9540690e05f9ff9231b4e144be` +
  v0.1.0 GitHub Release tarball / `docs/quick-start.md`.
- 2-container compatibility: `demos/two-container/` in public core; this
  repo's clean source/recipe is the legacy reproduction input.
- OCI base digests/old tags used by the legacy recipe remain available and
  unchanged.

Clean, owner-managed staging for the CPU demo candidate: source/patch/recipe/
runtime inputs, the MWS source closure, public provenance data, licenses/notices,
and reproduction/verification manifests. This is the public-equivalent clean
root used for the CPU first release; the accepted CPU images are public and
anonymously read back (see the GHCR section).

This root is self-contained for the recipes/build definitions: it includes the
432/78 apt locks and snapshot, the MWS build definition (official release
fetch/verify + 78-lock Containerfile), the gamepad tester C source/build
recipe, the Wayland bridge source/build definition, the official launcher and
quickstart scripts, corrected fixed-CPU build scripts, and the standalone
source/binary builder. It does not bundle huge dependency tarballs, old Git
history, raw logs, keys, credentials, or volumes.

## Contents

- `source-builder.sh` — standalone fixed-pin builder: `--fetch/--verify/
  --configure/--build/--manifest/--assembly [file-verify|--run]/--pristine`.
- `patches/` — P13a/P13b production patches; `qa/` — QA-only test target.
- `recipe/` — clean rootless main build (`build-production.sh`,
  `Containerfile.main`), CA fetch/canonical bundle, `packages-main.lock`
  (432), `packages-mws.lock` (78), `snapshot.sources`, and the MWS build
  definition (`Containerfile.mws`, `build-mws-image.sh`,
  `verify-mws-release.sh` with the official v3.1.0 release SHA/78-lock path).
- `runtime/` — own runtime scripts/configs, `gamepad_tester.c` + build
  reference, `vinput_wayland.c` + `wayland/build.sh`/README, and the unified
  runtime scripts.
- `launcher/` — the official CPU demo launcher, demo setup/cert, quickstart
  pair/verify/URL helpers, and MWS release verification; `QUICKSTART.md` is
  the user quickstart (fixed digests/tags, non-root Podman, loopback HTTP /
  normal CA HTTPS, first demo/demo, pair, Desktop 720p, stop/cleanup,
  credential change, GPU/strict gaps).
- `mws-source-bundle/` — MWS fetch/lock graphs/source manifest/build control/
  verify/CI.
- `provenance/` — Debian 20261231 source table, binary ledger summary/full
  ledger (public data).
- `licenses/`, `NOTICE.md`, `docs/FILE-LICENSES.md` — license texts/notices/
  per-file mapping and source acquisition.
- `HYGIENE-NOTES.md` — saved-OCI hygiene addendum (generic PKCS#8/ENCRYPTED/
  OPENSSH, libssh2 deb verification, libgio format marker/UNC, OCI config/
  ordered diffIDs/canonical CA).

## GHCR distribution (public; anonymous pull verified)

- Dedicated packages (public; old `libvirtualinput`/`wayland`/`archive`/`p22-web-stream` not reused):
  `ghcr.io/nohara-makoto/libvirtualinput-demo-main` and `...-web`.
- Pushed existing rootfs without rebuild/labels: main digest
  `sha256:b9dda8e7… (remote/Packages)` (GitHub version id 1878735162, tag `cpu-20261231-ca`),
  MWS digest `sha256:57958393… (remote/Packages)` (version id 1878735780, tag
  `3.1.0-clean-8226545049`). Both packages are public with 1 active version
  each (Packages API). Anonymous pull-by-digest/tag succeeded for both and
  matches the accepted local images (same IDs/config/ordered diffIDs). The
  source repo is public; source revision: this root (see `git log`/commit
  history).
- Label note: `podman commit --change LABEL` added a layer and env vars
  (ordered diffIDs/runtime fields changed), so it was rejected; skopeo/crane/
  regctl are not installed, so OCI source labels/annotations were not added.
  The source URL/revision is documented here and in QUICKSTART; the images keep
  their existing build labels (build_id/recipe/etc.) and the accepted rootfs.
- The source repo and both packages are public; anonymous readback is
  verified. No old package/source/raw published.


Verified remote refs: the Packages/registry version digests `b9dda8e7…`/`57958393…`
(and the tags) resolve to the same image as the local platform manifests
`da0d5647…`/`01f17d14…` (config `6cac654d…`/`9150e2ba…`, identical ordered
diffIDs/entrypoint/user/env); anonymous pull by the remote version digest or
tag works, with no private auth.

## Build / assembly

- Source mode: `./source-builder.sh --fetch/--verify/--configure/--build/
  --manifest` and `--pristine [lvh|sunshine|all]`. It clones the official
  pinned sources, checks patches/pins/trees, configures/builds the production
  targets (`gamepad_adapter`, `sunshine`), and writes a self-generated manifest.
  Source-mode hashes may differ from the pinned production binary; assembly does
  not substitute them.
- Assembly: `./source-builder.sh --assembly [file-verify|--run]` file-verifies
  the clean recipe locks/snapshot/official production SHAs and runs
  `recipe/build-production.sh --check` (or `--build` with `--run` and the pinned
  env inputs). The clean recipe assembles from the pinned base/signed snapshot
  delta/verified inputs, with no old-image COPY and no host trust bundle.
- The clean recipe does not claim bit-identical source rebuilds; assembly uses
  the verified official production asset SHA. `COMMIT`/`BUILD_VERSION` are
  assembly text unless a real source build is promoted (known limitation; no
  fake version).
- The earlier full-default test rebuild that was OOM-killed was an
  environment/target-selection issue; the builder builds only the production
  targets (`gamepad_adapter`, `sunshine`).

## Verification performed

- `source-builder.sh --verify`: PASS (patch SHA/size, lvh git pin/tree,
  Sunshine plain source/patch, retained/build outputs MATCH, clean recipe
  locks/snapshot present).
- Clean recipe `build-production.sh --check` with the existing inputs: PASS
  (Sunshine/public core/bridge/gamepad/desktop SHAs, locks 432/78, base/delta,
  canonical CA, no build started).
- Launcher/runtime/recipe shell `bash -n` and Python `py_compile`: PASS.
- Mock harness (fake podman/launcher, no real containers): 29/29 PASS.
- A real CPU acceptance trial was performed separately (private record); this
  clean-root verification is static/mock/check-only and does not restart the
  same rootfs.

## Source retrieval / licenses

Sources are fetched from official upstream commits/URLs (see `NOTICE.md`,
`docs/FILE-LICENSES.md`, and `REPRO-MANIFEST.tsv`); no huge dependencies are
copied. The actual NOTICE/source ledger is the license gate; the header
heuristic is supplementary. GPL/Apache/LGPL corresponding-source acquisition
uses the upstream commits/codeload/release archives plus the included patches;
the necessary source archives are upstream artifacts, not vendored here. This
root is the public source for the CPU first release; the accepted CPU digests
are public and anonymously read back (see the GHCR section). No new OCI
build/rebuild is made here.
## Canonical entry / demos

The canonical public entry point for the 2-container demo source/recipe is the
public core repository's `demos/two-container/`:
https://github.com/nohara-makoto/libvirtualinput-core/tree/main/demos/two-container

This repository remains the clean 2-container source/recipe/compatibility tree.
The public core `demos/two-container` includes this clean tree.  The Core v0.1.0
product/distribution remains the parent core release.
