import CGtk
import Foundation
import Gtk
import GtkBackend
import HDiffGtkSnapshot
import SwiftCrossUI

extension View {
    @MainActor
    func onFileDrop(_ receive: @escaping @MainActor @Sendable ([String]) -> Bool) -> some View {
        inspect(.onCreate) { widget in
            guard let target = gtk_drop_target_new(gdk_file_list_get_type(), GDK_ACTION_COPY) else { return }
            let callback: @convention(c) (OpaquePointer?, UnsafePointer<GValue>?, Double, Double, UnsafeMutableRawPointer?) -> gboolean = {
                _, value, _, _, data in
                guard let data, let paths = fileListPaths(value) else { return 0 }
                let action = Unmanaged<FileDropAction>.fromOpaque(data).takeUnretainedValue()
                return MainActor.assumeIsolated { action.receive(paths) ? 1 : 0 }
            }
            g_signal_connect_data(UnsafeMutableRawPointer(target), "drop", unsafeBitCast(callback, to: GCallback.self),
                                  Unmanaged.passRetained(FileDropAction(receive)).toOpaque(), { data, _ in
                if let data { Unmanaged<FileDropAction>.fromOpaque(data).release() }
            }, GConnectFlags(rawValue: 0))
            gtk_widget_add_controller(widget.widgetPointer, target)
        }
    }
}

private func fileListPaths(_ value: UnsafePointer<GValue>?) -> [String]? {
    guard let value, let list = g_value_get_boxed(value) else { return nil }
    let files = gdk_file_list_get_files(OpaquePointer(list))
    defer { g_slist_free(files) }
    var paths: [String] = []
    var item = files
    while let entry = item {
        guard let path = g_file_get_path(OpaquePointer(entry.pointee.data)) else { return nil }
        paths.append(String(cString: path))
        g_free(path)
        item = entry.pointee.next
    }
    return paths
}

private final class FileDropAction: Sendable {
    let receive: @MainActor @Sendable ([String]) -> Bool

    init(_ receive: @escaping @MainActor @Sendable ([String]) -> Bool) {
        self.receive = receive
    }
}

enum DesktopFiles {
    enum TextEditor: String, Codable, CaseIterable, CustomStringConvertible, Sendable {
        case system = "Default Application", vscode = "Visual Studio Code", cursor = "Cursor"
        case sublime = "Sublime Text", emacs = "Emacs"
        var description: String { rawValue }

        private var command: String? {
            switch self {
            case .system: nil
            case .vscode: "code"
            case .cursor: "cursor"
            case .sublime: "subl"
            case .emacs: "emacs"
            }
        }

        var available: Bool {
            guard let command else { return true }
            guard let path = g_find_program_in_path(command) else { return false }
            g_free(path)
            return true
        }

        func open(_ path: String, location: EditorLocation?) throws {
            let path = URL(fileURLWithPath: path).path
            if self == .system { try DesktopFiles.open(path); return }
            let program: String
            var arguments = [path]
            switch self {
            case .system: return
            case .vscode, .cursor:
                program = self == .vscode ? "code" : "cursor"
                if let location { arguments = ["--goto", path + ":" + location.address] }
            case .sublime:
                program = "subl"
                if let location { arguments = [path + ":" + location.address] }
            case .emacs:
                program = "emacs"
                if let location { arguments = ["--visit", path, "--eval", location.emacsSelection] }
            }
            guard try DesktopFiles.run(program, arguments) else {
                throw Core.Failure(message: "\(rawValue) could not open the file. Check that \(program) is on PATH.")
            }
        }
    }

    static func reveal(_ path: String) throws {
        let url = URL(fileURLWithPath: path)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        let uris = String(decoding: try encoder.encode([url.absoluteString]), as: UTF8.self)
        if (try? run("gdbus", ["call", "--session", "--timeout", "2",
                              "--dest", "org.freedesktop.FileManager1",
                              "--object-path", "/org/freedesktop/FileManager1",
                              "--method", "org.freedesktop.FileManager1.ShowItems", uris, ""])) == true {
            return
        }
        try open(url.deletingLastPathComponent().path)
    }

    static func open(_ path: String) throws {
        guard try run("xdg-open", [URL(fileURLWithPath: path).path]) else {
            throw Core.Failure(message: "The desktop could not open \(path).")
        }
    }

    static func openWeb(_ url: URL) throws {
        guard url.scheme == "https", try run("xdg-open", [url.absoluteString]) else {
            throw Core.Failure(message: "The desktop could not open the commit URL.")
        }
    }

