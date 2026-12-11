# Development snapshot — 11 December 2026

This source snapshot includes the pending native window manager, Settings and plugin-management work, and the Glance workspace fixes. Nick explicitly requested pushing the current Barbar and Aven repositories. This is a development branch, without a release tag or packaged-binary publication.

## Verification

- `cargo fmt --check` and `cargo clippy --all-targets --locked -- -D warnings` passed.
- Five signing-helper tests passed. The latest app build passed stable-signature verification; its normal installation preserved configuration and all 10 workspaces.
- All 56 focused window-manager/trace tests and the hidden native close-focus regression passed. The unexplained final Glance interaction is still awaiting diagnostic evidence.
- The broader parallel Rust test run passed 107 tests, failed `plugin_manager::tests::registry_roundtrip_preferences_locking_and_disabled_checks` with a transient file-lock error, and skipped three hardware-facing tests. The failed test passed alone. Preserve this parallel-run failure rather than treating an isolated pass as a clean parallel suite.
- The serial broader run passed all 108 selected tests; three hardware-facing tests remained skipped.
- Full visible native rendering, physical device/permission checks, Intel hardware and minimum macOS qualification were not rerun for this source push. Personal Aven was not used for tests.

## Publication checks and provenance

The source scan found no credential candidates, executable payloads or merge markers. Generated builds and local runtime/configuration data are ignored. Cargo metadata reports dependency licenses as MIT, Apache-2.0, Unlicense and their documented Unicode/LLVM combinations; no missing license field was found. The AeroSpace-derived window-rule material retains its MIT notice in `licenses/AeroSpace.txt`. SF Symbols are requested through platform APIs; no Nerd Font or Apple font files are bundled.

The Glance corrections derive from Nick's behavioral reports, Barbar's own source and public macOS APIs, with regression/provenance notes in `window-manager.md`. No proprietary binary implementation research was used. Existing app artwork's origin was not independently re-established during this push; no new artwork or trademark clearance is claimed. This check is a source inventory, not legal or release clearance.

Local check receipts are retained in the Aven checkout under `.local/publish-2026-12-11/`; current focus receipts are under `.local/macos-glance-focus-trace/`.
