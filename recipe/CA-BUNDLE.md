# Canonical CA bundle for the clean build (no host trust store)

`build-production.sh` no longer defaults to the host
`/etc/ssl/certs/ca-certificates.crt`. It uses `ca-certificates-canonical.crt`,
generated only from the signed Debian `ca-certificates` package.

## Source / generation

- Signed binary: `ca-certificates_20250419+deb13u1_all.deb`
  - pool: `debian/20261231T000000Z/pool/main/c/ca-certificates/`
  - SHA256: `c10585ac22c7f617a73d394eea29ba71d0356f350ae973b19043d1b017f80f54`
  - size: 160,720 B
- Canonical bundle: `/usr/share/ca-certificates/mozilla/*.crt` from that .deb,
  sorted and concatenated; 148 certificates.
- Canonical bundle SHA256:
  `e9c7b63ee2623386e9b0a3ee32f499d01a8ea23dc83b8383ddff9f8e749543b7`
  (222,073 B).
- `fetch-ca-certificates.sh OUT.crt` re-downloads the .deb, verifies the
  ledger SHA, extracts only the mozilla public CAs, asserts 148 certs and the
  canonical SHA. It does not use the host bundle, local/enterprise CAs, or key
  material; no certificate bodies are printed.

## Use / verification

- The build copies this canonical bundle to `/etc/ssl/certs/ca-certificates.crt`
  and uses it for the initial signed snapshot `apt-get update`/install. The
  signed ca-certificates package in the same delta also installs/regenerates
  the official Debian bundle from the same mozilla CAs.
- `BUILD-RECORD.txt` records the .deb SHA, bundle SHA/count, and the build ID.
  The image hygiene scan checks the CA source/classification and confirms no
  host trust bundle/raw host path is copied. The final image's CA bundle is
  the Debian package-official bundle (same mozilla set), not the host trust
  store.
- This is public CA material only; private/internal CA names or certificate
  bodies are not included in the closure/repo.