import AppIntents
import Foundation
import HDiffIntake

struct CompareFilesIntent: AppIntent {
    static let title: LocalizedStringResource = "Compare Files"
    static let description = IntentDescription("Open files in an hdiff comparison.")
    static let openAppWhenRun = true

    @Parameter(title: "Files") var files: [IntentFile]
    @Parameter(title: "Comparison Title") var label: String?

    @MainActor
    func perform() async throws -> some IntentResult {
        guard !files.isEmpty else { throw IntakeFailure("Provide files to compare.") }
        let directory = IntakeDirectory(id: UUID())
        do {
            try directory.create()
            let items = try files.enumerated().map { index, file in
                let folder = directory.url.appendingPathComponent(String(index), isDirectory: true)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
                let filename = URL(fileURLWithPath: file.filename).lastPathComponent
                let url = folder.appendingPathComponent(filename.isEmpty || filename == ".." ? "File" : filename)
                if let original = file.fileURL {
                    let scoped = original.startAccessingSecurityScopedResource()
                    defer { if scoped { original.stopAccessingSecurityScopedResource() } }
                    try FileManager.default.copyItem(at: original, to: url)
                } else {
                    try file.data.write(to: url, options: .atomic)
                }
                return url
            }
            let title = label
            WorkspaceAutomation.run { workspace in
                let mode: Mode = items.first?.hasDirectoryPath == true ? .folders : .files
                let tab = workspace.incomingTab(mode: mode, label: title, reuseLabel: title != nil)
                tab.ownedSnapshots.append(directory)
                workspace.offer(items.map(Input.file), to: tab)
            }
        } catch {
            directory.remove()
            throw error
        }
        return .result()
    }
}

struct CompareTextIntent: AppIntent {
    static let title: LocalizedStringResource = "Compare Text"
    static let description = IntentDescription("Open two text values in hdiff.")
    static let openAppWhenRun = true

    @Parameter(title: "Text A") var a: String
    @Parameter(title: "Text B") var b: String
    @Parameter(title: "Comparison Title") var label: String?

    @MainActor
    func perform() async throws -> some IntentResult {
        WorkspaceAutomation.texts([a, b], label: label)
        return .result()
    }
}

struct CompareClipboardIntent: AppIntent {
    static let title: LocalizedStringResource = "Compare Clipboard"
    static let description = IntentDescription("Open clipboard contents in hdiff.")
    static let openAppWhenRun = true

    @Parameter(title: "Add to Front Comparison", default: false) var front: Bool

    @MainActor
    func perform() async throws -> some IntentResult {
        WorkspaceAutomation.clipboard(front: front)
        return .result()
    }
}

struct ShowFileHistoryIntent: AppIntent {
    static let title: LocalizedStringResource = "Show File History"
    static let description = IntentDescription("Open Git history for a file in a working copy.")
    static let openAppWhenRun = true

    @Parameter(title: "File") var file: IntentFile

    @MainActor
    func perform() async throws -> some IntentResult {
        guard let url = file.fileURL else { throw IntakeFailure("Provide a file from a Git working copy.") }
        WorkspaceAutomation.history(url)
        return .result()
    }
}

struct ShowChangesetIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Git Changeset"
    static let description = IntentDescription("Open a commit in a Git repository known to hdiff.")
    static let openAppWhenRun = true

    @Parameter(title: "Commit Hash") var hash: String

    @MainActor
    func perform() async throws -> some IntentResult {
        guard Workspace.isCommitHash(hash) else { throw IntakeFailure("Provide a valid Git commit hash.") }
        WorkspaceAutomation.changeset(hash)
        return .result()
    }
}

struct HDiffShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: CompareClipboardIntent(), phrases: ["Compare clipboard with \(.applicationName)"],
                    shortTitle: "Compare Clipboard", systemImageName: "document.on.clipboard")
    }
}
