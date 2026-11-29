import CGtk
import Foundation
import Gtk
import GtkBackend
import HDiffGtkSnapshot
import SwiftCrossUI

struct FolderScreen: View {
    @State private var snapshot: FolderSnapshot
    @State private var selected: FolderRow?
    @State private var selectedSide = 0
    @State private var keyboardReveal: String?
    @State private var quickPreviewSide: Int?
    @State private var properties: FileComparisonRequest?
    @State private var preview: WorkspaceContent?
    @State private var filter = ""
    @State private var status: StatusFilter? = .all
    @State private var showingTreeControls = false
    @State private var staged: [String: FolderSnapshot.Copy] = [:]
    @State private var confirming = false
    @State private var editingRules = false
    @State private var showingFileActions = false
    @State private var showingShelf = false
    @State private var previewHeight = 200.0
    @Environment(\.workspaceShortcut) private var shortcut
    @Environment(\.workspaceTabOptions) private var tabOptions
    @Binding var shelfItems: [ShelfItem]
    @State private var notice: String?
    @State private var previewRequest: UUID?
    @State private var scanning = false
    @State private var applying = false
    @State private var collapsed: Set<String> = []
    @State private var inspection: FolderInspection?
    @State private var inspectionRequest: UUID?
    @State private var watching: FileSnapshot?
    @AppStorage("linuxFolderAppearance") private var folderAppearance = FolderAppearance()
    @AppStorage("linuxFolderLiveUpdates") private var liveUpdates = true
    @AppStorage(FolderAppearance.confirmCopiesKey) private var confirmCopies = true
    let active: Bool
    let width: Double
    let palette: ComparisonPalette
    let compareFromShelf: @MainActor @Sendable (SourceInput, SourceInput) -> Void
    let open: @MainActor @Sendable (WorkspaceContent) -> Void
    let onWriting: @MainActor @Sendable (Bool) -> Void
    let onRefresh: @MainActor @Sendable (FolderSnapshot) -> Void

    private enum StatusFilter: String, CaseIterable, CustomStringConvertible {
        case all = "All", changes = "All Changes", modified = "Different", equal = "Equal"
        case unmatched = "Unmatched", onlyA = "Only A", onlyB = "Only B"
        var description: String { rawValue }
        func includes(_ row: FolderRow) -> Bool {
            switch self {
            case .all: true
            case .changes: row.kind != .same
            case .modified: row.kind == .modified
            case .equal: row.kind == .same
            case .unmatched: row.kind == .removed || row.kind == .added
            case .onlyA: row.kind == .removed
            case .onlyB: row.kind == .added
            }
        }
    }

    private var directories: Set<String> {
        Set(snapshot.rows.filter { $0.left == "Directory" || $0.right == "Directory" }.map(\.path))
    }

    private var filtering: Bool { !filter.isEmpty || (status ?? .all) != .all }

    init(snapshot: FolderSnapshot, width: Double, palette: ComparisonPalette, active: Bool,
         shelfItems: Binding<[ShelfItem]>,
         compareFromShelf: @escaping @MainActor @Sendable (SourceInput, SourceInput) -> Void,
         open: @escaping @MainActor @Sendable (WorkspaceContent) -> Void,
         onWriting: @escaping @MainActor @Sendable (Bool) -> Void,
         onRefresh: @escaping @MainActor @Sendable (FolderSnapshot) -> Void) {
        _snapshot = State(wrappedValue: snapshot)
        _shelfItems = shelfItems
        self.compareFromShelf = compareFromShelf
        self.width = width
        self.palette = palette
        self.open = open
        self.onWriting = onWriting
        self.onRefresh = onRefresh
        self.active = active
    }

    private var visible: [FolderRow] {
        let matches = snapshot.rows.filter { (status ?? .all).includes($0) &&
            (filter.isEmpty || $0.path.localizedCaseInsensitiveContains(filter)) }
        let paths = Set(matches.flatMap { [$0.path] + $0.parents })
        return snapshot.rows.filter { row in
            paths.contains(row.path) && (filtering || row.parents.allSatisfy { !collapsed.contains($0) })
        }.sorted { $0.path.split(separator: "/").lexicographicallyPrecedes($1.path.split(separator: "/")) }
    }

