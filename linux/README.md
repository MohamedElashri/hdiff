# hdiff on Linux

The Linux app uses SwiftCrossUI 0.11.0 with GTK 4.14 or newer. The shipping [macOS app](../macos/Sources/HDiffMac) is the reference for the layout and behavior.

The app uses the same Rust bridge as the Mac app. The [GTK adapter](Sources/HDiffSharedUI/Platform/PlatformViews.swift) supplies native file picking, selectable text with inline highlights, and scroll positioning.

## Run

Use a Swift toolchain, stable Rust, and a C toolchain. The build was tested on Zorin OS 18.1 with Swift 6.4.3 and GTK 4.14.5. On Ubuntu 24.04 or Zorin OS 18.1, install the GTK headers and compiler tools if needed.

```sh
sudo apt install build-essential clang libgtk-4-dev pkg-config
```

Run from the repository root. Use `make SWIFT=/path/to/swift` if Swift is outside your PATH. Install Git for repository comparisons. Folder clones use GNU `cp` from `coreutils` and require a destination filesystem that supports atomic directory exchange.

Use GTK and its dependencies from the same installation. If Homebrew is also on your PATH, put the distribution's `pkg-config` first when building against the distribution's GTK packages.

For HEIC and AVIF decoding and ICC color conversion, install the optional runtime packages. ICC conversion requires `liblcms2-2`.

```sh
sudo apt install libheif1 libheif-plugin-libde265 libheif-plugin-aomdec liblcms2-2
```

```sh
make release
target/release/hdiff
target/release/hdiff --welcome
target/release/hdiff before.txt after.txt
target/release/hdiff before.png after.png
target/release/hdiff before/ after/
target/release/hdiff --text "old text" "new text"
printf '%s\n' "generated text" | target/release/hdiff --stdin expected.txt
target/release/hdiff --git /path/to/repository
target/release/hdiff --history /path/to/repository/file.txt
target/release/hdiff --commit COMMIT_HASH /path/to/repository
target/release/hdiff --changeset "Review" before-a.txt after-a.txt before-b.txt after-b.txt
target/release/hdiff --merge base.txt ours.txt theirs.txt --output merged.txt
target/release/hdiff --merge-no-base ours.png theirs.png --output chosen.png
target/release/hdiff --check before.txt after.txt
```

On first launch, hdiff opens the release-notes example. Use the folder icon in the top toolbar or the **New** menu to add a comparison or paste text. **File → Open Recent** takes you to the recent comparisons. Switch tabs to return to an open comparison. The appearance control in the toolbar applies across workspaces.

The Welcome screen has a guided tour with runnable text, image, folder, Git, file-history, and merge examples. **Recents** records file and folder paths. Mark a recent comparison to keep it in **Favorites**. **Repositories** lists opened repositories and lets you add one directly. Choose **Open Welcome on a Fresh Launch** in **Settings → General** to start there when the app has no workspace to reopen, or **Keep Welcome Open in Its Own Window** to open comparisons from Welcome in separate windows.

