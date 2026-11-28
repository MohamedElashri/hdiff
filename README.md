<img src="assets/hdiff.png" width="104" height="104" align="right" alt="">

# hdiff

**Desktop diff and merge for macOS and Linux.**

Compare text, images, and folders, browse Git changesets and file history, and resolve three-way merge conflicts. hdiff is free and open source. Its native SwiftUI and AppKit interface on macOS and egui interface on Linux share a Rust engine.

The macOS release is tested on Apple Silicon. The Linux frontend is experimental.

The screenshot index maps the macOS interface to its source for the SwiftCrossUI port. [macOS UI reference](docs/ui-reference/README.md)

## Build from source

Install GNU Make and stable Rust with `rustfmt`. On macOS, install the current Xcode Command Line Tools. On Linux, use a Wayland or X11 desktop. Git workflows require `git` on your PATH.

```sh
make          # Build a release
make run      # Build and launch
make help     # List all targets
```

Run these commands from the repository root. Release output is `target/macos/hdiff.app` on macOS and `target/release/hdiff` on Linux. Use `make debug` for a debug build. On macOS, both profiles write to the same bundle path. Repeat builds reuse Swift outputs and the verified local bundle when their inputs match.

## Develop

| Command | Action |
| --- | --- |
| `make test` | Run the Rust suite and, on macOS, the native Swift suite. Use `make -j2 test` to run both in parallel. |
| `make check` | Check Rust formatting and compilation. On macOS, also validate packaging script syntax. |
| `make fmt` | Format Rust code. |
| `make clean` | Remove build caches. On macOS, keep the packaged app. |
| `make rebuild` | Clear build caches and build a release. |
| `make verify` | Verify the packaged app signature on macOS. |

## macOS integrations

The bundle includes `hdiffctl` and a menu-bar companion. Run `target/macos/hdiff.app/Contents/MacOS/hdiffctl --help` for file comparison, merge, and changeset commands. Settings → Integration provides Git and Mercurial configuration. Full Xcode enables Shortcuts metadata.

Local bundles use ad hoc signing by default. The build script accepts signing, App Group, version, and update feed settings for release packaging. [macOS build script](macos/build.sh)

## License

hdiff is licensed under the GNU General Public License, version 3 only (`GPL-3.0-only`). [LICENCE.md](LICENCE.md)
