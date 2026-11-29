# Contributing to hdiff

## Where to work

| Area | Source |
| --- | --- |
| Text diff and three-way merge algorithms | [`src/text_diff.rs`](src/text_diff.rs) |
| File sources, safe writes, staged text edits, folder operations, and Git | [`src/files/`](src/files/) |
| Image decoding, color conversion, and compositing | [`src/images/`](src/images/) |
| C entry points and JSON request dispatch | [`src/bridge.rs`](src/bridge.rs), [`include/hdiff_core.h`](include/hdiff_core.h) |
| JSON handlers for text, image, folder, Git, and merge workflows | [`src/bridge/`](src/bridge/) |
| Foundation text filters used by both apps | [`shared-swift/`](shared-swift/) |
| macOS SwiftUI and AppKit frontend, command-line tool, and companion | [`macos/`](macos/) |
| Linux SwiftCrossUI and GTK frontend, launcher, and desktop integrations | [`linux/`](linux/) |

Both frontend targets group code under `Workspace`, `Intake`, `Text`, `Images`, `Folders`, `Git`, `Merge`, `Platform`, and `Welcome`. Start in `Workspace` for tab behavior, window state, and recovery. Start in `Intake` for paste, drops, and the file shelf. On Linux, `WorkspaceIntake` handles external requests, `WorkspaceTabOrder` holds selection rules, `WorkspaceWindowGuard` connects GTK lifecycle and focus, and `WorkspaceTabContent` wires each tab to its editor.

Use the macOS app as the reference for Linux workflow behavior. Keep native rendering, image surfaces, accessibility, window handling, and desktop integration in their frontend. Use fixtures to establish common behavior before sharing code. The Rust engine already owns file and Git operations, text diff and merge, and image processing. Both apps use Foundation for saved regex filters to preserve matching and replacement semantics. The image registration adapters still take samples from their respective native image representations.

When changing a bridge operation, check its consumers in both frontend targets. Test response fields, default values, and errors through the C entry point. Existing clients rely on whether a field is omitted or explicitly `null`. When changing workspace recovery or settings, exercise data saved by the previous version.

## Checks

Install the build prerequisites for your host and start with `make check test`. [Build instructions](README.md#build-from-source)

| Command | Coverage |
| --- | --- |
| `make test-rust` | Engine algorithms, filesystem and Git operations, and the JSON bridge contract |
| `make test-shared` | Shared text filters, including regex captures, Unicode, and line endings |
| `make test-macos` | Native macOS Swift suite on a Mac |
| `make test-linux` | Linux workspace grouping, URL intake, and tab selection without a display |
| `make smoke-linux` | Linux GTK workflows under an isolated X11 session |

The Linux desktop suite checks exact CRLF merge output, failed merge writes, staged Git text edit recovery, merge-parent selection, and HDR pixel inspection. It creates disposable files, Git history, and separate XDG home directories. It uses Python 3, Xvfb with `xauth`, Openbox, `wmctrl`, `xdotool`, a D-Bus session, and the GTK development headers. On Ubuntu 24.04 and Zorin OS 18.1, the extra packages are `python3 xvfb xauth openbox wmctrl xdotool dbus-daemon`. Install the optional AVIF and color profile libraries for the HDR test. Use `./tests/linux-smoke.sh target/release/hdiff` to test a release binary in the same suite. [Linux codec packages](linux/README.md#run)

Prefer small changes with fixtures in the suite closest to the behavior. Keep layout and shortcut changes in the frontend and exercise them on a desktop. Put exact output, failed saves, and repository state checks in the engine suite when possible.

## Local release verification

1. Run `make check test release` on each host. On Linux with the optional codecs installed, run `make test RUST_TEST_ARGS=--include-ignored` and the GTK smoke suite against the release binary.
2. On Linux, run `target/release/hdiff --help` and launch the app on the desktop backend you intend to support. Open one text, image, and folder comparison, review a Git changeset and file history, and save a merge to a scratch file.
3. On macOS, run `make verify`, open `target/macos/hdiff.app`, and check the same workflows. Confirm that the bundled `hdiffctl --help` works and that requested macOS integrations are present in the built bundle.
4. Record the tested OS, architecture, desktop or SDK, and any hardware-dependent checks that need a separate machine.