    var body: some View {
        VStack(spacing: 0) {
            WorkspaceHeading(title: displayNames.joined(separator: " | "),
                             detail: "\(snapshot.rows.filter { $0.kind != .same }.count) changes",
                             palette: palette) {
                TextField("Filter file names", text: $filter).frame(width: 180)
                Button("View Options") { showingTreeControls.toggle() }
                Button(snapshot.hideHidden ? "Show Hidden" : "Hide Hidden") {
                    Task { await refresh(roots: snapshot.roots, hidden: !snapshot.hideHidden, rules: snapshot.rules) }
                }
                Button("Folder Options") { editingRules.toggle(); confirming = false }
                Button("Refresh") { Task { await refresh(roots: snapshot.roots) } }.disabled(scanning || applying)
                ChromeButton(title: "File Shelf", icon: .shelf, palette: palette, active: showingShelf) { showingShelf.toggle() }
            }
            if showingShelf {
                FileShelf(items: $shelfItems, sources: snapshot.roots.map(SourceInput.file), width: width,
                          palette: palette, type: "Folder", directories: true,
                          acceptsChanges: staged.isEmpty && !applying && !scanning,
                          assign: { if let path = $0.path { replaceFolder($1, path: path) } },
                          compare: compareFromShelf, history: nil, reportError: { notice = $0 })
                palette.rule.frame(height: 1)
            }
            if showingTreeControls {
                HStack(spacing: 7) {
                    Picker(of: StatusFilter.allCases, selection: $status).frame(width: 125)
                    Button("Expand All Folders") { collapsed = [] }
                    Button("Collapse All Folders") { collapsed = directories }
                    Button("Expand Changed Folders") {
                        let changed = Set(snapshot.rows.filter { $0.kind != .same }.flatMap(\.parents))
                        collapsed = directories.subtracting(changed)
                    }
                    Spacer(minLength: 0)
                }.padding(6).background(palette.card)
            }
            WorkspaceSourceBar(names: displayNames, width: width, palette: palette, directories: true, enabled: staged.isEmpty) { side, path in
                replaceFolder(side, path: path)
            }
            if editingRules {
                palette.rule.frame(height: 1)
                Toggle("Refresh After External Edits", isOn: $liveUpdates).padding(8)
                FolderOptions(rules: snapshot.rules, skipAbove: snapshot.skipAbove, palette: palette, close: { editingRules = false }) { rules, threshold in
                    Task {
                        guard await refresh(roots: snapshot.roots, rules: rules, threshold: .some(threshold)) else { return }
                        FolderIgnoreRule.save(rules)
                        editingRules = false
                    }
                }
            }
            palette.rule.frame(height: 1)
            columnHeadings
            WorkspaceRows(rows: displayedRows, width: width, palette: palette, rowHeight: rowHeight, reveal: keyboardReveal) { entry, width in
                outlineRow(entry.row, width: max(0, width - 12), alternate: entry.alternate)
            }.frame(minHeight: 105)
            if let selected, inspection == nil, properties == nil, quickPreviewSide == nil,
               selected.canPreview || selected.error != nil {
                ResizeGrip(vertical: true) { previewHeight = min(345, max(100, previewHeight - $0)) }
                SummaryPreview(title: previewRequest == nil ? selected.path : "Loading \(selected.path)…", content: preview, width: width, palette: palette, open: open)
                    .frame(height: previewHeight)
            }
            if showingFileActions, let selected {
                palette.rule.frame(height: 1)
                fileActions(selected)
            }
            if let properties {
                palette.rule.frame(height: 1)
                FileComparisonPanel(request: properties, palette: palette) { self.properties = nil }
            }
            if let inspection {
                palette.rule.frame(height: 1)
                FolderInspectionPanel(item: inspection, palette: palette, loadPage: {
                    inspect(inspection.path, showContent: true, page: $0)
                }) { closePreview() }
            }
            if scanning || applying {
                HStack { ProgressView(); Text(applying ? "Applying Folder Operations…" : "Scanning Folders…"); Spacer(minLength: 0) }.padding(6)
            }
            if let notice { WorkspaceNotice(message: notice, palette: palette) { self.notice = nil } }
            palette.rule.frame(height: 1)
            if confirming {
                confirmation.disabled(scanning || applying)
            } else {
                actions.disabled(scanning || applying)
            }
        }
        .onAppear {
            refreshWatch()
            updateExpansion()
            showingShelf = tabOptions?.wrappedValue.shelfVisible ?? false
        }
        .onChange(of: folderAppearance.expansion) { updateExpansion() }
        .onChange(of: filter) { clearHiddenSelection() }
        .onChange(of: status) { clearHiddenSelection() }
        .onChange(of: collapsed) { clearHiddenSelection() }
        .onChange(of: showingShelf) { tabOptions?.wrappedValue.shelfVisible = showingShelf }
        .onChange(of: shortcut) { if let action = shortcut?.action { handle(action) } }
        .onFileChanges(active && liveUpdates ? watching : nil) {
            await refresh(roots: snapshot.roots, keepSelection: true)
        }
    }

