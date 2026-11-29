# hdiff

## Code boundaries

- **Rust engine.** Use `src/text_diff.rs` for text and merge algorithms, `src/files/` for filesystem and Git
  operations, and `src/images/` for image decoding and compositing.
- **Bridge.** `src/bridge.rs` dispatches requests to `src/bridge/`. Both apps call the C interface in
  `include/hdiff_core.h` from their `Core.swift`.
- **Frontends.** The SwiftUI and AppKit app in `macos/Sources/HDiffMac/` is the reference for Linux layout and
  workflows. The Linux SwiftCrossUI and GTK app is in `linux/Sources/HDiffSharedUI/`, with native GTK helpers
  in `linux/Sources/HDiffGtkSnapshot/`. Start in each app's `Workspace/` for tabs and recovery or `Intake/`
  for the file shelf and pasted input.
- **Entry points.** Linux app arguments live in `HDiffSharedUI.swift`. The CLI lives in `linux/hdelta` and
  `macos/Sources/HDiffCLI/`. The root `Makefile` delegates builds to each platform's `build.sh`.
- **Shared Swift.** `shared-swift/` owns Foundation regex filtering. Keep rendering, keyboard and pointer
  handling, accessibility, and desktop integration in each frontend. Use fixtures to establish equivalent
  behavior before sharing additional logic.

## Compatibility

- Preserve the C ABI and JSON contract, including request defaults, error envelopes, and the distinction
  between omitted and `null` fields. Release each allocated response with `hdiff_release`. Use
  `src/bridge/tests.rs` for contract regressions and check both Swift clients when changing the bridge.
- Preserve existing CLI arguments and exit statuses, workspace recovery, and saved settings. Exercise
  data from an earlier version when changing a persisted format.
- Use disposable files and repositories for write tests. Check exact saved bytes and verify that a failed
  write leaves existing data intact. For Git edits, verify which of the index and working tree changed.

## Verification

Run `make check test` from the repository root for host build checks and automated suites.
Use Make targets for native builds so the platform scripts link the Rust archive.
[Build prerequisites](README.md#build-from-source)

| Change | Focused check |
| --- | --- |
| Rust engine or bridge | `make test-rust` |
| Linux HEIF, AVIF, or color conversion | `make test-rust RUST_TEST_ARGS=--include-ignored` with the [optional image libraries](linux/README.md#run) |
| Shared text filters | `make test-shared` |
| Linux workspace logic | `make test-linux` with GTK build dependencies. It runs without a display. |
| Linux desktop workflows | `make smoke-linux` under Xvfb on X11. Exercise Wayland-specific changes in a Wayland session. |
| macOS native behavior | `make test-macos` on macOS |

Exercise changes to a shared workflow in both apps when the hosts are available. Report which checks ran,
the desktop backend used for GUI checks, and any verification that still needs another host or session.
[Linux smoke-test setup](linux/README.md#desktop-smoke-tests)

For launch or packaging changes, run `make release` and open the resulting app. On Linux, check
`target/release/hdiff --help`. On macOS, run `make verify` and
`target/macos/hdiff.app/Contents/MacOS/hdelta --help`.

## Workflow dependencies

Sanad 0.3.9 manages the inline Action SHAs and `.github/sanad.lock.json`. After editing a pinned `uses:` reference,
run `sanad lock refresh --yes --write` with that version and commit the updated lockfile. Run `sanad check` before
pushing and `sanad upgrade` to preview eligible version changes.

The scheduled workflow reports updates every Monday. To let it open review PRs, configure `SANAD_TOKEN` with
Contents, Workflows, and Pull requests write access limited to this repository.
