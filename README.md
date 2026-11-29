<img src="assets/hdiff.png" width="104" height="104" align="right" alt="">

# hdiff

**Desktop diff and merge for macOS and Linux.**

Compare text, images, and folders, browse Git changesets and file history, and resolve three-way merge conflicts. hdiff is free and open source. Its native SwiftUI and AppKit interface on macOS and GTK interface on Linux share a Rust engine.

The macOS release is tested on Apple Silicon. The GTK app is tested on Zorin OS 18.1 with Wayland and X11.

## Build from source

Install GNU Make and stable Rust with `rustfmt`. Git workflows require `git` on your PATH.

```sh
make          # Build a release
make run      # Build and launch
make help     # List all targets
```

Run these commands from the repository root. Release output is `target/macos/hdiff.app` on macOS and `target/release/hdiff` on Linux. Use `make debug` for a debug build. On macOS, both profiles write to the same bundle path. Repeat builds reuse Swift outputs and the verified local bundle when their inputs match.

### macOS

The Swift package targets macOS 14 or newer. Install Xcode or the Xcode Command Line Tools with the macOS SDK. The native test suite uses Swift Testing and requires a Swift 6 toolchain.

```sh
make check
make test
make release
open target/macos/hdiff.app
```

### Linux

Install a Linux Swift toolchain and development packages for GTK 4.14 or newer. The build was tested on x86-64 with Swift 6.4.3, Rust 1.92.0, and GTK 4.14.5. If Swift is outside your PATH, pass `SWIFT=/path/to/swift` to Make.

```sh
sudo apt install build-essential clang git libgtk-4-dev pkg-config
make check
make test
make release
target/release/hdiff --help
```

Launch hdiff from a Wayland or X11 desktop session. GTK provides the file and folder pickers.

```sh
target/release/hdiff
target/release/hdiff old.txt new.txt
target/release/hdiff before.png after.png
target/release/hdiff before/ after/
target/release/hdiff --merge base.txt ours.txt theirs.txt --output merged.txt
```

For Git changes and file history, open the local repository in Git mode. The default compares `HEAD` with the working tree. In merge mode, resolve each conflict, then save the merged text. With `--output` the process exits with status 1 if the window closes before a successful save to that path.

Install `libheif1` and `libheif-plugin-libde265` for HEIC, and `libheif-plugin-aomdec` for AVIF. Image comparisons and gain-map decoding use `liblcms2-2` for supported embedded ICC profiles. With these libraries installed, run `make test RUST_TEST_ARGS=--include-ignored` to include the optional image codec tests. The [Linux guide](linux/README.md) covers desktop integration, Git difftool, browser and stdin capture, workspace recovery, and native HDR display requirements.

## Develop

The Rust engine serves both native frontends through a C interface. The root Makefile selects the frontend for the host OS. The contributor guide maps the source tree and gives the local release checks for both apps. [Contributing to hdiff](CONTRIBUTING.md)

| Command | Action |
| --- | --- |
| `make test` | Run the Rust, shared Swift, and host frontend test suites. |
| `make check` | Check Rust formatting, compilation, and build and launcher script syntax. Linux also builds the GTK app and runs a command-line smoke test. |
| `make smoke-linux` | Run the GTK workflow suite under Xvfb on Linux. |
| `make fmt` | Format Rust code. |
| `make clean` | Remove build caches. On macOS, keep the packaged app. |
| `make rebuild` | Clear build caches and build a release. |
| `make verify` | Verify the packaged app signature on macOS. |

## macOS integrations

The bundle includes `hdiffctl` and a menu-bar companion. Run `target/macos/hdiff.app/Contents/MacOS/hdiffctl --help` for file comparison, merge, and changeset commands. Settings → Integration provides Git and Mercurial configuration. Full Xcode enables Shortcuts metadata.

Local bundles use ad hoc signing by default. The build script accepts signing, App Group, version, and update feed settings for release packaging. [macOS build script](macos/build.sh)

## License

hdiff is licensed under the GNU General Public License, version 3 only (`GPL-3.0-only`). [LICENCE.md](LICENCE.md)
