# Public quickstart — clean CPU demo (main + MWS), non-root Podman, loopback only

This root is the public clean source/recipe staging. The container images are
the fixed CPU digests below (no rebuild), now public. Use a non-root Podman,
loopback ports, and change the demo credentials for any real deployment. GPU/NVENC,
strict input, and physical input are not measured in this CPU first release;
do not use this guide for them.

## Fixed images (pull by digest)

- Main: `ghcr.io/nohara-makoto/libvirtualinput-demo-main@sha256:b9dda8e72c9f9c08b0571509b829de170e955769114781330ebcdb8b2eb674c6`
- MWS: `ghcr.io/nohara-makoto/libvirtualinput-demo-web@sha256:579583935446db24a32215089402eb726242f38f3585d679a33478db0cbdb2b1`

> **Public status:** the source root and both GHCR image packages are public.
> Anonymous pull-by-digest/tag was verified for both packages; the pulled
> images match the accepted local images (same IDs/config/ordered diffIDs).
> No private login is required.
>
> For the local trial the same digests were run under `localhost/*` tags.


Verified remote refs: the Packages/registry version digests `b9dda8e7…`/`57958393…`
(and the tags) resolve to the same image as the local platform manifests
`da0d5647…`/`01f17d14…` (config `6cac654d…`/`9150e2ba…`, identical ordered
diffIDs/entrypoint/user/env); anonymous pull by the remote version digest or
tag works, with no private auth.

## 1) Pull and set the same GHCR full refs

```sh
podman pull ghcr.io/nohara-makoto/libvirtualinput-demo-main@sha256:b9dda8e72c9f9c08b0571509b829de170e955769114781330ebcdb8b2eb674c6
podman pull ghcr.io/nohara-makoto/libvirtualinput-demo-web@sha256:579583935446db24a32215089402eb726242f38f3585d679a33478db0cbdb2b1

export MAIN_IMAGE=ghcr.io/nohara-makoto/libvirtualinput-demo-main@sha256:b9dda8e72c9f9c08b0571509b829de170e955769114781330ebcdb8b2eb674c6
export MWS_IMAGE=ghcr.io/nohara-makoto/libvirtualinput-demo-web@sha256:579583935446db24a32215089402eb726242f38f3585d679a33478db0cbdb2b1
export PROJECT=lvi-public-demo
```

## 2) Start the isolated stack (non-root, CPU, loopback)

Default for a new host (default ports 18080/47990 must be free):

```sh
./launcher/run-demo-web.sh
```

The launcher uses UID 1000/`vinput`, `cap-drop ALL`, `no-new-privileges`,
new disposable volumes, loopback-only binds (default 127.0.0.1:18080 MWS HTTP
and 127.0.0.1:47990 Sunshine HTTPS), and cleans up on exit/TERM. It does not
publish stream/UDP ports or use host networking. Wait for `LVI_READY`; the
launcher prints the main container name (`${PROJECT}-main` with the fixed
PROJECT above) and the per-run cert setup.

The default ports 18080/47990 must be free. Changing `PROJECT` does not change
the ports and does not resolve a port collision; use the optional alternate
ports below for a co-existing run.

Optional LOGIN_ONLY co-existing run (alternate ports, which must also be
free; PROJECT is irrelevant to the ports):

```sh
LOGIN_ONLY=1 LOGIN_MWS_PORT=18082 LOGIN_SUN_PORT=47992 ./launcher/run-demo-web.sh
```

## 3) Set the initial demo admin (separate terminal)

Use the actual main name; re-export PROJECT in this terminal (or use the
literal `${PROJECT}-main` from step 2):

```sh
export PROJECT=lvi-public-demo
# Use the corrected HTTPS/CA helper from this checkout.  The image's built-in
# demo-setup.sh may be the old HTTP-only version, so copy and run this one.
podman cp launcher/demo-setup.sh "${PROJECT}-main:/tmp/demo-setup.sh"
podman exec "${PROJECT}-main" sh /tmp/demo-setup.sh
```

