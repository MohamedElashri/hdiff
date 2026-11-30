import Foundation
import SwiftCrossUI

struct GitScreen: View {
    @State private var snapshot: RepositorySnapshot
    @State private var a: String
    @State private var b: String
    @State private var appliedRevision: RevisionRequest
    @AppStorage("linuxGitLiveUpdates") private var liveUpdates = true
    @Environment(\.workspaceTabOptions) private var tabOptions
    @State private var firstAppearance = FirstAppearance()
    @State private var filter = ""
    @State private var filterKind: ChangeFilter? = .all
    @State private var collapsed: Set<String> = []
    @State private var outlineCache = WorkspaceOutlineCache<OutlineRequest, [FileEntry]>()
    @State private var showingFileList = true
    @State private var showingTreeControls = false
    @State private var fileListWidth = 210.0
    @State private var historyWidth = 230.0
    @State private var fileReview = FileReview()
    @State private var refreshRequest: UUID?
    @State private var updatingIndex = false
    @State private var browsing = false
    @State private var browsingChangeset = false
    @State private var showingHistory = false
    @State private var historyQuery = ""
    @State private var submittedHistoryQuery = ""
    @State private var historyLimit = 100
    @State private var historyRequest: UUID?
    @State private var commits: [GitCommit] = []
    @State private var firstCommit: GitCommit?
    @State private var notice: String?
    let width: Double
    let active: Bool
    let palette: ComparisonPalette
    let textEditRevision: Int
    let reviewActions: InlineReviewActions
    let open: @MainActor @Sendable (WorkspaceContent) -> Void
    let onRefresh: @MainActor @Sendable (String, String, String) -> Void

    private final class FirstAppearance: ObservableObject {
        var restoredSelection = false
    }

    private struct FileReview {
        var selected: GitRow?
        var preview: WorkspaceContent?
        var request: UUID?
    }

    private var selected: GitRow? { fileReview.selected }
    private var preview: WorkspaceContent? { fileReview.preview }
    private var previewRequest: UUID? { fileReview.request }

    private enum ChangeFilter: String, CaseIterable, CustomStringConvertible {
        case all = "All Changes", modified = "Modified", added = "Added", removed = "Removed"
        var description: String { rawValue }
        func includes(_ row: GitRow) -> Bool { self == .all || row.kind.rawValue == rawValue }
    }

    private struct FileEntry: Identifiable {
        let path: String
        let depth: Int
        let row: GitRow?
        var id: String { (row == nil ? "directory:" : "file:") + path }
    }

    private struct RevisionRequest: Equatable, Sendable {
        let root: String
        let a: String
        let b: String
    }

    private struct WatchStamp: Equatable, Sendable {
        let status: [String?]
        let files: FileSnapshot

        static func read(_ snapshot: RepositorySnapshot) -> Self {
            let reference = snapshot.reference
            let roots = Set([0, 1].compactMap { reference.workingCopyRoot(side: $0) }).sorted()
            let metadata = snapshot.metadataRoots.flatMap { root in
                [root + "/index", root + "/HEAD", root + "/packed-refs", root + "/refs/heads"]
            }
            let paths = roots.flatMap { root in snapshot.rows.map { root + "/" + $0.id } }
            let status = roots.map { root in
                LocalGit.run(["status", "--porcelain=v1", "-z", "--untracked-files=all"],
                             in: URL(fileURLWithPath: root, isDirectory: true))
            }
            return Self(status: status, files: FileSnapshot(paths: metadata + paths))
        }
    }

    init(snapshot: RepositorySnapshot, a: String, b: String, width: Double, palette: ComparisonPalette,
         active: Bool, textEditRevision: Int, reviewActions: InlineReviewActions,
         open: @escaping @MainActor @Sendable (WorkspaceContent) -> Void,
         onRefresh: @escaping @MainActor @Sendable (String, String, String) -> Void) {
        _snapshot = State(wrappedValue: snapshot)
        _a = State(wrappedValue: a)
        _b = State(wrappedValue: b)
        _appliedRevision = State(wrappedValue: RevisionRequest(root: snapshot.reference.root, a: a, b: b))
        self.width = width
        self.active = active
        self.palette = palette
        self.textEditRevision = textEditRevision
        self.reviewActions = reviewActions
        self.open = open
        self.onRefresh = onRefresh
    }