    private struct OutlineEntry: Identifiable {
        let row: FolderRow
        let alternate: Bool
        var id: String { row.id }
    }

    private var displayedRows: [OutlineEntry] {
        visible.enumerated().map { OutlineEntry(row: $0.element, alternate: folderAppearance.alternateRows && $0.offset % 2 == 1) }
    }

    private var rowHeight: Double { folderAppearance.largeRows ? 34 : 26 }
    private var showDates: Bool { folderAppearance.dates && width >= 790 }

    private func updateExpansion() {
        switch folderAppearance.expansion {
        case .all: collapsed = []
        case .changed:
            collapsed = directories.subtracting(Set(snapshot.rows.filter { $0.kind != .same }.flatMap(\.parents)))
        case .none: collapsed = directories
        }
    }

    private var displayNames: [String] {
        snapshot.roots.map { path in
            shelfItems.first { $0.source == .file(path) }?.displayName ?? pathName(path)
        }
    }

    private func replaceFolder(_ side: Int, path: String) {
        let previous = snapshot.roots
        let next = previous.assigningComparisonSide(path, to: side)
        Task {
            if await refresh(roots: next), next != previous {
                shelfItems = ShelfItem.including((previous + next).map(SourceInput.file), in: shelfItems)
            }
        }
    }

    private var actions: some View {
        HStack(spacing: 8) {
            if let selected, selected.error == nil, !underClone(selected.path) {
                Button(showingFileActions ? "Hide File Actions" : "File Actions") { showingFileActions.toggle() }
                if selected.kind != .same, selected.canPreview, staged[selected.path]?.deletions == nil {
                    Button("Copy A to B") { stage(selected, from: 0) }.disabled(selected.left != "File")
                    Button("Copy B to A") { stage(selected, from: 1) }.disabled(selected.right != "File")
                }
                if selected.left == "Directory" { Button("Clone A to B…") { stageClone(selected, from: 0) } }
                if selected.right == "Directory" { Button("Clone B to A…") { stageClone(selected, from: 1) } }
                if staged.keys.contains(where: { $0 == selected.path || $0.hasPrefix(selected.path + "/") }) {
                    Button("Clear Copy Direction") {
                        staged = staged.filter { $0.key != selected.path && !$0.key.hasPrefix(selected.path + "/") }
                    }
                }
            }
            if !staged.isEmpty { Button("Clear Staged Copies") { staged = [:] } }
            Spacer(minLength: 0)
            Button("Apply \(staged.count) Staged Copies") {
                editingRules = false
                if confirmCopies || staged.values.contains(where: { $0.deletions != nil }) {
                    confirming = true
                } else {
                    apply()
                }
            }
            .disabled(staged.isEmpty)
        }
        .padding(.horizontal, 8)
        .frame(height: 36)
    }

