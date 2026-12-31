# Clean root verification — B

Machine-checked checks for the clean root (before/after adding the missing
runtime/launcher/MWS/build files). No real CPU restart was performed for these
static/mock/check steps.

## Builder / recipe preflight

- `./source-builder.sh --verify` (WORK pointing at the retained sources/builds;
  clean repo patches/recipe/locks/snapshot): PASS
  - P13a patch `2dc1f083…`/3,449; P13b patch `06cd6db7…`/22,210.
  - lvh git pin `bef56ce…`/tree `c4c4eac…`, patch applied, adapter
    `58f45d9b…`/537,320 MATCH.
  - Sunshine plain non-git source + P13b applied, production
    `81c32f38…`/73,738,952 MATCH.
  - Clean recipe locks/snapshot present (main 432/MWS 78 data rows).
- `recipe/build-production.sh --check` with the clean recipe/locks/snapshot/CA
  and the existing inputs (Sunshine build dir, public core tar, bridge,
  gamepad, runtime inputs): PASS
  - Sunshine `81c32f38…`/73,738,952; public core `0315c266…`/1,012,819;
    bridge `79243b11…`/40,824; gamepad `370ddf03…`/41,496; desktop
    `64e76794…`/266.
  - locks main=432/mws=78 (`all=44/9`, MWS subset), base/delta/lock OK,
    canonical CA `e9c7b63e…`/148, plan printed, no build started.
- `source-builder.sh --assembly` file-verify runs the same `build-production
  --check` preflight (the `--run` path requires the pinned env inputs and a
  fresh OUT and is not run here).

## Launcher/quickstart static/mock

- `bash -n` on all clean `launcher/*.sh`, `runtime/*.sh`, `recipe/*.sh`: PASS.
- `python3 -m py_compile launcher/quickstart-*.py`: PASS.
- Mock harness (fake podman/launcher, no real containers/volumes/start):
  29/29 PASS (including normal/pass, readiness/redirect/TLS/MWS lag/cleanup
  cases). One mock-only timing case (`mws_never_ready_deadline`) showed a
  one-off flake on the first mock scope; a re-run with a fresh mock-only scope
  passed 29/29. No real container/start was used.
- Launcher contract greps on the clean root: LOGIN_ONLY, LOGIN_MWS_PORT=18080,
  LOGIN_SUN_PORT=47990, `require LOGIN_ONLY=1`, GPU_ENCODER=libx264,
  `--user 1000:1000`, `--cap-drop ALL`, `no-new-privileges`: all present.
- The launcher defaults/headers now use the fixed new tags/digests; the
  QUICKSTART documents digest-pinned env and the cleanup/credential/GPU gaps.

## Wayland bridge clean build (real, source mode)

- `runtime/wayland/build.sh` was rewritten for the clean layout: repo root is
  `runtime/wayland/../..`, inputs are tracked under `runtime/wayland/inputs/`,
  the ABI image is opt-in (`ABI_IMAGE`, not required), and all three input
  tarballs are SHA-checked.
- `runtime/wayland/build.sh --check`: PASS (inputs/toolchain/disk).
- `runtime/wayland/build.sh --build OUT`: PASS. Output binary 40,824 B /
  SHA256 `80c2eff27c257dadbf28d389c5cc549a7f96d71f1d29253c97c830c3f54a3c93`
  (source mode; same size as the retained final reference
  `79243b11…`/40,824 but a different build root/flags — not bit-identical).
  The package includes the binary, MPL-2.0 `LICENSE`, upstream `LICENSE`,
  `THIRD-PARTY-NOTICES.md`, and `licenses/` (7 entries including
  libvirtualhid LICENSES). `BUILD-INFO.txt` records the three input SHAs and
  source/internal commits. No old image or private path is required.

## Files added to close the standalone-use gaps

- `recipe/packages-main.lock` (432), `recipe/packages-mws.lock` (78),
  `recipe/snapshot.sources` (from the existing signed build; the builder/recipe
  preflight verifies them).