    var body: some View {
        Group {
            if browsing {
                RepositoryBrowser(root: snapshot.reference.root, palette: palette, close: { browsing = false }, open: open,
                    initialRange: browsingChangeset ? .init(from: snapshot.reference.resolvedA,
                        to: snapshot.reference.resolvedB ?? snapshot.reference.workingTreeHead ?? "Empty Tree") : nil)
            } else {
                changes
            }
        }
        .onChange(of: textEditRevision) {
            refresh(root: snapshot.reference.root, keepSelection: selected?.id)
        }
        .onAppear {
            guard !firstAppearance.restoredSelection else { return }
            firstAppearance.restoredSelection = true
            guard let path = tabOptions?.wrappedValue.inlineText?.key ?? tabOptions?.wrappedValue.inlineImage?.key
                    ?? tabOptions?.wrappedValue.gitFile else {
                if let first = snapshot.rows.first { select(first) }
                return
            }
            guard let row = snapshot.rows.first(where: { $0.id == path }) else {
                if reviewLocked { notice = "The file for the staged choices is no longer in this changeset." }
                tabOptions?.wrappedValue.inlineText = nil
                tabOptions?.wrappedValue.inlineImage = nil
                if let first = snapshot.rows.first { select(first) }
                return
            }
            select(row)
            if tabOptions?.wrappedValue.gitHistory == true { loadHistory() }
        }
        .onChange(of: showingHistory) { tabOptions?.wrappedValue.gitHistory = showingHistory }
        .taskWhilePageVisible(id: watchRequest) {
            guard let request = watchRequest else { return }
            await watch(request)
        }
    }

    private var watchRequest: RevisionRequest? {
        let repo = snapshot.reference
        let working = repo.workingCopyRoot(side: 0) != nil || repo.workingCopyRoot(side: 1) != nil
        let index = repo.resolvedA == "Git Index" || repo.resolvedB == "Git Index"
        return active && !comparisonLocked && liveUpdates && !browsing && refreshRequest == nil && (working || index) ? appliedRevision : nil
    }

    private var reviewLocked: Bool { tabOptions?.wrappedValue.inlineText?.options.staged != nil }
    private var comparisonLocked: Bool { reviewLocked || updatingIndex }

    private func watch(_ request: RevisionRequest) async {
        let initial = snapshot
        var last = await Task.detached(priority: .utility) { WatchStamp.read(initial) }.value
        while !Task.isCancelled {
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            let current = snapshot
            let stamp = await Task.detached(priority: .utility) { WatchStamp.read(current) }.value
            guard !Task.isCancelled, watchRequest == request else { return }
            guard stamp != last else { continue }
            last = stamp
            do {
                let next = try await Task.detached(priority: .utility) {
                    try RepositorySnapshot.compare(request.root, request.a, request.b)
                }.value
                guard !Task.isCancelled, watchRequest == request else { return }
                let path = selected?.id
                snapshot = next
                if let path, let row = next.rows.first(where: { $0.id == path }) { select(row, refreshHistory: false) }
                else { clearSelection() }
                onRefresh(next.reference.root, request.a, request.b)
            } catch {
                if !Task.isCancelled { notice = error.localizedDescription }
            }
        }
    }