    private func fileActions(_ row: FolderRow) -> some View {
        HStack(spacing: 8) {
            ForEach(Array(0...1), id: \.self) { side in
                if (side == 0 ? row.left : row.right) != nil {
                    let path = URL(fileURLWithPath: snapshot.roots[side], isDirectory: true).appendingPathComponent(row.path).path
                    let label = side == 0 ? "A" : "B"
                    DesktopFileButton(title: "Open \(label)", path: path, reveal: false) { notice = $0 }
                    DesktopFileButton(title: "Reveal \(label) in Files", path: path) { notice = $0 }
                    Button("Preview \(label)") { quickPreview(row, side: side) }
                    Button("Properties \(label)") {
                        closePreview()
                        properties = nil
                        inspect(path, showContent: false)
                    }
                }
            }
            Button("Compare Properties") { compareProperties(row) }
            Spacer(minLength: 0)
        }
        .padding(6)
    }

    private func inspect(_ path: String, showContent: Bool, page: Int = 1) {
        let request = UUID()
        inspectionRequest = request
        Task { @MainActor in
            do {
                let item = try await Task.detached(priority: .utility) {
                    try FolderInspection(path: path, showContent: showContent, page: page)
                }.value
                if inspectionRequest == request { inspection = item }
            } catch {
                if inspectionRequest == request { notice = error.localizedDescription }
            }
        }
    }