    static func composeEmail(attaching url: URL) throws {
        if let app = g_app_info_get_default_for_uri_scheme("mailto") {
            defer { g_object_unref(UnsafeMutableRawPointer(app)) }
            let id = g_app_info_get_id(app).map { String(cString: $0) }
            // Thunderbird ignores attachments in mailto links. Its compose command accepts file URIs.
            if id == "thunderbird.desktop", let executable = g_app_info_get_executable(app) {
                let attachment = url.absoluteString.replacingOccurrences(of: "'", with: "%27")
                    .replacingOccurrences(of: ",", with: "%2C")
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
                process.arguments = [String(cString: executable), "-compose", "attachment='\(attachment)'"]
                process.standardOutput = FileHandle.nullDevice
                process.standardError = FileHandle.nullDevice
                if (try? process.run()) != nil { return }
            }
        }
        if hdiff_email_report(url.path) >= 0 { return }
        guard (try? run("xdg-email", ["--attach", url.path])) == true else {
            throw Core.Failure(message: "The report was saved, but the desktop could not open a mail composer.")
        }
    }

    struct FileApplication: Identifiable, Sendable {
        let id: String
        let name: String
    }

    static func applications(for path: String) -> [FileApplication] {
        guard let names = hdiff_file_applications(path) else { return [] }
        defer { g_strfreev(names) }
        var result: [FileApplication] = []
        var index = 0
        while let id = names[index], let name = names[index + 1] {
            result.append(.init(id: String(cString: id), name: String(cString: name)))
            index += 2
        }
        return result
    }

    static func open(_ path: String, in app: FileApplication) throws {
        guard hdiff_launch_file_application(path, app.id) != 0 else {
            throw Core.Failure(message: "\(app.name) could not open \(path).")
        }
    }

    static func openEnclosingTerminal(_ path: String) throws {
        let folder = URL(fileURLWithPath: path).deletingLastPathComponent().path
        let choices = [
            ("xdg-terminal-exec", ["--working-directory=" + folder]),
            ("kgx", ["--working-directory", folder]),
            ("gnome-terminal", ["--working-directory", folder]),
            ("konsole", ["--workdir", folder]),
            ("xfce4-terminal", ["--working-directory", folder]),
            ("xterm", []),
        ]
        for (program, arguments) in choices {
            guard let executable = g_find_program_in_path(program) else { continue }
            defer { g_free(executable) }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: String(cString: executable))
            process.currentDirectoryURL = URL(fileURLWithPath: folder, isDirectory: true)
            process.arguments = arguments
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            if (try? process.run()) != nil { return }
        }
        throw Core.Failure(message: "A supported terminal application could not be started.")
    }

    private static func run(_ program: String, _ arguments: [String]) throws -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = [program] + arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus == 0
    }
}

struct EditorLocation: Sendable {
    let line: Int
    var column: Int? = nil
    var endLine: Int? = nil
    var endColumn: Int? = nil

    var address: String {
        column.map { "\(line):\($0)" } ?? String(line)
    }

    var emacsSelection: String {
        let end = if let endLine, let endColumn { "(funcall locate \(endLine) \(endColumn))" } else { "start" }
        return """
            (let* ((locate (lambda (line column)
                             (save-excursion
                               (goto-char (point-min))
                               (forward-line (1- line))
                               (let ((offset 1))
                                 (while (and (< offset column) (not (eolp)))
                                   (setq offset (+ offset (if (> (char-after) #xffff) 2 1)))
                                   (forward-char)))
                               (point))))
                   (start (funcall locate \(line) \(column ?? 1)))
                   (end \(end)))
              (goto-char end)
              (when (> end start) (push-mark start t t) (activate-mark)))
            """
    }
}

@MainActor
func readClipboardText() async -> String? {
    guard let display = gdk_display_get_default(), let clipboard = gdk_display_get_clipboard(display) else { return nil }
    return await withCheckedContinuation { continuation in
        let data = Unmanaged.passRetained(ClipboardRead(continuation)).toOpaque()
        gdk_clipboard_read_text_async(clipboard, nil, { source, result, data in
            guard let data else { return }
            let request = Unmanaged<ClipboardRead>.fromOpaque(data).takeRetainedValue()
            guard let text = gdk_clipboard_read_text_finish(OpaquePointer(source), result, nil) else {
                request.continuation.resume(returning: nil)
                return
            }
            defer { g_free(text) }
            request.continuation.resume(returning: String(cString: text))
        }, data)
    }
}

