# MWS source manifest / build control — 8246530660

This is the source manifest/provisioning record for MWS v3.1.0. It does not
include the monolithic cargo metadata JSON, logs, or internal paths.

## Pinned sources / blobs

- MWS repo `MrCreativ3001/moonlight-web-stream` commit
  `a3c4e21b3b90d97890137d27f44be3b49c52e33b` (v3.1.0):
  - `Cargo.toml` `cee527dac1ba9a5584ea5c0da9364264294801d8`
  - `Cargo.lock` `ac9a4e9f28dae7e0091ff55938248fdd285f37cd`
  - `package.json` `baee237d43f079ec9ee9454ff5119a025775e77c`
  - `package-lock.json` `7c9db37be9867c8d90cd12d1de3452767b77d128`
  - `ubrn.config.yaml` `df43aacdba7fb9e967cfd30edb324a09a7e4303b`
  - `Cargo.wasm.toml` `dfb8bc9ff8db1d8f2250832fa00352559165c346`
  - `rust-toolchain.toml` `28d5617f605b740a794ffdcb25201def3cca5261`
  - `LICENSE` `e72bfddabc15be5718a7cc061ac10e47741d8219`
  - `docker/Dockerfile` `54736c0ab6756aebaa6a73328877de8ca2808d63`
- Server graph: `moonlight-common` git rev `990f6005548300715b5b947c83ce6ea20498a1ee`
  (tokio/rustcrypto/webrtc/serde).
- Frontend graph: MCR `23bbe19d3bb760a5c659bfc9e0db16747beac878`,
  `bindings/Cargo.toml`, `features: ["web"]`, `Cargo.wasm.toml` manifest patch,
  `wasm-bindgen = "=0.2.128"`, Rust `1.100.0`/wasm32.
- package.json engines node `>=26.4 <27`, npm `>=11.17 <12`,
  `@ubjs/core 0.31.0-6`; LICENSE GPL-3.0-or-later.

## Actual release archive / ELF

- Local archive `moonlight-web-x86_64-unknown-linux-gnu.tar.gz`:
  10,074,616 B, SHA256 `58340917c8741d993421b28f1464be4c55715c06f2f01af79c2bc0267bb0e8aa`.
- 25 app files: `package/web-server` + **24 static files** (incl.
  `manifest.json` and one `.wasm`). “static24” is the count of static web
  assets, **not** an ELF static-link claim.
- `web-server`: ELF 64-bit LSB PIE x86-64, dynamically linked,
  BuildID `49ced3a40629d7f00716fd9a4bb3f7c2e92d0802`, NEEDED 4, not stripped.
- Recipe tarball `mws-recipe-candidate-source.tar.gz`: 69,175 B,
  SHA256 `bd9a46aafa3927bb637bb9e222fea3753d4b33e84801e8889d8bb5af933554d2`,
  38 entries, recipe-only (not the app/source).

## CI run 49800703925 (v3.1.0, a3c4e21b)

- Success; push event; branch `v3.1.0`; head SHA `a3c4e21b…`;
  created 2026-12-16T12:50:42Z.
- Jobs all success: Test x86_64-unknown-linux-gnu; builds for
  x86_64-unknown-linux-gnu, x86_64-unknown-linux-musl, x86_64-pc-windows-gnu,
  aarch64-unknown-linux-gnu, aarch64-unknown-linux-musl,
  aarch64-apple-darwin, x86_64-apple-darwin; Create GitHub Release; Docker
  jobs; Publish GitHub Release Artifacts for each target.
- `ci.yml`: Node 26 (`actions/setup-node@v6`), Rust
  (`actions-rust-lang/setup-rust-toolchain`), cargo-binstall, cross at
  `a9301e91f72bba3850460512685f6b16062015ff`,
  `wasm-bindgen-cli@0.2.128`, `cargo build --locked --release --target
  ${{ matrix.target }}` (or cross), `npm ci`, `npm run build`, upload
  artifact, create-release.
- `prepare-release.yml`: bump `Cargo.toml` version, `cargo update --workspace`,
  commit/tag.

## Metadata / lock

- `cargo metadata --locked`: server 366 packages / 1 workspace member;
  frontend bindings 238 packages / 4 members; both resolve true (not full
  links/builds).
- `package-lock.json`: lockfileVersion 3, 167 packages, 165 dev / 1
  prod/non-dev, 166 with integrity. `@ubjs/core` 0.31.0-6 is the production
  dependency (integrity recorded); uniffi-bindgen-react-native/webpack are
  dev dependencies. This distinguishes build/JS dependencies from the
  distributed runtime component.
- Monolithic metadata JSON is not published; only these counts/pins are
  recorded.

## Source bundle / provisioning / lock graph

`fetch.sh` checks out the three pinned repos (MWS, MCR server, MCR frontend),
verifies each HEAD/tree and any recorded submodule, downloads the fixed
release archive as a labeled binary artifact (not source), verifies its SHA,
and fails closed on a non-empty/incompatible output directory. It writes
`SOURCE-MANIFEST.tsv` (path/SHA256/git blob for the MWS key files) and copies
the pinned CI workflows. It does not use the old recipe tarball or any review
number.

The bundle also contains:

- `lock-graph-server.tsv` (366 metadata rows) and
  `lock-graph-server-lock-only.tsv` (30 target/optional-only rows);
- `lock-graph-frontend.tsv` (238 metadata rows) and
  `lock-graph-frontend-lock-only.tsv` (46 target/optional-only rows);
- `lock-graph-summary.txt` (counts/method; no monolithic metadata JSON);
- `ci/ci.yml` and `ci/prepare-release.yml` from the pinned commit;
- `BUILD-CONTROL.md` (exact cargo/npm/wasm-bindgen/cross commands and
  toolchain pins) and `ARTIFACTS.txt` (fixed release archive is a binary
  artifact, not source).

Exact lock graph counts: server metadata 366 / workspace 1 / lock-only 30;
frontend metadata 238 / workspace 4 / lock-only 46. The full Cargo.lock entry
sets are 396 (server) and 284 (frontend); the metadata graph is the default
build graph, and lock-only rows are target/optional-only. Checksums come from
Cargo.lock (cargo metadata does not carry them); license/manifest come from
cargo metadata. 9 server / 4 frontend metadata rows have no checksum
(workspace/path deps); 1 frontend metadata row has no license (recorded
empty). No absolute local paths or secrets are included.

`fetch.sh` verifies the pinned commits/trees and the release archive SHA; the
lock graph TSVs are the extracted graph record and are checked by
`verify-bundle.sh` (row counts/columns) when run alongside a fresh fetch. The
actual frontend build (Node 26/npm 11) and a full MWS rebuild remain later
units; the source manifest/build control here is the completed source/provisioning
object.