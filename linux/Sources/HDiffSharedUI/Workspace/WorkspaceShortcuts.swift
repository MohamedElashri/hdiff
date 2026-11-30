import CGtk
import Foundation
import HDiffGtkSnapshot
import SwiftCrossUI

struct WorkspaceShortcut: Equatable, Sendable {
    enum Action: Equatable, Sendable {
        case save, saveCopy, printComparison, undo, redo, find, findStep(Int), change(Int), layout(Int), imageSide(Int), dismiss
        case showShelf, pixelLock
        case folderMove(Int), folderSide(Int), folderOpen, folderPreview, folderProperties
        case copyPatch, savePatch, exportReport(html: Bool)
        case mergeChoice(MergeDocument.Choice?), copyOutput
    }

    let id = UUID()
    let target: UUID
    let action: Action
}

private struct WorkspaceShortcutKey: EnvironmentKey {
    static let defaultValue: WorkspaceShortcut? = nil
}

extension EnvironmentValues {
    var workspaceShortcut: WorkspaceShortcut? {
        get { self[WorkspaceShortcutKey.self] }
        set { self[WorkspaceShortcutKey.self] = newValue }
    }
}

struct WindowKey {
    let key: Int32
    let modifiers: UInt32
    let editing: Bool

    static let control = GDK_CONTROL_MASK.rawValue
    static let shift = GDK_SHIFT_MASK.rawValue
    static let alt = GDK_ALT_MASK.rawValue
}

enum WorkspaceMenu {
    @MainActor private static var relaunchSignal: Pipe?

    enum Command {
        case new(WelcomeScreen.Mode), recent, comparison(WorkspaceShortcut.Action), detach, mergeWindows, about
    }

    @MainActor
    static func send(_ command: Command) {
        activeWindow?.commandHandler?(command)
    }

    @MainActor
    static var activeWindow: WorkspaceWindowGuard? {
        guard let app = g_application_get_default(),
              let window = gtk_application_get_active_window(UnsafeMutableRawPointer(app).assumingMemoryBound(to: GtkApplication.self)) else { return nil }
        return windowGuard(UnsafeMutableRawPointer(window))
    }

    @MainActor
    static func window(for url: URL) -> WorkspaceWindowGuard? {
        guard url.scheme == "hdiff", url.host?.lowercased() == "changeset",
              let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "id" })?.value,
              let app = g_application_get_default() else { return activeWindow }
        var node = gtk_application_get_windows(UnsafeMutableRawPointer(app).assumingMemoryBound(to: GtkApplication.self))
        while let window = node {
            if let pointer = window.pointee.data, let guardState = windowGuard(pointer),
               guardState.hasChangeset?(id) == true { return guardState }
            node = window.pointee.next
        }
        return activeWindow
    }

    @MainActor
    private static func windowGuard(_ window: UnsafeMutableRawPointer) -> WorkspaceWindowGuard? {
        guard let data = g_object_get_data(window.assumingMemoryBound(to: GObject.self),
                                           "hdiff-workspace-key-handler") else { return nil }
        return Unmanaged<WorkspaceWindowGuard>.fromOpaque(data).takeUnretainedValue()
    }

    @MainActor
    static func restart(using executable: URL) throws {
        guard relaunchSignal == nil, let app = g_application_get_default(),
              FileManager.default.isExecutableFile(atPath: executable.path) else {
            throw Core.Failure(message: "Couldn’t restart hdiff.")
        }
        var node = gtk_application_get_windows(UnsafeMutableRawPointer(app).assumingMemoryBound(to: GtkApplication.self))
        while let window = node {
            if let pointer = window.pointee.data { try windowGuard(pointer)?.checkpointForRestart?() }
            node = window.pointee.next
        }
        // The helper starts the new app when this process closes its end of the pipe.
        let signal = Pipe()
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sh")
        helper.arguments = ["-c", "cat >/dev/null && exec \"$1\"", "hdiff-restart", executable.path]
        helper.standardInput = signal
        helper.standardOutput = FileHandle.nullDevice
        helper.standardError = FileHandle.nullDevice
        try helper.run()
        relaunchSignal = signal
        g_application_quit(app)
    }

    @MainActor
    static func send(_ key: Int32, _ modifiers: UInt32 = WindowKey.control) {
        _ = activeWindow?.keyHandler?(WindowKey(key: key, modifiers: modifiers, editing: false))
    }
}
