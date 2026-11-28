# hdiff macOS UI reference

These screenshots show hdiff 0.1.0 on macOS 27.2.1, based on source commit `d05f6a4`. They use the built-in samples and synthetic files in a separate app session. Main windows are captured at 1180 × 730 points on a Retina display. Dialogs and Settings have their own window dimensions.

Use this reference when building the SwiftCrossUI frontend. Match the workspace structure, control placement, typography, spacing, selection states, and theme behavior. Keep comparison, merge, image, folder, and Git operations on the shared Rust engine.

![Text comparison with File Shelf and Change List in light appearance](111-text-workspace-light.jpg)

## Workspace layout

- The title bar groups layout controls, auxiliary panes, and intake actions. The tab strip sits below it, with a distinct selected tab and a close affordance.
- The File Shelf sits above the A/B source bar. Its cards show the file name, an icon or thumbnail, and A/B assignment. The source bar shows the active inputs and the swap control.
- The center shows the comparison. Optional sidebars provide the change list, Git files and history, or pixel inspection. The bottom bar holds view options, merge choices, and navigation.
- Light and dark appearances affect the whole app. The text background and window tint are independently controlled by the syntax theme. Nord and Plateau captures show the effect on toolbar, tabs, sidebars, and canvas surroundings.
- The merge, folder, and Git images include setup, selection, staged changes, and confirmation states. Apply, save, and cancellation behavior are defined in the corresponding views and shared logic.

This set covers the main app and its settings, sheets, and in-window menus. The standalone menu-bar companion, OS file pickers, and external integrations have no screenshots in this set.

## Source map

| Area | macOS source |
| --- | --- |
| Window, toolbar, tabs, and intake | [App](../../macos/Sources/HDiffMac/App.swift), [ComparisonWindows](../../macos/Sources/HDiffMac/ComparisonWindows.swift), [WorkspaceView](../../macos/Sources/HDiffMac/WorkspaceView.swift), [FileShelf](../../macos/Sources/HDiffMac/FileShelf.swift) |
| Theme, colors, and settings | [ComparisonTheme](../../macos/Sources/HDiffMac/ComparisonTheme.swift), [ComparisonChrome](../../macos/Sources/HDiffMac/ComparisonChrome.swift), [TextAppearance](../../macos/Sources/HDiffMac/TextAppearance.swift), [ImagePreferences](../../macos/Sources/HDiffMac/ImagePreferences.swift) |
| Welcome and sample fixtures | [WelcomeView](../../macos/Sources/HDiffMac/WelcomeView.swift), [WelcomeTour](../../macos/Sources/HDiffMac/WelcomeTour.swift) |
| Text comparison and merge | [DiffSurface](../../macos/Sources/HDiffMac/DiffSurface.swift), [Reviews](../../macos/Sources/HDiffMac/Reviews.swift), [MergeReview](../../macos/Sources/HDiffMac/MergeReview.swift), [MergeSurface](../../macos/Sources/HDiffMac/MergeSurface.swift) |
| Folder comparison | [FolderReview](../../macos/Sources/HDiffMac/FolderReview.swift), [FolderOutline](../../macos/Sources/HDiffMac/FolderOutline.swift), [FilePropertiesView](../../macos/Sources/HDiffMac/FilePropertiesView.swift) |
| Image comparison | [ImageReview](../../macos/Sources/HDiffMac/ImageReview.swift), [PixelComparison](../../macos/Sources/HDiffMac/PixelComparison.swift) |
| Git and file history | [RepositoryBrowser](../../macos/Sources/HDiffMac/RepositoryBrowser.swift), [Reviews](../../macos/Sources/HDiffMac/Reviews.swift) |
| Branding and engine | [hdiff icon](../../assets/hdiff.svg), [Rust library](../../src/lib.rs), [Rust bridge](../../src/bridge.rs) |

## Screenshots

### Welcome and intake

- [Welcome](01-welcome.jpg)
- [Tour text](02-tour-text.jpg)
- [Tour merge](03-tour-merge.jpg)
- [Tour images](04-tour-images.jpg)
- [Tour folders](05-tour-folders.jpg)
- [Tour changesets](06-tour-changesets.jpg)
- [Tour history](07-tour-history.jpg)
- [Tour integration](08-tour-integration.jpg)
- [Welcome light](96-welcome-light.jpg)
- [Welcome recents](100-welcome-recents.jpg)
- [Welcome favorites](101-welcome-favorites.jpg)
- [Welcome repositories](102-welcome-repositories.jpg)
- [Welcome integration](103-welcome-integration.jpg)
- [Welcome articles](104-welcome-articles.jpg)
- [Welcome whats new](105-welcome-whats-new.jpg)
- [Compare pasted text dialog](106-paste-text-dialog.jpg)

### Text and binary comparison

