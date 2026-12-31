# Notices / license source acquisition — clean root

This is the clean-root notice/source-acquisition record. It is not a legal
clearance; it identifies the actual components, licenses, and how third parties
can obtain the corresponding upstream/release sources. The actual NOTICE/source
ledger is the gate; header heuristics are supplementary.

## Own project (MPL-2.0)

- Runtime scripts/configs, launcher/quickstart scripts, `gamepad_tester.c`,
  `vinput_wayland.c`, the standalone builder, the fixed-CPU build scripts, the
  clean recipe scripts (`build-production.sh`, `Containerfile.main`,
  `fetch-ca-certificates.sh`, `build-mws-image.sh`,
  `verify-mws-release.sh`), and the QA test-target patch are MPL-2.0 (headers
 /notices included in `licenses/`).
- The canonical CA bundle is public CA material from the signed Debian
  `ca-certificates` package (no private/enterprise CA); it is data, not code.

## Sunshine (GPL-3.0) + P13b patch

- Upstream: LizardByte/Sunshine, pin `30662b32a06664afcef4a06b81cb0cbc7593e9d7`,
  tree `8c2157f35962e6037d2a5e0b2c97e453c546581a`, GPL-3.0 (`LICENSE`,
  `licenses/GPL-3.0.txt`).
- Production patch: `sunshine-p13b-switch-rumble-30662b32.patch`,
  SHA256 `06cd6db7976b7fd9c08c6ef3051dd8d97f7ff5375eaaf47d3a762a7df4ef1713`,
  22,210 B, 4 files/+342/−7 (GPL-3.0 derivative).
- The production binary `81c32f38…`/73,738,952 is a self-patched build from the
  above source/patch, not an official Sunshine release. Corresponding source:
  upstream git/codeload at the pin plus the included patch; the clean root does
  not vendor the full upstream tree (large). Concrete acquisition: the upstream
  repository/commit/archive and `patches/p13b/…`; the build recipe
  (`recipe/build-fixed-sunshine.sh`) records the CPU flags/patch.
- QA-only test-target patch (`qa/p13b-focused-test-target.patch`, MPL-2.0) is
  not production.

## libvirtualhid (MIT core / SAL boundary) + P13a patch

- Upstream: LizardByte/libvirtualhid, pin `bef56cead609cb5d181c85cf20f4f521f70061f2`,
  tree `c4c4eac2438b163e6415bb885d5efeea70b4cf06`; MIT core
  (`licenses/MIT.txt`, `licenses/libvirtualhid-LICENSE.md`) with SAL components
  mapped in `licenses/libvirtualhid-SAL-MAPPING.md` (SAL texts/components are
  not bundled; the mapping identifies the boundary).
- P13a patch: `libvirtualhid-p13a-components.patch`, SHA256
  `2dc1f08310d5d9ac2ef0e611108eaba7498d674aa2fc85d6e97c49c66e3d3998`,
  3,449 B, 2 files/+74 (MIT core).
- The adapter `58f45d9b…`/537,320 is a build from the above source/patch.
  Corresponding source: upstream git/codeload at the pin plus the included patch;
  not vendored (large).

## Public core (MPL-2.0) and Wayland bridge/tools

- Public core v0.1.0: MPL-2.0; binary tar `0315c266…`/1,012,819; the source
  candidate/commit and build inputs are recorded in `runtime/wayland/README.md`
  (public core source tarball `d69a649f…`/523,679 B, source commit `68dbd1b…`,
  public CMake/scripts blobs, internal `tools/` blobs).
- The Wayland build tracks the necessary source archives under
  `runtime/wayland/inputs/`: public core source `d69a649f…`/523,679 B, public
  core binary `0315c266…`/1,012,819 B, and internal `5c8acd8` source
  `e68cdbb7…`/17,783 B (tools-only allowlist). All are MPL-2.0 code/data (protocol XMLs are
  wayland-protocols MIT); `runtime/wayland/build.sh` builds the bridge from
  them without fetching, and the optional ABI image is not required.
- `tools/vinput_wayland.c` and the runtime tools are MPL-2.0; the Wayland
  protocol XMLs are wayland-protocols (MIT); generated protocol code is build
  input. The build (`runtime/wayland/build.sh`) separates runtime bridge/tools
  from test-only clients/helpers.

## MWS / Rust/npm runtime

- MWS v3.1.0 is built from the official release archive
  `moonlight-web-x86_64-unknown-linux-gnu.tar.gz`,
  SHA256 `58340917c8741d993421b28f1464be4c55715c06f2f01af79c2bc0267bb0e8aa`,
  10,074,616 B; contained web-server
  `c258062f9963fb6c6f4e5dce6be3043a77b3676f94a92075b2b479ba7a2e146a`,
  26,617,984 B. The build uses the 78-row lock and the recipe
  (`recipe/Containerfile.mws`, `build-mws-image.sh`,
  `verify-mws-release.sh`). MWS upstream/source pins and the Rust/npm dependency
  graphs are in `mws-source-bundle/` (`SOURCE-MANIFEST.md`, lock graphs, CI);
  the MWS source bundle/fetch defines the corresponding source/lock/notice
  closure. The clean root does not vendor the full MWS/Rust/npm trees; the
  fetch/lock/source manifests and CI define acquisition.
- MWS archive/source license/NOTICE: follow the upstream MWS release/source
  notices and the `mws-source-bundle` records; the clean root includes the
  fetch/lock/verify scripts and summaries.

## Third-party assets/fonts/runtime Debian copyrights

- Sunshine/MWS static assets, fonts, and bundled third-party code are covered by
  their upstream notices/source (not vendored here); the clean root references
  the upstream source/notice and the pinned build inputs.
- Debian package copyrights for the runtime base/delta are recorded in
  `provenance/` (source table/binary ledger) and the existing signed package
  ledger; the clean root includes the public ledger/source table. The image
  package set is the 432-row main lock (MWS 78 is a subset).

## Corresponding-source acquisition (concrete)

- GPL/Apache/LGPL upstream sources: use the upstream repository/commit or the
  official codeload/release archive at the pins above, plus the included patches;
  the necessary source archives are upstream artifacts (not vendored to keep the
  clean root small). The build scripts/REPRO-MANIFEST record the pins/patches
  and commands. For MWS, use the official release asset (SHA-pinned) and the
  `mws-source-bundle` fetch/lock/source manifest.
- The clean root does not include private/local references as the sole
  acquisition path; the upstream URLs/commits/archives and the included patches
  are the concrete paths. If a specific source archive is required for a
  distribution, provide it separately; this root does not duplicate huge
  dependencies.

## Hygiene notes / limits

- `HYGIENE-NOTES.md` records the saved-OCI generic PKCS#8/ENCRYPTED/OPENSSH
  scan, the libssh2 official-deb hash/PEM-marker result (closed), the libgio
  format-marker/no-body result and the official-deb extraction UNC, the OCI
  config/ordered diffID/canonical-CA check, and the public-core/license-gate
  notes. The libgio official-deb extraction remains UNC with the exact attempted
  paths/SHA; the image-level classification is parser marker/no body.
- This root contains no keys, credentials, raw logs, volumes, or old private
  Git history; the clean root history is fresh.