    private func outlineRow(_ row: FolderRow, width: Double, alternate: Bool) -> some View {
        let depth = min(row.parents.count, 9)
        let indent = Double(depth * 13)
        return HStack(spacing: 0) {
            Spacer(minLength: 0).frame(width: indent)
            if row.left == "Directory" || row.right == "Directory" {
                Button {
                    if collapsed.contains(row.path) { collapsed.remove(row.path) }
                    else { collapsed.insert(row.path) }
                } label: {
                    Text(collapsed.contains(row.path) ? "▸" : "▾").untruncatedLabel().frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .help(collapsed.contains(row.path) ? "Expand Folder" : "Collapse Folder")
                .disabled(filtering)
            } else {
                Spacer(minLength: 0).frame(width: 24)
            }
            rowView(row, width: width, leading: indent + 24, alternate: alternate)
        }
        .frame(width: width, height: rowHeight, alignment: .leading)
    }

    private var confirmation: some View {
        let operations = staged.values.sorted { $0.path < $1.path }
        return VStack(alignment: .leading, spacing: 5) {
            Text("Review \(operations.count) staged operations. Existing files may be replaced.")
                .font(.system(size: 12, weight: .semibold))
            if operations.contains(where: { $0.deletions != nil }) {
                Text("Clones include hidden and excluded entries. Review the destination deletions below.")
                    .font(.system(size: 11)).foregroundColor(palette.muted)
            }
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(operations, id: \.path) { operation in
                        Text("\(operation.deletions == nil ? "Copy" : "Clone") \(operation.from == 0 ? "A → B" : "B → A")  \(operation.path)")
                            .font(.system(size: 12, weight: .semibold))
                        if let deletions = operation.deletions {
                            Text(deletions.isEmpty ? "No destination deletions" : deletions.map { "Delete  \($0)" }.joined(separator: "\n"))
                                .font(comparisonCodeFont).padding(.leading, 12)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 130)
            HStack {
                Spacer(minLength: 0)
                Button("Cancel") { confirming = false }
                Button("Apply Copies") { apply() }
            }
        }
        .padding(8)
    }

    private var columnHeadings: some View {
        let cellWidth = max(0, (width - 12 - 54) / 2)
        return HStack(spacing: 0) {
            ForEach(Array(0...1), id: \.self) { side in
                if side == 1 { palette.rule.frame(width: 54, height: 1) }
                HStack(spacing: 6) {
                    Text("Name").frame(maxWidth: .infinity, alignment: .leading)
                    if showDates { Text("Modified").frame(width: 108, alignment: .leading) }
                    Text("Size").frame(width: 62, alignment: .trailing)
                }.font(.system(size: 11, weight: .semibold)).foregroundColor(palette.muted)
                    .padding(.horizontal, 8).frame(width: cellWidth, alignment: .leading)
            }
        }.frame(width: width, height: 23, alignment: .leading).background(palette.card)
    }

    private func rowView(_ row: FolderRow, width: Double, leading: Double, alternate: Bool) -> some View {
        let cellWidth = max(0, (width - 54) / 2)
        return HStack(spacing: 0) {
            rowCell(row, side: 0, kind: row.left, alternate: alternate).frame(width: max(0, cellWidth - leading))
            ForEach(Array(0...1), id: \.self) { side in
                let kind = side == 0 ? row.left : row.right
                let possible = row.error == nil && !underClone(row.path) &&
                    (kind == "Directory" || (row.kind != .same && row.canPreview && kind == "File"))
                if possible {
                    Button(side == 0 ? "→" : "←") {
                        select(row, side: side)
                        if kind == "Directory" { stageClone(row, from: side) } else { stage(row, from: side) }
                    }.buttonStyle(.plain).frame(width: 27, height: 24)
                        .foregroundColor(staged[row.path]?.from == side ? palette.accent : palette.muted)
                        .help("Stage row \(kind == "Directory" ? "clone" : "copy") \(side == 0 ? "A to B" : "B to A")")
                        .accessibleName("\(kind == "Directory" ? "Clone" : "Copy") \(side == 0 ? "A to B" : "B to A")")
                        .disabled(scanning || applying)
                } else {
                    Spacer(minLength: 0).frame(width: 27)
                }
            }
            rowCell(row, side: 1, kind: row.right, alternate: alternate).frame(width: cellWidth)
        }.frame(width: max(0, width - leading), height: rowHeight)
        .background(alternate ? palette.card : palette.canvas)
    }

    private func rowCell(_ row: FolderRow, side: Int, kind: String?, alternate: Bool) -> some View {
        let seconds = row.modified.flatMap { $0.indices.contains(side) ? $0[side] : nil }
        let size = row.sizes.indices.contains(side) ? row.sizes[side] : nil
        let date = showDates ? seconds.map { Date(timeIntervalSince1970: Double($0)).formatted(date: .numeric, time: .shortened) } ?? "—" : nil
        let name = kind == nil ? "—" : (filter.isEmpty ? pathName(row.path) : row.path)
        return Button { select(row, side: side) } label: {
            FolderRowLabel(name: name, date: date, size: size.map { "\($0.formatted()) B" } ?? "",
                           height: rowHeight, fontSize: folderAppearance.largeRows ? 14 : 12,
                           foreground: palette.textRGB, muted: palette.mutedRGB, status: palette.accentRGB(for: row.kind))
        }
        .buttonStyle(.plain)
        .background(selected?.id == row.id ? (side == selectedSide ? palette.selectedList : palette.card) : (alternate ? palette.card : palette.canvas))
        .accessibleName("\(side == 0 ? "A" : "B"): \(kind == nil ? "Missing" : row.path)")
        .doubleClick { activate(row, side: side) }
        .contextActions(rowActions(row, side: side))
    }

    private func rowActions(_ row: FolderRow, side: Int) -> [ContextAction] {
        let path = entryPath(row, side: side)
        let name = side == 0 ? "A" : "B"
        return [
            .init(title: "Open Comparison", enabled: (row.canPreview || matchingFolders(row)) && row.error == nil) { activate(row, side: side) },
            .init(title: "Open \(name)", enabled: path != nil) { if let path { desktopAction { try DesktopFiles.open(path) } } },
            .init(title: "Reveal \(name) in Files", enabled: path != nil) { if let path { desktopAction { try DesktopFiles.reveal(path) } } },
            .init(title: "Quick Preview \(name)", enabled: path != nil) { quickPreview(row, side: side) },
            .init(title: "Compare Properties") { select(row, side: side); compareProperties(row) },
            .init(title: "Copy Path", enabled: path != nil) { if let path { copyText(path) } },
            .init(title: "Copy Relative Path") { copyText(row.path) },
        ]
    }

    private func desktopAction(_ work: @escaping @Sendable () throws -> Void) {
        Task {
            do { try await Task.detached(priority: .utility) { try work() }.value }
            catch { notice = error.localizedDescription }
        }
    }

    private func entryPath(_ row: FolderRow, side: Int) -> String? {
        guard (side == 0 ? row.left : row.right) != nil else { return nil }
        return URL(fileURLWithPath: snapshot.roots[side], isDirectory: true).appendingPathComponent(row.path).path
    }

    private func compareProperties(_ row: FolderRow) {
        closePreview()
        properties = .init(names: displayNames, pair: .folder(snapshot.roots, row), revision: UUID(),
                           paths: (0...1).map { entryPath(row, side: $0) })
    }

    private func closePreview() {
        quickPreviewSide = nil
        inspection = nil
        inspectionRequest = nil
    }

    private func quickPreview(_ row: FolderRow, side: Int) {
        guard let path = entryPath(row, side: side) else { return }
        properties = nil
        quickPreviewSide = nil
        select(row, side: side)
        quickPreviewSide = side
        inspect(path, showContent: true)
    }

    private func activate(_ row: FolderRow, side: Int) {
        select(row, side: side)
        if matchingFolders(row), let a = entryPath(row, side: 0), let b = entryPath(row, side: 1) {
            let settings = snapshot
            Task {
                do {
                    let nested = try await Task.detached(priority: .userInitiated) {
                        try FolderSnapshot.compare([a, b], hideHidden: settings.hideHidden,
                                                   rules: settings.rules, skipAbove: settings.skipAbove)
                    }.value
                    open(.folders(nested))
                } catch { notice = error.localizedDescription }
            }
        } else if directories.contains(row.path) {
            if !filtering, !collapsed.insert(row.path).inserted { collapsed.remove(row.path) }
        } else if row.canPreview && row.error == nil {
            let pair = ComparisonPair.folder(snapshot.roots, row)
            Task {
                do {
                    let content = try await Task.detached(priority: .userInitiated) { try WorkspaceContent.compare(pair) }.value
                    open(content)
                } catch { notice = error.localizedDescription }
            }
        } else if let path = entryPath(row, side: side) {
            desktopAction { try DesktopFiles.open(path) }
        }
    }

    private func matchingFolders(_ row: FolderRow) -> Bool {
        row.left == "Directory" && row.right == "Directory"
    }

    private func clearHiddenSelection() {
        guard let selected, !visible.contains(where: { $0.id == selected.id }) else { return }
        self.selected = nil
        keyboardReveal = nil
        preview = nil
        previewRequest = nil
        showingFileActions = false
        properties = nil
        closePreview()
    }

    private func handle(_ action: WorkspaceShortcut.Action) {
        switch action {
        case .showShelf: showingShelf = true
        case let .folderMove(step):
            let rows = visible
            guard !rows.isEmpty else { return }
            let index = selected.flatMap { current in rows.firstIndex { $0.id == current.id } } ?? (step > 0 ? -1 : rows.count)
            let row = rows[min(rows.count - 1, max(0, index + step))]
            select(row, side: selectedSide)
            keyboardReveal = row.id
        case let .folderSide(side): if let selected { select(selected, side: side) }
        case .folderOpen: if let selected { activate(selected, side: selectedSide) }
        case .folderPreview:
            if quickPreviewSide != nil { closePreview() }
            else if let selected {
                let side = entryPath(selected, side: selectedSide) == nil ? 1 - selectedSide : selectedSide
                quickPreview(selected, side: side)
            }
        case .folderProperties: if let selected { compareProperties(selected) }
        default: break
        }
    }

    private func select(_ row: FolderRow, side: Int? = nil) {
        keyboardReveal = nil
        let changedRow = selected?.id != row.id
        selected = row
        if let side { selectedSide = side }
        if let side = quickPreviewSide {
            inspection = nil
            inspectionRequest = nil
            if let path = entryPath(row, side: side) { inspect(path, showContent: true) }
        }
        if properties != nil { compareProperties(row) }
        guard changedRow || preview == nil else { return }
        preview = nil
        previewRequest = nil
        if let error = row.error { notice = error; return }
        guard row.canPreview else { return }
        let pair = ComparisonPair.folder(snapshot.roots, row)
        let request = UUID()
        previewRequest = request
        Task {
            defer { if previewRequest == request { previewRequest = nil } }
            do {
                let content = try await Task.detached(priority: .userInitiated) { try WorkspaceContent.compare(pair) }.value
                if previewRequest == request { preview = content }
            } catch {
                if previewRequest == request { notice = error.localizedDescription }
            }
        }
    }

    @discardableResult
    private func refresh(roots: [String], hidden: Bool? = nil, rules: [FolderIgnoreRule]? = nil,
                         threshold: UInt64?? = nil, keepSelection: Bool = false, afterCopy: Bool = false) async -> Bool {
        guard !scanning && (!applying || afterCopy) else { return false }
        scanning = true
        defer { scanning = false }
        let hideHidden = hidden ?? snapshot.hideHidden
        let activeRules = rules ?? snapshot.rules
        let limit = threshold ?? snapshot.skipAbove
        do {
            let next = try await Task.detached(priority: .userInitiated) {
                try FolderSnapshot.compare(roots, hideHidden: hideHidden, rules: activeRules, skipAbove: limit)
            }.value
            let replacedRoots = roots != snapshot.roots
            let path = keepSelection ? selected?.path : nil
            snapshot = next
            if replacedRoots { updateExpansion() }
            onRefresh(snapshot)
            refreshWatch()
            selected = nil
            preview = nil
            previewRequest = nil
            notice = nil
            if let path, let row = visible.first(where: { $0.path == path }) { select(row) }
            else { closePreview(); properties = nil }
            return true
        } catch {
            notice = error.localizedDescription
            return false
        }
    }

    private func refreshWatch() {
        let paths = snapshot.roots.enumerated().flatMap { side, root in
            [root] + snapshot.rows.compactMap { row -> String? in
                guard (side == 0 ? row.left : row.right) != nil else { return nil }
                return root + "/" + row.path
            }
        }
        watching = FileSnapshot(paths: paths)
    }

    private func stage(_ row: FolderRow, from: Int) {
        staged[row.path] = FolderSnapshot.Copy(path: row.path, from: from)
    }

    private func underClone(_ path: String) -> Bool {
        staged.values.contains { $0.deletions != nil && path.hasPrefix($0.path + "/") }
    }

    private func stageClone(_ row: FolderRow, from: Int) {
        guard !scanning && !applying else { return }
        let roots = snapshot.roots
        scanning = true
        Task {
            defer { scanning = false }
            do {
                let deletions: [String] = try await Task.detached(priority: .userInitiated) {
                    try Core.call("clone_preview", ["roots": roots, "path": row.path, "from": from])
                }.value
                staged = staged.filter { !$0.key.hasPrefix(row.path + "/") }
                staged[row.path] = FolderSnapshot.Copy(path: row.path, from: from, deletions: deletions)
                notice = nil
            } catch { notice = error.localizedDescription }
        }
    }

    private func apply() {
        guard !applying && !scanning, !staged.isEmpty else { return }
        confirming = false
        applying = true
        onWriting(true)
        let copies = staged.values.sorted { $0.path < $1.path }
        let roots = snapshot.roots
        Task {
            defer { applying = false; onWriting(false) }
            do {
                let results: [FolderSnapshot.CopyResult] = try await Task.detached(priority: .userInitiated) {
                    try Core.call("copy", ["roots": roots, "items": copies])
                }.value
                for result in results where result.error == nil { staged.removeValue(forKey: result.path) }
                var errors = results.compactMap { result in result.error.map { "\(result.path): \($0)" } }
                if !(await refresh(roots: roots, afterCopy: true)), let notice { errors.append(notice) }
                if !errors.isEmpty { notice = errors.joined(separator: "\n") }
            } catch { notice = error.localizedDescription }
        }
    }
}

private struct FolderRowLabel: GtkWidgetRepresentable {
    let name: String
    let date: String?
    let size: String
    let height: Double
    let fontSize: Int
    let foreground: UInt32
    let muted: UInt32
    let status: UInt32

    struct LabelStyle: Equatable {
        let text: String?
        let size: Int
        let rgb: UInt32
    }

    final class Labels {
        let dot = Gtk.Label(string: "")
        let name = Gtk.Label(string: "")
        let date = Gtk.Label(string: "")
        let size = Gtk.Label(string: "")
        var previous: [LabelStyle] = []
    }

    func makeCoordinator() -> Labels { Labels() }

    func makeGtkWidget(context: Context) -> Gtk.Widget {
        let box = Gtk.Box(orientation: .horizontal, spacing: 6)
        let labels = context.coordinator
        gtk_widget_set_margin_start(labels.dot.widgetPointer, 8)
        gtk_widget_set_margin_end(labels.size.widgetPointer, 8)
        gtk_widget_set_hexpand(labels.name.widgetPointer, 1)
        gtk_widget_set_size_request(labels.dot.widgetPointer, 6, -1)
        gtk_widget_set_size_request(labels.date.widgetPointer, 108, -1)
        gtk_widget_set_size_request(labels.size.widgetPointer, 62, -1)
        for label in [labels.dot, labels.name, labels.date, labels.size] {
            label.xalign = label === labels.size ? 1 : 0
            gtk_label_set_single_line_mode(label.opaquePointer, 1)
            if label !== labels.dot { gtk_label_set_ellipsize(label.opaquePointer, PANGO_ELLIPSIZE_END) }
            box.add(label)
        }
        return box
    }

    func updateGtkWidget(_ widget: Gtk.Widget, context: Context) {
        let labels = context.coordinator
        let styles: [LabelStyle] = [
            .init(text: "●", size: 8, rgb: status), .init(text: name, size: fontSize, rgb: foreground),
            .init(text: date, size: 10, rgb: muted), .init(text: size, size: 11, rgb: muted),
        ]
        for (index, label) in [labels.dot, labels.name, labels.date, labels.size].enumerated() {
            let style = styles[index]
            let previous = labels.previous.indices.contains(index) ? labels.previous[index] : nil
            if style.text != previous?.text || previous == nil {
                gtk_widget_set_visible(label.widgetPointer, style.text == nil ? 0 : 1)
                label.label = style.text ?? ""
            }
            if style.size != previous?.size || style.rgb != previous?.rgb, let attributes = pango_attr_list_new() {
                pango_attr_list_insert(attributes, pango_attr_size_new_absolute(Int32(style.size) * PANGO_SCALE))
                let r = UInt16((style.rgb >> 16) & 255) * 257
                let g = UInt16((style.rgb >> 8) & 255) * 257
                let b = UInt16(style.rgb & 255) * 257
                pango_attr_list_insert(attributes, pango_attr_foreground_new(r, g, b))
                gtk_label_set_attributes(label.opaquePointer, attributes)
                pango_attr_list_unref(attributes)
            }
        }
        labels.previous = styles
    }

    func sizeThatFits(_ proposal: ProposedViewSize, gtkWidget: Gtk.Widget, context: Context) -> ViewSize {
        // The columns have fixed heights and the filename ellipsizes in GTK.
        ViewSize(proposal.width ?? 180, height)
    }
}
