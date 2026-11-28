import AppKit
import CoreServices
import QuickLookUI
import SwiftUI

enum FolderFilter: String, CaseIterable, Identifiable {
    case all = "All", different = "Different", equal = "Equal", unmatched = "Unmatched"
    case onlyA = "Only A", onlyB = "Only B"
    var id: Self { self }

    func includes(_ row: FolderRow) -> Bool {
        switch self {
        case .all: true
        case .different: row.kind == .modified
        case .equal: row.kind == .same
        case .unmatched: row.kind == .removed || row.kind == .added
        case .onlyA: row.kind == .removed
        case .onlyB: row.kind == .added
        }
    }
}

struct FolderAction: Equatable {
    let side: Int
    var deletions: [String]? = nil
    var isClone: Bool { deletions != nil }
    var direction: String { side == 0 ? "A → B" : "B → A" }
    var title: String { (isClone ? "Clone " : "Copy ") + direction }
}

struct FolderSettings: Codable, Equatable {
    struct Rule: Codable, Equatable, Identifiable {
        var id = UUID()
        var name: String
        var pattern: String
        var enabled = true
    }

    var includeHidden = false
    var rules = [
        Rule(name: "Git metadata", pattern: #"(^|/)\.git(/|$)"#, enabled: false),
        Rule(name: "Build directories", pattern: #"(^|/)(target|build|node_modules)(/|$)"#, enabled: false),
        Rule(name: "Finder metadata", pattern: #"(^|/)\.DS_Store$"#, enabled: false),
    ]
    var quickCompare = false
    var threshold = 500
    var autoExpand = true
    var liveUpdates = true
    var confirmCopy = true
    var largeIcons: Bool?
    var largerText: Bool?
    var alternatingRows: Bool?

    private static let key = "hdiff.folderSettings"

    static func load() -> Self {
        guard let data = UserDefaults.standard.data(forKey: key) else { return Self() }
        return (try? JSONDecoder().decode(Self.self, from: data)) ?? Self()
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.key)
        }
    }

    struct Scan {
        var fields: [String: Any]
        var ignored = 0
    }

    func scan(roots: [String]) async throws -> Scan {
        let expressions = try rules.filter { $0.enabled && !$0.pattern.isEmpty }.map {
            try NSRegularExpression(pattern: $0.pattern)
        }
        var scan = Scan(fields: ["roots": roots, "hide_hidden": !includeHidden])
        if quickCompare { scan.fields["skip_above"] = UInt64(max(1, threshold)) * 1_048_576 }
        guard !expressions.isEmpty || !includeHidden else { return scan }
        let paths: [[String]] = try await Core.request("folder_paths", ["roots": roots])
        let unique = Set(paths.flatMap { $0 })
        var excluded = Set<String>()
        for path in unique {
            let range = NSRange(path.startIndex..., in: path)
            if expressions.contains(where: { $0.firstMatch(in: path, range: range) != nil }) {
                excluded.insert(path)
            }
        }
        scan.ignored = unique.reduce(into: 0) { count, path in
            if (!includeHidden && path.split(separator: "/").contains(where: { $0.hasPrefix(".") })) ||
                FolderRow.ancestors(of: path, includeSelf: true).contains(where: { excluded.contains($0) }) {
                count += 1
            }
        }
        scan.fields["exclude"] = Array(excluded)
        return scan
    }
}

extension FolderRow {
    var isDirectory: Bool { left == .directory || right == .directory }
    var name: String { path.split(separator: "/").last.map(String.init) ?? path }

    static func ancestors(of path: String, includeSelf: Bool = false) -> [String] {
        var ancestors: [String] = includeSelf ? [path] : []
        var value = path[...]
        while let separator = value.lastIndex(of: "/") {
            value = value[..<separator]
            ancestors.append(String(value))
        }
        return ancestors
    }

    var ancestors: [String] { Self.ancestors(of: path) }

