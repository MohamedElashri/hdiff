import Foundation
import SwiftCrossUI

struct IntakeKey: Hashable, Sendable {
    let label: String
    let category: SourceInput.Category
}

extension Workspace {
    func receive(_ paths: [String]) -> Bool {
        guard !paths.isEmpty else { return false }
        let targets = paths.count == 1 && selection == nil && incoming.count == 1 ? incoming + paths : paths
        if targets.count == 1 {
            incoming = targets
            selection = nil
            showingTextSettings = false
            return true
        }
        acceptInputs(targets.map(SourceInput.file))
        return true
    }

    func receiveURL(_ url: URL) {
        if starting { startupURLs.append(url); return }
        if url.isFileURL {
            if url.host == nil || url.host == "" || url.host == "localhost" { _ = receive([url.path]) }
            return
        }
        let link: WorkspaceLink
        do {
            link = try WorkspaceLink(url)
        } catch {
            notice = error.localizedDescription
            return
        }
        let paths = link.paths
        let label = link.label
        switch link.action {
        case "compare", "diff":
            guard !paths.isEmpty else { notice = "The comparison link has no files."; return }
            acceptInputs(paths.map { $0 == "/dev/null" ? .missing("Missing") : .file($0) },
                         addToFront: link.value("front") == "1", label: label)
        case "batch":
            do {
                var batch = try ExternalChangeset(label: label ?? "External Changeset", paths: paths)
                let relatives = link.fields.filter { $0.name == "relative" }
                guard relatives.count == batch.files.count else {
                    throw Core.Failure(message: "A batch needs a relative-path field for each file pair.")
                }
                for index in batch.files.indices {
                    batch.files[index].relativePath = relatives[index].value.flatMap { $0.isEmpty ? nil : $0 }
                }
                open(.external(batch))
            } catch { notice = error.localizedDescription }
        case "changeset":
            do {
                let id = link.value("id")
                if let id, !ExternalText.validIdentifier(id) {
                    throw Core.Failure(message: "The external changeset ID is invalid.")
                }
                let process: ExternalChangeset.GitProcess?
                if let pid = link.value("pid").flatMap(Int.init), pid > 1,
                   let start = link.value("start").flatMap(UInt64.init),
                   let boot = link.value("boot"), UUID(uuidString: boot) != nil {
                    process = .init(pid: pid, start: start, boot: boot)
                } else {
                    process = nil
                }
                let update = try ExternalChangeset(label: label ?? "External Changeset", paths: paths,
                                                   externalID: id, complete: id.map { _ in link.value("done") == "1" },
                                                   relativePath: link.value("relative"), gitProcess: process)
                if let id, let index = externalChangesetIndex(id), case var .external(changeset) = tabs[index].content {
                    try changeset.append(update)
                    let existing = tabs[index]
                    let content = WorkspaceContent.external(changeset)
                    tabs[index] = WorkspaceTab(id: existing.id, content: content, restored: nil,
                                               parent: existing.parent, restoredShelf: existing.restoredShelf,
                                               label: existing.label, restoredView: existing.restoredView)
                    records[existing.id] = WorkspaceRecord(content)
                    checkpoint()
                } else if !update.files.isEmpty { open(.external(update)) }
            } catch { notice = error.localizedDescription }
        case "intake":
            guard let token = link.value("token"), UUID(uuidString: token) != nil, !token.contains("/") else {
                notice = "The shared text link is invalid."
                return
            }
            let front = link.value("front") == "1"
            let name = link.value("name").flatMap { $0.isEmpty ? nil : String($0.prefix(150)) } ?? "Shared Text"
            Task {
                do {
                    let text = try await Task.detached(priority: .userInitiated) { try ExternalText.take(token) }.value
                    acceptInputs([.text(name, text)] + paths.map(SourceInput.file), addToFront: front, label: label)
                } catch { notice = error.localizedDescription }
            }
        case "history":
            if let path = paths.first { openFileHistory(path) } else { notice = "The history link has no file." }
        case "commit":
            guard let hash = link.value("hash") else { notice = "The commit link has no hash."; return }
            let repositories = library.repositories
            loadComparison({ try GitCommitLookup.open(hash, path: paths.first, repositories: repositories) }) { open($0) }
        case "clipboard":
            let front = link.value("front") == "1"
            Task { @MainActor in acceptInputs(await readClipboardInputs(), addToFront: front, label: label) }
        case "welcome":
            windowGuard.focusTabBar()
            selection = nil
            incoming = []
            showingTextSettings = false
            checkpoint()
        default:
            notice = "Unknown hdiff link action."
        }
    }

