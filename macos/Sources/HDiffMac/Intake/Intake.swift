import AppKit
import Carbon
import Foundation
import HDiffIntake
import SwiftUI
import UniformTypeIdentifiers

struct RecentComparison: Codable, Identifiable, Equatable {
    var id: [String] { paths }
    let paths: [String]
    var favorite = false

    var title: String {
        paths.map { URL(fileURLWithPath: $0).lastPathComponent }.joined(separator: " ↔ ")
    }

    private static let key = "hdiff.recentComparisons"

    static func load() -> [Self] {
        guard let data = UserDefaults.standard.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([Self].self, from: data)) ?? []
    }

    static func save(_ values: [Self]) {
        if let data = try? JSONEncoder().encode(values) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}

extension Workspace {
    private enum ShelfKind: Hashable {
        case directory, image, file

        init(_ input: Input) {
            if case .image = input { self = .image; return }
            if let url = input.url {
                var isDirectory: ObjCBool = false
                if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue {
                    self = .directory
                    return
                }
                if UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true {
                    self = .image
                    return
                }
            }
            self = .file
        }

        var mode: Mode { self == .directory ? .folders : .files }
    }

    func chooseFileHistory() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.prompt = "Show History"
        if panel.runModal() == .OK, let file = panel.url {
            receiveRepositoryLink("history", parameters: [], file: file)
        }
    }

    private var isAvailable: Bool {
        !tab.hasInputs && tab.shelf.isEmpty && tab.externalChanges.isEmpty && tab.requests.isEmpty && tab.mode == .files
    }

    func incomingTab(mode: Mode = .files, label: String? = nil, reuseLabel: Bool = false) -> WorkspaceTab {
        if reuseLabel, let label, let existing = tabs.first(where: {
            $0.label == label && $0.mode == mode && $0.requests.isEmpty && $0.externalChanges.isEmpty
        }) {
            selected = existing.id
            return existing
        }
        let target = isAvailable ? tab : new(mode)
        target.mode = mode
        target.label = label
        return target
    }

    @discardableResult
    func offer(_ inputs: [Input], to item: WorkspaceTab, side: Int? = nil) -> [WorkspaceTab] {
        guard !inputs.isEmpty, !item.copying, canChangeTextInputs(item) else { return [] }
        var order: [ShelfKind] = []
        var groups: [ShelfKind: [Input]] = [:]
        for input in inputs {
            let kind = ShelfKind(input)
            if groups[kind] == nil { order.append(kind) }
            groups[kind, default: []].append(input)
        }
        let current = (item.a ?? item.b).map(ShelfKind.init)
        let matching = current.flatMap { groups[$0] == nil ? nil : $0 } ?? order[0]
        var targets: [WorkspaceTab] = []
        for kind in order {
            guard let group = groups[kind] else { continue }
            let compatible = (current == nil || current == kind) && item.externalChanges.isEmpty
            let useCurrent = kind == matching && compatible && (item.mode == kind.mode || !item.hasInputs)
            let target = useCurrent ? item : new(kind.mode)
            target.mode = kind.mode
            insert(group, into: target, side: useCurrent ? side : nil)
            targets.append(target)
        }
        return targets
    }

    private func insert(_ inputs: [Input], into target: WorkspaceTab, side: Int?) {
        target.error = nil
        inputs.forEach { target.remember($0) }
        if target.shelf.count > 2 && ShelfVisibility.current == .automatic { target.showShelf = true }
        if let side {
            let input = inputs.last
            if side == 0 { target.a = input } else { target.b = input }
        } else if inputs.count >= 2 {
            target.a = inputs[inputs.count - 2]
            target.b = inputs.last
        } else if target.a == nil {
            target.a = inputs[0]
        } else if target.b == nil {
            target.b = inputs[0]
        } else {
            target.a = target.b
            target.b = inputs[0]
        }
        compareShelf(target)
    }

    func compareShelf(_ item: WorkspaceTab) {
        if item.mode == .folders {
            item.staged.removeAll()
            item.copyErrors.removeAll()
            item.cloneRequest = UUID()
            item.openedFolders.removeAll()
            item.knownFolders.removeAll()
            refreshFolders(item)
        } else {
            compareInputs(item)
        }
        if let a = item.a?.path, let b = item.b?.path,
           a != "/dev/null", b != "/dev/null",
           !a.contains("/org.hdiff.request."), !b.contains("/org.hdiff.request.") {
            let paths = [a, b]
            let previous = recents.first { $0.paths == paths }
            recents.removeAll { $0.paths == paths }
            recents.insert(previous ?? RecentComparison(paths: paths), at: 0)
            if recents.filter({ !$0.favorite }).count > 20,
               let index = recents.lastIndex(where: { !$0.favorite }) {
                recents.remove(at: index)
            }
            RecentComparison.save(recents)
        }
    }

    func openRecent(_ recent: RecentComparison) {
        offer(recent.paths.map { .file(URL(fileURLWithPath: $0)) }, to: incomingTab())
    }

    func toggleFavorite(_ recent: RecentComparison) {
        guard let index = recents.firstIndex(where: { $0.id == recent.id }) else { return }
        recents[index].favorite.toggle()
        RecentComparison.save(recents)
    }

    func renameShelfInput(_ old: Input, _ name: String, in item: WorkspaceTab) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let index = item.shelf.firstIndex(of: old),
              canChangeTextInputs(item) else { return }
        let value: Input
        if let url = old.url { value = .labeledFile(url, name) }
        else if case let .text(_, text) = old { value = .text(name, text) }
        else if case let .image(_, data) = old { value = .image(name, data) }
        else { return }
        item.shelf[index] = value
        if item.a == old { item.a = value }
        if item.b == old { item.b = value }
        compareShelf(item)
    }

    func removeShelfInput(_ value: Input, from item: WorkspaceTab) {
        guard canChangeTextInputs(item) else { return }
        item.shelf.removeAll { $0 == value }
        if item.a == value { item.a = nil }
        if item.b == value { item.b = nil }
        compareShelf(item)
    }

    func moveShelfInput(_ input: Input, from source: WorkspaceTab) {
        guard canChangeTextInputs(source) else { return }
        let owners = source.requests.map { IntakeDirectory(id: $0.id) } + source.ownedSnapshots
        var moved = input
        var snapshot: IntakeDirectory?
        if let file = input.url, owners.contains(where: { file.path.hasPrefix($0.url.path + "/") }) {
            let directory = IntakeDirectory(id: UUID())
            do {
                try directory.create()
                let target = directory.url.appendingPathComponent(file.lastPathComponent, isDirectory: file.hasDirectoryPath)
                try FileManager.default.copyItem(at: file, to: target)
                moved = .labeledFile(target, input.name)
                snapshot = directory
            } catch {
                directory.remove()
                source.error = error.localizedDescription
                return
            }
        }
        let child = new(source.mode)
        if let snapshot { child.ownedSnapshots.append(snapshot) }
        offer([moved], to: child)
        removeShelfInput(input, from: source)
    }

    func clipboardInputs(_ pasteboard: NSPasteboard) -> [Input] {
        if let files = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !files.isEmpty {
            return files.map(Input.file)
        }
        for type in [NSPasteboard.PasteboardType.png, .tiff] {
            if let image = pasteboard.data(forType: type), !image.isEmpty {
                let format = type == .png ? "png" : "tiff"
                return [.image("Clipboard.\(format)", image)]
            }
        }
        if let text = pasteboard.string(forType: .string), !text.isEmpty {
            return [.text("Clipboard", text)]
        }
        return []
    }

    @discardableResult
    func pasteAsFile(_ pasteboard: NSPasteboard = .general, newTab: Bool = false, label: String? = nil) -> Bool {
        let inputs = clipboardInputs(pasteboard)
        guard !inputs.isEmpty else {
            tab.notice = "The clipboard does not contain files, images, or text."
            return false
        }
        let item = newTab || label != nil ? incomingTab(label: label, reuseLabel: label != nil) : tab
        let named = inputs.map { input in
            if case let .text(_, text) = input {
                var count = item.shelf.count + 1
                while item.shelf.contains(where: { $0.name == "Clipboard \(count)" }) { count += 1 }
                return Input.text("Clipboard \(count)", text)
            }
            return input
        }
        offer(named, to: item)
        return true
    }

    func receive(_ url: URL) {
        if url.isFileURL {
            open([url], in: tab)
            return
        }
        guard url.scheme?.lowercased() == "hdiff", let command = url.host?.lowercased() else { return }
        if command == "inbox" {
            importSharedItems()
            return
        }
        if command == "request" {
            let path = url.pathComponents.dropFirst()
            guard path.count == 1, let id = path.first.flatMap(UUID.init(uuidString:)) else { return }
            do { try receive(IntakeDirectory(id: id).consume()) }
            catch { tab.error = error.localizedDescription }
            return
        }
        let parameters = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let label = parameters.first { $0.name == "label" }?.value
        let files: [Input] = parameters.compactMap { parameter in
            guard parameter.name != "label" else { return nil }
            let path = (parameter.value ?? parameter.name) as NSString
            let absolute = path.expandingTildeInPath
            guard absolute.hasPrefix("/") else { return nil }
            let file = URL(fileURLWithPath: absolute).standardizedFileURL
            guard let name = parameter.value.map({ _ in parameter.name }), name != "file", name != "path" else {
                return .file(file)
            }
            return .labeledFile(file, name)
        }
        switch command {
        case "compare", "diff":
            guard !files.isEmpty else { tab.error = "The comparison link did not include file paths."; return }
            guard files.allSatisfy({ $0.path.map { FileManager.default.fileExists(atPath: $0) } == true }) else {
                tab.error = "The comparison link refers to a file that cannot be opened."
                return
            }
            let mode: Mode = files.first?.url?.hasDirectoryPath == true ? .folders : .files
            offer(files, to: incomingTab(mode: mode, label: label, reuseLabel: true))
        case "clipboard", "pasteboard":
            pasteAsFile(newTab: true, label: label)
        default:
            receiveRepositoryLink(command, parameters: parameters, file: files.first?.url)
        }
    }

    func importSharedItems() {
        guard let inbox = SharedInbox() else { return }
        if importingInbox {
            inboxNeedsRefresh = true
            return
        }
        importingInbox = true
        Task {
            repeat {
                inboxNeedsRefresh = false
                let imports = await Task.detached(priority: .userInitiated) { inbox.importPending() }.value
                for item in imports {
                    switch item {
                    case let .success(value):
                        let files = value.files.map(Input.file)
                        let mode: Mode = value.files.first?.hasDirectoryPath == true ? .folders : .files
                        let target = incomingTab(mode: mode, label: value.label, reuseLabel: value.label != nil)
                        let targets = offer(files, to: target)
                        if targets.isEmpty { value.directory.remove() }
                        for item in targets { item.ownedSnapshots.append(value.directory) }
                    case let .failure(error):
                        tab.error = error.localizedDescription
                    }
                }
            } while inboxNeedsRefresh
            importingInbox = false
        }
    }

    func receive(_ request: IntakeRequest) throws {
        let requestDirectory = IntakeDirectory(id: request.id)
        do {
            switch request.action {
            case .diff, .addToFront:
                guard !request.files.isEmpty else { throw IntakeFailure("The comparison has no inputs.") }
                let inputs = request.files.map(externalInput)
                let mode: Mode = inputs.first?.url?.hasDirectoryPath == true ? .folders : .files
                let canAppend = request.action == .addToFront && tab.externalChanges.isEmpty &&
                    !tab.copying && tab.mode == mode && tab.textChoices.isEmpty && !tab.savingTextEdits
                let target = canAppend ? tab : incomingTab(mode: mode, label: request.label)
                let targets = offer(inputs, to: target)
                guard !targets.isEmpty else { throw IntakeFailure("The comparison inputs could not be opened.") }
                for item in targets { item.requests.append(request) }
            case .merge:
                guard request.files.count == 2, let output = request.output else {
                    throw IntakeFailure("The merge requires two inputs and an output path.")
                }
                let target = incomingTab(mode: .merge, label: request.label)
                target.requests.append(request)
                target.a = externalInput(request.files[0])
                target.b = externalInput(request.files[1])
                target.base = request.base.map(externalInput)
                target.output = URL(fileURLWithPath: output)
                resetMerge(target)
            case .changeset, .partialChangeset:
                guard !request.entries.isEmpty, request.entries.allSatisfy({ $0.files.count == 2 }) else {
                    throw IntakeFailure("A changeset requires file pairs.")
                }
                let group = request.group
                let current = group.flatMap { group in
                    (windows?.all ?? [self]).lazy.flatMap(\.tabs).first { $0.incomingGroup == group }
                }
                let target = current ?? incomingTab(label: request.label)
                target.requests.append(request)
                target.externalChanges.append(contentsOf: request.entries)
                if current == nil {
                    target.incomingGroup = group
                    if let process = request.parentProcess { monitorChangeset(target, process: process) }
                }
                if target.selectedExternalChange == nil { selectExternalChange(request.entries[0], in: target) }
                if request.groupComplete == true { target.incomingGroup = nil }
            case .finishChangeset:
                for item in (windows?.all ?? [self]).lazy.flatMap(\.tabs) where item.incomingGroup == request.group {
                    item.incomingGroup = nil
                }
                requestDirectory.finish(success: true, waiting: request.wait)
            }
        } catch {
            requestDirectory.finish(success: false, waiting: request.wait)
            throw error
        }
    }

    func selectExternalChange(_ change: IntakeRequest.Entry, in item: WorkspaceTab) {
        guard change.files.count == 2 else { return }
        item.selectedExternalChange = change.id
        compare(.inputs(externalInput(change.files[0]), externalInput(change.files[1])), in: item)
    }

    func finishRequests(for item: WorkspaceTab) {
        let others = (windows?.all ?? [self]).flatMap(\.tabs).filter { $0 !== item }
        for request in item.requests {
            guard !others.contains(where: { tab in tab.requests.contains { $0.id == request.id } }) else { continue }
            let mergeSaved = item.imageConflict
                ? item.savedImage != nil && item.keepImage == item.savedImage
                : item.saved != nil && item.saved == item.merge?.draft.text
            let success = request.action != .merge || mergeSaved
            IntakeDirectory(id: request.id).finish(success: success, waiting: request.wait)
        }
        item.requests.removeAll()
        for snapshot in item.ownedSnapshots
        where !others.contains(where: { tab in tab.ownedSnapshots.contains { $0.id == snapshot.id } }) {
            snapshot.remove()
        }
        item.ownedSnapshots.removeAll()
    }

    private func externalInput(_ path: String) -> Input {
        path == "/dev/null" ? .missing("Missing") : .file(URL(fileURLWithPath: path))
    }

    private func monitorChangeset(_ item: WorkspaceTab, process: Int32) {
        guard process > 1, let group = item.incomingGroup else { return }
        Task { [weak item] in
            while let item, item.incomingGroup == group {
                if kill(process, 0) == -1, errno == ESRCH {
                    item.incomingGroup = nil
                    break
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }
}

struct ExternalChangesReview: View {
    let workspace: Workspace
    let tab: WorkspaceTab

    var body: some View {
        HSplitView {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text("\(tab.externalChanges.count.formatted()) Files").font(.headline)
                    Spacer()
                    if tab.incomingGroup != nil { ProgressView().controlSize(.mini).help("Receiving changes") }
                }
                .padding(12)
                Divider()
                List(tab.externalChanges, selection: Binding(get: { tab.selectedExternalChange }, set: { id in
                    if let change = tab.externalChanges.first(where: { $0.id == id }) {
                        workspace.selectExternalChange(change, in: tab)
                    }
                })) { change in
                    Label(change.title, systemImage: "doc").lineLimit(2).tag(change.id)
                        .help(change.title)
                }
                .listStyle(.sidebar)
            }
            .frame(minWidth: 185, idealWidth: 240, maxWidth: 370)

            if let comparison = tab.comparison {
                ComparisonReview(workspace: workspace, tab: tab, comparison: comparison)
                    .frame(minWidth: 450)
            } else if tab.updatingPreview {
                LoadingView(text: "Comparing files…").frame(minWidth: 450)
            } else {
                EmptyState(icon: "doc", title: "Select a changed file") { EmptyView() }.frame(minWidth: 450)
            }
        }
    }
}