    func fileURL(for side: Int, in snapshot: FolderSnapshot) -> URL? {
        let kind = side == 0 ? left : right
        guard let kind else { return nil }
        return URL(fileURLWithPath: snapshot.roots[side], isDirectory: true)
            .appendingPathComponent(path, isDirectory: kind == .directory)
    }
}

extension Workspace {
    func isUnderClone(_ path: String, in item: WorkspaceTab) -> Bool {
        FolderRow.ancestors(of: path).contains { item.staged[$0]?.isClone == true }
    }

    func stageClone(_ row: FolderRow, side: Int, in item: WorkspaceTab) {
        guard let snapshot = item.folder, !item.copying, !isUnderClone(row.path, in: item),
              (side == 0 ? row.left : row.right) == .directory else { return }
        let id = UUID()
        item.cloneRequest = id
        Task {
            do {
                let deletions: [String] = try await Core.request("clone_preview", [
                    "roots": snapshot.roots, "path": row.path, "from": side,
                ])
                guard item.cloneRequest == id, !item.copying, item.folder?.roots == snapshot.roots else { return }
                for path in Array(item.staged.keys) where path.hasPrefix(row.path + "/") {
                    item.staged[path] = nil
                    item.copyErrors[path] = nil
                }
                item.staged[row.path] = FolderAction(side: side, deletions: deletions)
                item.copyErrors[row.path] = nil
            } catch {
                if item.cloneRequest == id { item.error = error.localizedDescription }
            }
        }
    }

    func unstageFolder(_ row: FolderRow, in item: WorkspaceTab) {
        guard !item.copying, !isUnderClone(row.path, in: item) else { return }
        for path in Array(item.staged.keys) where path == row.path || path.hasPrefix(row.path + "/") {
            item.staged[path] = nil
            item.copyErrors[path] = nil
        }
    }

    func openFolderPair(_ row: FolderRow, in item: WorkspaceTab) {
        guard let snapshot = item.folder else { return }
        if row.left == .directory, row.right == .directory,
           let left = row.fileURL(for: 0, in: snapshot), let right = row.fileURL(for: 1, in: snapshot) {
            open([left, right], in: new(.folders, parent: item.id))
        } else if row.canPreview {
            compare(.folder(snapshot.roots, row), in: new(.files, parent: item.id))
        }
    }

    func changeFolderSettings(_ settings: FolderSettings) {
        folderSettings = settings
        settings.save()
        for item in tabs where item.mode == .folders && !item.copying {
            refreshFolders(item)
        }
    }
}

struct FolderReview: View {
    let workspace: Workspace
    @Bindable var tab: WorkspaceTab

    @ViewState private var settings = false
    @ViewState private var summary = false
    @ViewState private var properties: FolderRow?
    @ViewState private var watcher: FolderWatcher?
    @ViewState private var quickLook: FolderQuickLook?
    @ViewState private var selectionSide = 0

    var body: some View {
        Group {
            if let snapshot = tab.folder {
                VStack(spacing: 0) {
                    outline(snapshot)
                    Divider()
                    footer(snapshot)
                }
            } else if tab.busy {
                LoadingView(text: "Comparing folders…")
            } else {
                EmptyState(icon: "folder", title: "Choose two folders") {
                    Button("Open Folders…") { workspace.chooseFiles() }
                }
            }
        }
        .sheet(isPresented: $settings) { FolderSettingsView(workspace: workspace) }
        .sheet(item: $properties) { row in
            if let snapshot = tab.folder { FolderProperties(snapshot: snapshot, row: row) }
        }
        .sheet(isPresented: $summary) { FolderApplySummary(workspace: workspace, tab: tab) }
        .onChange(of: tab.selection) { _, _ in refreshQuickLook() }
        .onChange(of: selectionSide) { _, _ in refreshQuickLook() }
        .onChange(of: tab.filter) { _, _ in clearHiddenSelection() }
        .onChange(of: tab.folderFilter) { _, _ in clearHiddenSelection() }
        .onChange(of: watchedRoots, initial: true) { _, roots in
            watcher = roots.isEmpty ? nil : FolderWatcher(roots: roots) {
                if !tab.copying { workspace.refreshFolders(tab) }
            }
        }
        .onDisappear {
            watcher = nil
            quickLook?.close()
            quickLook = nil
        }
    }

