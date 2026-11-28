import AppKit
import SwiftUI

struct MergeRecovery: Codable {
    struct Choice: Codable {
        let part: MergePart
        let value: MergeChoice
    }

    let draft: Draft?
    let choices: [Choice]
    let activePart: MergePart?
    let output: String?
    let saved: String?
    let imageSide: Int?
    let savedImageSide: Int?

    @MainActor init(_ item: WorkspaceTab) {
        let parts = item.merge?.parts ?? []
        draft = item.merge?.draft
        choices = parts.compactMap { part in item.choices[part.index].map { Choice(part: part, value: $0) } }
        activePart = parts.first { $0.index == item.activePart }
        output = item.output?.path
        saved = item.saved
        imageSide = item.keepImage
        savedImageSide = item.savedImage
    }

    func index(for previous: MergePart, among parts: [MergePart]) -> Int? {
        if parts.contains(previous) { return previous.index }
        let matches = parts.filter { $0.sameAlternatives(as: previous) }
        return matches.count == 1 ? matches[0].index : nil
    }
}

@MainActor
enum WorkspacePersistence {
    private static let key = "hdiff.workspaceSession.v1"
    private static let windowsKey = "hdiff.comparisonWindows.v1"
    static let restoreKey = "hdiff.restoreWorkspace"
    static let keepWelcomeKey = "hdiff.keepWelcome"

    private struct Session: Codable {
        let tabs: [Tab]
        let selected: Int
    }

    private struct WindowSession: Codable {
        let id: UUID
        let session: Session
    }

    private struct Tab: Codable {
        let label: String?
        let mode: String
        let a: Source?
        let b: Source?
        let shelf: [Source]
        let repository: String?
        let refA: String
        let refB: String
        let gitPath: String?
        let layout: String
        let renderMode: String
        let showShelf: Bool
        let wrap: Bool
        let numbers: Bool
        let collapse: Bool
        let whitespace: Bool
        let syntaxLanguage: String?
        let base: Source?
        let merge: MergeRecovery?
    }

    private struct Source: Codable {
        let path: String?
        let label: String?
        let text: String?
        let bytes: Data?

        init?(_ input: Input?) {
            switch input {
            case .text(let name, let value):
                (path, label, text, bytes) = (nil, name, value, nil)
            case .image(let name, let data):
                (path, label, text, bytes) = (nil, name, nil, data)
            case .file, .labeledFile:
                guard let input, let path = input.path, WorkspacePersistence.isPersistent(path) else { return nil }
                let name = URL(fileURLWithPath: path).lastPathComponent
                (self.path, label, text, bytes) = (path, input.name == name ? nil : input.name, nil, nil)
            default:
                return nil
            }
        }

        var input: Input? {
            if let text, let label { return .text(label, text) }
            if let bytes, let label { return .image(label, bytes) }
            guard let path, WorkspacePersistence.isPersistent(path), FileManager.default.fileExists(atPath: path)
            else { return nil }
            return fileReference
        }

        var fileReference: Input? {
            guard let path, WorkspacePersistence.isPersistent(path) else { return nil }
            let url = URL(fileURLWithPath: path)
            if let label { return .labeledFile(url, label) }
            return .file(url)
        }
    }

    nonisolated private static func isPersistent(_ path: String) -> Bool {
        path.hasPrefix("/") && path != "/dev/null" && !path.contains("/org.hdiff.request.")
    }

    static func canRecoverMerge(_ item: WorkspaceTab) -> Bool {
        item.mode == .merge && item.requests.isEmpty && item.externalChanges.isEmpty
            && Source(item.a) != nil && Source(item.b) != nil && (item.base == nil || Source(item.base) != nil)
    }