    private var changes: some View {
        VStack(spacing: 0) {
            WorkspaceHeading(title: pathName(snapshot.reference.root), detail: statusDetail, palette: palette) {
                PathPickerButton(title: "Open Git Repository", directories: true,
                                 onPick: { refresh(root: $0) }) {
                    Text("Open Repository").padding(5)
                }
                .disabled(comparisonLocked)
                Button("Browse Repository") { browsingChangeset = false; browsing = true }.disabled(comparisonLocked)
                Button("Changeset Commits") { browsingChangeset = true; browsing = true }.disabled(comparisonLocked)
                Button(showingHistory ? "Hide File History" : "File History") {
                    if showingHistory { showingHistory = false; historyRequest = nil } else { loadHistory() }
                }
                .disabled(selected == nil)
                ChromeButton(title: "File List", icon: .sidebar, palette: palette, active: showingFileList) { showingFileList.toggle() }
                Button("Tree") { showingTreeControls.toggle() }
            }
            HStack(spacing: 8) {
                SideBadge(side: 0, palette: palette)
                TextField("Commit or branch", text: $a).frame(width: 150)
                    .disabled(updatingIndex)
                SideBadge(side: 1, palette: palette)
                TextField("Working Copy", text: $b).frame(width: 150)
                    .disabled(updatingIndex)
                Button("Compare") { refresh(root: snapshot.reference.root) }.disabled(comparisonLocked)
                Spacer(minLength: 4)
                Picker(of: ChangeFilter.allCases, selection: $filterKind).frame(width: 119)
                WorkspaceNameFilter(filter: $filter).frame(width: 175)
                Button(liveUpdates ? "Live On" : "Live Off") { liveUpdates.toggle() }.help("Live Working Copy Updates")
            }
            .padding(8)
            if showingTreeControls {
                HStack(spacing: 6) {
                    Button("Expand All") { collapsed = [] }
                    Button("Collapse All") { collapsed = allDirectories }
                    Spacer(minLength: 0)
                }.padding(6).background(palette.card)
            }
            palette.rule.frame(height: 1)
            HStack(spacing: 0) {
                if showingFileList {
                    WorkspaceRows(rows: fileEntries, width: fileListWidth, palette: palette, rowHeight: 28) { entry, width in
                        fileRow(entry, width: width)
                    }.frame(width: fileListWidth)
                    ResizeGrip { fileListWidth = min(310, max(145, fileListWidth + $0)) }
                }
                SummaryPreview(title: previewRequest != nil ? "Loading File Comparison…" : (selected?.title ?? "Select a changed file"), content: preview,
                               width: width - (showingFileList ? fileListWidth + ResizeGrip.thickness : 0)
                                            - (showingHistory ? historyWidth + ResizeGrip.thickness : 0),
                               palette: palette, open: open,
                               inline: updatingIndex ? nil : selected.map { InlineReview(key: $0.id, actions: reviewActions) })
                if showingHistory {
                    ResizeGrip { historyWidth = min(290, max(155, historyWidth - $0)) }
                    historyPanel.frame(width: historyWidth)
                }
            }
            if let notice { WorkspaceNotice(message: notice, palette: palette) { self.notice = nil } }
            if preview == nil, previewRequest == nil, reviewLocked {
                Button("Discard Staged Choices") { tabOptions?.wrappedValue.inlineText = nil }
                    .padding(8)
            }
            if indexAction != nil || selected != nil {
                palette.rule.frame(height: 1)
                HStack(spacing: 7) {
                    if let selected {
                        Button("Copy Path") { copyText(selected.id) }
                        if let submodule = selected.submodule {
                            Button("Open Submodule Changes") { openSubmodule(submodule) }.disabled(submodule.checkout == nil)
                        }
                    }
                    Spacer(minLength: 0)
                    if let stage = indexAction {
                        Button(stage ? "Stage Selected File" : "Unstage Selected File") {
                            guard let selected else { return }
                            updateIndex(selected, stage: stage)
                        }
                        .disabled(selected == nil || comparisonLocked || refreshRequest != nil)
                        .help(stage ? "Stage the complete working-copy change for this file." : "Remove this file’s staged changes from the index.")
                    }
                }
                .padding(6)
            }
        }
    }

    private var statusDetail: String {
        if updatingIndex { return "Updating Git Index…" }
        if refreshRequest != nil { return "Reading Git Changes…" }
        return "\(snapshot.rows.count) changed files"
    }

    private var indexAction: Bool? {
        let reference = snapshot.reference
        if reference.resolvedA == "Git Index", reference.resolvedB == nil { return true }
        if reference.resolvedB == "Git Index",
           reference.workingTreeHead == nil || reference.resolvedA == reference.workingTreeHead { return false }
        return nil
    }

    private struct OutlineRequest: Equatable {
        let revision: UUID
        let filter: String
        let kind: ChangeFilter
        let collapsed: Set<String>
    }