    private var watchedRoots: [String] {
        workspace.folderSettings.liveUpdates ? [tab.a?.path, tab.b?.path].compactMap { $0 } : []
    }

    private func outline(_ snapshot: FolderSnapshot) -> some View {
        let entries = outlineEntries(snapshot)
        return FolderOutline(entries: entries, selection: tab.selection, selectionSide: selectionSide,
                      copying: tab.copying, palette: workspace.changePalette,
                      largeIcons: workspace.folderSettings.largeIcons ?? false,
                      largerText: workspace.folderSettings.largerText ?? false,
                      alternatingRows: workspace.folderSettings.alternatingRows ?? true,
                      select: { path, side in
                          tab.selection = path
                          selectionSide = side
                      },
                      disclose: toggleFolder,
                      open: { workspace.openFolderPair($0, in: tab) },
                      quickLook: toggleQuickLook,
                      properties: showSelectedProperties,
                      stage: stage,
                      unstage: { workspace.unstageFolder($0, in: tab) },
                      fileURL: { $0.fileURL(for: $1, in: snapshot) })
            .overlay {
                if snapshot.rows.isEmpty {
                    Text(tab.ignoredFolderItems > 0 ? "No visible items" : "Both folders are empty")
                        .foregroundStyle(.secondary).allowsHitTesting(false)
                } else if entries.isEmpty {
                    Text("No matching items").foregroundStyle(.secondary).allowsHitTesting(false)
                }
            }
    }

    private var filtering: Bool { !tab.filter.isEmpty || tab.folderFilter != .all }

    private func outlinedRows(_ snapshot: FolderSnapshot) -> [FolderRow] {
        if !filtering {
            return snapshot.rows.filter { row in row.ancestors.allSatisfy { tab.openedFolders.contains($0) } }
        }
        let matching = snapshot.rows.filter {
            tab.folderFilter.includes($0) && (tab.filter.isEmpty || $0.name.localizedCaseInsensitiveContains(tab.filter))
        }
        let paths = Set(matching.flatMap { [$0.path] + $0.ancestors })
        return snapshot.rows.filter { paths.contains($0.path) }
    }

    private func outlineEntries(_ snapshot: FolderSnapshot) -> [FolderOutlineEntry] {
        var descendantCopies: [String: Set<Int>] = [:]
        var pendingDeletions = Set<String>()
        for (path, action) in tab.staged {
            for ancestor in FolderRow.ancestors(of: path) {
                descendantCopies[ancestor, default: []].insert(action.side)
            }
            if let deletions = action.deletions {
                pendingDeletions.formUnion(deletions.map { path + "/" + $0 })
            }
        }
        return outlinedRows(snapshot).map { row in
            let action = tab.staged[row.path]
            let ancestors = row.ancestors
            let parentClone = ancestors.lazy.compactMap { tab.staged[$0] }.first(where: \.isClone)
            return FolderOutlineEntry(row: row,
                                      expanded: tab.openedFolders.contains(row.path) || filtering,
                                      expandable: row.isDirectory && !filtering,
                                      action: action, inheritedSide: parentClone?.side,
                                      partialSides: descendantCopies[row.path] ?? [],
                                      deletedByClone: pendingDeletions.contains(row.path),
                                      copyError: tab.copyErrors[row.path])
        }
    }

    private func toggleFolder(_ path: String) {
        guard !filtering else { return }
        if tab.openedFolders.contains(path) {
            tab.openedFolders.remove(path)
            if tab.selection?.hasPrefix(path + "/") == true { tab.selection = path }
        } else {
            tab.openedFolders.insert(path)
        }
    }

    private func clearHiddenSelection() {
        guard let snapshot = tab.folder, let path = tab.selection else { return }
        if !outlinedRows(snapshot).contains(where: { $0.path == path }) { tab.selection = nil }
    }

