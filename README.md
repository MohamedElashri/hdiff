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
| Linux AppImage | Run `chmod +x hdiff-linux-x86_64.AppImage`, then run `./hdiff-linux-x86_64.AppImage`. The AppImage also accepts `hdelta` arguments. |
| Linux DEB | On Ubuntu 24.04 or compatible systems, run `sudo apt install ./hdiff-linux-x86_64.deb`. |
| Linux RPM | On Fedora or compatible systems, run `sudo dnf install ./hdiff-linux-x86_64.rpm`. |
| Linux portable tarball | Extract `hdiff-linux-x86_64.tar.gz` into a new directory and run `./hdiff` or `./hdelta` from there. |

The macOS DMG and the ZIP used by the curl installer both contain an ad hoc-signed app. Linux binaries are built on Ubuntu 24.04. The AppImage and portable archive use your system’s GTK and Python, and their update checker uses curl. The AppImage can run without FUSE using `--appimage-extract-and-run`. Optional Linux runtime packages for PDF preview, HEIC, AVIF, and ICC color conversion are listed in the Linux guide. [Linux runtime dependencies](linux/README.md#run)

For manual downloads, place the package and its `.sha256` file in the same directory. For example, verify the DMG with `shasum -a 256 -c hdiff-macos-arm64.dmg.sha256` or the AppImage with `sha256sum -c hdiff-linux-x86_64.AppImage.sha256`. The release also includes `SHA256SUMS` with all package hashes.

### Update from hdiff

Open **hdiff → About hdiff** on macOS or **Help → About hdiff** on Linux, then choose **Check for Updates**. hdiff checks the latest stable GitHub release and verifies the SHA-256 checksum of the matching download.

On macOS, open the verified disk image and replace your current app. On Linux, About shows the installation method. Curl installations can update in place and keep their existing prefix. DEB and RPM updates open in your desktop’s software installer. For AppImage and portable archives, About opens the verified download in your file manager.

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

On macOS, open **Settings → Integration** to configure Git or Mercurial. For Linux desktop integration, Git difftool, and headless checks, see the [Linux guide](linux/README.md).

## Build from source

Install GNU Make, Git, and stable Rust with `rustfmt`. On macOS, use Xcode with Swift 6 to build and run the full test suite. On Linux, install Swift 6 and the compiler, GTK 4.14 development headers, and `pkg-config` described in the [Linux build guide](linux/README.md#run).

```sh
git clone https://github.com/MohamedElashri/hdiff.git
cd hdiff
make check test
make release
```

Open `target/macos/hdiff.app` on macOS or run `target/release/hdiff` on Linux. Source layout and additional checks are documented in [AGENTS.md](AGENTS.md).

[CI](.github/workflows/ci.yml) runs the debug checks and tests on pull requests and pushes to `main`. Run the release workflow manually to build and verify the packages without publishing. Pushing a `vMAJOR.MINOR.PATCH` tag publishes all packages and their SHA-256 checksums after verification passes. [Release workflow](.github/workflows/release.yml)

## Licence

GNU General Public License, version 3 only (`GPL-3.0-only`). [LICENCE.md](LICENCE.md)