The MWS first login creates its own admin in its new volume. For the reviewed
trial the credentials were `demo`/`demo` on fresh volumes; change them for any
real deployment.

## 4) Copy the actual demo certificate (verified path)

The launcher mounts the main state volume at `/tmp/state` and
`launcher/demo-cert.sh` writes the Sunshine leaf cert/key there:

```sh
podman cp "${PROJECT}-main:/tmp/state/cert" ./demo-ca.crt
```

(The key is `/tmp/state/pkey`, mode 0600, and stays in the container/state
volume; do not copy the key.) The cert has `IP Address:127.0.0.1` and
`DNS:localhost` SANs; the launcher adds the Sunshine HTTPS origin for the
chosen port.

## 5) Pair / open / stream / stop

```sh
python3 launcher/quickstart-pair.py \
  --mws http://127.0.0.1:18080 --sun https://127.0.0.1:47990 \
  --sun-ca ./demo-ca.crt --user demo --password demo
```

Then open the MWS web player/Desktop app in the loopback UI. The reviewed CPU
run served 1280x720 H.264 (~59.97 fps) with decoded/non-silent audio. Stop via
the launcher (exit/TERM) or the printed cleanup; it removes its own
containers/volumes and leaves the originals untouched. To clean a leftover,
remove only the `${PROJECT}-*` containers/volumes printed by the launcher.

For the optional LOGIN_ONLY run above, use both alternate URLs in the pair
command (do not mix default and alternate):

```sh
python3 launcher/quickstart-pair.py \
  --mws http://127.0.0.1:18082 --sun https://127.0.0.1:47992 \
  --sun-ca ./demo-ca.crt --user demo --password demo
```

The LOGIN_ONLY=1 + alternate-ports path was exercised to delivery by the
existing real full CPU cycle harness; this docs-only correction adds no new
live run and does not claim unverified launcher modes.

## Menu repair when `menu.xml.tmp` remains (public 2-container runtime)

The public 2-container `runtime/session-unified.sh` writes
`$HOME/.config/labwc/menu.xml.tmp` and then moves it to `menu.xml`.  If a start
was interrupted, a leftover `menu.xml.tmp` can exist.  This is a provisional
manual repair, not a normal startup path; the AIO uses atomic
`aio-merge-menu.py`/`aio-merge-rc.py` writes and has no runtime `menu.xml.tmp`.

```sh
CFG="$HOME/.config/labwc"          # persistent home, adjust if different
TMP="$CFG/menu.xml.tmp"
[ -s "$TMP" ] || { echo "no menu.xml.tmp"; exit 0; }

# 1) Validate the candidate XML before replacing the live menu.
if python3 -c 'import sys, xml.etree.ElementTree as ET; ET.parse(sys.argv[1])' "$TMP"; then
    mv "$TMP" "$CFG/menu.xml"
    echo "menu.xml.tmp validated and moved to menu.xml"
else
    echo "menu.xml.tmp is invalid XML; preserving it as menu.xml.bad" >&2
    mv "$TMP" "$CFG/menu.xml.bad"
    # Restore/generate a known-good menu.xml (use the installed generator or
    # your last known-good copy) before reloading:
    #   labwc-menu-pipe.py full > "$CFG/menu.xml"   # if available
fi

# 2) Ask labwc to reload the menu (SIGHUP).  If the compositor does not pick
#    it up, use your normal session/compositor restart instead of editing
#    menu.xml in place while labwc is running.
pkill -HUP labwc 2>/dev/null || true
```

If the candidate is valid but the live menu still looks stale, verify the
moving user/session and reload again; do not overwrite a known-good
`menu.xml` with an unvalidated temp file.  No immutable public image change is
required for this repair.

## Source-mode assembly (exact commands)

