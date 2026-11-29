import Foundation
import Glibc
import SwiftCrossUI

struct TextTabOptions: Codable, Equatable, Sendable {
    var layout = TextLayout.blocks
    var shelf = true
    var changes = true
    var numbers = true
    var collapse = false
    var syntax: SyntaxChoice = .automatic
    var staged: StagedTextRecovery?
    var wrap: Bool?
    var whitespace: WhitespaceVisibility? = nil
    var changesWidth: Double? = nil
}

struct WorkspaceTabOptions: Codable, Equatable, Sendable {
    var shelfVisible: Bool? = nil
    var gitFile: String? = nil
    var gitHistory: Bool? = nil
    var inlineText: InlineTextOptions? = nil
    var inlineImage: InlineImageOptions? = nil
}

struct InlineTextOptions: Codable, Equatable, Sendable {
    let key: String
    var options: TextTabOptions
}

struct InlineImageOptions: Codable, Equatable, Sendable {
    let key: String
    let layout: ImageLayout
}

private struct WorkspaceTabOptionsKey: EnvironmentKey {
    static let defaultValue: Binding<WorkspaceTabOptions>? = nil
}

extension EnvironmentValues {
    var workspaceTabOptions: Binding<WorkspaceTabOptions>? {
        get { self[WorkspaceTabOptionsKey.self] }
        set { self[WorkspaceTabOptionsKey.self] = newValue }
    }
}

struct MergeTabRecovery: Codable, Sendable {
    let sources: MergeSources
    let files: FileSnapshot
    let choices: [Int: MergeDocument.Choice]
    let draft: MergeDocument.Draft
    let savedText: String?
    let layout: TextLayout
    let active: Int
    var destination: String? = nil
    var parts: [MergeDocument.Part]? = nil

    var dirty: Bool {
        if let savedText { return savedText != draft.text }
        return !choices.isEmpty || draft.text != draft.generated
    }

    func refreshing(_ sources: MergeSources) throws -> (MergeDocument, Self) {
        guard let parts, case let .text(fresh) = try MergeDocument.response(sources) else {
            throw Core.Failure(message: "The original conflict choices cannot be matched.")
        }
        func match(_ previous: MergeDocument.Part) -> Int? {
            if fresh.parts.contains(previous) { return previous.index }
            let alternatives = fresh.parts.filter { $0.hasSameAlternatives(as: previous) }
            return alternatives.count == 1 ? alternatives[0].index : nil
        }
        var matched: [Int: [MergeDocument.Choice]] = [:]
        for part in parts {
            if let choice = choices[part.index], let index = match(part) { matched[index, default: []].append(choice) }
        }
        let picks = matched.compactMapValues { values in values.count == 1 ? values[0] : nil }
        let refreshed = try MergeDocument.load(sources, choices: picks, draft: draft)
        let selected = parts.indices.contains(active) ? match(parts[active]) : nil
        let row = refreshed.parts.firstIndex { $0.index == selected } ?? 0
        return (refreshed, Self(sources: sources, files: sources.files, choices: picks, draft: refreshed.draft,
                               savedText: savedText, layout: layout, active: row, destination: destination,
                               parts: refreshed.parts))
    }
}

struct ImageMergeRecovery: Codable, Sendable {
    let sources: MergeSources
    let files: FileSnapshot
    let kept: Int?
    let saved: Int?
    var destination: String? = nil
}

struct DetachedMergeDraft: Codable, Sendable {
    let title: String
    var text: String
    var savedText: String? = nil
}

enum WorkspaceRecord: Codable, Sendable {
    case comparison(ComparisonPair, text: TextTabOptions? = nil, image: ImageLayout? = nil)
    case folders([String], hidden: Bool, rules: [FolderIgnoreRule], skipAbove: UInt64? = nil)
    case git(String, a: String, b: String)
    case fileHistory(String)
    case pending(PendingComparison)
    case external(ExternalChangeset)
    case merge(MergeSources, recovery: MergeTabRecovery? = nil)
    case imageMerge(MergeSources, recovery: ImageMergeRecovery? = nil)
    case draft(DetachedMergeDraft)

