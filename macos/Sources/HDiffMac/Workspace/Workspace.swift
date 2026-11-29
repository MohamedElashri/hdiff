import AppKit
import HDiffIntake
import Foundation
import Observation

enum Mode: String, CaseIterable, Identifiable {
    case files = "Compare Files", folders = "Compare Folders", git = "Git Changes", merge = "Merge Text"
    var id: Self { self }
    var icon: String {
        switch self {
        case .files: "rectangle.split.2x1"
        case .folders: "folder"
        case .git: "point.3.connected.trianglepath.dotted"
        case .merge: "arrow.triangle.merge"
        }
    }
}

enum ImageMode: String, CaseIterable, Identifiable {
    case twoUp = "Two Up", oneUp = "One Up", split = "Split", difference = "Difference"
    var id: Self { self }
    var symbol: String {
        switch self {
        case .twoUp: "rectangle.split.2x1"
        case .oneUp: "rectangle.on.rectangle"
        case .split: "square.lefthalf.filled"
        case .difference: "circle.hexagongrid.fill"
        }
    }

}

@MainActor @Observable
final class WorkspaceTab: Identifiable {
    let id = UUID()
    @ObservationIgnored weak var owner: Workspace?
    var parent: UUID?
    var mode: Mode {
        didSet {
            if mode == .merge && oldValue != .merge { wrap = true }
        }
    }
    var a: Input?
    var b: Input?
    var base: Input?
    var shelf: [Input] = []
    var showShelf = ShelfVisibility.current == .visible
    var label: String?
    var requests: [IntakeRequest] = []
    @ObservationIgnored var ownedSnapshots: [IntakeDirectory] = []
    var externalChanges: [IntakeRequest.Entry] = []
    var incomingGroup: String?
    var selectedExternalChange: UUID?
    var pair: Pair?
    var comparison: Comparison?
    var revision = UUID()
    @ObservationIgnored var viewport = DiffViewportState()
    var error: String?
    var notice: String?
    var busy = false
    var updatingPreview = false
    @ObservationIgnored var request = UUID()
    @ObservationIgnored var previewRequest = UUID()
    @ObservationIgnored var imageRequest = UUID()
    @ObservationIgnored var historyRequest = UUID()

    var layout = DiffLayout.blocks
    var wrap = false
    var numbers = true
    var collapse = false
    var whitespace = false
    var textProcessing = TextProcessing()
    var syntaxLanguage: String?
    var invisibleCharacters = InvisibleCharacters.hidden
    var readerMode = false
    var showChanges = false
    var selectedChange = 0
    var jump = 0
    var search = ""
    var searchSide = TextSearchSide.a
    var find = 0
    var findBackward = false
    var showSearch = false
    var textChoices: [Int: MergeChoice] = [:]
    var savingTextEdits = false
    var textPreviewNeedsRefresh = false
    var textUndoRevision = 0
    @ObservationIgnored let textUndoManager: UndoManager = {
        let manager = UndoManager()
        manager.groupsByEvent = false
        return manager
    }()

    var folder: FolderSnapshot?
    var repository: RepoSnapshot?
    var gitRoot: URL?
    var gitPath: String?
    var refA = "HEAD"
    var refB = ""
    var selection: String?
    var filter = ""
    var staged: [String: FolderAction] = [:]
    var folderFilter = FolderFilter.all
    var ignoredFolderItems = 0
    var openedFolders: Set<String> = []
    var knownFolders: Set<String> = []
    @ObservationIgnored var cloneRequest = UUID()
    var copyErrors: [String: String] = [:]
    var copying = false
    var showHistory = false
    var history: [Commit] = []
    var historyLimit = 50
    var historyQuery = ""
    var selectedCommit: String?

    var merge: MergeResult?
    @ObservationIgnored var recoveringMerge: MergeRecovery?
    var choices: [Int: MergeChoice] = [:]
    var activePart: Int?
    var output: URL?
    var saved: String?
    var imageConflict = false
    var keepImage: Int?
    var savedImage: Int?

