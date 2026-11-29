# hdiff on macOS

hdiff uses SwiftUI and AppKit with the shared Rust diff engine.

## Run

Released builds support Apple Silicon Macs running macOS 14 or newer. Open `hdiff.app` from Applications after installing it. The curl installer uses `~/Applications`. [Installation, DMG downloads, and Gatekeeper](../README.md#install)

## Desktop integration

Open **Settings → Integration** to copy Git or Mercurial configuration, find the bundled CLI, or launch the menu bar companion. In Finder, select files and choose **Services → Compare Files in hdiff**. In Shortcuts, use hdiff’s **Compare Clipboard** action.

## Command line

The examples below assume `hdelta` is on your PATH. The curl installer puts it in `~/.local/bin`. For a DMG install, use the bundled command at `/Applications/hdiff.app/Contents/MacOS/hdelta` or find it with **Copy Command Path** in **Settings → Integration**.

```sh
hdelta --diff before.txt after.txt
hdelta --merge --base base.txt --output merged.txt ours.txt theirs.txt
hdelta --help
```

To use the Git configuration copied from Settings, apply it inside the repository where you want to use hdiff.

```sh
git difftool --tool=hdiff --no-prompt
git mergetool --tool=hdiff
```

## Build and test

Install Xcode with Swift 6, stable Rust with `rustfmt`, GNU Make, and Git. Run from the repository root.

```sh
make check test
make release verify
open target/macos/hdiff.app
```

Use `make test-macos` to run just the native macOS test suite.