- **Text.** Switch among **Blocks**, **Fluid**, and **Unified** or use **Reader View**. Scroll continuously and select text across lines within each pane. The File Shelf and source bar let you replace either input. Ribbons connect corresponding changes in Blocks and Fluid. Click a changed line to select its hunk. Scroll the full Change List or use the footer to jump to a change. Click a folded range to expand it. Alt-click expands every folded range. The context menu offers both actions. **Find** searches both inputs or just A or B. **Text Processing** provides whitespace and JSON options, built-in filters, and an editor for custom regular expressions. Under **Text Options and Export**, show spaces, tabs, and line endings on changed lines or throughout the comparison. The `¬` marker appears after terminated lines. The marks are visual and leave copied text and patches intact.
- **External edits.** Direct text, image, and binary comparisons check for file changes while active and catch up when you return to the tab. Saving from another editor or replacing a file refreshes the comparison while keeping its view settings. Turn off **Automatically refresh after external edits** in **Text Settings**. A file that changes type can be reopened in a new comparison.
- **Syntax and appearance.** The brush icon selects **Automatic**, **None**, or a language for the current comparison. Automatic coloring uses the parser's language detection and pauses at the configured file-size limit. An explicit language selection still works above the limit. Open **Settings → Text** to choose a macOS syntax theme, tint the editor and window independently, or set the font and default layout. The font menu uses installed monospaced families. Tab width defaults to four spaces and accepts values from two to twelve. **Settings → Colors** sets the change palette and highlight intensity. **Settings → Images** sets canvas brightness and the transparency background.
- **Images.** Use **Two Up**, **Stacked**, **One Up**, **Split**, or **Difference**. The **Registration** controls align position or perspective, adjust B's pixel offset, or reset the registration. **Align Position on Open** saves a preference for automatic positioning. Perspective projects B onto A's canvas. Use **Pixel Comparison** to see aligned swatches, hex, decoded channels and bit depth, and the B−A values. Choose RGBA, linear RGBA, HSB, HSL, or Lab. Little CMS converts supported embedded RGB and grayscale ICC profiles to sRGB for the canvas, the difference mask, and the inspector. The inspector shows the source coordinates and decoded channels at their original bit depth. Its overall delta is the largest absolute change across RGBA, including alpha. Floating-point TIFF and Radiance HDR use tone-mapped previews with adjustable exposure. Their difference overlay and linear inspector use the original values. HEIF and AVIF decode PQ and HLG into linear HDR. They also reconstruct ISO 21496-1 gain maps and supported Apple HEIC gain maps. Turn off **Tone Map HDR Preview** to see the authored SDR rendition when the file supplies one. An image merge saves the selected original HEIC bytes. [Apple HDR gain maps](https://developer.apple.com/documentation/appkit/applying-apple-hdr-effect-to-your-photos)
- **Folders.** Expand or collapse folders, filter by name, and preview selected files or inspect their properties. Use the arrow keys to move between rows while the list scrolls to the selection. Use a row’s center arrows to stage a copy or clone and right-click either side for its actions. **Compare Properties** shows both entries. Quick Preview follows the selected row and supports text, images, archive listings, and media when a suitable GTK media backend and codecs are installed. Install the optional Poppler GLib runtime (`libpoppler-glib8t64` on Ubuntu 24.04 and Zorin OS 18.1) to browse PDF pages in hdiff. The build includes the preview helper. Folder comparisons can refresh after external edits. **Quick Compare** compares large file sizes above a configurable threshold. **Folder Options** manages regular-expression exclusions, including the Git metadata, build directory, and Finder metadata presets. Applied patterns are saved for future comparisons. Select a folder and choose **Clone A to B…** or **Clone B to A…** to stage a complete replacement, including hidden and excluded entries. Review the destination deletions before applying. In **Settings → Folders**, turn off **Confirm Staged Folder Copies** to apply ordinary copies directly. Clones always show the deletion preview. If the destination gains new entries that would be deleted, the clone fails and stays staged. Select the folder and stage the clone again to review the updated list.
- **Git.** Compare revisions, the index, and the working copy. Select a changed file for a preview. **File History** lets you select two revisions for a separate comparison. **Browse Repository** lists references, ranges, and commits. Search can filter the list or show matching commits in context. Use **Compare with Previous** for the parent changes or right-click a recent comparison to invert, edit, or remove it. Configured GitHub, GitLab, and Bitbucket remotes provide links to hosted commits and issue or review references in the commit message. Open **Unstaged Changes** to stage a selected file or **Staged Changes** to unstage one. These actions update the Git index and preserve the working files. From **Worktrees**, open a linked checkout’s changes, compare it to the selected reference, or compare both working copies.
- **Merge.** **Blocks** aligns A, the output, and B by line. **Fluid** gives each pane its own line flow and links scrolling at corresponding regions. **Unified** shows both alternatives in one source pane with the output beside it. Use the footer or the conflict picker to jump between conflicts and compare either side against Base. Right-click a source line inside a conflict to choose the version. Edit the resolved output in the center pane with line numbers, syntax coloring, and native undo. Right-click a source heading to replace that input. For a Git conflict, the header shows the operation and any commits that match the staged sides. Select a commit to read its details or open its changeset. **Save Merged Copy** writes to a chosen path while leaving the primary save destination and its status in place. For image merges, the saved bytes come from the selected original. With `--output`, the process returns status 1 when the current resolution differs from the last primary save or has never been saved.
- **Workspace recovery.** The next launch reopens comparison windows and tabs, active selections, and unsaved merge choices and drafts. Use **+** to open a comparison window. **Windows** lets you move the active tab to a new window or merge all open comparison windows into the current one. When text merge inputs change, hdiff reapplies matching conflict choices and replays manual draft edits. If the inputs are unavailable or the merge cannot be reopened, the previous output opens in a draft tab with **Save Draft As**. Recovery stores paths, pasted text, and drafts in `${XDG_STATE_HOME:-~/.local/state}/hdiff/workspace-v1.json` in a private directory. Turn it off with **Reopen Comparisons and Merge Drafts** in Settings, or launch a temporary comparison with `--no-recovery`. External merges with `--output` have their own window and exit status.

**Files Info** compares available side-by-side properties in text, binary, image, and merge workspaces. It includes formats and dimensions, embedded image color profiles, text encodings and line endings, and local file properties such as permissions and extended-attribute values. Open **Text Options and Export** to generate self-contained HTML, export a paginated PDF, or open the GTK print dialog. PDF and print reports highlight changed words.

Use **Page Setup** under **Text Options and Export** to set the PDF paper size and orientation and adjust the font size for printed and exported reports. **Email HTML** and **Email PDF** save an attachment and open a draft in the default mail client. hdiff uses the desktop Email portal with `xdg-email` as a fallback. A native Thunderbird installation registered as `thunderbird.desktop` uses Thunderbird’s compose command. Attachment support depends on the configured client. [Desktop Email portal](https://flatpak.github.io/xdg-desktop-portal/docs/doc-org.freedesktop.portal.Email.html)

Use **Copy Merged Output** to copy the text shown in the merge output.

**Open A in Editor** and **Open B in Editor** open local text sources at the current change. Right-click text for **Open Source in Editor** at the clicked line and column. Right-click a source’s editor button to choose its application. **Settings → Text** offers Visual Studio Code, Cursor, Sublime Text, and Emacs when their commands are on PATH. Emacs can select the exact highlighted range. The default uses the desktop's file association.

The **File Shelf** holds extra inputs for a direct comparison of text, binary files, images, or folders. Opening a mixed batch creates one tab per input type. Each tab compares the last two inputs of its type and keeps the earlier entries on its shelf. Add them with the picker or drag them onto the shelf. Drag a card onto another card to reorder it. Drag a card vertically off the shelf to remove it, or choose **Remove from Shelf** from its menu. Removing an assigned item clears that side and keeps the other side ready for a new input. Assigning the current A to B or B to A swaps the two sides. Right-click to assign a side, rename an item, choose an associated app, copy file text, or open the enclosing directory in a terminal. Set shelf visibility in **Settings → General**. **Settings → Images** can preload small comparisons with neighboring shelf items. Clipboard text and images can be saved from the shelf. A comparison opened from a shelf item, Git revision, or folder row can return to its parent tab.

The **Git Tools** button in the tab bar opens file history directly, including for unchanged files, or looks up a commit hash in a chosen working copy or the repositories listed in Welcome. Git changes can be filtered by status and expanded by folder. **Changeset Commits** opens the commit range for the current comparison. Select a merge commit and use **Compare with Parent** to choose its baseline. **Live Working Copy Updates** refreshes an active Git tab when working-copy or index changes are detected. Git and external changesets offer inline text search, hunk navigation, staged edits to writable files, image registration and pixel inspection, and binary file information. **Open in Tab** opens a separate comparison. Folder review offers inline previews. Open a matched directory row to compare its subdirectories in a child tab, or expand its disclosure control to stay in the same outline. Folder filters clear the selection and preview when they hide the selected row.

In a merge, **Compare Base to A** and **Compare Base to B** show the selected conflict. Use **Compare Entire Files** to open the full comparison.

`--check` prints a summary without opening a window. Command-line comparisons and saved workspaces open a window immediately and show progress while their inputs load. Interactive opens, Git previews, folder scans, and staged folder operations also show progress. After a debug build, launch directly with `target/debug/hdiff`.

GTK selects the desktop backend. If GDK reports `Error flushing display: Broken pipe` during a Wayland session, GTK has failed to write to the compositor connection and exits. With X11 or XWayland available, launch hdiff explicitly on X11. [GTK backend options](https://docs.gtk.org/gtk4/running.html)

```sh
GDK_BACKEND=x11 target/debug/hdiff
```

## Desktop smoke tests

Run `make smoke-linux` from the repository root to test a debug build under Xvfb. Run `./tests/linux-smoke.sh target/release/hdiff` to test an existing release build. The suite checks merge saves and failed writes, staged Git edit recovery, merge-parent selection, and HDR pixel inspection with disposable files and app state.

Install the build prerequisites and optional image libraries above. On Ubuntu 24.04 or Zorin OS 18.1, add the smoke test tools.

```sh
sudo apt install python3 xvfb xauth openbox wmctrl xdotool dbus-daemon
```

## Edit text comparisons

Select a change and use **Copy A to B** or **Copy B to A** to stage it. Alt-click either button to stage both versions in the indicated order. **Text Edit Options** offers both versions in either order, reset, undo, and redo. Review the preview and choose **Save Changes** to write the original files. A revision or Git index can supply text to a writable file. Git history and pasted text are read-only. Turn off Text Processing before staging edits.

Saving preserves each file's encoding, BOM, ownership, and permission bits. It checks for changes on disk and requires a filesystem that supports atomic file exchange. CLI-managed snapshots are read-only sources for staged edits. If the files change while choices are staged, reset the choices to reload them. With workspace recovery enabled, staged choices reopen when both comparison inputs still match.

## Keyboard and image controls

| Shortcut | Action |
| --- | --- |
| `Ctrl+N` / `Ctrl+Alt+N` | New comparison / new comparison window |
| `Ctrl+O` / `Ctrl+Shift+N` | Open a file / new comparison from clipboard |
| `Ctrl+Shift+O` / `Ctrl+Alt+G` | Open file history / show Git commit lookup |
| `Ctrl+Alt+V` | Add clipboard files, an image, or text to the active File Shelf |
| `Ctrl+[` / `Ctrl+Shift+0` | Return to the parent comparison / show Welcome |
| `Ctrl+W` | Close the active tab |
| `Ctrl+Page Up` / `Ctrl+Page Down` | Switch to the previous or next tab |
| `Ctrl+,` | Open settings |
| `Ctrl+S` | Save staged edits or merge output |
| `Ctrl+Shift+S` | Save a separate copy of the merge output |
| `Ctrl+P` | Print the current text comparison |
| `Ctrl+Z` / `Ctrl+Shift+Z` | Undo or redo a staged text choice. Editable fields keep their own undo shortcuts. |
| `Ctrl+F` / `Ctrl+G` / `Ctrl+Shift+G` | Find, find next, and find previous |
| `Alt+↑` / `Alt+↓` | Previous or next change |
| `Ctrl+1` through `Ctrl+5` | Select an available comparison layout |
| `←` / `→` | Show A or B in One Up or Difference |
| `Ctrl+Alt+L` | Lock or unlock the active pixel sample |
| `↑` / `↓` / `←` / `→` in folder review | Select a row or side |
| `Enter` / `Space` / `Ctrl+I` in folder review | Open the selected comparison / toggle Quick Preview / compare properties |
| `Shift+F10` or the Menu key | Open context actions for a focused control |

Drag a zoomed image to pan. Use `Ctrl` with the mouse wheel or pinch on a trackpad to zoom. The zoom menu includes **Adaptive**, **Fit**, and **Actual Pixels**. Use **Blink** in One Up to alternate A and B, or drag the splitter in Split. **Slanted Split** gives you independent top and bottom handles. In **Pixel Comparison**, hover to sample the aligned pixel on both images. Click to lock the sample, and click again or use **Unlock Point** to resume hovering.

**Image Options** controls image outlines, the transparency background, splitter presets, and the Difference color. When an image extends beyond the viewport, click or drag its navigator thumbnail to pan.

## Desktop integration

Drop local files, images, or folders onto the workspace to open comparisons. Drop one to start a comparison, or drop directly on an editable source heading to replace that side. Use **Paste A** and **Paste B** to capture clipboard text in **Paste Text**. Folder rows offer **File Actions**, and linked worktrees can be revealed in the file manager. Reveal uses the desktop's FileManager1 interface and falls back to opening the parent folder. [Freedesktop file-manager interface](https://wiki.freedesktop.org/Specifications/file-manager-interface/)

Build hdiff once, then install the user launcher with Python 3 available. The entry points to this checkout and adds **New Comparison** and **Compare Clipboard Text** actions to desktops that expose launcher actions. The same commands can be assigned shortcuts in the desktop’s keyboard settings.

```sh
./linux/hdiffctl install-desktop
./linux/hdiffctl --open "first file.txt" "second file.txt"
./linux/hdiffctl --clipboard
./linux/hdiffctl install-file-manager nautilus
./linux/hdiffctl changeset "Review" before-a.txt after-a.txt before-b.txt after-b.txt
./linux/hdiffctl changeset-update review-1 "Review" before-a.txt after-a.txt
./linux/hdiffctl changeset-update --done review-1 "Review" before-b.txt after-b.txt
printf '%s\n' "captured text" | ./linux/hdiffctl stdin --label "Review" expected.txt
```

Choose your file manager when installing the action. `all` installs each integration into its user data directory.

| File manager | Installer argument | Where to find the action |
| --- | --- | --- |
| Nautilus | `nautilus` (default) | **Scripts → Compare with hdiff** |
| Nemo | `nemo` | **Compare with hdiff** in the context menu |
| Dolphin | `dolphin` | **Compare with hdiff** in the service menu |
| Thunar | `thunar` | **Send To → Compare with hdiff** |

The integrations use each file manager’s user action format. [Nemo actions](https://github.com/linuxmint/nemo/blob/master/files/usr/share/nemo/actions/sample.nemo_action), [Dolphin service menus](https://develop.kde.org/docs/apps/dolphin/service-menus/), [Thunar Send To](https://docs.xfce.org/xfce/thunar/send-to)

The desktop launcher registers the `hdiff:` scheme. The command below opens a named comparison in the running app when it is available on the session bus. Repeating the label adds matching files to that tab's shelf. You can also use `hdiffctl --open --label Review …`.

```sh
./linux/hdiffctl open-url 'hdiff://compare?label=Review&path=/tmp/before.txt&path=/tmp/after.txt'
```

Use `changeset-update` to add file pairs to a changeset in the running desktop app. Reuse the same ID for each batch and use `--done` to mark it complete. The original `changeset` command opens a standalone batch. The `stdin` command accepts UTF-8 text up to 8 MiB. Supply a file to compare it immediately or use `--front` to add the text to the active shelf.

The capture extension sends selected text or the current page’s HTML to the local **Browser Captures** comparison when you choose its context-menu action.

On Firefox 140 or later, install the native host and load the temporary add-on through `about:debugging#/runtime/this-firefox`. Select **Load Temporary Add-on** and choose `linux/browser/manifest.json`. Reload the temporary add-on after restarting Firefox.

```sh
./linux/hdiffctl install-browser-host firefox
./linux/hdiffctl build-browser-extension firefox /tmp/hdiff-firefox.zip
```

The ZIP can be submitted for Mozilla signing. Its Firefox consent declaration covers website content sent to the local desktop app. [Firefox signing and distribution](https://extensionworkshop.com/documentation/publish/signing-and-distribution-overview/)

For Chromium, build an unpacked extension and register its native host. In `chrome://extensions`, turn on **Developer mode**, choose **Load unpacked**, and select the output directory.

```sh
./linux/hdiffctl build-browser-extension chromium /tmp/hdiff-chromium
./linux/hdiffctl install-browser-host chromium
```

Use `chrome`, `chrome-for-testing`, or `brave` in the native-host command for those browsers. If the browser uses a custom user data directory, pass that directory with `--profile`. The generated Chromium manifest fixes the extension ID so one native host entry works across copies of the unpacked extension. [Chromium native messaging](https://developer.chrome.com/docs/extensions/develop/concepts/native-messaging)

For the tray companion, install `python3-gi gir1.2-gtk-3.0 gir1.2-ayatanaappindicator3-0.1`. Run `./linux/hdiffctl companion --drop-window` to open a floating target for files and text. On X11, `--watch-drags` uses XFixes to reveal it during drags. On Wayland use the tray or command to open it before dropping. `./linux/hdiffctl install-companion-startup` creates a user autostart entry. Configure global shortcuts in the tray where the desktop supplies the GlobalShortcuts portal. The GNOME session on the Zorin test machine did not expose that portal. [GlobalShortcuts portal](https://flatpak.github.io/xdg-desktop-portal/docs/doc-org.freedesktop.portal.GlobalShortcuts.html)

On GNOME desktops without that portal, register a custom shortcut through GNOME Settings, or use the opt-in command below with a free accelerator. The available actions are `compare`, `clipboard`, and `drop`. The command checks GNOME custom shortcuts for conflicts. GNOME Settings also shows shortcuts reserved by the desktop.

```sh
./linux/hdiffctl gnome-shortcut set clipboard '<Super><Alt>v'
./linux/hdiffctl gnome-shortcut remove clipboard
```

With the checkout's `linux` directory on `PATH`, run these commands inside a Git repository to register its local tools.

```sh
git config difftool.hdiff.cmd 'hdiffctl --git-difftool --relative-path "$MERGED" -- "$LOCAL" "$REMOTE"'
git config mergetool.hdiff.cmd 'hdiffctl git-merge "$BASE" "$LOCAL" "$REMOTE" "$MERGED"'
git config mergetool.hdiff.trustExitCode true
git difftool --no-prompt --tool=hdiff
git mergetool --tool=hdiff
```

Git difftool collects a run's files into one tab, labels pairs with their repository-relative paths, and marks the tab complete when Git reports the final pair or exits. Add `--wait` to the configured command for one comparison window at a time, with Git continuing when you close it. The `git-diff` subcommand also waits by default. Directory diffs open a folder comparison.

```sh
hdiffctl --diff --wait before.txt after.txt
hdiffctl --diff --no-wait before.txt --snapshot after.txt --no-snapshot
hdiffctl --diff --label Review extra.txt before.txt after.txt
hdiffctl --changeset --filelist --relative-path src/main.rs before.rs after.rs
hdiffctl --partial-changeset --UUID review-1 --relative-path src/main.rs before.rs after.rs
hdiffctl --mark-changeset-as-closed review-1
printf '%s\n' 'generated text' | hdiffctl --diff - expected.txt
```

The CLI snapshots temporary inputs before returning. Put `--snapshot` or `--no-snapshot` after a file to override just that file. A flag before the first file sets the default for the command. Explicit standard input (`-`) always becomes a scratch file. `--diff` also accepts piped or redirected input unless you pass `--no-stdin`. Ordinary comparisons keep scratch files until the isolated window closes. Grouped changeset snapshots live under `${XDG_STATE_HOME:-$HOME/.local/state}/hdiff/difftool`. hdiff prunes groups older than seven days when no live tab or saved workspace references them and no producer holds the group lock.

For Mercurial, add the following entries to the repository's `.hg/hgrc`, then run `hg resolve --tool hdiff PATH` for an unresolved merge. [Mercurial merge-tool settings](https://www.mercurial-scm.org/help/topics/config#merge-tools)

```ini
[merge-tools]
hdiff.executable = hdiffctl
hdiff.args = git-merge $base $local $other $output
hdiff.gui = True
hdiff.premerge = False
```

## Native HDR

On Wayland with GTK 4.16 or newer, open an HDR image and use **Native HDR Output** in the **HDR** controls. hdiff sends linear floating-point textures to GTK, which handles display color management. Actual HDR presentation requires an HDR-capable graphics stack, monitor, and Wayland compositor with HDR enabled. The system GTK 4.14 on Zorin OS 18.1 and the X11 backend use the SDR preview with tone mapping. The SDR preview also handles image pairs that exceed the native texture memory limit. GTK 4.22 was verified to receive the tagged textures on Wayland. Physical HDR output was unavailable on the test display. [GDK texture builder](https://docs.gtk.org/gdk4/class.MemoryTextureBuilder.html) [GTK color management](https://blogs.gnome.org/gtk/2024/08/11/the-colors-of-gtk/)

## Limits

Native HDR presentation depends on the display and compositor. PQ and HLG comparisons use 203 cd/m² as reference white. HLG uses the BT.2100 reference display with a 1,000 cd/m² peak. Image previews can tone-map these values for SDR displays. [ITU-R BT.2100](https://www.itu.int/rec/R-REC-BT.2100) [ITU-R BT.2408](https://www.itu.int/pub/R-REP-BT.2408)

The panes link vertical scrolling by diff position. Blocks mode aligns wrapped rows. Fluid mode lets each side wrap independently. Folder Quick Preview uses the installed GTK loaders and media codecs, `bsdtar`, `tar`, or `unzip` for archive listings, and the Poppler GLib runtime for PDFs up to 32 MiB. Use **Open** for other formats. Workspace recovery stores pasted content on the local disk when enabled.

Images with unsupported ICC profiles use the decoder's default colors and the pixel sidebar reports that conversion is unavailable. Lab uses linear sRGB with a D65 white point. Perspective samples interpolate in linear sRGB. HEIF and AVIF inspectors report the decoder's RGB or RGBA channels at the decoded bit depth. Supported SDR color tags include sRGB, Rec.709, Display P3, and Rec.2020. Tagged linear, PQ, and HLG transfers are also supported. ISO gain maps support monochrome and RGB maps and the standard base and alternate color spaces, including supported matrix ICC profiles. Decoding uses the color tags supplied by libheif. Files with unsupported tags or unusable gain-map metadata retain their decodable base preview. [ISO 21496-1](https://www.iso.org/standard/86775.html)

Some browser packages restrict native messaging. Firefox release distribution still requires Mozilla signing. Physical trackpad gestures, HDR display output, and live activation through the Global Shortcuts portal need suitable hardware or a desktop backend that exposes the portal.
