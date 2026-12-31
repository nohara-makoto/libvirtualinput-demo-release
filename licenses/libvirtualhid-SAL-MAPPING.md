# libvirtualhid bef56cea + P13a — SAL/MIT/HIDMaestro file mapping (actual files)

Source: `LICENSES/license-map.md` in the build tree, explicit
`SPDX-License-Identifier: LicenseRef-LizardByte-SAL-1.0` headers, and the
license-map path rules. This is a mapping/verification record, not a legal
approval; distributability is not assumed.

## SAL 1.0 (`LicenseRef-LizardByte-SAL-1.0`)

By license-map path rules:

- `src/platform/windows/driver/**` (8 files):
  `CMakeLists.txt`, `libvirtualhid.inf.in`, `libvirtualhid_driver_setup.cpp`,
  `libvirtualhid_umdf.cpp`, `libvirtualhid_xbox360_umdf.cpp`,
  `rotating_trace_log.cpp`, `rotating_trace_log.hpp`, `unique_win32_handle.hpp`.
- `src/platform/windows/broker/**` (5 files):
  `CMakeLists.txt`, `broker_request_validation.hpp`,
  `libvirtualhid_broker.cpp`, `xbox_360_software_device.cpp`,
  `xbox_360_software_device.hpp`.
- `src/platform/macos/broker/**` (9 files): `CMakeLists.txt`, `Info.plist`,
  `entitlements.plist`, `io.hpp`, `libvirtualhid_macos_broker.cpp`,
  `license_cli.cpp`, `license_manager.hpp`, `license_manager.mm`,
  `protocol.hpp`.
- `src/platform/windows/shared/lvh_windows_broker_config.hpp`
- `src/platform/windows/shared/lvh_windows_github_actions_evaluation.hpp`
- Generated Windows driver package artifacts, including the MSI (not in the
  source tree).
- Generated macOS broker bundles/DMGs (not in the source tree).

By explicit SAL header (grep over `src/`), 24 files:
the macOS broker 6 files (`io.hpp`, `libvirtualhid_macos_broker.cpp`,
`license_cli.cpp`, `license_manager.hpp`, `license_manager.mm`,
`protocol.hpp`), the Windows broker 4 files
(`broker_request_validation.hpp`, `libvirtualhid_broker.cpp`,
`xbox_360_software_device.cpp`, `xbox_360_software_device.hpp`), the Windows
driver 7 files (all except `CMakeLists.txt`), and
`src/platform/shared/lvh_broker_license_policy.hpp` plus
`src/platform/windows/shared/{keyboard_protocol,mouse_protocol,
vhf_input_report_queue,vhf_report_response}.hpp`.

Flag / ambiguity: `lvh_broker_license_policy.hpp` and the four
`windows/shared/*_protocol*.hpp`/`vhf_*.hpp` files carry the SAL header but
are not explicitly named in `license-map.md` (which names only the Windows
broker entitlement/evaluation headers). Owner/legal clarification is required
for these; do not assume they are distributable under MIT.

## HIDMaestro

`src/platform/windows/shared/generic_pid_protocol.hpp` — the
`MinimumViablePidFfbBlock` descriptor bytes used by the Windows library
backend/UMDF driver/packaged tools carry the HIDMaestro MIT notice
(`LICENSES/HIDMaestro-MIT.md`), per license-map. The file itself has no
SPDX SAL/MIT line matched by the grep; use the license-map notice.

## MIT

Cross-platform library source, public headers, non-driver backends, examples,
tests, build scripts, and documentation unless listed above. This includes
`src/core/profiles.cpp` (the `LizardByte` strings are manufacturer data, not a
license) and all files outside the SAL/HIDMaestro paths.

## Demo relevance / status

The Linux demo uses the cross-platform/MIT path; the Windows/macOS SAL
components are not used by the Linux demo, but the SAL texts are included in
the bundle. Formal distribution/legal approval remains with the owner; no
distributability is assumed. The bundle includes the SAL/MIT/HIDMaestro texts
and this mapping.