    private func stage(_ entry: FolderOutlineEntry, side: Int, clone: Bool) {
        guard !tab.copying else { return }
        let row = entry.row
        tab.selection = row.path
        if clone, entry.permitsClone(from: side) {
            workspace.stageClone(row, side: side, in: tab)
        } else if entry.permitsCopy(from: side) {
            workspace.stage(side)
        }
    }

    private var selectedRow: FolderRow? {
        tab.folder?.rows.first(where: { $0.path == tab.selection })
    }

    private func showSelectedProperties() { properties = selectedRow }

    private func quickLookURLs() -> (urls: [URL], initial: Int) {
        guard let snapshot = tab.folder, let row = selectedRow else { return ([], 0) }
        let side = row.fileURL(for: selectionSide, in: snapshot)
        let urls = (0...1).compactMap { row.fileURL(for: $0, in: snapshot) }
        return (urls, side.flatMap { urls.firstIndex(of: $0) } ?? 0)
    }

    private func toggleQuickLook(side: Int) {
        if let quickLook, quickLook.isVisible {
            quickLook.close()
            self.quickLook = nil
            return
        }
        selectionSide = side
        let preview = quickLookURLs()
        guard !preview.urls.isEmpty else { return }
        quickLook?.close()
        let panel = FolderQuickLook()
        quickLook = panel
        panel.show(urls: preview.urls, initial: preview.initial)
    }

    private func refreshQuickLook() {
        guard let quickLook, quickLook.isVisible else { return }
        let preview = quickLookURLs()
        if preview.urls.isEmpty {
            quickLook.close()
            self.quickLook = nil
        } else {
            quickLook.update(urls: preview.urls, initial: preview.initial)
        }
    }

