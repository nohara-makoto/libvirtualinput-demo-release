# Quickstart — clean CPU demo (main + MWS), non-root Podman, loopback only

This directory is the clean source/recipe staging for the CPU demo. It is not
a published image registry and does not replace the official images; use the
fixed digest/tag refs below. No host root/apt, no wide listen, no demo start
from this document (the reviewed trial was run separately and is recorded in
the private staging).

## Fixed images

- Main (public pull-by-digest): `ghcr.io/nohara-makoto/libvirtualinput-demo-main@sha256:da0d56478f26ca079a1cad4c617d1c7e5e9d6b10a23e6f8ab5153661d732b3c0`
  (local trial tag `localhost/libvirtualinput-desktop:clean-cpu-20261231-ca`, same digest/ID `6cac654d…`)
- MWS (public pull-by-digest): `ghcr.io/nohara-makoto/libvirtualinput-demo-web@sha256:01f17d146cf2f6745bd4a2b77d7fa2db33126180de51f42f740525841ab14e0f`
  (local trial tag `localhost/p22-web-stream:3.1.0-clean-8226545049`, same digest/ID `9150e2ba…`)

Pull the published digests directly (no local rebuild):
```sh
podman pull ghcr.io/nohara-makoto/libvirtualinput-demo-main@sha256:da0d56478f26ca079a1cad4c617d1c7e5e9d6b10a23e6f8ab5153661d732b3c0
podman pull ghcr.io/nohara-makoto/libvirtualinput-demo-web@sha256:01f17d146cf2f6745bd4a2b77d7fa2db33126180de51f42f740525841ab14e0f
```
The GHCR packages are currently private; the local launcher defaults remain the
`localhost:*` tags for the isolated trial (same digests, no rebuild).

For a digest-pinned run, pass the full refs, e.g.:

```sh
export MAIN_IMAGE=localhost/libvirtualinput-desktop@sha256:da0d56478f26ca079a1cad4c617d1c7e5e9d6b10a23e6f8ab5153661d732b3c0
export MWS_IMAGE=localhost/p22-web-stream@sha256:01f17d146cf2f6745bd4a2b77d7fa2db33126180de51f42f740525841ab14e0f
```

## Run (CPU, login-only or default loopback)

From this directory:

```sh
# default: 127.0.0.1:18080 (MWS HTTP) and 127.0.0.1:47990 (Sunshine HTTPS)
./launcher/run-demo-web.sh

# or login-only on alternate loopback ports (explicit ports required)
LOGIN_ONLY=1 LOGIN_MWS_PORT=18082 LOGIN_SUN_PORT=47992 \
  ./launcher/run-demo-web.sh
```

The launcher is non-root (UID 1000/`vinput`), `cap-drop ALL`,
`no-new-privileges`, CPU/libx264 only, new disposable volumes, loopback-only
binds, and cleans up its containers/volumes on exit/TERM. It does not publish
stream/UDP ports or use host networking. The main owns the shared netns; MWS
joins it. The original `lvi-p22-cpu`/`lvi-p22-web` environment is not touched.

After the main reaches `LVI_READY`, set the initial demo admin (changeable in
the web UI):

```sh
podman exec <main-name> demo-setup.sh
```

The MWS first login creates its own admin in its new volume. The launcher
prints/uses the per-run public cert for the Sunshine HTTPS origin; use the
normal CA bundle (the per-run cert is trusted via the launcher/CA setup). For
the reviewed trial, the Sunshine per-run cert had `IP Address:127.0.0.1` and
the MWS/Sunshine logins used `demo/demo` on the fresh volumes.

## Pair / Desktop 720p / stream

The reviewed CPU cycle used the real pair and the MWS web player:

```sh
# pair Sunshine with MWS (demo/demo), then open the MWS stream/Desktop app
python3 launcher/quickstart-pair.py \
  --mws http://127.0.0.1:18080 --sun https://127.0.0.1:47990 \
  --sun-ca <per-run-cert> --user demo --password demo
```

The reviewed stream was 1280x720 H.264 (~60 fps) with decoded/non-silent audio.
The launcher/quickstart do not expose a blanket stream publish; use the MWS web
player/pair flow and the main's internal Sunshine ports. The per-run cert and
the exact quickstart flags are in the trial record (private staging).

## Stop / cleanup

The launcher removes its own containers/volumes on exit/TERM and verifies the
originals are untouched. To clean a leftover trial explicitly, remove only the
trial project names/volumes printed by the launcher; do not remove the original
`lvi-p22-cpu`/`lvi-p22-web` containers/volumes. In the reviewed trial, cleanup
was complete with original stop/start=0 and no leftovers.

## Operational notes / known gaps

- Change the demo/MWS credentials for any real deployment; `demo/demo` is the
  reviewed trial default on fresh volumes.
- This is the CPU first release. GPU/NVENC, strict input, and P22 full-scope
  items are known gaps/separate trials; the launcher supports explicit GPU
  profiles only with the required image/crun/device and does not silently fall
  back to CPU.
- The MWS image is the clean 3.1.0 build; rebuilding it uses
  `recipe/verify-mws-release.sh` + `recipe/build-mws-image.sh` with the pinned
  release SHA/78-lock definition (not this quickstart).
- The reviewed trial was a single attempt with bounded cleanup; this
  quickstart does not start a demo by itself.

## Verification performed for this clean root

- `launcher/run-demo-web.sh`, `demo-setup.sh`, `demo-cert.sh`,
  `verify-mws-release.sh`, `recipe/*.sh`: `bash -n` PASS.
- `launcher/quickstart-*.py`: `py_compile` PASS.
- Mock harness (fake podman/launcher, no real containers): 29/29 PASS.
- Clean recipe `build-production.sh --check` with the existing inputs/locks/
  snapshot: PASS (no build started).
- `source-builder.sh --verify`: PASS (pins/patches/sources/build outputs/clean
  recipe locks/snapshot).
- No same-rootfs CPU restart was performed for these static/mock checks.