# MWS v3.1.0 build control (pinned source)

This is the build-control record for the MWS source at
`a3c4e21b3b90d97890137d27f44be3b49c52e33b` (v3.1.0). It is derived from the
repository's own `.github/workflows/ci.yml` and `prepare-release.yml` (copied
under `ci/`). It does not assert a bit-for-bit rebuild unless the same tool
chain/inputs are used; the official release archive is a separate binary
artifact (see `ARTIFACTS.txt`).

## Toolchain

- Node `>=26.4 <27`, npm `>=11.17 <12` (package.json engines); CI uses
  `actions/setup-node@v6` with Node 26 and npm cache.
- Rust toolchain from `rust-toolchain.toml` (Rust 1.100.0 in the verified
  closure); wasm32 target for the frontend/bindings.
- `wasm-bindgen-cli` `=0.2.128` (CI installs with `cargo binstall`).
- `cross` at `a9301e91f72bba3850460512685f6b16062015ff` for non-native
  targets; native x86_64-linux-gnu uses `cargo build`.
- `cargo build --locked --release`; `npm ci`; `npm run build`; move `dist` to
  `static`; the server binary is `web-server`.

## Server (Rust) build

From the MWS workspace root:

```
cargo build --locked --release --target x86_64-unknown-linux-gnu
# or, for the CI cross matrix:
cross build --locked --release --target <target>
```

The CI matrix builds x86_64-unknown-linux-gnu, x86_64-unknown-linux-musl,
x86_64-pc-windows-gnu, aarch64-unknown-linux-gnu,
aarch64-unknown-linux-musl, aarch64-apple-darwin, and
x86_64-apple-darwin. The artifact is `web-server` (plus `.exe` on Windows).

## Frontend / bindings build

```
npm ci
npm run build
mv dist static
```

`package-lock.json` is lockfileVersion 3 with 167 packages (165 dev / 1 prod
non-dev; `@ubjs/core` 0.31.0-6 is the production dependency; 166 entries with
integrity). `npm ci` uses the lockfile; `npm run build` produces `dist`, which
CI moves to `static`. The bindings use `wasm-bindgen = "=0.2.128"` and the
`web` feature; the wasm32/Rust 1.100.0 toolchain is required.

## MCR server/frontend graphs

- Server graph: `moonlight-common` rev `990f6005548300715b5b947c83ce6ea20498a1ee`
  (tokio/rustcrypto/webrtc/serde).
- Frontend graph: MCR rev `23bbe19d3bb760a5c659bfc9e0db16747beac878`,
  `bindings/Cargo.toml`, `features: ["web"]`, `Cargo.wasm.toml` manifest patch.
- Lock graph TSVs: `lock-graph-server.tsv` (366 metadata rows / 30 lock-only)
  and `lock-graph-frontend.tsv` (238 metadata rows / 46 lock-only), with
  `lock-graph-summary.txt`. These are extracted package/version/source/
  checksum/license/manifest rows; the monolithic metadata JSON is not published.

## Reproducibility notes

- `SOURCE_DATE_EPOCH`/RUSTFLAGS should be fixed for a bit-for-bit claim; this
  record does not assert one.
- The official release archive is not a source tarball; its ELF is dynamic
  PIE (BuildID `49ced3a40629d7f00716fd9a4bb3f7c2e92d0802`), not statically
  linked. The recipe tarball is not a build input and is not downloaded by
  `fetch.sh`.
- No host Node/Rust install is required by this record; use the CI/rootless
  pinned toolchain if a rebuild is attempted.