- `recipe/Containerfile.mws`, `recipe/build-mws-image.sh`,
  `recipe/verify-mws-release.sh` (official MWS v3.1.0 release
  `58340917…`/10,074,616 B, web-server `c258062f…`/26,617,984 B, 78-lock
  build path).
- `runtime/gamepad_tester.c` (MPL-2.0, 29,446 B) +
  `runtime/gamepad-tester-build.txt` (CMake target/build-unified definition;
  SDL2/SDL2_ttf).
- `runtime/vinput_wayland.c` (MPL-2.0) + `runtime/wayland/build.sh`/README
  (wayland-client/xkbcommon/wayland-scanner, generated protocols, runtime vs
  test-only separation) with the three fixed tarballs tracked under
  `runtime/wayland/inputs/` and a clean-layout build that reproduces
  40,824 B/`80c2eff2…` (source mode; see the Wayland section above).
- `launcher/run-demo-web.sh` (defaults updated to the clean tags; digest refs
  in QUICKSTART), `demo-setup.sh`, `demo-cert.sh`,
  `quickstart-pair.py`, `quickstart-verify.py`, `quickstart_url.py`,
  `verify-mws-release.sh`, and `QUICKSTART.md`.
- `recipe/build-fixed-lvh.sh`/`build-fixed-sunshine.sh` (fixed CPU flags, no
  CUDA) and the rewritten standalone `source-builder.sh` (fetch/verify/
  configure/build/manifest/assembly --run/pristine; no old private paths).

## Empty-stage / missing-input preflight

- `recipe/build-production.sh --check` with an empty OUT and no pinned inputs:
  rc=1, first failure `./build-production.sh: line 37: SUNSHINE_BUILD_DIR:
  SUNSHINE_BUILD_DIR required`. Missing paths fail clearly; no build starts and
  there is no silent fallback. With the pinned existing inputs, `--check`
  passes (see the builder/recipe preflight above).

## Source-mode input manifest → build-production

- `source-builder.sh --build` writes `$OUT/source-manifest.tsv` with
  `source_mode<TAB>name<TAB>pin<TAB>sha256<TAB>size<TAB>production_sha`
  rows.
- `recipe/build-production.sh --check` accepts `SOURCE_MANIFEST=<path>`: it
  verifies the rows' pins and `production_sha` against the fixed official
  production SHAs (and the SHA/size format), prints
  `SOURCE_MANIFEST OK N source-mode row(s); assembly uses official production
  SHAs (not source-mode hashes)`, and still assembles the fixed-SHA image.
  Source-mode hashes are never substituted for the fixed production SHAs.
- Tested with the retained builds (lvh `58f45d9b…`/537,320, Sunshine
  `81c32f38…`/73,738,952): RC=0 with the `SOURCE_MANIFEST OK` line; a corrupted
  production SHA (`deadbeef…`) gives RC=1 with a clear mismatch.
  `source-builder.sh --assembly` picks up `$OUT/source-manifest.tsv`
  automatically (or `SOURCE_MANIFEST=`), passes a fresh preflight OUT to
  build-production, and was tested both ways: with the retained manifest
  RC=0 (`SOURCE_MANIFEST OK 2 source-mode row(s)...`), and without it
  (fixed-SHA) RC=0.

## Mechanical manifest

- `CLEAN-MANIFEST.sha256` lists every file (tracked/untracked, excluding `.git`
  and the manifest itself) as `<git-mode>  <sha256>  <path>`; it has 71 entries.
  Git modes are `100644`/`100755` (the executable bit is what git tracks).
  Verification loop: every line's file exists, its SHA256 matches, and its
  executable bit matches the recorded git mode (umask write bits such as 664/775
  are ignored); the result is 0 mismatches (PASS). Regenerate the manifest
  if any tracked file changes.

## History / reference scan

- The clean repo has a fresh single-root history (no old private body history
  mixed in). Tracked-file scan for internal review IDs, home/scratch paths, and
  private build paths found none after sanitizing the launcher header/defaults;
  the old defaults/comment were replaced by the clean fixed refs.
- Mechanical manifest: `CLEAN-MANIFEST.sha256` (tracked files + SHA256) is
  generated alongside this note; each referenced file exists with the recorded
  mode/SHA (the preflight/checks above exercise the key files).