    private var fileEntries: [FileEntry] {
        let allowsCollapse = filter.isEmpty && (filterKind ?? .all) == .all
        let request = OutlineRequest(revision: snapshot.outline.revision, filter: filter, kind: filterKind ?? .all,
                                     collapsed: allowsCollapse ? collapsed : [])
        return outlineCache.value(for: request) {
            var directories: Set<String> = []
            var entries: [FileEntry] = []
            for entry in snapshot.outline.entries {
                let row = entry.row
                guard request.kind.includes(row),
                      request.filter.isEmpty || row.title.localizedCaseInsensitiveContains(request.filter) else { continue }
                var hidden = false
                for (depth, path) in entry.parents.enumerated() {
                    if directories.insert(path).inserted { entries.append(FileEntry(path: path, depth: depth, row: nil)) }
                    if request.collapsed.contains(path) { hidden = true; break }
                }
                if !hidden { entries.append(FileEntry(path: row.id, depth: entry.parents.count, row: row)) }
            }
            return entries
        }
    }

    private var allDirectories: Set<String> {
        Set(snapshot.outline.entries.flatMap(\.parents))
    }

    private func fileRow(_ entry: FileEntry, width: Double) -> some View {
        let title = entry.row.map { $0.a != nil && $0.b != nil && $0.a != $0.b ? $0.title : pathName(entry.path) }
            ?? pathName(entry.path)
        let symbol = entry.row == nil ? (collapsed.contains(entry.path) ? "▸" : "▾") : "●"
        let highlight: NativeTreeRow.Highlight = entry.row?.id == selected?.id && selected != nil ? .selected : .none
        let cell = NativeTreeRow.Cell(x: 0, width: max(0, width - 12), title: title,
                                      symbol: symbol, symbolColor: entry.row.map { palette.accentRGB(for: $0.kind) },
                                      indent: entry.depth * 12 + 8, highlight: highlight,
                                      enabled: entry.row != nil || (filter.isEmpty && (filterKind ?? .all) == .all),
                                      tooltip: entry.row?.title ?? entry.path, select: {
            if let row = entry.row { select(row) }
            else if !collapsed.insert(entry.path).inserted { collapsed.remove(entry.path) }
        }, actions: { rowActions(entry) })
        return NativeTreeRow(width: cell.width, height: 28, palette: palette, cells: [cell])
    }

    private func rowActions(_ entry: FileEntry) -> [ContextAction] {
        guard let row = entry.row else { return [] }
        return [
            .init(title: "Show File History") { select(row); loadHistory() },
            .init(title: "Copy Path") { copyText(row.id) }
        ]
    }

    private var historyPanel: some View {
        VStack(spacing: 0) {
            TextField("Search file history", text: $historyQuery).padding(6)
            HStack {
                Text(firstCommit == nil ? "Select two revisions" : "Select the second revision")
                    .font(.system(size: 11)).foregroundColor(palette.muted)
                Button("Search") { loadHistory() }
            }
            .padding(.bottom, 5)
            palette.rule.frame(height: 1)
            HistoryRevisionList(revisions: commits, width: historyWidth, palette: palette, first: $firstCommit, comparePrevious: { revision in
                let reference = snapshot.reference
                openHistoryComparison {
                    try WorkspaceContent.compare(.history(reference, reference.previousFileRevision(revision), revision))
                }
            }) { first, second in
                let pair = ComparisonPair.history(snapshot.reference, first, second)
                openHistoryComparison { try WorkspaceContent.compare(pair) }
            }
            if commits.count >= historyLimit {
                Button("Load Older Revisions") { loadHistory(older: true) }.padding(6)
            }
        }
    }

    private func refresh(root: String, keepSelection: String? = nil) {
        guard !comparisonLocked else { return }
        let request = UUID()
        refreshRequest = request
        let left = a.isEmpty ? "HEAD" : a
        let right = b.isEmpty ? "Working Copy" : b
        Task {
            defer { if refreshRequest == request { refreshRequest = nil } }
            do {
                let next = try await Task.detached(priority: .userInitiated) {
                    try RepositorySnapshot.compare(root, left, right)
                }.value
                guard refreshRequest == request, !reviewLocked else { return }
                if next.reference.root != snapshot.reference.root { collapsed = [] }
                snapshot = next
                appliedRevision = RevisionRequest(root: next.reference.root, a: left, b: right)
                onRefresh(snapshot.reference.root, left, right)
                clearSelection()
                notice = nil
                if let keepSelection, let row = next.rows.first(where: { $0.id == keepSelection }) { select(row) }
            } catch {
                if refreshRequest == request { notice = error.localizedDescription }
            }
        }
    }

