# hdiff

**A native diff and merge app for macOS and Linux.**

Compare text, images, and folders, inspect Git changes and file history, and resolve three-way merges in one workspace. hdiff uses SwiftUI and AppKit on macOS and GTK on Linux, with a shared Rust comparison engine.

![The full hdiff workspace showing a side-by-side text diff, File Shelf, and Change List](docs/screenshots/workspace.jpg)

## Install

For a public release, run this as your regular user. The installer selects the package for your platform, downloads it from the latest GitHub release, and verifies its SHA-256 checksum before installing. Run the same command to update. [GitHub releases](https://github.com/MohamedElashri/hdiff/releases)

```sh
curl -fsSL https://raw.githubusercontent.com/MohamedElashri/hdiff/main/install.sh | sh
```

While the repository is private, use [GitHub CLI](https://cli.github.com/) signed in with access to hdiff.

```sh
gh api --hostname github.com -H 'Accept: application/vnd.github.raw+json' \
  'repos/MohamedElashri/hdiff/contents/install.sh?ref=main' | HDIFF_PRIVATE_RELEASE=1 sh
```

| Platform | Requirements | Launch |
| --- | --- | --- |
| macOS | Apple Silicon, macOS 14 or newer | Open `~/Applications/hdiff.app` in Finder |
| Linux | x86-64, GTK 4.14 or newer, Python 3, Wayland or X11. Packages are built on Ubuntu 24.04. | Open **hdiff** from the application menu or run `hdiff` |

The installer places `hdiffctl` in `~/.local/bin` on both platforms. Linux also gets the `hdiff` command in that directory. If needed, add it to your shell’s `PATH`.

```sh
export PATH="$HOME/.local/bin:$PATH"
hdiffctl --help
hdiffctl --diff before.txt after.txt
```

The macOS archive is ad hoc signed. Linux runtime packages for HEIC, AVIF, and ICC color conversion are listed in the [Linux guide](linux/README.md#run).

## What you can do

- **Review and edit text.** Switch among Blocks, Fluid, and Unified layouts. Search, fold unchanged lines, apply text filters, or stage individual changes before saving.
- **Compare images and folders.** Align images, reveal differences, and inspect pixel values. Browse folder changes and stage copies between trees.
- **Work with Git.** Compare commits, the index, and the working tree, browse file history, and review linked worktrees.
- **Resolve merges.** Compare both sides against a base, choose changes, edit the result, and save it to your merge tool’s output path.

<table>
  <tr>
    <td width="50%"><a href="docs/screenshots/image-comparison.jpg"><img src="docs/screenshots/image-comparison.jpg" alt="Two images with the pixel comparison inspector open"></a><br><strong>Image comparison</strong></td>
    <td width="50%"><a href="docs/screenshots/three-way-merge.jpg"><img src="docs/screenshots/three-way-merge.jpg" alt="Three-way merge with A, output, and B panes"></a><br><strong>Three-way merge</strong></td>
  </tr>
  <tr>
    <td width="50%"><a href="docs/screenshots/folder-comparison.jpg"><img src="docs/screenshots/folder-comparison.jpg" alt="Side-by-side folder comparison showing matched and unmatched files"></a><br><strong>Folder comparison</strong></td>
    <td width="50%"><a href="docs/screenshots/git-changeset.jpg"><img src="docs/screenshots/git-changeset.jpg" alt="Git changeset with a file list and text diff"></a><br><strong>Git changeset</strong></td>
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

Pushing a `vMAJOR.MINOR.PATCH` tag triggers the [GitHub Actions release workflow](.github/workflows/release.yml). It builds and tests both platforms before publishing their archives and checksums together.

## Licence

GNU General Public License, version 3 only (`GPL-3.0-only`). [LICENCE.md](LICENCE.md)
