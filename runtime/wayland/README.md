# Minimal Wayland addition: public core v0.1.0 + internal Wayland tools

Local recipe/build candidate. It does not publish, push, or overwrite existing
images. The runtime addition is `vinput-wayland` only; the test clients are
built/built-test separately and are not bundled.

## Fixed local inputs (tracked under `inputs/`; no external fetch)

| Input | SHA256 | Note |
|---|---|---|
| public core source tarball | `d69a649f4614bfab11a63c843f3d349c6bc400c9a7b4007e0206407773438175` | `libvirtualinput-core-0.1.0-source.tar.gz`, `SOURCE_COMMIT=68dbd1b...` (verified original source candidate, not the public tag commit `707b364e...`) |
| public core binary tarball | `0315c2665f381aeddf8ed4e8df04351ae2f5e2c6df2750118b954091a869f14d` | `libvirtualinput-0.1.0-linux-amd64-public-core.tar.gz`; used for the packaged notices/licenses and ABI reference |
| internal `5c8acd8` source candidate | `e68cdbb7d13b7aed0042309b42ec604bb0da710c768083f3b8e1786232c9c620` | `5c8acd8-tools-allowlist.tar.gz`, `SOURCE_COMMIT=5c8acd8...`; supplies the missing top-level `tools/` |
> The tracked internal archive is the **tools-only allowlist** (8 members: 4 tools + 2 protocol XMLs + dirs). It contains no logs/certs/keys/secret/traversal; the old full source candidate with logs/certs is not included.
| public `CMakeLists.txt` blob | `571c249c0287954fc84f60ffb6dca5b254a55c8f` | P17 Wayland section present |
| public `scripts/make_dist.sh` blob | `ded342dac9980b81f9b38028b21323bcba197575` | public-core packaging variant |
| internal `tools/vinput_wayland.c` | blob `6c1884dc8cab735c413347e4308524c0ec1785dc` | runtime bridge (MPL-2.0) |
| internal `tools/wl_test_client.c` | blob `6140c41689229245ebb4972dbc652eae94c634da` | test-only (MPL-2.0) |
| internal `tools/x11_test_client.c` | blob `c7d50c8bd9244ef9404c00c8bf0d7f135b1fdb7d` | test-only (MPL-2.0) |
| internal `tools/vinput-diagnose.sh` | blob `d789f9b4d16ca5d5ade98909b6a4ce333254b2ae` | dev helper (MPL-2.0) |
| Wayland protocol XMLs | blobs `5095c91b...`, `ea243e7c...` | build inputs (wayland-protocols derived) |

The three tarballs total about 1.9 MB. They are the necessary source/archive
inputs for this bridge build; the public core binary tarball also carries the
runtime notices/licenses. All are MPL-2.0 code/data (protocol XMLs are
wayland-protocols MIT).

`tools/` runtime vs test-only:

- Runtime/package: `tools/vinput_wayland.c` (the bridge), generated protocol
  code, public core libs/headers. Do not bundle `wl_test_client.c`,
  `x11_test_client.c`, or `vinput-diagnose.sh` in the product package.
- Build/test only: `wl_test_client.c`, `x11_test_client.c` (separate targets),
  `vinput-diagnose.sh` (dev helper), the protocol XMLs (build inputs).
- Dependencies: wayland-client, xkbcommon, wayland-scanner; the testers may
  need wayland-protocols pkgdatadir / X11 x11.

## Build/check

```sh
# static input/toolchain/disk check only (no build)
runtime/wayland/build.sh --check

# local small build from the tracked tarballs/tools; new output, no image overwrite
runtime/wayland/build.sh --build ./build-out

# optional ABI comparison against a locally available image (not required):
ABI_IMAGE=localhost/libvirtualinput-desktop:<tag> runtime/wayland/build.sh --build ./build-out
```

`build.sh` extracts the tracked tarballs to a temp dir, copies the internal
`tools/` into the public core source at the paths the public CMake expects,
builds the `vinput-wayland` target (runtime) and optionally the test-client
targets separately, writes the runtime package (binary + MPL-2.0 text + the
public core notices/licenses), and runs ABI/layout checks (`file`, `ldd`,
exported symbols, `readelf -d`). It does not fetch/pull/install, does not
overwrite existing images, and refuses insufficient disk space or missing/
mismatched fixed inputs. The ABI reference image is opt-in; without
`ABI_IMAGE` the build does not require any pre-existing image.

## Source/ABI/license correspondence

- Public core CMake P17 section is the same as internal 5c8acd8 (the CMake
  diff is the public P23c tests, not the Wayland target). The internal
  top-level `tools/` files are the missing inputs; copying them into the
  public core tree satisfies the public CMake references.
- The retained build reference is the runtime `vinput-wayland` at 40,824 B/
  SHA256 `79243b11bf46c40a9d0c32579a1285f649189be573159a0dc03822778694a30b`
  from the accepted bridge build. A clean build from the tracked inputs above
  reproduces the same size (40,824 B) with SHA256
  `80c2eff27c257dadbf28d389c5cc549a7f96d71f1d29253c97c830c3f54a3c93`
  (the old e/old bridge ABI reference): same size/ABI, different build root/
  flags, so this is source mode, not bit-identical. The tracked input SHAs
  above are verified before build; `build.sh` records the new binary SHA/ABI
  and does not by itself assert a bit-identical result. Full public-core
  reproducibility/other targets are not asserted.
- License: the bridge/test clients are MPL-2.0 (headers present); the public
  core is MPL-2.0; the protocol XMLs are wayland-protocols (MIT). The runtime
  package includes the MPL-2.0 text and the public core notices/licenses.

## P13b / upstream apps / patches

- P13b Switch Pro `evdev_legacy` is a separate optional patch; it is not in
  public core and not in this minimal candidate. Keep it separate.
- Upstream apps/source that users obtain are specified by their own fixed
  pins/SHAs (Sunshine, MWS, etc.); this recipe only adds the Wayland bridge
  package and does not vendor those apps.
- Missing upstream/license/corresponding-source gaps are tracked separately;
  this root includes the necessary bridge source archives listed above.