    private func clearSelection() {
        if let tabOptions {
            var options = tabOptions.wrappedValue
            options.inlineText = nil
            options.inlineImage = nil
            options.gitFile = nil
            options.gitHistory = false
            tabOptions.wrappedValue = options
        }
        fileReview = FileReview()
        showingHistory = false
        firstCommit = nil
        historyRequest = nil
    }

    private func updateIndex(_ row: GitRow, stage: Bool) {
        guard !comparisonLocked, refreshRequest == nil else { return }
        let root = snapshot.reference.root
        updatingIndex = true
        reviewActions.saving(true)
        notice = nil
        Task { @MainActor in
            defer { reviewActions.saving(false) }
            do {
                try await Task.detached(priority: .userInitiated) {
                    let _: Core.Empty = try Core.call("git_update_index", ["root": root, "row": row, "stage": stage])
                }.value
                updatingIndex = false
                // Reopen the index view the action came from even if the revision fields contain edits.
                a = stage ? "Git Index" : "HEAD"
                b = stage ? "Working Copy" : "Git Index"
                clearSelection()
                refresh(root: root)
            } catch {
                updatingIndex = false
                notice = error.localizedDescription
            }
        }
    }

    private func select(_ row: GitRow, refreshHistory: Bool = true) {
        guard !updatingIndex else { return }
        if reviewLocked, let selected {
            if selected.id != row.id { notice = "Save or reset the staged choices before selecting another file." }
            return
        }
        if let tabOptions {
            var options = tabOptions.wrappedValue
            if options.inlineText?.key != row.id { options.inlineText = nil }
            if options.inlineImage?.key != row.id { options.inlineImage = nil }
            options.gitFile = row.id
            tabOptions.wrappedValue = options
        }
        let pair = ComparisonPair.git(snapshot.reference, row)
        let request = UUID()
        fileReview = FileReview(selected: row, request: request)
        Task {
            do {
                let content = try await Task.detached(priority: .userInitiated) { try WorkspaceContent.compare(pair) }.value
                if previewRequest == request {
                    if case .image = content {} else { tabOptions?.wrappedValue.inlineImage = nil }
                    fileReview = FileReview(selected: row, preview: content)
                }
            } catch {
                if previewRequest == request {
                    fileReview = FileReview(selected: row)
                    notice = error.localizedDescription
                }
            }
        }
        if showingHistory && refreshHistory { loadHistory() }
    }

    private func openSubmodule(_ submodule: GitRow.Submodule) {
        guard let checkout = submodule.checkout else { return }
        let a = submodule.a.map { $0.dirty ? "Working Copy" : $0.commit } ?? "Empty Tree"
        let b = submodule.b.map { $0.dirty ? "Working Copy" : $0.commit } ?? "Empty Tree"
        do { open(.git(try .compare(checkout, a, b), a, b)) }
        catch { notice = error.localizedDescription }
    }

    private func openHistoryComparison(_ load: @escaping @Sendable () throws -> WorkspaceContent) {
        Task {
            do { open(try await Task.detached(priority: .userInitiated, operation: load).value) }
            catch { notice = error.localizedDescription }
        }
    }

    private func loadHistory(older: Bool = false) {
        guard let selected, !older || historyRequest == nil else { return }
        let historySnapshot = snapshot
        let limit = older ? historyLimit + 50 : 100
        let query = older ? submittedHistoryQuery : historyQuery
        let request = UUID()
        historyRequest = request
        showingHistory = true
        if !older {
            firstCommit = nil
            commits = []
        }
        Task {
            defer { if historyRequest == request { historyRequest = nil } }
            do {
                let results = try await Task.detached(priority: .userInitiated) {
                    try historySnapshot.history(selected, query: query, limit: limit)
                }.value
                guard historyRequest == request else { return }
                commits = results
                historyLimit = limit
                submittedHistoryQuery = query
            } catch { if historyRequest == request { notice = error.localizedDescription } }
        }
    }
}