## B1/B2 source-builder and source-mode assembly fixes (this unit)

- `source-builder.sh`: added `prepare_one` (fetch → apply patch if not-applied →
  verify pin/tree/patch SHA/size/applied, lvh submodule pins, build outputs/assets,
  locks/snapshot). `--pristine` now fetch+prepare+verify+configure-only+build;
  `--configure` is configure-only (`CONFIGURE_ONLY=1`, no ninja); `--build` builds
  production targets only. `--fetch` no longer `rm -rf` an existing different
  checkout: it reuses a git checkout at the pin or a plain source with a matching
  `.source-pin` marker, otherwise dies clearly (user data preserved). Sunshine
  fetch now does recursive submodule update; lvh verifies the embedded submodule
  pins (dockle `13ef4359…`, lizardbyte-common `f9d91e1d…`). Manifests are written
  per component and merged into a unique 2-row `$OUT/source-manifest.tsv` with
  7 columns (incl. actual path); duplicate/missing fail. `--selftest` covers the
  valid/duplicate/missing merge.
- `recipe/build-fixed-sunshine.sh`: uses the official options matching the
  retained production CMakeCache (`CMAKE_BUILD_TYPE=Release`,
  `BUILD_TESTING=OFF`, `SUNSHINE_ENABLE_CUDA=OFF`,
  `CUDA_FAIL_ON_MISSING=ON`, `CUDA_INHERIT_COMPILE_OPTIONS=ON`); the old
  `-DCUDA=OFF` alias was replaced. Configure-only succeeds and the cache shows
  those values; it also requires `assets/apps.json` and writes a 7-column row.
  `recipe/build-fixed-lvh.sh` adds CONFIGURE_ONLY, a `CMAKE_CXX_STANDARD=23`
  cache check, and a 7-column row (mkdir for OUT).
- `recipe/build-production.sh`: added explicit `SOURCE_MODE=1` with
  `SOURCE_MANIFEST`: it verifies each manifest path's actual SHA/size and uses
  those source-built values for Sunshine/bridge/gamepad_tester, while the
  fixed-SHA mode (`SOURCE_MODE=0`/unset) still rejects a different bridge SHA.
  Test: SOURCE_MODE=1 with bridge `80c2eff2…`/40,824 → RC=0 (all inputs OK,
  locks OK); SOURCE_MODE=0 with the same bridge → RC=1 clear
  `bridge SHA256 mismatch ... != 79243b11…`.
- Verification this unit: `--selftest` PASS; `--verify` on the retained
  sources/builds PASS (lvh submodules/build MATCH, plain sunshine patch applied,
  assets/apps.json, locks 434/80 lines); `--configure lvh|sunshine` RC=0
  (configure-only, no ninja; sunshine cache official options incl.
  SUNSHINE_ENABLE_CUDA=OFF); lvh helper build RC=0 with the 7-column row
  `58f45d9b…`/537,320 + path. A full sunshine rebuild was not run (per the
  review, no long full build); the retained production build/configure are the
  provenance. Bit-identical source rebuild is still not claimed.

## Remaining / not claimed

- The clean Wayland bridge build is source mode: 40,824 B/`80c2eff2…` from the
  tracked inputs vs the retained final `79243b11…`/40,824 (same size, different
  build root/flags); bit-identical is not claimed. A full pristine Sunshine
  build from scratch (all submodules/deps) was not re-run here; the
  builder/source mode and retained production build are validated, and the
  clean recipe/assembly contract is preflighted. Source-mode bit-identical is
  not claimed; the libgio official-deb extraction remains UNC (documented in
  `HYGIENE-NOTES.md`) while the image-level format marker/no-body is confirmed.
- The clean root is committed (and pushed/read back on the private remote for
  this unit); the commit hash and manifest verification are in the report. No
  OCI/GHCR publication, merge, force-push, or visibility change was performed.
- GHCR new-package/version inventory, any private-stage push, metadata-only
  label proof, public visibility, and third-party anonymous pull/source-link
  confirmation are the publication gate (separate; owner-approved final OCI
  publication, no re-ask). No old package/source/raw is published.