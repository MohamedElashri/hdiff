import Foundation
import HDiffIntake

struct TextEditPlan: Decodable, Sendable {
    let originals: [String]
    let outputs: [String?]

    static func prepare(pair: Pair, stamps: [String], choices: [Int: MergeChoice],
                        ignoreWhitespace: Bool) async throws -> Self {
        let picks = choices.map { MergePick(index: $0.key, choice: $0.value) }
        return try await Core.request("text_edits", [
            "pair": try Core.encoded(pair),
            "stamps": stamps,
            "choices": try Core.encoded(picks),
            "ignore_line_edges": ignoreWhitespace,
        ])
    }

    func write(to destinations: [URL?], replaceItem: (URL, URL) throws -> Void = { destination, replacement in
        _ = try FileManager.default.replaceItemAt(destination, withItemAt: replacement)
    }) throws -> Int {
        let manager = FileManager.default
        var directories: [URL] = []
        defer { directories.forEach { try? manager.removeItem(at: $0) } }
        var writes: [TextFileWrite] = []
        guard originals.count == 2, outputs.count == 2, destinations.count == 2 else {
            throw Core.Failure(message: "The text edit plan did not contain both sides of the comparison.")
        }
        for (side, output) in outputs.enumerated() {
            guard let output else { continue }
            guard let url = destinations[side] else {
                throw Core.Failure(message: "A staged change targets a read-only comparison input.")
            }
            let before = try Data(contentsOf: url)
            let format = TextFileFormat(before)
            guard let current = format.decode(before), current.utf8.elementsEqual(originals[side].utf8) else {
                throw Self.changed(url)
            }
            let after = format.encode(output)
            guard before != after else { continue }
            let directory = url.deletingLastPathComponent()
                .appendingPathComponent(".hdiff-" + UUID().uuidString, isDirectory: true)
            try manager.createDirectory(at: directory, withIntermediateDirectories: false,
                                        attributes: [.posixPermissions: 0o700])
            directories.append(directory)
            let write = TextFileWrite(url: url, before: before, after: after, staging: directory)
            try before.write(to: write.backup)
            try after.write(to: write.replacement)
            writes.append(write)
        }
        var attempted = 0
        do {
            for write in writes {
                guard try Data(contentsOf: write.url) == write.before else { throw Self.changed(write.url) }
                attempted += 1
                try replaceItem(write.url, write.replacement)
            }
            return attempted
        } catch {
            var backups: [String] = []
            for write in writes.prefix(attempted).reversed() {
                do {
                    let current = try Data(contentsOf: write.url)
                    if current == write.before { continue }
                    guard current == write.after else { throw Self.changed(write.url) }
                    let restore = write.staging.appendingPathComponent("restore")
                    try manager.copyItem(at: write.backup, to: restore)
                    try replaceItem(write.url, restore)
                } catch {
                    directories.removeAll { $0 == write.staging }
                    backups.append(write.backup.path)
                }
            }
            if !backups.isEmpty {
                throw Core.Failure(message: "Saving did not complete. The original contents are in the files below.\n\(backups.joined(separator: "\n"))")
            }
            throw error
        }
    }

    private static func changed(_ url: URL) -> Core.Failure {
        Core.Failure(message: "\(url.lastPathComponent) changed on disk. Reset the staged changes and reopen the current version.")
    }
}

private struct TextFileWrite {
    let url: URL
    let before: Data
    let after: Data
    let staging: URL
    var backup: URL { staging.appendingPathComponent("original") }
    var replacement: URL { staging.appendingPathComponent("revised") }
}

struct TextFileFormat {
    let encoding: String.Encoding
    let prefix: Data

    init(_ data: Data) {
        if data.starts(with: [0xff, 0xfe]) {
            encoding = .utf16LittleEndian
            prefix = Data([0xff, 0xfe])
        } else if data.starts(with: [0xfe, 0xff]) {
            encoding = .utf16BigEndian
            prefix = Data([0xfe, 0xff])
        } else {
            encoding = .utf8
            prefix = data.starts(with: [0xef, 0xbb, 0xbf]) ? Data([0xef, 0xbb, 0xbf]) : Data()
        }
    }

    var name: String {
        switch encoding {
        case .utf16LittleEndian: "UTF-16 Little Endian"
        case .utf16BigEndian: "UTF-16 Big Endian"
        default: prefix.isEmpty ? "UTF-8" : "UTF-8 with BOM"
        }
    }

    func decode(_ data: Data) -> String? {
        let body = data.dropFirst(prefix.count)
        guard encoding == .utf8 || body.count.isMultiple(of: 2) else { return nil }
        return String(bytes: body, encoding: encoding)
    }

    func encode(_ text: String) -> Data {
        if encoding == .utf8 { return prefix + Data(text.utf8) }
        var result = prefix
        for unit in text.utf16 {
            let bytes = encoding == .utf16LittleEndian ? unit.littleEndian : unit.bigEndian
            withUnsafeBytes(of: bytes) { result.append(contentsOf: $0) }
        }
        return result
    }
}

