import AppKit
import Foundation

@MainActor
enum WorkspaceAutomation {
    private static weak var workspace: Workspace?
    private static var pending: [(Workspace) -> Void] = []

    static func attach(_ workspace: Workspace) {
        Self.workspace = workspace
        let actions = pending
        pending.removeAll()
        actions.forEach { $0(workspace) }
    }

    static func run(_ action: @escaping (Workspace) -> Void) {
        if let workspace { action(workspace) }
        else { pending.append(action) }
    }

    static func files(_ files: [URL], label: String? = nil) {
        run { workspace in
            let mode: Mode = files.first?.hasDirectoryPath == true ? .folders : .files
            let tab = workspace.incomingTab(mode: mode, label: label, reuseLabel: label != nil)
            workspace.offer(files.map(Input.file), to: tab)
        }
    }

    static func texts(_ values: [String], label: String? = nil) {
        run { workspace in
            let tab = workspace.incomingTab(label: label, reuseLabel: label != nil)
            let inputs = values.enumerated().map { index, text in Input.text("Text \(index + 1)", text) }
            workspace.offer(inputs, to: tab)
        }
    }

    static func clipboard(front: Bool) {
        run { _ = $0.pasteAsFile(newTab: !front) }
    }

    static func history(_ url: URL) {
        run { $0.receiveRepositoryLink("history", parameters: [], file: url) }
    }

    static func changeset(_ hash: String) {
        run { $0.receiveRepositoryLink("commit", parameters: [URLQueryItem(name: "hash", value: hash)], file: nil) }
    }
}

@MainActor
private extension NSScriptCommand {
    var comparisonLabel: String? { evaluatedArguments?["label"] as? String }

    func inputError(_ message: String) -> Any? {
        scriptErrorNumber = -1700
        scriptErrorString = message
        return nil
    }

    func fileURL(_ parameter: Any?) -> URL? {
        if let url = parameter as? URL, url.isFileURL { return url }
        if let descriptor = parameter as? NSAppleEventDescriptor, let url = descriptor.fileURLValue { return url }
        return nil
    }
}

@objc(HDiffCompareFilesCommand)
final class HDiffCompareFilesCommand: NSScriptCommand {
    override func performDefaultImplementation() -> Any? {
        MainActor.assumeIsolated {
            let arguments = directParameter as? [Any] ?? [directParameter as Any]
            let files = arguments.compactMap(fileURL)
            guard !files.isEmpty, files.count == arguments.count else {
                return inputError("Supply a list of files or folders.")
            }
            WorkspaceAutomation.files(files, label: comparisonLabel)
            return nil
        }
    }
}

@objc(HDiffCompareTextCommand)
final class HDiffCompareTextCommand: NSScriptCommand {
    override func performDefaultImplementation() -> Any? {
        MainActor.assumeIsolated {
            let values = directParameter as? [String] ?? (directParameter as? String).map { [$0] } ?? []
            guard !values.isEmpty else { return inputError("Supply text values to compare.") }
            WorkspaceAutomation.texts(values, label: comparisonLabel)
            return nil
        }
    }
}

@objc(HDiffCompareClipboardCommand)
final class HDiffCompareClipboardCommand: NSScriptCommand {
    override func performDefaultImplementation() -> Any? {
        MainActor.assumeIsolated {
            WorkspaceAutomation.clipboard(front: evaluatedArguments?["front"] as? Bool ?? false)
            return nil
        }
    }
}

@objc(HDiffShowFileHistoryCommand)
final class HDiffShowFileHistoryCommand: NSScriptCommand {
    override func performDefaultImplementation() -> Any? {
        MainActor.assumeIsolated {
            guard let url = fileURL(directParameter) else { return inputError("Supply a file for Git history.") }
            WorkspaceAutomation.history(url)
            return nil
        }
    }
}

@objc(HDiffShowChangesetCommand)
final class HDiffShowChangesetCommand: NSScriptCommand {
    override func performDefaultImplementation() -> Any? {
        MainActor.assumeIsolated {
            guard let hash = directParameter as? String, Workspace.isCommitHash(hash) else {
                return inputError("Supply a Git commit hash.")
            }
            WorkspaceAutomation.changeset(hash)
            return nil
        }
    }
}