    private func footer(_ snapshot: FolderSnapshot) -> some View {
        let path = tab.selection
        let row = snapshot.rows.first { $0.path == path }
        let blocked = row == nil || tab.copying || row.map { workspace.isUnderClone($0.path, in: tab) } == true
        return ZStack {
            HStack(spacing: 9) {
                Menu {
                    Button("Expand All Folders") { tab.openedFolders = tab.knownFolders }
                    Button("Collapse All Folders") { tab.openedFolders.removeAll() }
                    Button("Expand Changed Folders") {
                        tab.openedFolders = Set(snapshot.rows.filter { $0.isDirectory && $0.kind != .same }.map(\.path))
                    }
                } label: {
                    Image(systemName: "chevron.down.circle.fill").accessibilityLabel("Folder Expansion")
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().disabled(filtering)
                Menu {
                    Picker("Show", selection: $tab.folderFilter) {
                        ForEach(FolderFilter.allCases) { filter in Text(filter.rawValue).tag(filter) }
                    }
                    Divider()
                    Button("Folder Settings…") { settings = true }
                    Button("Refresh") { workspace.refreshFolders(tab) }.disabled(tab.copying)
                    Divider()
                    Button("Quick Look") { toggleQuickLook(side: selectionSide) }.disabled(tab.selection == nil)
                    Button("Show Properties") { showSelectedProperties() }.disabled(tab.selection == nil)
                } label: { Image(systemName: "ellipsis.circle").accessibilityLabel("Folder Options") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                if tab.copying || tab.busy { ProgressView().controlSize(.small) }
                Spacer()
                if !tab.copyErrors.isEmpty {
                    Text("\(tab.copyErrors.count.formatted()) failed").foregroundStyle(.orange)
                        .help(tab.copyErrors.values.sorted().joined(separator: "\n"))
                }
                if !tab.staged.isEmpty {
                    Text(tab.staged.count == 1 ? "1 item to copy" : "\(tab.staged.count.formatted()) items to copy")
                        .foregroundStyle(.secondary)
                }
                Button("Apply…") {
                    if workspace.folderSettings.confirmCopy || tab.staged.values.contains(where: \.isClone) {
                        summary = true
                    } else {
                        workspace.applyCopies(tab)
                    }
                }
                .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).controlSize(.small)
                .disabled(tab.staged.isEmpty || tab.copying)
            }
            HStack(spacing: 9) {
                actionMenu(for: row, side: 1)
                Button("Clear Copy Direction", systemImage: "xmark.circle") {
                    if let row { workspace.unstageFolder(row, in: tab) }
                }
                .labelStyle(.iconOnly).buttonStyle(.borderless)
                .disabled(blocked || row.map { row in
                    !tab.staged.keys.contains { $0 == row.path || $0.hasPrefix(row.path + "/") }
                } == true)
                actionMenu(for: row, side: 0)
            }
            .disabled(blocked)
        }
        .font(.system(size: 11))
        .padding(.horizontal, 11).frame(height: 32).comparisonBar()
    }

    private func actionMenu(for row: FolderRow?, side: Int) -> some View {
        let direction = side == 0 ? "A to B" : "B to A"
        let source = side == 0 ? row?.left : row?.right
        let destination = side == 0 ? row?.right : row?.left
        return Menu {
            Button("Copy \(direction)") { workspace.stage(side) }
                .disabled(row?.kind == .same || source == .other || (destination != nil && source != destination)
                          || row.map { tab.staged[$0.path]?.isClone == true } == true)
            if let row, source == .directory {
                Button("Clone \(direction)…") { workspace.stageClone(row, side: side, in: tab) }
            }
        } label: {
            Image(systemName: side == 0 ? "arrowtriangle.right" : "arrowtriangle.left")
                .accessibilityLabel("Copy \(direction)")
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .disabled(source == nil)
        .help("Copy \(direction)")
    }
}

private struct FolderApplySummary: View {
    let workspace: Workspace
    let tab: WorkspaceTab
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let paths = tab.staged.keys.sorted()
        let groupTitles = ["Copy A → B", "Copy B → A", "Clone A → B", "Clone B → A"]
        let grouped = Dictionary(grouping: paths) { tab.staged[$0]?.title ?? "" }
        VStack(alignment: .leading, spacing: 12) {
            Text("Apply Folder Changes").font(.headline)
            Text(tab.staged.values.contains(where: \.isClone)
                 ? "Cloning replaces the entire destination folder."
                 : "Matching files in the destination may be replaced.")
                .foregroundStyle(.secondary)
            List {
                ForEach(groupTitles, id: \.self) { title in
                    if let entries = grouped[title] {
                        Section(title) {
                            ForEach(entries, id: \.self) { path in
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(path).fontWeight(.medium)
                                    ForEach(tab.staged[path]?.deletions ?? [], id: \.self) { removed in
                                        Label(removed, systemImage: "trash")
                                            .font(.caption).foregroundStyle(.red)
                                    }
                                }
                                .padding(.vertical, 3)
                            }
                        }
                    }
                }
            }.frame(minHeight: 170)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply \(paths.count) Operations") {
                    workspace.applyCopies(tab)
                    dismiss()
                }.buttonStyle(.borderedProminent).disabled(paths.isEmpty)
            }
        }
        .padding(18).frame(width: 530, height: 320)
    }
}

private struct FolderSettingsView: View {
    let workspace: Workspace
    @Environment(\.dismiss) private var dismiss
    @ViewState private var draft: FolderSettings