    func externalChangesetIndex(_ id: String) -> Int? {
        tabs.firstIndex { tab in
            if case let .external(existing) = tab.content { return existing.externalID == id }
            return false
        }
    }

    func acceptInputs(_ inputs: [SourceInput], addToFront: Bool = false, label: String? = nil) {
        guard !inputs.isEmpty else { notice = "The clipboard does not contain files, images, or text."; return }
        var newGroups: [[SourceInput]] = []
        for inputs in SourceInput.groups(inputs) {
            guard let first = inputs.first else { continue }
            let category = inputs.first(where: { $0.kind != "missing" })?.category ?? first.category
            let key = label.map { IntakeKey(label: $0, category: category) }
            if let key, pendingNamedInputs[key] != nil {
                pendingNamedInputs[key]?.append(contentsOf: inputs)
                continue
            }
            if let target = tabs.first(where: { tab in
                guard label.map({ tab.label == $0 }) ?? (addToFront && tab.id == selection) else { return false }
                let current = records[tab.id] ?? WorkspaceRecord(tab.content)
                switch current {
                case .folders: return category == .folder
                case let .comparison(pair, _, _): return pair.sources?.first { $0.kind != "missing" }?.category == category
                case let .pending(batch): return batch.inputs.first { $0.kind != "missing" }?.category == category
                default: return false
                }
            }), let base = tabSources(target) {
                let binding = shelf(for: target)
                binding.wrappedValue = ShelfItem.including(base + inputs, in: binding.wrappedValue)
                selection = target.id
                shortcut = WorkspaceShortcut(target: target.id, action: .showShelf)
                showingTextSettings = false
                if label != nil, case .pending = target.content {
                    let sources = binding.wrappedValue.map(\.source)
                    if sources.count >= 2 {
                        finishPending(target, a: sources[sources.count - 2], b: sources[sources.count - 1])
                    }
                }
            } else {
                if let key { pendingNamedInputs[key] = inputs }
                newGroups.append(inputs)
            }
        }
        guard !newGroups.isEmpty else { return }
        loadingComparisons += 1
        Task { @MainActor in
            defer { loadingComparisons -= 1 }
            let groups = newGroups
            let results = await Task.detached(priority: .userInitiated) {
                groups.map { inputs -> Result<WorkspaceContent, any Error> in
                    guard inputs.count >= 2 else { return .success(.pending(PendingComparison(inputs: inputs))) }
                    return Result { try WorkspaceContent.compareInputs(inputs[inputs.count - 2], inputs[inputs.count - 1]) }
                }
            }.value
            for (inputs, result) in zip(groups, results) {
                let category = inputs.first(where: { $0.kind != "missing" })?.category ?? .file
                let key = label.map { IntakeKey(label: $0, category: category) }
                let batch = key.flatMap { pendingNamedInputs.removeValue(forKey: $0) } ?? inputs
                let content: WorkspaceContent
                switch result {
                case .success(.pending): content = .pending(PendingComparison(inputs: batch))
                case let .success(value): content = value
                case let .failure(error):
                    notice = error.localizedDescription
                    content = .pending(PendingComparison(inputs: batch))
                }
                open(content, items: ShelfItem.including(batch, in: []), label: label)
                if case .success(.pending) = result, batch.count >= 2, let target = tabs.last {
                    finishPending(target, a: batch[batch.count - 2], b: batch[batch.count - 1])
                }
            }
            showingTextSettings = false
        }
    }

    private func tabSources(_ tab: WorkspaceTab) -> [SourceInput]? {
        switch records[tab.id] {
        case let .comparison(pair, _, _): return pair.sources
        case let .folders(paths, _, _, _): return paths.map(SourceInput.file)
        default: return tab.content.shelfSources
        }
    }
}