    var imageMode = ImageMode.twoUp
    @ObservationIgnored var imagePreload: Task<Void, Never>?
    @ObservationIgnored var preloadedImages: [ImagePreviewKey: Comparison] = [:]
    var alignment = ImageAlignment.center
    var imageShiftX = 0
    var imageShiftY = 0
    var imageRegistration = ImageRegistrationSession()
    var absolute = true
    var imageInfo: ImageDetails?
    var imageBusy = false
    var opacity = 0.68
    var splitTop = 0.5
    var splitBottom = 0.5
    var imageSide = 0
    var imageZoom = 1.0
    var imageZoomMode = ImageZoomMode.adaptive
    var imageCenter = CGPoint(x: 0.5, y: 0.5)
    var imageVertical = false
    var imageBackground = 0
    var maskColor = ImageMaskColor.palette
    var blink = false
    var blinkInterval = 500
    var inspect = false

    init(mode: Mode = .files, parent: UUID? = nil) {
        self.mode = mode
        self.parent = parent
        wrap = mode == .merge
    }

    var title: String {
        if let label { return label }
        if !externalChanges.isEmpty { return "Changeset" }
        switch mode {
        case .files:
            if let a, let b { return "\(a.name) | \(b.name)" }
            if let name = a?.name ?? b?.name { return name }
            if let comparison { return comparison.names.joined(separator: " | ") }
        case .folders:
            if let a, let b { return "\(a.name) | \(b.name)" }
        case .git:
            if let root = gitRoot?.lastPathComponent { return root }
        case .merge:
            if let name = output?.lastPathComponent ?? b?.name ?? a?.name { return "Merge \(name)" }
        }
        return mode.rawValue
    }

    var hasInputs: Bool { a != nil || b != nil || base != nil || gitRoot != nil || pair != nil }

    var unsavedMerge: Bool {
        if imageConflict { return keepImage != nil && keepImage != savedImage }
        guard let draft = merge?.draft else { return false }
        return draft.text != saved && (draft.text != draft.generated || !choices.isEmpty)
    }

    var hasUnsavedWork: Bool { unsavedMerge || !textChoices.isEmpty }

    var canSaveMerge: Bool {
        if imageConflict { return !busy && comparison?.kind == .image && keepImage != nil }
        guard let merge else { return false }
        return !busy && merge.unresolved == 0 && !merge.draft.needsReview
    }

    func remember(_ input: Input) {
        if !shelf.contains(input) { shelf.append(input) }
    }
}

@MainActor @Observable
final class WorkspaceLibrary {
    var recents = RecentComparison.load()
    var knownRepositories = UserDefaults.standard.stringArray(forKey: "hdiff.repositoryPaths") ?? []
    var folderSettings = FolderSettings.load()
    var textAppearance = TextAppearance.load()
    var changePalette = ChangePalette.load()
    var syntaxLanguages: [String] = []

    func loadSyntaxCatalog() async {
        guard syntaxLanguages.isEmpty else { return }
        if let catalog = try? await Core.request("syntax_catalog", [:], as: TextSyntaxCatalog.self) {
            syntaxLanguages = Set(catalog.languages + TextLanguage.additionalChoices)
                .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        }
    }
}

@MainActor @Observable
final class Workspace {
    let id: UUID
    let library: WorkspaceLibrary
    @ObservationIgnored weak var windows: ComparisonWindows?
    @ObservationIgnored weak var nativeWindow: NSWindow?
    var tabs: [WorkspaceTab]
    var selected: UUID
    var closeConfirmation: UUID?
    var commitLookup = false
    @ObservationIgnored var importingInbox = false
    @ObservationIgnored var inboxNeedsRefresh = false
    var recents: [RecentComparison] {
        get { library.recents }
        set { library.recents = newValue }
    }
    var knownRepositories: [String] {
        get { library.knownRepositories }
        set { library.knownRepositories = newValue }
    }
    var folderSettings: FolderSettings {
        get { library.folderSettings }
        set { library.folderSettings = newValue }
    }
    var textAppearance: TextAppearance {
        get { library.textAppearance }
        set { library.textAppearance = newValue }
    }
    var changePalette: ChangePalette {
        get { library.changePalette }
        set { library.changePalette = newValue }
    }

