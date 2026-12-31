# Debian snapshot 20261231 source/version table — 8246530660

`snapshot/snapshot-20261231-source-table.tsv` contains **289/289** unique
source/version pairs from the two image ledgers (55 MWS pairs are within the
main 289). 0 missing source stanzas and 0 missing binary indexes. The table
records the signed-index SHA256/size, source directory, `Checksums-Sha256`
(.dsc/orig/debian tarballs), and each binary `.deb` filename/SHA256 with its
index/verification flag.

## Index verification (snapshot 20261231T000000Z)

| suite/repo | component | InRelease SHA256 | Packages.xz InRelease → actual | verified | Sources.xz InRelease → actual | verified |
|---|---|---|---|---|---|---|
| debian/trixie | main | `bfacad4ca61899ce20d4a0d439f29339f66541561b67506364efb88e27dee870` | `be3d7d96…7412` / 9,679,304 → same | yes | `b449439c…e06c` / 10,538,456 → same | yes |
| debian/trixie-updates | main | `d5460846…2cf666` | `eea860c5…1978a` / 1,108 → same | yes | `81007778…0bdf50` / 1,400 → same | yes |
| debian-security/trixie-security | main | `32b172a2…86fcc10bf` | by-hash `4c1604d0…77520` / 330,856 → same (normal path `8f480d40…be31d` / 328,116 does **not** match) | yes via by-hash | `2dced865…a185c70a` / 285,004 → same | yes |

The security `Packages.xz` at the timestamp path does not match the InRelease
entry (hash/size). The ledger resolves this with the signed by-hash path
`.../trixie-security/main/binary-amd64/by-hash/SHA256/4c1604d0…77520`
(330,856 B, SHA `4c1604d0…`); the security i386 normal path `dc5a4302…` /
280,456 and security Sources `2dced865…` / 285,004 also match their InRelease
entries. All three InRelease files pass `gpgv` with the Debian archive keyring
(see `public-recipe/APT-VERIFICATION.md`). The exact binary ledger below has
**510/510 verified rows and 0 unverified rows**; the earlier 32
`binary_index_verified=false` flags were a pre-by-hash source-index view and
are superseded by the by-hash/ledger resolution, not 32 unsigned installed
packages.

## Coverage / flags

- 289 source/version pairs, 289 source stanzas, 0 missing.
- 34 rows use the security source index (security/updates versions). These
  correspond to **8 source versions** (`dbus`, `ffmpeg`, `glibc`, `krb5`,
  `libzstd`, `openssl`, `samba`, `shadow`) but 34 source rows/stanzas because
  a version can have multiple source entries/binaries. The earlier aggregate
  had 32 `binary_index_verified=false` flags from the pre-by-hash security
  Packages.xz mismatch; those flags are a source-index view, not 32 distinct
  unsigned installed packages.
- The exact **binary ledger** supersedes the aggregate `binary_debs` list:
  `snapshot/snapshot-20261231-binary-ledger.tsv` has **510 data rows**
  (main 432 + MWS 78), 0 unmatched, 0 fallbacks, all
  `exact-package-version-arch`, and all 510 `index_verified=true`.
  Indexes: main-amd64 476, security-amd64-byhash 30, main-i386 3,
  security-i386 1. The four i386 rows are exact:
  `gcc-14-base:i386`, `libc6:i386` 2.41-12+deb13u6 (security i386),
  `libgcc-s1:i386`, `libstdc++6:i386`.
- The security amd64 index mismatch is resolved by the by-hash path
  `.../trixie-security/main/binary-amd64/by-hash/SHA256/4c1604d0…77520`
  (330,856 B, SHA `4c1604d0…`), and the security i386 index is
  `dc5a4302…/280456`; both match their InRelease entries. The 30 security
  binaries in the ledger are therefore verified, not unsigned. The 1744-entry
  aggregate is not the clean distribution ledger.

## Binary ledger (510/510 exact)

- `snapshot/snapshot-20261231-binary-ledger.tsv` / `binary-ledger-summary.json`:
  510 rows, 0 unmatched, 510 verified, all exact Package/Version/Architecture.
- This is the exact 432+78 binary ledger; the 289-row source table remains
  the source/version coverage. Do not use the 1744 aggregated binary entries
  as the clean distribution ledger.

## Fetch/provisioning and recipe

- Fetch each `.dsc`/tarball by the table's pool path and verify the recorded
  SHA256; the binary `.deb` by its `Filename`/SHA256. InRelease/index SHA256
  above bind the metadata.
- `public-recipe/snapshot.sources` uses the three signed snapshot repos with
  `check-valid-until=no` only for the old snapshot Release timestamp; APT
  signature verification remains enabled. `packages-main.lock` (432 pins) and
  `packages-mws.lock` (78 pins) were regenerated from the 510-row binary
  ledger so `Architecture: all` packages use `:all` (44 main + 9 MWS); the
  previous locks had those rows as `:amd64`. The MWS lock remains an exact
  subset of main (0 MWS-only rows). Rootless full simulation with the
  corrected locks: 510 specs → 354 `Inst` + 78 already-newest = 432 unique
  specs, `simulate_rc=0` (see `public-recipe/APT-VERIFICATION.md`).
- The recipe files are not yet built into a production image, but the exact
  locks are validated by rootless apt simulation: 510 lock rows (432 unique
  package=version specs; 78 MWS rows are exact duplicates of main) resolve
  with `simulate_rc=0` (354 `Inst` + 78 already-newest), including i386/amd64
  and the security versions. The next build must compare the resulting 432/510
  package set (base manifest/config separate) and diff against the ledger; the
  old 03-day range success is not retested.
- The 8 security source versions (`dbus`, `ffmpeg`, `glibc`, `krb5`,
  `libzstd`, `openssl`, `samba`, `shadow`) are the security-index scope. The
  32 pre-by-hash flags are resolved by the signed by-hash amd64 index and the
  510/510 ledger; there is no unresolved source/index row. The remaining build
  blocker is the actual production build/strip, not an unresolved row.