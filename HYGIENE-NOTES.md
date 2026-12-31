# Hygiene addendum — existing saved OCI, no re-save

This addendum closes the small remaining hygiene items from review
this review/C using the already-saved new main OCI archive
`oci/main-ca.oci.tar`
(SHA `71893f65…beb7`, 464,280,576 B). No new image/archive was saved and no
full re-scan/rebuild was run.

## 1. Generic PKCS#8 / ENCRYPTED / OPENSSH key-block scan (existing archive)

Scanned every layer member ≤64 MiB for PEM headers, counting occurrences and
paths only (no key bodies):

| Header | Count | Path(s) |
|---|---:|---|
| `BEGIN PRIVATE KEY` (generic PKCS#8) | 5 | `usr/lib/x86_64-linux-gnu/libgnutls.so.30.40.3` |
| `BEGIN ENCRYPTED PRIVATE KEY` | 1 | `usr/lib/x86_64-linux-gnu/libgio-2.0.so.0.8400.4` |
| `BEGIN OPENSSH PRIVATE KEY` | 1 | `usr/lib/x86_64-linux-gnu/libssh2.so.1.0.1` |
| `BEGIN RSA/EC/DSA PRIVATE KEY` | 1/5/1 | `libgnutls.so.30.40.3` |
| PGP private-key magic in `mime.magic`/`mime.cache`/`freedesktop.org.xml` | 1 each | format strings, false positives |

libgnutls total = 12 PEM occurrences (5 PKCS#8 + 1 RSA + 5 EC + 1 DSA), matching
the prior 12/12 official `lib/crypto-selftests-pk.c` gate (the 5 generic PKCS#8
blocks were previously outside the scanner regex; now captured). No
`tmp_state`/`cloud_credential`/real key body was found.

### libssh2 (official deb extracted and verified)

- Official `libssh2-1t64_1.11.1-1+deb13u2_amd64.deb` SHA
  `dbb1024c192d4d292b7cfa902b96076cfe81b56a5eed4fb28da36e8bf543e49a`
  (matches the review-pinned SHA; snapshot main path
  `debian/20260905T205002Z/pool/main/libs/libssh2/...`).
- Extracted `libssh2.so.1.0.1` SHA
  `bea384b0ed8797abdba6cb31b2de38ae2a6ad38d5a1cc13fb3704863bcbb15ca`
  — byte-identical to the image's `/usr/lib/x86_64-linux-gnu/libssh2.so.1.0.1`.
- The single `BEGIN OPENSSH PRIVATE KEY` block has **5 NUL bytes** between the
  markers and no base64/key data: a parser marker/placeholder, not a real key.
  **Closed** (not a key; no key body).

### libgio (official deb not resolvable — UNC)

- The review-pinned `libglib2.0-0t64_2.84.4-3~deb13u5_amd64.deb`
  SHA `e2baf92c57d1db1753e5781a61450d9a01e7833c7bd2dfe87776a6811c11ecc2`
  could not be fetched: snapshot binary/version page 404, pool paths under
  `debian`/`debian-security` at 20260905T205002Z and 20261231T000000Z 404,
  `/mr/file/<sha256>` and `/sha256/<sha256>` 404, live `deb.debian.org` 404.
  **UNC** for the official-deb extraction step, with the exact attempted paths/
  SHA recorded.
- Image `/usr/lib/x86_64-linux-gnu/libgio-2.0.so.0.8400.4`
  SHA `ada55aa768da50c23a114736ac39dd8d8c62f77a5519747f99e8836e86a1fd35`/
  2,051,320 B contains the string `-----BEGIN ENCRYPTED PRIVATE KEY-----` as a
  GLib parser/error format string (`No PEM-encoded private key found`,
  `Cannot decrypt PEM-encoded private key`, `../../../gio/gtlscertificate.c`),
  with **no `END ...` and no body**. This is a parser marker, not a key; the
  earlier "test key" label is refined to parser marker. The official-deb
  extraction remains UNC for the reason above; the image-level classification
  is marker/parser (no key material).

## 2. New OCI archive / config / ordered diffIDs / canonical CA

- Index/manifest `sha256:b9dda8e72c9f9c08b0571509b829de170e955769114781330ebcdb8b2eb674c6`;
  config `sha256:6cac654d5e73cec6ad5c0d7854a2901d8bab7a9e81457e1bf63c051575ccc297`
  (= image ID `6cac654d…`); 9 layers; amd64/linux; env only `PATH`.
- Uncompressed layer diffIDs in order match `config.rootfs.diff_ids` 9/9
  (`bef60947…`, `7ce48b8d…`, `51170f78…`, `e67a8b03…`, `ed066fb0…`,
  `d3803cab…`, `2020d681…`, `5f490693…`, `1e1ca886…`).
- Final-rootfs `/etc/ssl/certs/ca-certificates.crt` = `e9c7b63e…`/222,073 B/148
  certs (canonical Debian bundle, not the host trust store); no host path/raw
  trust material in the archive.

## 3. Public-core build-path strings / license-source gate

- The /tmp/opencode, /work, and a build-prefix class in the prebuilt
  public-core/Sunshine binaries are build-path literals in already-public
  upstream/prebuilt sources; no repeated strip/rebuild was performed. The
  corresponding public source/notice range was checked; these are not
  credentials.
- License/source gate is based on the actual `NOTICE`/source ledger and per-file
  license mapping; the header-marker scan is supplementary, not a completion
  basis. No unlicensed binary/source was identified by the heuristic, and the
  gate is not closed on the heuristic alone.

## Limitations

- The libgio official-deb extraction is UNC (snapshot/live 404 for the exact
  pinned filename/SHA); the image-level block is a parser marker. No key body
  was printed. No full image re-save/re-scan/rebuild was run for this addendum.