    init(id: UUID = UUID(), library: WorkspaceLibrary? = nil, tab: WorkspaceTab? = nil) {
        let first = tab ?? WorkspaceTab()
        self.id = id
        self.library = library ?? WorkspaceLibrary()
        tabs = [first]
        selected = first.id
        first.owner = self
    }

    var tab: WorkspaceTab { tabs.first { $0.id == selected } ?? tabs[0] }

    @discardableResult
    func new(_ mode: Mode = .files, parent: UUID? = nil) -> WorkspaceTab {
        let new = WorkspaceTab(mode: mode, parent: parent)
        new.owner = self
        tabs.append(new)
        selected = new.id
        return new
    }

    func selectMode(_ mode: Mode) {
        guard tab.mode != mode else { return }
        if tab.hasInputs { new(mode) } else { tab.mode = mode }
    }

    func back() {
        guard let parent = tab.parent else { return }
        if tabs.contains(where: { $0.id == parent }) { selected = parent }
        else { windows?.focusTab(parent) }
    }

    func close(_ id: UUID) {
        guard let index = tabs.firstIndex(where: { $0.id == id }), !tabs[index].copying,
              !tabs[index].savingTextEdits else { return }
        finishRequests(for: tabs[index])
        for workspace in windows?.all ?? [self] {
            for tab in workspace.tabs where tab.parent == id { tab.parent = nil }
        }
        _ = removeTab(at: index)
        if !tab.hasInputs, tabs.count == 1, let windows, self !== windows.primary {
            nativeWindow?.performClose(nil)
        }
    }

    func removeTab(at index: Int) -> WorkspaceTab {
        let removed = tabs[index]
        tabs.remove(at: index)
        if tabs.isEmpty { new() }
        else if selected == removed.id {
            selected = removed.parent.flatMap { id in tabs.first { $0.id == id }?.id }
                ?? tabs[min(index, tabs.count - 1)].id
        }
        return removed
    }

    func requestClose(_ item: WorkspaceTab) {
        if item.hasUnsavedWork { closeConfirmation = item.id }
        else { close(item.id) }
    }

    func chooseFiles(side: Int? = nil, base: Bool = false) {
        let item = tab
        guard canChangeTextInputs(item) else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = item.mode != .git && item.mode != .folders
        panel.canChooseDirectories = item.mode != .merge
        panel.allowsMultipleSelection = side == nil && !base && item.mode != .git
        panel.prompt = "Open"
        if panel.runModal() == .OK { open(panel.urls, in: item, side: side, base: base) }
    }