@MainActor
func readClipboardInputs() async -> [SourceInput] {
    guard let display = gdk_display_get_default(), let clipboard = gdk_display_get_clipboard(display) else { return [] }
    let paths: [String] = await withCheckedContinuation { continuation in
        let data = Unmanaged.passRetained(DesktopRead(continuation)).toOpaque()
        gdk_clipboard_read_value_async(clipboard, gdk_file_list_get_type(), 0, nil, { source, result, data in
            guard let data else { return }
            let request = Unmanaged<DesktopRead<[String]>>.fromOpaque(data).takeRetainedValue()
            let value = gdk_clipboard_read_value_finish(OpaquePointer(source), result, nil)
            request.continuation.resume(returning: fileListPaths(value) ?? [])
        }, data)
    }
    if !paths.isEmpty { return paths.map(SourceInput.file) }
    let png: Data? = await withCheckedContinuation { continuation in
        let data = Unmanaged.passRetained(DesktopRead(continuation)).toOpaque()
        gdk_clipboard_read_texture_async(clipboard, nil, { source, result, data in
            guard let data else { return }
            let request = Unmanaged<DesktopRead<Data?>>.fromOpaque(data).takeRetainedValue()
            var png: Data?
            if let texture = gdk_clipboard_read_texture_finish(OpaquePointer(source), result, nil) {
                defer { g_object_unref(UnsafeMutableRawPointer(texture)) }
                if let bytes = gdk_texture_save_to_png_bytes(texture) {
                    defer { g_bytes_unref(bytes) }
                    var size = 0
                    if let storage = g_bytes_get_data(bytes, &size), size > 0 {
                        png = Data(bytes: storage, count: size)
                    }
                }
            }
            request.continuation.resume(returning: png)
        }, data)
    }
    if let png { return [.image(png)] }
    return await readClipboardText().map { [.text("Clipboard Text", $0)] } ?? []
}

@MainActor
func chooseLocalFiles(title: String, parent: UnsafeMutablePointer<GtkWindow>?, directories: Bool = false) async -> [String] {
    guard let dialog = gtk_file_dialog_new() else { return [] }
    defer { g_object_unref(UnsafeMutableRawPointer(dialog)) }
    gtk_file_dialog_set_title(dialog, title)
    gtk_file_dialog_set_modal(dialog, 1)
    return await withCheckedContinuation { continuation in
        let data = Unmanaged.passRetained(DesktopRead(continuation)).toOpaque()
        let callback: GAsyncReadyCallback = { source, result, data in
            guard let source, let data else { return }
            let form = OpaquePointer(source)
            let request = Unmanaged<DesktopRead<[String]>>.fromOpaque(data).takeRetainedValue()
            let folders = g_object_get_data(source, "hdiff-select-folders") != nil
            let model = folders ? gtk_file_dialog_select_multiple_folders_finish(form, result, nil)
                                : gtk_file_dialog_open_multiple_finish(form, result, nil)
            guard let model else { request.continuation.resume(returning: []); return }
            defer { g_object_unref(UnsafeMutableRawPointer(model)) }
            var files: [String] = []
            for index in 0..<g_list_model_get_n_items(model) {
                guard let file = g_list_model_get_item(model, index) else { continue }
                defer { g_object_unref(file) }
                if let path = g_file_get_path(OpaquePointer(file)) {
                    defer { g_free(path) }
                    files.append(String(cString: path))
                }
            }
            request.continuation.resume(returning: files)
        }
        if directories {
            g_object_set_data(UnsafeMutableRawPointer(dialog).assumingMemoryBound(to: GObject.self),
                              "hdiff-select-folders", UnsafeMutableRawPointer(bitPattern: 1))
            gtk_file_dialog_select_multiple_folders(dialog, parent, nil, callback, data)
        } else {
            gtk_file_dialog_open_multiple(dialog, parent, nil, callback, data)
        }
    }
}

private final class DesktopRead<Value> {
    let continuation: CheckedContinuation<Value, Never>
    init(_ continuation: CheckedContinuation<Value, Never>) { self.continuation = continuation }
}

private final class ClipboardRead {
    let continuation: CheckedContinuation<String?, Never>

    init(_ continuation: CheckedContinuation<String?, Never>) { self.continuation = continuation }
}

struct DesktopFileButton: View {
    let title: String
    let path: String
    var reveal = true
    let onError: @MainActor @Sendable (String) -> Void

    var body: some View {
        Button(title) {
            Task { @MainActor in
                do {
                    try await Task.detached {
                        if reveal { try DesktopFiles.reveal(path) } else { try DesktopFiles.open(path) }
                    }.value
                } catch { onError(error.localizedDescription) }
            }
        }
    }
}