extension WorkspaceTab {
    var textEditDestinations: [URL?] {
        guard mode != .merge, externalChanges.isEmpty, !textProcessing.isActive,
              comparison?.kind == .text, let pair else { return [nil, nil] }
        let snapshots = requests.map(\.id) + ownedSnapshots.map(\.id)
        return (0...1).map { side in
            guard let input = pair.workingFile(side: side),
                  !snapshots.contains(where: {
                      input.path.hasPrefix(IntakeDirectory(id: $0).url.path + "/")
                  }) else { return nil }
            let file = input.resolvingSymlinksInPath()
            guard !file.path.contains("/org.hdiff.request."),
                  FileManager.default.isWritableFile(atPath: file.path),
                  (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return nil }
            return file
        }
    }

    func allowsTextChoice(_ choice: MergeChoice) -> Bool {
        guard !busy, !savingTextEdits, comparison?.changes?.indices.contains(selectedChange) == true else { return false }
        let destinations = textEditDestinations
        switch choice {
        case .a: return destinations[1] != nil
        case .b: return destinations[0] != nil
        case .aThenB, .bThenA: return destinations.allSatisfy { $0 != nil }
        case .base, .neither: return false
        }
    }

    var canUndoTextEdit: Bool {
        _ = textUndoRevision
        return !savingTextEdits && textUndoManager.canUndo
    }

    var canRedoTextEdit: Bool {
        _ = textUndoRevision
        return !savingTextEdits && textUndoManager.canRedo
    }

    func forgetTextUndo() {
        textUndoManager.removeAllActions()
        textUndoRevision += 1
    }
}

extension Workspace {
    func canChangeTextInputs(_ item: WorkspaceTab) -> Bool {
        guard item.textChoices.isEmpty && !item.savingTextEdits else {
            item.notice = item.savingTextEdits ? "Saving text changes…" :
                "Save or reset the staged text changes before updating this comparison."
            return false
        }
        return true
    }

    func chooseTextEdit(_ choice: MergeChoice?, in item: WorkspaceTab? = nil) {
        let item = item ?? tab
        guard !item.savingTextEdits else { return }
        if let choice, !item.allowsTextChoice(choice) { return }
        var next = item.textChoices
        next[item.selectedChange] = next[item.selectedChange] == choice ? nil : choice
        updateTextChoices(next, selected: item.selectedChange, in: item,
                          name: choice == nil ? "Reset Text Choice" : "Text Choice")
    }

    func resetTextEdits(in item: WorkspaceTab? = nil) {
        let item = item ?? tab
        guard !item.savingTextEdits, !item.textChoices.isEmpty else { return }
        updateTextChoices([:], selected: item.selectedChange, in: item, name: "Reset Text Choices")
    }

    private func updateTextChoices(_ next: [Int: MergeChoice], selected: Int, in item: WorkspaceTab, name: String) {
        let previous = item.textChoices
        guard next != previous else { return }
        let previousSelection = item.selectedChange
        let undo = item.textUndoManager
        let register = !undo.isUndoing && !undo.isRedoing
        if register { undo.beginUndoGrouping() }
        undo.registerUndo(withTarget: item) { [weak self] item in
            MainActor.assumeIsolated {
                (item.owner ?? self)?.updateTextChoices(previous, selected: previousSelection, in: item, name: name)
            }
        }
        undo.setActionName(name)
        if register { undo.endUndoGrouping() }
        item.textChoices = next
        item.textUndoRevision += 1
        if item.selectedChange != selected { jumpTo(selected, in: item) }
        item.notice = nil
        if next.isEmpty, item.textPreviewNeedsRefresh {
            Task { [weak item] in
                guard let item, item.textChoices.isEmpty, item.textPreviewNeedsRefresh else { return }
                refreshTextPreview(item)
            }
        }
    }

    func saveTextEdits(in item: WorkspaceTab? = nil, closeWhenSaved: Bool = false) {
        let item = item ?? tab
        guard !item.savingTextEdits, !item.textChoices.isEmpty,
              let pair = item.pair, let stamps = item.comparison?.textStamps else { return }
        let choices = item.textChoices
        let destinations = item.textEditDestinations
        let ignoreWhitespace = item.whitespace
        item.savingTextEdits = true
        item.notice = nil
        item.error = nil
        Task {
            do {
                let plan = try await TextEditPlan.prepare(pair: pair, stamps: stamps, choices: choices,
                                                          ignoreWhitespace: ignoreWhitespace)
                let count = try await Task.detached(priority: .userInitiated) {
                    try plan.write(to: destinations)
                }.value
                item.savingTextEdits = false
                item.textChoices.removeAll()
                item.forgetTextUndo()
                let parent = (windows?.all ?? [self]).lazy.flatMap(\.tabs).first { $0.id == item.parent }
                if let parent, let owner = parent.owner {
                    if parent.mode == .folders { owner.refreshFolders(parent) }
                    if parent.mode == .git { owner.refreshGit(parent, keepViewport: true) }
                }
                if closeWhenSaved {
                    close(item.id)
                } else {
                    refreshTextPreview(item)
                    item.notice = count == 1 ? "Saved changes to one file." : "Saved changes to \(count) files."
                }
            } catch {
                item.savingTextEdits = false
                item.error = error.localizedDescription
            }
        }
    }
}