    static func restoresSessions(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: restoreKey) == nil || defaults.bool(forKey: restoreKey)
    }

    @discardableResult
    static func save(_ workspace: Workspace, defaults: UserDefaults = .standard) -> Bool {
        let session = restoresSessions(defaults) ? snapshot(workspace) : Session(tabs: [], selected: 0)
        return write(session, key: key, defaults: defaults)
    }

    @discardableResult
    static func saveWindows(_ windows: ComparisonWindows, defaults: UserDefaults = .standard) -> Bool {
        let savedMain = save(windows.primary, defaults: defaults)
        let additional = restoresSessions(defaults) ? windows.additional : []
        let others = additional.compactMap { workspace -> WindowSession? in
            let session = snapshot(workspace)
            return session.tabs.isEmpty ? nil : WindowSession(id: workspace.id, session: session)
        }
        return write(others, key: windowsKey, defaults: defaults) && savedMain
    }

    private static func sessionFile(_ key: String, defaults: UserDefaults) -> URL? {
        guard defaults === UserDefaults.standard else { return nil }
        return URL.applicationSupportDirectory.appending(path: "org.hdiff.app/Sessions/\(key).json")
    }

    private static func write(_ value: some Encodable, key: String, defaults: UserDefaults) -> Bool {
        do {
            let data = try JSONEncoder().encode(value)
            if let file = sessionFile(key, defaults: defaults) {
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
                try data.write(to: file, options: .atomic)
            } else {
                defaults.set(data, forKey: key)
            }
            return true
        } catch {
            return false
        }
    }

    private static func read(_ key: String, defaults: UserDefaults) -> Data? {
        if let file = sessionFile(key, defaults: defaults), let data = try? Data(contentsOf: file) { return data }
        return defaults.data(forKey: key)
    }

    private static func snapshot(_ workspace: Workspace) -> Session {
        var tabs: [Tab] = []
        var selected = 0
        for item in workspace.tabs {
            guard item.requests.isEmpty, item.externalChanges.isEmpty else { continue }
            if item.mode == .merge && !canRecoverMerge(item) { continue }
            let a = Source(item.a)
            let b = Source(item.b)
            let shelf = item.shelf.compactMap { Source($0) }
            let repository = item.gitRoot.flatMap { isPersistent($0.path) ? $0.path : nil }
            guard a != nil || b != nil || !shelf.isEmpty || repository != nil else { continue }
            if item.id == workspace.selected { selected = tabs.count }
            tabs.append(Tab(label: item.label, mode: item.mode.rawValue, a: a, b: b, shelf: shelf,
                            repository: repository, refA: item.refA, refB: item.refB, gitPath: item.gitPath,
                            layout: item.layout.rawValue, renderMode: item.imageMode.rawValue,
                            showShelf: item.showShelf, wrap: item.wrap, numbers: item.numbers,
                            collapse: item.collapse, whitespace: item.whitespace, syntaxLanguage: item.syntaxLanguage,
                            base: Source(item.base), merge: item.mode == .merge ? item.recoveringMerge ?? MergeRecovery(item) : nil))
        }
        return Session(tabs: tabs, selected: selected)
    }

    static func restore(_ workspace: Workspace, defaults: UserDefaults = .standard) {
        guard restoresSessions(defaults),
              let data = read(key, defaults: defaults),
              let session = try? JSONDecoder().decode(Session.self, from: data) else { return }
        restore(session, in: workspace)
    }

    static func restoreWindows(in windows: ComparisonWindows, defaults: UserDefaults = .standard) -> [UUID] {
        guard restoresSessions(defaults),
              let data = read(windowsKey, defaults: defaults),
              let records = try? JSONDecoder().decode([WindowSession].self, from: data) else { return [] }
        return records.compactMap { record in
            let workspace = windows.add(id: record.id)
            restore(record.session, in: workspace)
            guard workspace.tabs.contains(where: \.hasInputs) || workspace.tabs.contains(where: { !$0.shelf.isEmpty }) else {
                windows.closed(workspace)
                return nil
            }
            return workspace.id
        }
    }

    private static func restore(_ session: Session, in workspace: Workspace) {
        var selected: UUID?
        var last: UUID?
        for (index, record) in session.tabs.enumerated() {
            let mode = Mode(rawValue: record.mode) ?? .files
            let a = record.a?.input
            let b = record.b?.input
            let shelf = record.shelf.compactMap(\.input)
            let repo = record.repository.flatMap { path in
                isPersistent(path) && FileManager.default.fileExists(atPath: path) ? URL(fileURLWithPath: path) : nil
            }
            if mode == .git {
                guard repo != nil else { continue }
            } else {
                guard a != nil || b != nil || !shelf.isEmpty || record.merge?.draft != nil else { continue }
            }
            let tab = workspace.incomingTab(mode: mode, label: record.label)
            tab.a = a
            tab.b = b
            tab.base = record.base?.input
            tab.shelf = shelf
            tab.layout = DiffLayout(rawValue: record.layout) ?? .blocks
            tab.imageMode = ImageMode(rawValue: record.renderMode) ?? .twoUp
            tab.showShelf = record.showShelf
            tab.wrap = record.wrap
            tab.numbers = record.numbers
            tab.collapse = record.collapse
            tab.whitespace = record.whitespace
            tab.syntaxLanguage = record.syntaxLanguage
            switch mode {
            case .folders:
                workspace.refreshFolders(tab)
            case .files:
                workspace.compareInputs(tab)
            case .git:
                tab.gitRoot = repo
                tab.refA = record.refA
                tab.refB = record.refB
                tab.gitPath = record.gitPath
                tab.showHistory = record.gitPath != nil
                workspace.refreshGit(tab)
            case .merge:
                if let merge = record.merge {
                    tab.output = merge.output.map { URL(fileURLWithPath: $0) }
                    tab.saved = merge.saved
                    tab.keepImage = merge.imageSide
                    tab.savedImage = merge.savedImageSide
                    tab.recoveringMerge = merge
                }
                if a == nil || b == nil || (record.base != nil && tab.base == nil) {
                    if let draft = record.merge?.draft {
                        tab.a = a ?? record.a?.fileReference
                        tab.b = b ?? record.b?.fileReference
                        tab.base = tab.base ?? record.base?.fileReference
                        let recovered = MergeRegion(index: nil, a: "", output: draft.text, b: "")
                        tab.merge = MergeResult(parts: [], unresolved: 1, draft: draft, regions: [recovered])
                        tab.error = "An original file is missing. The merge draft is still available to copy."
                    }
                } else {
                    workspace.refreshMerge(tab)
                }
            }
            last = tab.id
            if index == session.selected { selected = tab.id }
        }
        if let selected = selected ?? last { workspace.selected = selected }
    }
}

