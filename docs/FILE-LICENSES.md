# Per-file / per-component license and source mapping — clean root

This mapping is a hygiene/index, not a legal clearance. It maps the clean-root
files/components to licenses/notices and the corresponding upstream/release
source. The actual NOTICE/source ledger is the gate.

## Clean-root files/components

| Path/component | License/notice | Corresponding source / note |
|---|---|---|
| `source-builder.sh`, `recipe/build-fixed-*.sh`, `recipe/build-production.sh`, `recipe/Containerfile.main`, `recipe/fetch-ca-certificates.sh`, `recipe/build-mws-image.sh`, `recipe/verify-mws-release.sh` | MPL-2.0 (own) | Own build/recipe definitions; pins/SHAs in the scripts/REPRO-MANIFEST. |
| `patches/p13a/libvirtualhid-p13a-components.patch` | MIT core (own patch to MIT upstream) | libvirtualhid `bef56ce…`/tree `c4c4eac…`; patch SHA `2dc1f083…`/3,449. |
| `patches/p13b/sunshine-p13b-switch-rumble-30662b32.patch` | GPL-3.0 derivative | Sunshine `30662b32…`/tree `8c2157f…`; patch SHA `06cd6db7…`/22,210. |
| `qa/p13b-focused-test-target.patch` | MPL-2.0 (QA-only) | Not production. |
| `recipe/Containerfile.mws`, `recipe/build-mws-image.sh`, `recipe/verify-mws-release.sh`, `recipe/packages-mws.lock` | Own recipe MPL-2.0; MWS upstream notices | Official MWS v3.1.0 archive `58340917…`/10,074,616 B; web-server `c258062f…`/26,617,984 B; 78-row lock. |
| `recipe/packages-main.lock`, `recipe/snapshot.sources`, `recipe/CA-BUNDLE.md`, `recipe/ca-certificates-canonical.crt`, `recipe/fetch-ca-certificates.sh` | Own recipe MPL-2.0; public CA data | Signed snapshot `20261231T000000Z`; ca-certificates `20250419+deb13u1` SHA `c10585ac…`/160,720 B; canonical bundle `e9c7b63e…`/148. |
| `runtime/*.sh`, `runtime/*.py`, `runtime/entrypoint-unified.sh`, `runtime/stack-unified.sh`, `runtime/session-unified.sh`, `runtime/demo-setup.sh`, `runtime/csrf-origins.sh`, `runtime/gpu-preflight`, `runtime/vinput-diagnostics`, `runtime/labwc-menu-pipe.py`, `runtime/asound.conf`, `runtime/gamepad-tester.desktop` | MPL-2.0 (own) | Own runtime scripts; pins/SHAs in REPRO-MANIFEST. |
| `runtime/gamepad_tester.c`, `runtime/gamepad-tester-build.txt` | MPL-2.0 (own source) | Own gamepad tester; SDL2/SDL2_ttf build; source SHA 29,446 B / `6da83f25…` (recorded in the build reference). |
| `runtime/vinput_wayland.c` | MPL-2.0 (own) | Own Wayland bridge; wayland-client/xkbcommon/wayland-scanner; protocol XMLs MIT (wayland-protocols). |
| `runtime/wayland/build.sh`, `runtime/wayland/README.md`, `runtime/wayland/inputs/*` | Own build doc MPL-2.0; tarballs are public core/internal MPL-2.0 code/data, wayland-protocols MIT for XMLs | Clean-root layout (`runtime/wayland/`); the three tarballs are the fixed bridge inputs (SHAs in the README/NOTICE); optional ABI image only. |
| `launcher/run-demo-web.sh`, `demo-setup.sh`, `demo-cert.sh`, `verify-mws-release.sh`, `quickstart-pair.py`, `quickstart-verify.py`, `quickstart_url.py`, `QUICKSTART.md` | MPL-2.0 (own) | Official launcher/quickstart; fixed new tags/digests; no old environment restoration. |
| `mws-source-bundle/*` (fetch/lock graphs/SOURCE-MANIFEST/BUILD-CONTROL/verify/ci) | Own scripts MPL-2.0; upstream MWS notices | MWS v3.1.0 official archive/source pins/lock graphs; Rust/npm dependency resolution. |
| `provenance/*` (source table/binary ledger summary/full ledger) | Public data / package copyrights | Debian 20261231 snapshot source/version and binary ledger; no code license grant. |
| `licenses/*` | GPL-3.0/MIT/MPL-2.0 texts; libvirtualhid MIT/SAL mapping | License texts/mappings for the components above. |
| `HYGIENE-NOTES.md`, `VERIFY-CLEAN-ROOT.md`, `README.md`, `REPRO-MANIFEST.tsv`, `NOTICE.md` | Own docs MPL-2.0 | Verification/acquisition records; not license grants. |

## Corresponding-source acquisition (concrete)

- Sunshine: upstream git/codeload at `30662b32…`/tree `8c2157f…` +
  `patches/p13b/…`; production binary `81c32f38…` is a self-patched build, not
  an official release. The full upstream tree is not vendored; use the upstream
  commit/archive plus the included patch and the build recipe.
- libvirtualhid: upstream git/codeload at `bef56ce…`/tree `c4c4eac…` +
  `patches/p13a/…`; adapter `58f45d9b…` is a build from that source/patch.
- MWS: official release archive (SHA-pinned) + `mws-source-bundle` fetch/lock/
  source manifest; Rust/npm runtime via the lock graphs/source manifest/CI.
- Public core/Wayland: public core v0.1.0 source candidate/commit and internal
  `tools/` blobs are tracked in `runtime/wayland/inputs/` (SHAs recorded in
  `runtime/wayland/README.md`); `runtime/wayland/build.sh` builds from them
  without fetching, and protocol XMLs are wayland-protocols (MIT).
- Debian runtime copyrights: `provenance/` source table/binary ledger and the
  existing signed package ledger; the clean root includes the public ledger.
- GPL/Apache/LGPL corresponding-source archives are upstream artifacts; the
  clean root does not vendor huge trees. If a specific archive is required for
  distribution, provide it separately; the included patches/build controls are
  the local delta.

## Limits

- This is not legal clearance; the actual NOTICE/source ledger and upstream
  notices govern. The libgio official-deb extraction remains UNC (image-level
  format marker/no body confirmed; see HYGIENE-NOTES). No keys/credentials/raw
  logs/volumes/old private history are included.