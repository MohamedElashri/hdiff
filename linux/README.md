# hdiff on Linux

hdiff uses GTK 4 and SwiftCrossUI with the shared Rust diff engine.

## Run

Released builds target x86-64 and use GTK 4.14 or newer, Python 3, and a Wayland or X11 session. The curl installer adds a user-local app and launcher. [Installation and package downloads](../README.md#install)

Optional libraries add HEIC and AVIF decoding, ICC color conversion, and PDF previews. Install the Ubuntu 24.04 packages below.

```sh
sudo apt install libheif1 libheif-plugin-libde265 libheif-plugin-aomdec liblcms2-2 libpoppler-glib8t64
```

Use `GDK_BACKEND=x11 hdiff` to select X11 when an X server is available.

## Desktop integration

Create a launcher with `hdelta install-desktop`. Add a **Compare with hdiff** action with `hdelta install-file-manager nautilus`. Use `nemo`, `dolphin`, `thunar`, or `all` for other integrations. From a built checkout, invoke these commands with `./linux/hdelta`.

Use `hdelta --help` for tray companion, browser capture, and automation commands.

## Command line

```sh
hdelta --diff before.txt after.txt
hdelta --merge base.txt ours.txt theirs.txt --output merged.txt
hdiff --check before.txt after.txt
```

`--check` prints a comparison summary without opening a window. With `hdelta` on PATH, configure Git tools inside the repository where you want to use them.

```sh
git config difftool.hdiff.cmd 'hdelta --git-difftool --relative-path "$MERGED" -- "$LOCAL" "$REMOTE"'
git config mergetool.hdiff.cmd 'hdelta git-merge "$BASE" "$LOCAL" "$REMOTE" "$MERGED"'
git config mergetool.hdiff.trustExitCode true
git difftool --tool=hdiff --no-prompt
git mergetool --tool=hdiff
```

## Build and test

Install Swift 6, stable Rust with `rustfmt`, GNU Make, Git, and a C toolchain. On Ubuntu 24.04, install the build dependencies and run the commands below from the repository root.

```sh
sudo apt install build-essential clang libgtk-4-dev libcurl4-openssl-dev libxml2-dev pkg-config
make check test
make release
./target/release/hdiff
```

## Desktop smoke tests

Install the build dependencies and optional image libraries above, then add the Xvfb test tools. Run from the repository root.

```sh
sudo apt install python3 xvfb xauth openbox wmctrl xdotool dbus-daemon
make smoke-linux
```

Use `./tests/linux-smoke.sh target/release/hdiff` to test an existing release build under X11.

The suite uses disposable files and app state to exercise merge save and recovery, Git index changes,
recent comparisons, patch export, reviewed folder clones, HDR inspection, Files Info, settings, and About.