Fixed-SHA assembly (distributed default) uses the pinned production inputs:

```sh
./source-builder.sh --verify
./source-builder.sh --assembly file-verify
```

Source mode (independently built inputs; not the distributed digest) requires
an explicit manifest and `SOURCE_MODE=1`. Generate/build the components, then
preflight (no full build here):

```sh
# after --build/--pristine for the components you source-built:
export SOURCE_MANIFEST="$HOME/.cache/libvirtualinput/build/out/source-manifest.tsv"
export SOURCE_MODE=1
export SUNSHINE_BUILD_DIR=/path/to/sunshine-build
export PUBLIC_CORE_TAR=/path/to/public-core.tar.gz
export BRIDGE=/path/to/source-bridge
export GAMETESTER=/path/to/source-gamepad_tester
export INPUTS=runtime
export BASE_MANIFEST=debian:trixie@sha256:44d3090379a2b9c3035efbb6c4176fcd8f10c4ee8cb929b545126f6dc320b02f
export BASE_CONFIG_ID=sha256:329938ef459e4c7ccaf8364ecc0ae8803253c31544bdf1396d22d2a188aecb2e
export OUT=/tmp/fresh-stage
recipe/build-production.sh --check
```

`SOURCE_MODE=1` verifies each manifest path's actual SHA/size and uses those
source-built values for Sunshine/bridge/gamepad_tester; the fixed-SHA mode
(`SOURCE_MODE=0`/unset) rejects a different bridge SHA and remains the
distributed assembly. Source-mode hashes are not substituted into the fixed
distribution digest. The fixed inputs (public core tar, desktop, INPUTS, locks,
snapshot, CA) stay pinned; the Sunshine/bridge/gamepad rows are the
self-generated ones. Build dependencies/assets: the recipes and
`runtime/wayland/build.sh` document the required toolchain/deps and the public
core/internal source tarballs; MWS uses the official v3.1.0 archive + 78-lock
(`recipe/verify-mws-lock.sh`, diff 0).

## Acquisition / licenses

- Public core v0.1.0: MPL-2.0; source `d69a649f…`/523,679 B and binary
  `0315c266…`/1,012,819 B are tracked under `runtime/wayland/inputs/`.
- Internal tools: tools-only allowlist `e68cdbb7…`/17,783 B (8 members; no
  logs/certs/keys). The old full candidate with logs/certs is not distributed.
- Sunshine: GPL-3.0, pin `30662b32…`/tree `8c2157f…` + `patches/p13b/…`
  (22,210 B); production binary `81c32f38…` is a self-patched build, not an
  official release. libvirtualhid: MIT core + SAL boundary, pin
  `bef56ce…`/tree `c4c4eac…` + `patches/p13a/…` (3,449 B).
- MWS v3.1.0: official archive `58340917…`/10,074,616 B, web-server
  `c258062f…`/26,617,984 B, 78-package lock; Rust/npm locks in
  `mws-source-bundle/`. See `NOTICE.md`, `docs/FILE-LICENSES.md`,
  `REPRO-MANIFEST.tsv`, and `CLEAN-MANIFEST.sha256` for per-file/source
  classification and acquisition paths.

## Public evidence summary (CPU first release)

Login/CA/protected/unauth, pair/apps, 1280x720 H.264 ~59.97 fps/902 delta,
decoded non-silent audio, cleanup complete, originals stop/start 0 — recorded
in the private acceptance evidence; this root carries the public-safe summary,
not raw logs. Source revision for the published images is this new root commit;
the external distribution manifest/README commit link handles the reference,
and the image itself is unchanged.

## Known gaps / safety

- CPU first release only: GPU/NVENC, strict input, and physical input are not
  measured; do not assume them.
- Loopback-only; change `demo`/`demo` and any deployed credentials.
- The MWS/web images are the fixed digests above; do not relabel/rebuild and
  expect the same digest. No old private packages/source/raw are published.