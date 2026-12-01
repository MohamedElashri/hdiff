# hdiff

**A native diff and merge app for macOS and Linux.**

Compare text, images, and folders, inspect Git changes and file history, and resolve three-way merges in one workspace. hdiff uses SwiftUI and AppKit on macOS and GTK on Linux, with a shared Rust comparison engine.

![The full hdiff workspace reviewing eight changes to a TypeScript tile cache, with the File Shelf and Change List open](docs/screenshots/workspace.jpg)

## Install

Run this as your regular user. The installer downloads the latest release for your platform and verifies its SHA-256 checksum before installing. Linux uses the portable archive and installs entirely under `~/.local`, with a launcher in your application menu. Run the same command to update.

```sh
curl -fsSL https://raw.githubusercontent.com/MohamedElashri/hdiff/main/install.sh | sh
```

| Platform | Requirements | Launch |
| --- | --- | --- |
| macOS | Apple Silicon, macOS 14 or newer | Open `~/Applications/hdiff.app` in Finder |
| Linux | x86-64, GTK 4.14 or newer, Python 3, Wayland or X11 | Open **hdiff** from the application menu or run `hdiff` |

The installer places `hdelta` in `~/.local/bin` on both platforms. Linux also gets the `hdiff` command in that directory. If needed, add it to your shell’s `PATH`.

```sh
export PATH="$HOME/.local/bin:$PATH"
hdelta --help
hdelta --diff before.txt after.txt
```

### Download a package

Every package includes the app and the `hdelta` CLI. Download the format for your system from the latest release. [GitHub releases](https://github.com/MohamedElashri/hdiff/releases/latest)

| Package | Install or run |
| --- | --- |
| macOS DMG | Open the disk image and drag **hdiff** to **Applications**. |
| Linux AppImage | Run `chmod +x hdiff-linux-x86_64.AppImage`, then run `./hdiff-linux-x86_64.AppImage`. Use `--appimage-extract-and-run` if FUSE is unavailable. |
| Linux DEB | On Ubuntu 24.04 or compatible systems, run `sudo apt install ./hdiff-linux-x86_64.deb`. |
| Linux RPM | On Fedora or compatible systems, run `sudo dnf install ./hdiff-linux-x86_64.rpm`. |
| Linux portable tarball | Extract `hdiff-linux-x86_64.tar.gz` into a new directory and run `./hdiff` or `./hdelta` from there. |

Linux packages are built on Ubuntu 24.04 for x86-64. The AppImage and portable tarball use your system’s GTK 4.14 or newer and Python 3. Place the package and its `.sha256` file in the same directory, then run `sha256sum -c FILE.sha256` on Linux or `shasum -a 256 -c FILE.sha256` on macOS. [Linux runtime dependencies](linux/README.md#run)

> **macOS Gatekeeper.** hdiff uses ad hoc signing and ships without an Apple Developer ID signature or notarization. If Gatekeeper blocks hdiff, verify the release checksum first, then run the command for your install location. It clears quarantine from the app bundle and both bundled executables, `hdiff` and `hdelta`. [Apple’s Gatekeeper documentation](https://support.apple.com/en-us/102445)
>
> ```sh
> # DMG installed in Applications
> xattr -dr com.apple.quarantine /Applications/hdiff.app
>
> # Curl installer
> xattr -dr com.apple.quarantine "$HOME/Applications/hdiff.app"
> ```

## What you can do

- **Review and edit text.** Switch among Blocks, Fluid, and Unified layouts. Search, fold unchanged lines, apply text filters, or stage individual changes before saving.
- **Compare images and folders.** Align images, reveal differences, and inspect pixel values. Browse folder changes and stage copies between trees.
- **Work with Git.** Compare commits, the index, and the working tree, browse file history, and review linked worktrees.
- **Resolve merges.** Compare both sides against a base, choose changes, edit the result, and save it to your merge tool’s output path.

<table>
  <tr>
    <td width="50%"><a href="docs/screenshots/image-comparison.jpg"><img src="docs/screenshots/image-comparison.jpg" alt="Two revisions of a coastal relief map with sampled pixel values and an RGBA difference"></a><br><strong>Image comparison</strong></td>
    <td width="50%"><a href="docs/screenshots/three-way-merge.jpg"><img src="docs/screenshots/three-way-merge.jpg" alt="Three-way merge of a gateway configuration with three conflicts highlighted"></a><br><strong>Three-way merge</strong></td>
  </tr>
  <tr>
    <td width="50%"><a href="docs/screenshots/folder-comparison.jpg"><img src="docs/screenshots/folder-comparison.jpg" alt="Two atlas releases with expanded folders and added, removed, and modified files"></a><br><strong>Folder comparison</strong></td>
    <td width="50%"><a href="docs/screenshots/git-changeset.jpg"><img src="docs/screenshots/git-changeset.jpg" alt="Fifteen-file Git changeset with a TypeScript renderer diff selected"></a><br><strong>Git changeset</strong></td>
  </tr>
</table>

For desktop integration and command-line examples, see the [Linux guide](linux/README.md) or the [macOS guide](macos/README.md).

## Build from source

Install Meson 1.3+, Ninja, Git, and stable Rust with `rustfmt`. On macOS, use Xcode with Swift 6. On Linux, install Swift 6 and the compiler and GTK development packages. [Linux build prerequisites](linux/README.md#build-and-test)

```sh
git clone https://github.com/MohamedElashri/hdiff.git
cd hdiff
meson setup build-meson
meson compile -C build-meson
meson test -C build-meson --print-errorlogs
```

Open `build-meson/macos/hdiff.app` on macOS or run `build-meson/release/hdiff` on Linux.
For a Rust-only build, configure with `-Ddesktop=false`. Use `-Dbuildtype=debug` for
a debug desktop build or `meson test -C build-meson --suite rust` to run the engine suite.
Meson puts the Rust and Swift build output in the same build directory. GNU Make still
provides the desktop smoke and release checks. [Source layout and checks](AGENTS.md)

[CI](.github/workflows/ci.yml) runs the debug checks and tests on pull requests and pushes to `main`. Run the release workflow manually to verify the packages. Pushing an annotated `vMAJOR.MINOR.PATCH` tag publishes the verified packages and SHA-256 checksums, using the tag message as release notes. [Release workflow](.github/workflows/release.yml) · [Changelog](CHANGELOG.md)

## Licence

GNU General Public License, version 3 only (`GPL-3.0-only`). [LICENCE.md](LICENCE.md)