- [Text blocks](10-text-blocks.jpg)
- [Text with File Shelf and Change List](11-text-shelf-and-change-list.jpg)
- [Text fluid](12-text-fluid.jpg)
- [Text unified](13-text-unified.jpg)
- [Reader View](14-text-reader.jpg)
- [Text find](15-text-find.jpg)
- [Files Info for text inputs](16-text-files-info.jpg)
- [Syntax Coloring submenu entry](17-text-syntax-menu.jpg)
- [Text processing menu](18-text-processing-menu.jpg)
- [Share and export menu](19-text-share-menu.jpg)
- [Text collapsed](20-text-collapsed.jpg)
- [Staged text choice](21-text-staged-choice.jpg)
- [File properties for a writable comparison](22-text-file-properties.jpg)
- [Text blocks light](110-text-blocks-light.jpg)
- [Light workspace with File Shelf and Change List](111-text-workspace-light.jpg)
- [Text unified light](112-text-unified-light.jpg)
- [Binary comparison](130-binary-comparison.jpg)
- [Text view options](135-text-view-options.jpg)
- [Text merge menu](136-text-merge-menu.jpg)
- [File Shelf item actions](137-file-shelf-actions.jpg)

### Merge

- [Merge unified](23-merge-unified.jpg)
- [Merge blocks](24-merge-blocks.jpg)
- [Merge fluid](25-merge-fluid.jpg)
- [Merge choices](26-merge-choices.jpg)
- [Compare the merge base to A](27-merge-base-comparison.jpg)
- [Merge resolved](28-merge-resolved.jpg)
- [Edit the merged output](29-merge-edit-output.jpg)
- [Merge unified light](113-merge-unified-light.jpg)
- [Merge blocks light](114-merge-blocks-light.jpg)
- [Merge empty](131-merge-empty.jpg)
- [Image merge](132-image-merge.jpg)
- [Image merge version menu](133-image-merge-version-menu.jpg)
- [Image merge with a version selected](134-image-merge-selected.jpg)

### Folders

- [Folder missing peer](30-folder-missing-peer.jpg)
- [Folder compare](31-folder-compare.jpg)
- [Folder options](32-folder-options.jpg)
- [Folder staged copy](33-folder-staged-copy.jpg)
- [Confirm staged folder operations](34-folder-apply-confirmation.jpg)
- [Folder name filter](35-folder-name-filter.jpg)
- [Folder file preview](36-folder-file-preview.jpg)
- [Folder light](117-folder-light.jpg)

### Images

- [Image Two Up](40-image-two-up.jpg)
- [Image stacked](41-image-stacked.jpg)
- [Image One Up](42-image-one-up.jpg)
- [Image split](43-image-split.jpg)
- [Image difference](44-image-difference.jpg)
- [Pixel Comparison waiting for a sample](45-image-pixel-inspector-empty.jpg)
- [Image splitter menu](46-image-splitter-menu.jpg)
- [Image slanted split](47-image-slanted-split.jpg)
- [Image options](48-image-options.jpg)
- [Image offset dialog](49-image-offset.jpg)
- [Pixel Comparison with a locked sample](50-image-pixel-sample.jpg)
- [Image zoom at 244%](51-image-zoom.jpg)
- [Image file properties](52-image-file-properties.jpg)
- [Image Two Up light](115-image-two-up-light.jpg)
- [Image difference light](116-image-difference-light.jpg)

### Git and file history

- [Git changeset](60-git-changeset.jpg)
- [Git filter added](61-git-filter-added.jpg)
- [Git repository menu](62-git-repository-menu.jpg)
- [Git compare revisions](63-git-compare-revisions.jpg)
- [Git repository browser](64-git-repository-browser.jpg)
- [Git commit search](65-git-commit-search.jpg)
- [Selected commit details](66-git-commit-detail.jpg)
- [Changeset commits with no committed changes](67-git-changeset-commits-empty.jpg)
- [Git committed changeset](68-git-committed-changeset.jpg)
- [Git changeset commits](69-git-changeset-commits.jpg)
- [Git file history](70-git-file-history.jpg)
- [Git history selected revision](71-git-history-selected-revision.jpg)
- [File history search](72-git-history-search.jpg)
- [Git light](118-git-light.jpg)

### Settings

- [Settings general dark](80-settings-general-dark.jpg)
- [Settings text dark](81-settings-text-dark.jpg)
- [Settings text layout dark](82-settings-text-layout-dark.jpg)
- [Settings images dark](83-settings-images-dark.jpg)
- [Settings colors dark](84-settings-colors-dark.jpg)
- [Settings color presets dark](85-settings-color-presets-dark.jpg)
- [Settings integration dark](86-settings-integration-dark.jpg)
- [Settings syntax theme menu](87-settings-syntax-theme-menu.jpg)
- [Settings general light](94-settings-general-light.jpg)
- [Settings colors light](95-settings-colors-light.jpg)
- [Settings images light](95-settings-images-light.jpg)
- [Settings integration light](95-settings-integration-light.jpg)
- [Settings text light](95-settings-text-light.jpg)

### Syntax-themed workspaces

- [Text dark Nord](90-text-dark-nord.jpg)
- [Folder dark Nord](91-folder-dark-nord.jpg)
- [Image dark Nord](92-image-dark-nord.jpg)
- [Git dark Nord](93-git-dark-nord.jpg)
- [Text light Plateau](120-text-light-plateau.jpg)
- [Folder light Plateau](121-folder-light-plateau.jpg)
- [Image light Plateau](122-image-light-plateau.jpg)