@MainActor
final class HDiffApplicationDelegate: NSObject, NSApplicationDelegate {
    weak var comparisonWindows: ComparisonWindows?
    weak var workspace: Workspace? {
        didSet {
            let files = pendingFiles
            pendingFiles.removeAll()
            for group in files { openFiles(group) }
            let urls = pendingURLs
            pendingURLs.removeAll()
            for url in urls { openURL(url) }
        }
    }
    private var pendingFiles: [[String]] = []
    private var pendingURLs: [URL] = []
    private var quickAccess: QuickAccessItem?
    private var restartBundle: URL?
    private var restartFailure: Error?
    private var relaunchSignal: Pipe?
    var launch: LaunchArguments?
    private var receivingWorkspace: Workspace? { comparisonWindows?.active ?? workspace }

    func applicationWillFinishLaunching(_ notification: Notification) {
        let events = NSAppleEventManager.shared()
        events.setEventHandler(
            self, andSelector: #selector(openDocuments(_:reply:)),
            forEventClass: AEEventClass(kCoreEventClass), andEventID: AEEventID(kAEOpenDocuments)
        )
        // Route incoming URLs here so SwiftUI does not open or close a scene for the same event.
        events.setEventHandler(
            self, andSelector: #selector(openURLEvent(_:reply:)),
            forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL)
        )
    }

    @objc private func openDocuments(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        guard let documents = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject)),
              documents.numberOfItems > 0 else { return }
        let files = (1...documents.numberOfItems).compactMap { index in
            documents.atIndex(index)?.fileURLValue?.path
        }
        openFiles(files)
    }

    @objc private func openURLEvent(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        guard let address = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.stringValue,
              let url = URL(string: address) else { return }
        openURL(url)
    }

    func configureQuickAccess(_ enabled: Bool) {
        if enabled, quickAccess == nil, let workspace {
            quickAccess = QuickAccessItem(workspace: workspace)
        } else if !enabled {
            quickAccess?.remove()
            quickAccess = nil
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.servicesProvider = self
        NSUpdateDynamicServices()
    }

    func application(_ sender: NSApplication, openFiles filenames: [String]) {
        openFiles(filenames)
        sender.reply(toOpenOrPrint: .success)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        let files = urls.filter(\.isFileURL)
        if !files.isEmpty { openFiles(files.map(\.path)) }
        for url in urls where !url.isFileURL { openURL(url) }
    }

    private func openURL(_ url: URL) {
        guard let workspace = receivingWorkspace, self.workspace != nil else {
            pendingURLs.append(url)
            return
        }
        workspace.receive(url)
    }

    private func openFiles(_ filenames: [String]) {
        guard let workspace = receivingWorkspace else { pendingFiles.append(filenames); return }
        let files = filenames.map { URL(fileURLWithPath: $0) }
            .filter { launch?.isDuplicateFileOpen($0) != true }
        guard !files.isEmpty else { return }
        workspace.open(files, in: workspace.incomingTab())
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard canQuit() else { return .terminateCancel }
        if let restartBundle {
            do {
                // Keep the helper waiting until the old process has released its bundle and session.
                let signal = Pipe()
                let helper = Process()
                helper.executableURL = URL(fileURLWithPath: "/bin/sh")
                helper.arguments = ["-c", "cat >/dev/null && exec /usr/bin/open \"$1\"", "hdiff-restart", restartBundle.path]
                helper.standardInput = signal
                helper.standardOutput = FileHandle.nullDevice
                helper.standardError = FileHandle.nullDevice
                try helper.run()
                relaunchSignal = signal
            } catch {
                restartFailure = error
                return .terminateCancel
            }
        }
        return .terminateNow
    }

    func restart(at bundle: URL) throws {
        restartBundle = bundle
        restartFailure = nil
        defer { restartBundle = nil; restartFailure = nil }
        NSApp.terminate(nil)
        if let restartFailure { throw restartFailure }
    }

    private func canQuit() -> Bool {
        let tabs = comparisonWindows?.all.flatMap(\.tabs) ?? workspace?.tabs ?? []
        guard tabs.contains(where: { $0.hasUnsavedWork || $0.copying || $0.savingTextEdits }) else {
            return true
        }
        if tabs.contains(where: { $0.copying || $0.savingTextEdits }) { return false }
        if WorkspacePersistence.restoresSessions() {
            let unsaved = tabs.filter(\.hasUnsavedWork)
            if unsaved.allSatisfy({ $0.textChoices.isEmpty && WorkspacePersistence.canRecoverMerge($0) }) {
                if let windows = comparisonWindows, WorkspacePersistence.saveWindows(windows) { return true }
                if comparisonWindows == nil, let workspace, WorkspacePersistence.save(workspace) { return true }
            }
        }
        let alert = NSAlert()
        alert.messageText = "Quit with unsaved changes?"
        alert.informativeText = "Unsaved comparison and merge changes will be discarded."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Quit")
        return alert.runModal() == .alertSecondButtonReturn
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let windows = comparisonWindows {
            WorkspacePersistence.saveWindows(windows)
            for workspace in windows.all {
                workspace.tabs.forEach { workspace.finishRequests(for: $0) }
            }
        } else if let workspace {
            WorkspacePersistence.save(workspace)
            workspace.tabs.forEach { workspace.finishRequests(for: $0) }
        }
    }

    @objc(compareService:userData:error:)
    func compareService(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        guard let workspace = receivingWorkspace, workspace.pasteAsFile(pasteboard) else {
            error.pointee = "Select files or text to compare."
            return
        }
        NSApp.activate(ignoringOtherApps: true)
        workspace.nativeWindow?.makeKeyAndOrderFront(nil)
    }

    @objc(lookupCommitService:userData:error:)
    func lookupCommitService(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let selected = pasteboard.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let workspace = receivingWorkspace, let selected, Workspace.isCommitHash(selected) else {
            error.pointee = "Select a Git commit hash."
            return
        }
        workspace.receiveRepositoryLink("commit", parameters: [URLQueryItem(name: "hash", value: selected)], file: nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

extension Workspace {
    static func isCommitHash(_ value: String) -> Bool {
        (7...64).contains(value.count) && value.utf8.allSatisfy {
            (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
        }
    }

    func rememberRepository(_ root: String) {
        guard !root.contains("/org.hdiff.request.") else { return }
        knownRepositories.removeAll { $0 == root }
        knownRepositories.insert(root, at: 0)
        UserDefaults.standard.set(knownRepositories, forKey: "hdiff.repositoryPaths")
    }

    func receiveRepositoryLink(_ command: String, parameters: [URLQueryItem], file: URL?) {
        let values = parameters.compactMap { $0.name == "label" ? nil : ($0.value ?? $0.name) }
        let hash = values.first(where: Self.isCommitHash)
        let origin = tab
        guard ["history", "changeset", "commit", "working-copy", "workingcopy"].contains(command) else {
            origin.error = "Unknown hdiff URL action."
            return
        }
        Task {
            do {
                if command == "history" {
                    guard let file else { throw IntakeFailure("Choose a file in a Git working copy.") }
                    let root = try await repositoryRoot(containing: file)
                    let rootPath = root.resolvingSymlinksInPath().path
                    let path = file.deletingLastPathComponent().resolvingSymlinksInPath()
                        .appendingPathComponent(file.lastPathComponent).path
                    guard path.hasPrefix(rootPath + "/") else {
                        throw IntakeFailure("File history requires a file inside the repository.")
                    }
                    let target = incomingTab(mode: .git, label: "History · \(file.lastPathComponent)")
                    target.gitRoot = root
                    target.gitPath = String(path.dropFirst(rootPath.count + 1))
                    target.showHistory = true
                    refreshGit(target)
                } else if let hash, let file {
                    let root = try await repositoryRoot(containing: file)
                    openGitCommit(root: root, revision: hash, parent: nil)
                } else if let hash {
                    for path in knownRepositories {
                        let fields = ["root": path, "a": "Parent of \(hash)", "b": hash]
                        if (try? await Core.request("git", fields) as RepoSnapshot) != nil {
                            openGitCommit(root: URL(fileURLWithPath: path, isDirectory: true), revision: hash, parent: nil)
                            return
                        }
                    }
                    throw IntakeFailure("Commit \(hash) was not found in hdiff’s known repositories.")
                } else if let file {
                    let root = try await repositoryRoot(containing: file)
                    openGitChangeset(root: root, a: "HEAD", b: "", parent: nil)
                } else {
                    throw IntakeFailure("Provide a Git commit hash or a working-copy path.")
                }
            } catch {
                origin.error = error.localizedDescription
            }
        }
    }
}

struct CommitLookup: View {
    let workspace: Workspace
    @Environment(\.dismiss) private var dismiss
    @ViewState private var hash = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Lookup Git Commit").font(.headline)
            TextField("Commit Hash", text: $hash)
                .textFieldStyle(.roundedBorder)
                .font(.system(.body, design: .monospaced))
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Open Changeset") {
                    workspace.receiveRepositoryLink("commit", parameters: [URLQueryItem(name: "hash", value: value)], file: nil)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!Workspace.isCommitHash(value))
            }
        }
        .padding(18).frame(width: 370)
        .onAppear {
            let clipboard = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let clipboard, Workspace.isCommitHash(clipboard) { hash = clipboard }
        }
    }

    private var value: String { hash.trimmingCharacters(in: .whitespacesAndNewlines) }
}