    init(_ content: WorkspaceContent) {
        switch content {
        case let .text(document): self = .comparison(document.pair)
        case let .image(document): self = .comparison(document.pair)
        case let .binary(_, pair, _): self = .comparison(pair)
        case let .folders(snapshot):
            self = .folders(snapshot.roots, hidden: snapshot.hideHidden, rules: snapshot.rules, skipAbove: snapshot.skipAbove)
        case let .git(snapshot, a, b): self = .git(snapshot.reference.root, a: a, b: b)
        case let .fileHistory(history): self = .fileHistory(history.path)
        case let .pending(batch): self = .pending(batch)
        case let .external(changeset): self = .external(changeset)
        case let .merge(sources, _): self = .merge(sources)
        case let .imageMerge(sources, _): self = .imageMerge(sources)
        case let .draft(draft): self = .draft(draft)
        }
    }

    var dirty: Bool {
        switch self {
        case let .comparison(_, text, _): return text?.staged?.choices.isEmpty == false
        case let .merge(_, recovery): return recovery?.dirty == true
        case let .imageMerge(_, recovery): return recovery.map { $0.kept != $0.saved } ?? false
        case let .draft(draft): return draft.savedText != draft.text
        default: return false
        }
    }

    func reopened() throws -> (WorkspaceContent, Self) {
        if case let .merge(sources, recovery?) = self {
            if recovery.files == recovery.files.current(),
               let document = try? MergeDocument.load(sources, choices: recovery.choices, draft: recovery.draft),
               document.draft.text == recovery.draft.text {
                return (.merge(sources, document), self)
            }
            if let (document, updated) = try? recovery.refreshing(sources) {
                return (.merge(sources, document), .merge(sources, recovery: updated))
            }
            let draft = DetachedMergeDraft(title: sources.names.joined(separator: " | "), text: recovery.draft.text)
            return (.draft(draft), .draft(draft))
        }
        return (try reopenUnchanged(), self)
    }

    private func reopenUnchanged() throws -> WorkspaceContent {
        switch self {
        case let .comparison(pair, _, _): return try .compare(pair)
        case let .folders(roots, hidden, rules, skipAbove):
            return .folders(try .compare(roots, hideHidden: hidden, rules: rules, skipAbove: skipAbove))
        case let .git(root, a, b): return .git(try .compare(root, a, b), a, b)
        case let .fileHistory(path): return .fileHistory(try .load(path))
        case let .pending(batch): return .pending(batch)
        case let .external(changeset): return .external(changeset)
        case let .merge(sources, _): return try .merge(sources)
        case let .imageMerge(sources, _): return try .merge(sources)
        case let .draft(draft): return .draft(draft)
        }
    }
}

struct RecoveredDraftScreen: View {
    @State private var draft: DetachedMergeDraft
    @State private var notice: String?
    @Environment(\.chooseFileSaveDestination) private var chooseFileSaveDestination
    @Environment(\.workspaceShortcut) private var shortcut
    let palette: ComparisonPalette
    let checkpoint: @MainActor @Sendable (DetachedMergeDraft) -> Void

    init(draft: DetachedMergeDraft, palette: ComparisonPalette,
         checkpoint: @escaping @MainActor @Sendable (DetachedMergeDraft) -> Void) {
        _draft = State(wrappedValue: draft)
        self.palette = palette
        self.checkpoint = checkpoint
    }

    var body: some View {
        VStack(spacing: 8) {
            WorkspaceHeading(title: draft.title, detail: "Recovered Merge Draft", palette: palette) {
                Button("Save Draft As…") { save() }
            }
            Text("The original inputs changed or are unavailable. Review this draft before using it.")
                .foregroundColor(palette.muted)
            TextEditor(text: Binding { draft.text } set: { text in
                draft.text = text
                checkpoint(draft)
            })
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if let notice { WorkspaceNotice(message: notice, palette: palette) { self.notice = nil } }
        }
        .onChange(of: shortcut) { if shortcut?.action == .save { save() } }
    }

    private func save() {
        Task { @MainActor in
            guard let url = await chooseFileSaveDestination(title: "Save Recovered Draft", defaultFileName: "recovered.txt") else { return }
            do {
                try Core.save(draft.text, to: url.path)
                draft.savedText = draft.text
                checkpoint(draft)
                notice = "Saved \(url.path)"
            } catch { notice = error.localizedDescription }
        }
    }
}