    init(workspace: Workspace) {
        self.workspace = workspace
        _draft = ViewState(initialValue: workspace.folderSettings)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Folder Settings").font(.headline)
            Toggle("Include hidden files and folders", isOn: $draft.includeHidden)
            Toggle("Automatically expand changes", isOn: $draft.autoExpand)
            Toggle("Update when folder contents change", isOn: $draft.liveUpdates)
            Toggle("Show summary before copying", isOn: $draft.confirmCopy)
            HStack(spacing: 18) {
                Toggle("Large icons", isOn: Binding(
                    get: { draft.largeIcons ?? false }, set: { draft.largeIcons = $0 }
                ))
                Toggle("Larger text", isOn: Binding(
                    get: { draft.largerText ?? false }, set: { draft.largerText = $0 }
                ))
                Toggle("Alternating rows", isOn: Binding(
                    get: { draft.alternatingRows ?? true }, set: { draft.alternatingRows = $0 }
                ))
            }
            HStack {
                Toggle("Assume same-size files are equal above", isOn: $draft.quickCompare)
                TextField("MiB", value: $draft.threshold, format: .number).frame(width: 65).disabled(!draft.quickCompare)
                Text("MiB").foregroundStyle(.secondary)
            }
            Divider()
            HStack {
                Text("Ignore Patterns").font(.headline)
                Spacer()
                Button("Add Ignore Pattern", systemImage: "plus") {
                    draft.rules.append(.init(name: "", pattern: ""))
                }.labelStyle(.iconOnly)
            }
            List {
                ForEach($draft.rules) { $rule in
                    HStack {
                        Toggle("Enabled", isOn: $rule.enabled).labelsHidden()
                        TextField("Name", text: $rule.name).frame(width: 135)
                        TextField("Regular expression", text: $rule.pattern)
                            .font(.system(.body, design: .monospaced))
                        Button("Remove Pattern", systemImage: "minus.circle") {
                            draft.rules.removeAll { $0.id == rule.id }
                        }.labelStyle(.iconOnly).buttonStyle(.borderless)
                    }
                }
            }.frame(minHeight: 125)
            HStack {
                if !valid { Text("Enter valid regular expressions.").foregroundStyle(.orange) }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply") {
                    workspace.changeFolderSettings(draft)
                    dismiss()
                }.keyboardShortcut(.defaultAction).disabled(!valid)
            }
        }
        .padding(20).frame(width: 555)
    }

    private var valid: Bool {
        draft.rules.allSatisfy { !$0.enabled || (try? NSRegularExpression(pattern: $0.pattern)) != nil }
    }
}

private struct FolderProperties: View {
    let snapshot: FolderSnapshot
    let row: FolderRow
    @Environment(\.dismiss) private var dismiss
    @ViewState private var properties: [FileSystemProperties] = []