    func open(_ urls: [URL], in item: WorkspaceTab, side: Int? = nil, base: Bool = false) {
        guard !urls.isEmpty, !item.copying else { return }
        let paths = urls.map(\.standardizedFileURL)
        let directories = paths.map { url in
            (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        }
        if item.mode == .git && paths.count == 1 && directories[0] {
            item.gitRoot = paths[0]
            item.gitPath = nil
            refreshGit(item)
            return
        }
        if item.mode == .merge {
            guard !directories.contains(true), paths.count <= 3 else {
                item.error = "Choose two text or image files. Text merges can include a base."
                return
            }
            let inputs = paths.map(Input.file)
            let item = editableMergeTab(item)
            if base { item.base = inputs[0] }
            else if inputs.count == 3 { item.a = inputs[0]; item.base = inputs[1]; item.b = inputs[2] }
            else if inputs.count == 2 { item.a = inputs[0]; item.b = inputs[1]; item.base = nil }
            else if side == 1 || (side == nil && item.a != nil && item.b == nil) { item.b = inputs[0] }
            else { item.a = inputs[0] }
            resetMerge(item)
            return
        }
        offer(paths.map(Input.file), to: item, side: side)
    }

    func paste(_ a: String, _ b: String) {
        let item = tab.mode == .files && tab.textChoices.isEmpty && !tab.savingTextEdits ? tab : new()
        item.a = .text("Pasted Text A", a)
        item.b = .text("Pasted Text B", b)
        [item.a, item.b].compactMap { $0 }.forEach { item.remember($0) }
        compareInputs(item)
    }

    func assign(_ value: Input, side: Int) {
        let item = tab
        guard canChangeTextInputs(item) else { return }
        if side == 0 {
            if item.b == value { (item.a, item.b) = (item.b, item.a) } else { item.a = value }
        } else {
            if item.a == value { (item.a, item.b) = (item.b, item.a) } else { item.b = value }
        }
        compareShelf(item)
    }

    func swap() {
        var item = tab
        guard !item.copying, canChangeTextInputs(item) else { return }
        if item.mode == .merge { item = editableMergeTab(item) }
        (item.a, item.b) = (item.b, item.a)
        switch item.mode {
        case .files: compareInputs(item)
        case .folders:
            item.staged.removeAll()
            item.copyErrors.removeAll()
            item.cloneRequest = UUID()
            refreshFolders(item)
        case .merge: resetMerge(item)
        case .git: break
        }
    }

    func compareInputs(_ item: WorkspaceTab) {
        guard let a = item.a, let b = item.b else {
            item.comparison = nil
            item.pair = nil
            item.previewRequest = UUID()
            item.updatingPreview = false
            return
        }
        compare(.inputs(a, b), in: item)
    }

    func compare(_ pair: Pair, in item: WorkspaceTab, keepViewport: Bool = false) {
        guard canChangeTextInputs(item) else { return }
        item.forgetTextUndo()
        item.imagePreload?.cancel()
        if !keepViewport { item.viewport = DiffViewportState(); item.jump = 0 }
        item.pair = pair
        item.comparison = nil
        item.error = nil
        item.imageInfo = nil
        item.imageRequest = UUID()
        item.imageBusy = false
        item.updatingPreview = true
        let id = UUID()
        item.previewRequest = id
        let processing = item.textProcessing
        let whitespace = item.whitespace
        let alignment = item.alignment
        let cached = UserDefaults.standard.bool(forKey: ImagePreviewKey.enabledKey)
            ? ImagePreviewKey(pair, alignment: alignment).flatMap { item.preloadedImages.removeValue(forKey: $0) }
            : nil
        Task {
            do {
                let comparison: Comparison
                if let cached { comparison = cached }
                else {
                    comparison = try await TextProcessing.compare(pair, ignoreWhitespace: whitespace,
                                                                  alignment: alignment, settings: processing)
                }
                guard item.previewRequest == id else { return }
                item.revision = UUID()
                item.comparison = comparison
                item.selectedChange = min(item.selectedChange, max((comparison.changes?.count ?? 1) - 1, 0))
                if comparison.kind == .image, item.imageMode == .difference || item.imageShiftX != 0 || item.imageShiftY != 0 {
                    updateImage(item)
                }
                preloadShelfImages(item, comparison: comparison)
            } catch {
                if item.previewRequest == id { item.error = error.localizedDescription }
            }
            if item.previewRequest == id { item.updatingPreview = false }
        }
    }

    func moveChange(_ delta: Int) {
        let item = tab
        if item.mode == .merge, let parts = item.merge?.parts, !parts.isEmpty {
            let index = parts.firstIndex { $0.index == item.activePart } ?? 0
            item.activePart = parts[(index + delta + parts.count) % parts.count].index
            item.jump += 1
        } else if let count = item.comparison?.changes?.count, count > 0 {
            jumpTo((item.selectedChange + delta + count) % count)
        }
    }

    func jumpTo(_ index: Int, in item: WorkspaceTab? = nil) {
        let item = item ?? tab
        item.selectedChange = index
        item.jump += 1
    }

    func rerunComparison(_ item: WorkspaceTab) {
        if let pair = item.pair { compare(pair, in: item, keepViewport: true) }
    }

    func refreshTextPreview(_ item: WorkspaceTab) {
        guard canChangeTextInputs(item) else {
            item.textPreviewNeedsRefresh = true
            return
        }
        item.textPreviewNeedsRefresh = false
        if item.mode == .git { refreshGit(item, keepViewport: true) }
        else { rerunComparison(item) }
    }

    func selectGitRow(_ selection: String?, in item: WorkspaceTab) {
        guard selection != item.selection, canChangeTextInputs(item) else { return }
        item.selection = selection
    }

    func previewInTab() {
        guard let pair = tab.pair else { return }
        let parent = tab.id
        compare(pair, in: new(.files, parent: parent))
    }

    func compareFromText() {
        guard let a = tab.a, let b = tab.b else { return }
        let item = new(.merge, parent: tab.id)
        item.a = a
        item.b = b
        refreshMerge(item)
    }

    func refreshFolders(_ item: WorkspaceTab) {
        item.error = nil
        guard let a = item.a?.path, let b = item.b?.path else {
            item.folder = nil
            item.request = UUID()
            item.busy = false
            return
        }
        let settings = folderSettings
        start(item) {
            let options = try await settings.scan(roots: [a, b])
            let snapshot: FolderSnapshot = try await Core.request("folders", options.fields)
            return {
                item.folder = snapshot
                item.ignoredFolderItems = options.ignored
                let directories = snapshot.rows.filter(\.isDirectory)
                let newFolders = directories.filter { !item.knownFolders.contains($0.path) }
                if settings.autoExpand {
                    item.openedFolders.formUnion(newFolders.filter { $0.kind != .same }.map(\.path))
                }
                item.knownFolders = Set(directories.map(\.path))
                item.openedFolders.formIntersection(item.knownFolders)
                if let selection = item.selection, !snapshot.rows.contains(where: { $0.path == selection }) {
                    item.selection = nil
                }
                let visible = Set(snapshot.rows.map(\.path))
                item.staged = item.staged.filter { visible.contains($0.key) }
                item.copyErrors = item.copyErrors.filter { item.staged[$0.key] != nil }
            }
        }
    }

    func refreshGit(_ item: WorkspaceTab, keepViewport: Bool = false) {
        guard let root = item.gitRoot?.path, canChangeTextInputs(item) else { return }
        item.textPreviewNeedsRefresh = false
        let a = item.refA
        let b = item.refB
        let path = item.gitPath
        start(item) {
            var fields: [String: Any] = ["root": root, "a": a, "b": b]
            if let path { fields["path"] = path }
            let snapshot: RepoSnapshot = try await Core.request("git", fields)
            return {
                item.repository = snapshot
                item.gitRoot = URL(fileURLWithPath: snapshot.reference.root, isDirectory: true)
                self.rememberRepository(snapshot.reference.root)
                self.rememberGitComparison(snapshot, a: a, b: b, path: path)
                let previous = item.selection
                if path != nil || !snapshot.rows.contains(where: { $0.id == previous }) {
                    item.selection = snapshot.rows.first?.id
                }
                item.selectedCommit = nil
                self.previewSelected(item, keepViewport: keepViewport && item.selection == previous)
            }
        }
    }

    func previewSelected(_ item: WorkspaceTab, keepViewport: Bool = false) {
        guard canChangeTextInputs(item) else { return }
        item.pair = nil
        item.comparison = nil
        item.previewRequest = UUID()
        item.updatingPreview = false
        item.history = []
        item.selectedCommit = nil
        item.historyRequest = UUID()
        guard let key = item.selection else { return }
        if let snapshot = item.folder, let row = snapshot.rows.first(where: { $0.id == key }), row.canPreview {
            compare(.folder(snapshot.roots, row), in: item, keepViewport: keepViewport)
        } else if let repo = item.repository, let row = repo.rows.first(where: { $0.id == key }) {
            compare(.git(repo.reference, row), in: item, keepViewport: keepViewport)
            if item.showHistory { loadHistory(item) }
        }
    }

    func stage(_ side: Int) {
        let item = tab
        guard !item.copying, let folder = item.folder,
              let selected = folder.rows.first(where: { $0.id == item.selection }) else { return }
        guard !isUnderClone(selected.path, in: item) else { return }
        let remove = item.staged[selected.id] == FolderAction(side: side)
        let directory = (side == 0 ? selected.left : selected.right) == .directory
        for row in folder.rows where row.id == selected.id || (directory && row.id.hasPrefix(selected.id + "/")) {
            let source = side == 0 ? row.left : row.right
            let destination = side == 0 ? row.right : row.left
            if !isUnderClone(row.path, in: item), item.staged[row.path]?.isClone != true,
               row.kind != .same, source == .file || source == .directory || source == .link,
               destination == nil || destination == source {
                item.staged[row.id] = remove ? nil : FolderAction(side: side)
                item.copyErrors[row.id] = nil
            }
        }
    }

    func applyCopies(_ item: WorkspaceTab) {
        guard !item.copying, let folder = item.folder, !item.staged.isEmpty else { return }
        item.copying = true
        let items = item.staged.map { CopyItem(path: $0.key, from: $0.value.side, deletions: $0.value.deletions) }
        Task {
            defer { item.copying = false }
            do {
                let results: [CopyResult] = try await Core.request("copy", [
                    "roots": folder.roots, "items": try Core.encoded(items),
                ])
                for result in results {
                    item.copyErrors[result.path] = result.error
                    if result.error == nil { item.staged[result.path] = nil }
                }
                let count = results.count - item.staged.count
                item.notice = item.staged.isEmpty ? "Applied \(count) operations." : "Applied \(count) operations. \(item.staged.count) still staged."
                refreshFolders(item)
            } catch { item.error = error.localizedDescription }
        }
    }

    func loadHistory(_ item: WorkspaceTab) {
        guard let repo = item.repository, let row = repo.rows.first(where: { $0.id == item.selection }) else { return }
        let id = UUID()
        item.historyRequest = id
        let query = item.historyQuery
        Task {
            do {
                let history: [Commit] = try await Core.request("history", [
                    "repo": try Core.encoded(repo.reference), "row": try Core.encoded(row),
                    "limit": item.historyLimit, "query": query,
                ])
                if item.historyRequest == id { item.history = history }
            } catch {
                if item.historyRequest == id { item.error = error.localizedDescription }
            }
        }
    }

    func commitPicked(_ commit: Commit) {
        let item = tab
        guard let repo = item.repository else { return }
        if let selected = item.selectedCommit, selected != commit.id,
           let first = item.history.firstIndex(where: { $0.id == selected }),
           let second = item.history.firstIndex(where: { $0.id == commit.id }) {
            item.selectedCommit = nil
            compare(.history(repo.reference, item.history[max(first, second)], item.history[min(first, second)]),
                    in: new(.files, parent: item.id))
        } else {
            item.selectedCommit = item.selectedCommit == commit.id ? nil : commit.id
        }
    }

    private func editableMergeTab(_ item: WorkspaceTab) -> WorkspaceTab {
        guard item.unsavedMerge else { return item }
        let next = new(.merge, parent: item.id)
        (next.a, next.base, next.b) = (item.a, item.base, item.b)
        return next
    }

    func clearMergeBase() {
        let item = editableMergeTab(tab)
        item.base = nil
        resetMerge(item)
    }

    func resetMerge(_ item: WorkspaceTab) {
        item.request = UUID()
        item.busy = false
        item.merge = nil
        item.recoveringMerge = nil
        item.choices = [:]
        item.activePart = nil
        item.saved = nil
        item.imageConflict = false
        item.keepImage = nil
        item.savedImage = nil
        item.comparison = nil
        item.pair = nil
        item.previewRequest = UUID()
        item.updatingPreview = false
        refreshMerge(item)
    }

    func chooseMerge(_ choice: MergeChoice?, at index: Int? = nil, in item: WorkspaceTab? = nil) {
        let item = item ?? tab
        guard !item.busy, let index = index ?? item.activePart,
              let part = item.merge?.parts.first(where: { $0.index == index }),
              choice != .base || part.base != nil, item.choices[index] != choice else { return }
        item.activePart = index
        item.choices[index] = choice
        refreshMerge(item)
    }

    func refreshMerge(_ item: WorkspaceTab) {
        guard let a = item.a, let b = item.b else { return }
        let base = item.base
        let choices = item.choices
        let recovery = item.recoveringMerge
        let draft = item.merge?.draft ?? recovery?.draft
        start(item) {
            var fields: [String: Any] = [
                "a": try Core.encoded(a), "b": try Core.encoded(b),
            ]
            if let base { fields["base"] = try Core.encoded(base) }
            var picks = choices
            let restoredSelection: Int?
            if let recovery {
                fields["choices"] = []
                let fresh: MergeResponse = try await Core.request("merge", fields)
                if case let .text(text) = fresh {
                    for choice in recovery.choices {
                        if let index = recovery.index(for: choice.part, among: text.parts) { picks[index] = choice.value }
                    }
                    restoredSelection = recovery.activePart.flatMap { recovery.index(for: $0, among: text.parts) }
                } else {
                    restoredSelection = nil
                }
            } else {
                restoredSelection = nil
            }
            fields["choices"] = try Core.encoded(picks.map { MergePick(index: $0.key, choice: $0.value) })
            if let draft { fields["draft"] = try Core.encoded(draft) }
            let result: MergeResponse = try await Core.request("merge", fields)
            return {
                switch result {
                case .text(let text):
                    item.choices = picks
                    if let restoredSelection { item.activePart = restoredSelection }
                    item.merge = text
                    if item.activePart == nil { item.activePart = text.parts.first?.index }
                case .image:
                    item.imageConflict = true
                    self.compare(.inputs(a, b), in: item)
                }
                item.recoveringMerge = nil
            }
        }
    }

    func confirmDraft(_ item: WorkspaceTab) {
        guard let draft = item.merge?.draft else { return }
        start(item) {
            let result: Draft = try await Core.request("confirm_draft", ["draft": try Core.encoded(draft)])
            return { item.merge?.draft = result }
        }
    }

    func saveMerge(asCopy: Bool = false) {
        let item = tab
        guard item.canSaveMerge else { return }
        if item.imageConflict, let side = item.keepImage, let input = side == 0 ? item.a : item.b {
            guard let output = (asCopy ? nil : item.output) ?? saveURL(input.name) else { return }
            start(item) {
                let _: EmptyResponse = try await Core.request("save_input", [
                    "path": output.path, "input": try Core.encoded(input),
                ])
                return {
                    if !asCopy { item.output = output; item.savedImage = side }
                    item.notice = "Saved \(output.lastPathComponent)."
                }
            }
            return
        }
        guard let text = item.merge?.draft.text else { return }
        let output = (asCopy ? nil : item.output) ?? saveURL(item.output?.lastPathComponent ?? "merged.txt")
        guard let output else { return }
        start(item) {
            let _: EmptyResponse = try await Core.request("save", ["path": output.path, "text": text])
            return {
                if !asCopy { item.output = output; item.saved = text }
                item.notice = "Saved \(output.lastPathComponent)."
            }
        }
    }

    func exportPatch(in item: WorkspaceTab? = nil) {
        let item = item ?? tab
        guard !item.textProcessing.isActive, let pair = item.pair, let file = saveURL("changes.diff") else { return }
        start(item) {
            let patch: TextResponse = try await Core.request("patch", ["pair": try Core.encoded(pair)])
            let _: EmptyResponse = try await Core.request("save", ["path": file.path, "text": patch.text])
            return { item.notice = "Saved \(file.lastPathComponent)." }
        }
    }

    private func saveURL(_ name: String) -> URL? {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        return panel.runModal() == .OK ? panel.url : nil
    }

    func updateImage(_ item: WorkspaceTab) {
        guard let pair = item.pair else { return }
        let id = UUID()
        item.imageRequest = id
        item.imageBusy = true
        let alignment = item.alignment.rawValue
        let mask = item.imageMode == .difference ? item.absolute : nil
        let color = item.maskColor.rgb(palette: changePalette)
        let shift = [item.imageShiftX, item.imageShiftY]
        Task {
            do {
                var fields: [String: Any] = ["pair": try Core.encoded(pair), "alignment": alignment, "shift": shift]
                if let mask { fields["mask"] = mask; fields["color"] = color }
                let info: ImageDetails = try await Core.request("image", fields)
                if item.imageRequest == id { item.imageInfo = info }
            } catch {
                if item.imageRequest == id { item.error = error.localizedDescription }
            }
            if item.imageRequest == id { item.imageBusy = false }
        }
    }

    private func start(_ item: WorkspaceTab, work: @escaping @MainActor () async throws -> (() -> Void)) {
        let request = UUID()
        item.request = request
        item.error = nil
        item.busy = true
        Task {
            do {
                let apply = try await work()
                if item.request == request { apply() }
            } catch {
                if item.request == request { item.error = error.localizedDescription }
            }
            if item.request == request { item.busy = false }
        }
    }
}