@MainActor
final class WorkspaceStore {
    struct WindowUpdate {
        let id: UUID?
        let session: Session
    }

    final class LiveWindow: ObservableObject {
        var snapshot: (() -> Session?)?
        var didTransfer: (() -> Void)?
    }

    struct OpenWindow {
        let id: UUID?
        let window: LiveWindow
    }

    private final class WeakWindow {
        weak var window: LiveWindow?
        init(_ window: LiveWindow) { self.window = window }
    }

    struct Entry: Codable, Sendable {
        let id: UUID
        var record: WorkspaceRecord
        var parent: UUID? = nil
        var shelf: [ShelfItem]? = nil
        var label: String? = nil
        var view: WorkspaceTabOptions? = nil
    }

    struct Session: Codable, Sendable {
        var version = 1
        let entries: [Entry]
        let selected: UUID?
        var windows: [SavedWindow]? = nil
    }

    struct SavedWindow: Codable, Identifiable, Sendable {
        let id: UUID
        let entries: [Entry]
        let selected: UUID?
        var session: Session { Session(entries: entries, selected: selected) }
    }

    static let restoreKey = "linuxRestoreWorkspace"
    private let directory: URL
    private let lock: Int32
    private var file: URL { directory.appendingPathComponent("workspace-v1.json") }
    private var primary = Session(entries: [], selected: nil)
    private var windows: [SavedWindow] = []
    private var pending: [SavedWindow] = []
    private var live: [UUID?: WeakWindow] = [:]
    private var nextSnapshotScan = Date.distantPast

    nonisolated private static var stateDirectory: URL {
        let environment = ProcessInfo.processInfo.environment
        let base = environment["XDG_STATE_HOME"].flatMap { $0.hasPrefix("/") ? URL(fileURLWithPath: $0) : nil }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/state", isDirectory: true)
        return base.appendingPathComponent("hdiff", isDirectory: true)
    }

    nonisolated static func isManagedSnapshot(_ path: String) -> Bool {
        var roots = [stateDirectory.appendingPathComponent("difftool", isDirectory: true)]
        if let worker = ProcessInfo.processInfo.environment["HDIFF_SNAPSHOT_DIR"], worker.hasPrefix("/") {
            roots.append(URL(fileURLWithPath: worker, isDirectory: true))
        }
        let file = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        return roots.contains { file.hasPrefix($0.resolvingSymlinksInPath().path + "/") }
    }

    init() throws {
        directory = Self.stateDirectory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        lock = Glibc.open(directory.appendingPathComponent("workspace.lock").path, O_CREAT | O_WRONLY | O_CLOEXEC, 0o600)
        guard lock >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else {
            let error = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            _ = Glibc.close(lock)
            throw error
        }
    }

    deinit { _ = Glibc.close(lock) }

    func load() throws -> Session? {
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        let session = try JSONDecoder().decode(Session.self, from: Data(contentsOf: file))
        guard session.version == 1 else { throw Core.Failure(message: "Unsupported workspace recovery version.") }
        primary = Session(entries: session.entries, selected: session.selected)
        windows = session.windows ?? []
        pending = windows
        return session
    }

    var pendingCount: Int { pending.count }

    func nextWindow() -> SavedWindow {
        if !pending.isEmpty { return pending.removeFirst() }
        return SavedWindow(id: UUID(), entries: [], selected: nil)
    }

    func register(_ window: LiveWindow, id: UUID?) {
        live[id] = WeakWindow(window)
    }

    func unregister(_ window: LiveWindow, id: UUID?) {
        if live[id]?.window === window { live.removeValue(forKey: id) }
    }

    func otherWindows(_ id: UUID?) -> [OpenWindow] {
        live.compactMap { key, value in
            guard key != id, let window = value.window else { return nil }
            return OpenWindow(id: key, window: window)
        }
    }

    func detach(_ entry: Entry, source: WindowUpdate, enabled: Bool) throws {
        let window = SavedWindow(id: UUID(), entries: [entry], selected: entry.id)
        try saveWindows([source, WindowUpdate(id: window.id, session: window.session)], enabled: enabled)
        pending.append(window)
    }