struct WorkspacePreferences: View {
    @AppStorage(ApplicationAppearance.key) private var appearance = ApplicationAppearance.system
    @AppStorage(ShelfVisibility.key) private var shelfVisibility = ShelfVisibility.automatic
    @AppStorage(WorkspacePersistence.restoreKey) private var restore = true
    @AppStorage(WorkspacePersistence.keepWelcomeKey) private var keepWelcome = false
    @AppStorage(ImagePreviewKey.enabledKey) private var preloadImages = false

    var body: some View {
        Form {
            Section("Appearance") {
                Picker("Appearance", selection: $appearance) {
                    ForEach(ApplicationAppearance.allCases) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented)
                Picker("File Shelf in New Comparisons", selection: $shelfVisibility) {
                    ForEach(ShelfVisibility.allCases) { Text($0.rawValue).tag($0) }
                }
            }
            Section("Startup") {
                Toggle("Reopen comparisons and merge drafts at launch", isOn: $restore)
                Text("Pasted content and unsaved merge output are stored locally for reopening.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Keep the Welcome window open after opening a comparison", isOn: $keepWelcome)
            }
            Section("Performance") {
                Toggle("Preload adjacent shelf images", isOn: $preloadImages)
            }
        }.formStyle(.grouped)
    }
}