    private let keys = ["Kind", "Size", "Created", "Modified", "Owner", "Group", "Permissions",
                        "Hidden", "Locked", "Symbolic Link"]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(row.name).font(.headline)
            if properties.count == 2 {
                ScrollView {
                    Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 13, verticalSpacing: 7) {
                        GridRow {
                            Text("Property").font(.caption.weight(.semibold))
                            path(0)
                            path(1)
                        }
                        Divider()
                        ForEach(keys.filter { properties[0].details[$0] != nil || properties[1].details[$0] != nil }, id: \.self) { key in
                            values(key, a: properties[0].details[key], b: properties[1].details[key],
                                   changed: properties[0].details[key] != properties[1].details[key])
                        }
                        if !attributeKeys.isEmpty {
                            Divider()
                            Text("Extended Attributes").font(.caption.weight(.semibold)).gridCellColumns(3)
                            ForEach(attributeKeys, id: \.self) { key in
                                let a = properties[0].attributes[key], b = properties[1].attributes[key]
                                values(key, a: a?.display, b: b?.display, changed: a != b)
                            }
                        }
                    }
                    .padding(.horizontal, 2)
                    .textSelection(.enabled)
                }
            } else {
                LoadingView(text: "Reading file properties…")
            }
            HStack { Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.defaultAction) }
        }
        .padding(18).frame(width: 700, height: 375)
        .task {
            let urls = [0, 1].map { row.fileURL(for: $0, in: snapshot) }
            properties = await Task.detached { urls.map(FileSystemProperties.read) }.value
        }
    }

    private var attributeKeys: [String] {
        Set(properties.flatMap { $0.attributes.keys }).sorted()
    }

    private func path(_ side: Int) -> some View {
        Group {
            if let url = properties[side].url {
                Menu {
                    PathActions(input: .file(url))
                } label: {
                    Text((side == 0 ? "A   " : "B   ") + url.lastPathComponent)
                        .lineLimit(1).truncationMode(.middle).font(.caption.weight(.semibold))
                }
                .menuStyle(.borderlessButton).help(url.path)
            } else {
                Text(side == 0 ? "A   Missing" : "B   Missing").font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func values(_ key: String, a: String?, b: String?, changed: Bool) -> some View {
        GridRow {
            Text(key).font(.caption.weight(.medium)).foregroundStyle(.secondary)
            detail(a, changed: changed)
            detail(b, changed: changed)
        }
    }

    private func detail(_ value: String?, changed: Bool) -> some View {
        Text(value ?? "—")
            .font(.caption.monospacedDigit())
            .foregroundStyle(value == nil ? Color.secondary : changed ? .comparisonAccent : .primary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

@MainActor
private final class FolderQuickLook: NSObject, QLPreviewPanelDataSource {
    private var urls: [URL] = []

    var isVisible: Bool {
        guard QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared() else { return false }
        return panel.dataSource === self && panel.isVisible
    }

    func show(urls: [URL], initial: Int) {
        guard let panel = QLPreviewPanel.shared() else { return }
        panel.dataSource = self
        update(urls: urls, initial: initial)
        panel.makeKeyAndOrderFront(nil)
    }

    func update(urls: [URL], initial: Int) {
        guard QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(),
              panel.dataSource === self, !urls.isEmpty else { return }
        if urls != self.urls {
            self.urls = urls
            panel.reloadData()
        }
        if urls.indices.contains(initial) { panel.currentPreviewItemIndex = initial }
    }

    func close() {
        guard QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(),
              panel.dataSource === self else { return }
        panel.orderOut(nil)
        panel.dataSource = nil
    }

    nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        MainActor.assumeIsolated { urls.count }
    }

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        MainActor.assumeIsolated { urls.indices.contains(index) ? urls[index] as NSURL : nil }
    }
}

@MainActor
final class FolderWatcher {
    private var stream: FSEventStreamRef?
    private var pending: Task<Void, Never>?
    private let update: () -> Void

    init?(roots: [String], update: @escaping () -> Void) {
        self.update = update
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer |
                                              kFSEventStreamCreateFlagWatchRoot)
        guard let stream = FSEventStreamCreate(nil, { _, info, _, _, _, _ in
            guard let info else { return }
            MainActor.assumeIsolated {
                Unmanaged<FolderWatcher>.fromOpaque(info).takeUnretainedValue().schedule()
            }
        }, &context, roots as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.3, flags) else { return nil }
        self.stream = stream
        FSEventStreamSetDispatchQueue(stream, .main)
        if !FSEventStreamStart(stream) { return nil }
    }

    deinit {
        pending?.cancel()
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
    }

    private func schedule() {
        pending?.cancel()
        pending = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            self?.update()
        }
    }
}


struct FolderTitleControls: View {
    @Bindable var tab: WorkspaceTab

    var body: some View {
        HStack(spacing: 7) {
            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Filter Item Name", text: $tab.filter)
                    .textFieldStyle(.plain)
                if !tab.filter.isEmpty {
                    Button("Clear Filter", systemImage: "xmark.circle.fill") { tab.filter = "" }
                        .labelStyle(.iconOnly).buttonStyle(.borderless).foregroundStyle(.secondary)
                }
            }
            .font(.system(size: 11))
            .padding(.horizontal, 8)
            .frame(width: 146, height: 26)
            .background(.regularMaterial, in: Capsule())
            .overlay { Capsule().strokeBorder(.primary.opacity(0.09), lineWidth: 0.6) }
            ComparisonPill {
                filter(.different, label: "Different Items", symbol: "rectangle.split.2x1.fill")
                filter(.equal, label: "Equal Items", symbol: "rectangle.split.2x1")
                filter(.unmatched, label: "Unmatched Items", symbol: "arrow.left.and.right")
            }
        }
    }

    private func filter(_ filter: FolderFilter, label: String, symbol: String) -> some View {
        ComparisonIconButton(title: label, symbol: symbol, active: tab.folderFilter == filter) {
            tab.folderFilter = tab.folderFilter == filter ? .all : filter
        }
    }
}