    func save(_ session: Session, window: UUID?, enabled: Bool) throws {
        try saveWindows([WindowUpdate(id: window, session: session)], enabled: enabled)
    }

    func saveWindows(_ updates: [WindowUpdate], enabled: Bool) throws {
        var nextPrimary = enabled ? primary : Session(entries: [], selected: nil)
        var nextWindows = enabled ? windows : []
        if enabled {
            for update in updates {
                guard let id = update.id else { nextPrimary = update.session; continue }
                let entry = SavedWindow(id: id, entries: update.session.entries, selected: update.session.selected)
                if let index = nextWindows.firstIndex(where: { $0.id == id }) {
                    if entry.entries.isEmpty { nextWindows.remove(at: index) } else { nextWindows[index] = entry }
                } else if !entry.entries.isEmpty {
                    nextWindows.append(entry)
                }
            }
        }
        var archive = nextPrimary
        archive.windows = nextWindows
        // The private directory also protects the temporary file used by Foundation's atomic write.
        let data = try JSONEncoder().encode(archive)
        try data.write(to: file, options: .atomic)
        primary = nextPrimary
        windows = nextWindows
        pruneGroupedSnapshots(archive: data, updates: updates)
    }

    private func pruneGroupedSnapshots(archive: Data, updates: [WindowUpdate]) {
        let now = Date()
        guard now >= nextSnapshotScan else { return }
        let root = directory.appendingPathComponent("difftool", isDirectory: true).resolvingSymlinksInPath()
        let catalog = Glibc.open(root.appendingPathComponent("lock").path, O_CREAT | O_WRONLY | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard catalog >= 0 else {
            nextSnapshotScan = now.addingTimeInterval(3600)
            return
        }
        defer { _ = Glibc.close(catalog) }
        guard flock(catalog, LOCK_EX | LOCK_NB) == 0 else { return }

        // Include live windows even if recovery is disabled. A busy window cannot provide a reliable snapshot.
        var sessions = updates.map(\.session) + pending.map(\.session)
        for (id, value) in live where !updates.contains(where: { $0.id == id }) {
            guard let window = value.window else { continue }
            guard let session = window.snapshot?() else { return }
            sessions.append(session)
        }
        guard let liveData = try? JSONEncoder().encode(sessions),
              let saved = try? JSONSerialization.jsonObject(with: archive),
              let current = try? JSONSerialization.jsonObject(with: liveData),
              let groups = try? FileManager.default.contentsOfDirectory(at: root,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else { return }

        let prefix = root.path + "/"
        let storagePrefix = directory.appendingPathComponent("difftool").standardizedFileURL.path + "/"
        var retained: Set<String> = []
        func collectPaths(_ value: Any) {
            if let fields = value as? [String: Any] {
                for child in fields.values { collectPaths(child) }
            } else if let array = value as? [Any] {
                for child in array { collectPaths(child) }
            } else if let value = value as? String, value.hasPrefix("/") {
                let path = URL(fileURLWithPath: value).standardizedFileURL.path
                let match = [prefix, storagePrefix].first(where: { path.hasPrefix($0) })
                if let match, let group = path.dropFirst(match.count).split(separator: "/").first {
                    retained.insert(String(group))
                }
            }
        }
        collectPaths(saved)
        collectPaths(current)

        nextSnapshotScan = now.addingTimeInterval(3600)
        let cutoff = now.addingTimeInterval(-7 * 24 * 3600)
        for group in groups {
            let name = group.lastPathComponent
            guard name.range(of: "^git-[0-9a-f]{32}$", options: .regularExpression) != nil,
                  !retained.contains(name),
                  let attributes = try? group.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                  attributes.isDirectory == true, attributes.isSymbolicLink != true else { continue }
            let lockURL = group.appendingPathComponent("lock")
            let groupLock = Glibc.open(lockURL.path, O_WRONLY | O_CLOEXEC | O_NOFOLLOW)
            guard groupLock >= 0 else { continue }
            defer { _ = Glibc.close(groupLock) }
            guard flock(groupLock, LOCK_EX | LOCK_NB) == 0,
                  let lastUse = try? lockURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  lastUse < cutoff else { continue }
            try? FileManager.default.removeItem(at: group)
        }
    }
}
