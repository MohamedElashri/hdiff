import CGtk
import Foundation
import Gtk
import GtkBackend
import HDiffGtkSnapshot
import SwiftCrossUI

struct FolderInspection: Sendable {
    let id = UUID()
    let path: String
    let properties: String
    let details: [String]
    let text: String?
    let image: Data?
    let page: Int
    var pages: Int? = nil
    var media: String? = nil

    init(path: String, showContent: Bool, page: Int = 1) throws {
        self.path = path
        self.page = page
        let info = try FileManager.default.attributesOfItem(atPath: path)
        let kind = info[.type] as? FileAttributeType
        let type = switch kind {
        case .typeRegular: "File"
        case .typeDirectory: "Folder"
        case .typeSymbolicLink: "Symbolic Link"
        default: "Special File"
        }
        let size = (info[.size] as? NSNumber)?.intValue ?? 0
        let mode = (info[.posixPermissions] as? NSNumber).map { String($0.intValue, radix: 8) } ?? "—"
        let date = (info[.modificationDate] as? Date)?.formatted() ?? "—"
        properties = "\(type)    \(size.formatted()) bytes    •    Modified \(date)    •    Mode \(mode)"
        if !showContent {
            let facts = FileFacts(path: path)
            details = [FileFacts.Field.created, .owner, .group, .symlink, .attributes].compactMap { field in
                facts.fields[field].map { "\(field.rawValue)  \($0)" }
            }
        } else { details = [] }
        guard showContent, kind == .typeRegular else { text = nil; image = nil; return }
        let stream = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
        defer { try? stream.close() }
        let data = try stream.read(upToCount: 65_536) ?? Data()
        if data.starts(with: Data("%PDF-".utf8)) {
            guard size <= 32 * 1024 * 1024 else {
                image = nil
                text = "Open this PDF in its associated application to preview files over 32 MiB."
                return
            }
            let preview = Self.previewPDF(path, page: page)
            pages = preview.pages
            image = preview.image
            text = preview.error
            return
        }
        if size <= 32 * 1024 * 1024, path.lowercased().hasSuffix(".svg"), let thumbnail = Self.thumbnail(path) {
            image = thumbnail
            text = nil
            return
        }
        let mediaExtensions = ["mp3", "wav", "flac", "ogg", "oga", "opus", "m4a", "mp4", "webm", "ogv", "mov", "mkv"]
        let extensionName = URL(fileURLWithPath: path).pathExtension.lowercased()
        if mediaExtensions.contains(extensionName) {
            media = path
            text = nil
            image = nil
            return
        }
        let archives = ["zip", "jar", "epub", "tar", "tgz", "gz", "bz2", "tbz", "xz", "txz", "7z", "rar"]
        if size <= 64 * 1024 * 1024, archives.contains(extensionName), let entries = Self.archiveEntries(path, extensionName: extensionName) {
            text = entries
            image = nil
            return
        }
        if let preview = InspectedText(data, truncated: size > data.count) {
            text = size > data.count ? preview.value + "\n\n… Preview limited to 64 KiB." : preview.value
            image = nil
            return
        }
        let source = SourceInput.file(path)
        let result: ComparisonResponse? = size <= 32 * 1024 * 1024
            ? try? Core.call("compare", ["pair": ComparisonPair.inputs(source, source)]) : nil
        image = result?.images?.first ?? (size <= 32 * 1024 * 1024 ? Self.thumbnail(path) : nil)
        text = image == nil ? "Open this file in its associated application to preview it." : nil
    }

    private static func archiveEntries(_ path: String, extensionName: String) -> String? {
        let candidates = [("bsdtar", ["-tf", path])] +
            (["zip", "epub", "jar"].contains(extensionName) ? [("unzip", ["-Z1", path])] : [("tar", ["-tf", path])])
        for (command, options) in candidates {
            guard let executable = g_find_program_in_path(command) else { continue }
            defer { g_free(executable) }
            let process = Process()
            let output = Pipe()
            process.executableURL = URL(fileURLWithPath: String(cString: executable))
            process.arguments = options
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            guard (try? process.run()) != nil else { continue }
            let stream = output.fileHandleForReading
            var data = Data()
            while data.count < 65_536, let block = try? stream.read(upToCount: 65_536 - data.count), !block.isEmpty {
                data.append(block)
            }
            if data.count == 65_536, process.isRunning { process.terminate() }
            try? stream.close()
            process.waitUntilExit()
            if process.terminationStatus == 0 || data.count == 65_536 {
                let text = String(decoding: data, as: UTF8.self)
                return text.isEmpty ? "Empty archive" : text + (data.count == 65_536 ? "\n… Preview limited to 64 KiB." : "")
            }
        }
        return nil
    }

    private static func previewPDF(_ path: String, page: Int) -> (pages: Int?, image: Data?, error: String?) {
        do {
            let executable = try FileManager.default.destinationOfSymbolicLink(atPath: "/proc/self/exe")
            let helper = URL(fileURLWithPath: executable).deletingLastPathComponent().appendingPathComponent("hdiff-pdf-preview")
            let process = Process()
            process.executableURL = helper
            process.arguments = [path, String(page)]
            let output = Pipe()
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            if process.terminationStatus == 0, let newline = data.firstIndex(of: 10) {
                let pages = Int(String(decoding: data[..<newline], as: UTF8.self))
                return (pages, Data(data.dropFirst(newline + 1)), nil)
            }
            if process.terminationReason == .exit, process.terminationStatus == 1, !data.isEmpty {
                return (nil, nil, String(decoding: data, as: UTF8.self))
            }
        } catch { }
        return (nil, nil, "This PDF could not be previewed. Open it in its associated application.")
    }

    static func thumbnail(_ path: String, pixelSize: Int32 = 900) -> Data? {
        imageBytes(hdiff_file_thumbnail(path, pixelSize))
    }

    private static func imageBytes(_ handle: UnsafeMutableRawPointer?) -> Data? {
        guard let handle else { return nil }
        let bytes = OpaquePointer(handle)
        defer { g_bytes_unref(bytes) }
        var count = 0
        guard let data = g_bytes_get_data(bytes, &count) else { return nil }
        return Data(bytes: data, count: count)
    }
}

struct FolderInspectionPanel: View {
    let item: FolderInspection
    let palette: ComparisonPalette
    let loadPage: @MainActor @Sendable (Int) -> Void
    let close: @MainActor @Sendable () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(item.path).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                Spacer()
                if let pages = item.pages, pages > 1 {
                    Button("Previous Page") { loadPage(item.page - 1) }.disabled(item.page <= 1)
                    Text("Page \(item.page) of \(pages)").font(.system(size: 11))
                    Button("Next Page") { loadPage(item.page + 1) }.disabled(item.page >= pages)
                }
                Button("Close", action: close)
            }
            Text(item.properties).font(.system(size: 12)).foregroundColor(palette.muted)
            if !item.details.isEmpty {
                Text(item.details.joined(separator: "\n")).font(.system(size: 12)).textSelectionEnabled()
            }
            if let text = item.text {
                ScrollView(.vertical) {
                    CodePreview(text: text).frame(maxWidth: .infinity, alignment: .leading)
                }.frame(height: 116)
            }
            ForEach(item.media == nil ? [] : [item], id: \.id) { preview in
                if let path = preview.media { QuickPreviewMedia(path: path).frame(height: 180) }
            }
            ForEach(item.image == nil ? [] : [item], id: \.id) { preview in
                if let image = preview.image {
                    FolderPreviewPicture(bytes: image).frame(height: 150)
                }
            }
        }
        .padding(8)
        .background(palette.card)
    }
}

private struct QuickPreviewMedia: GtkWidgetRepresentable {
    let path: String
    func makeGtkWidget(context: Context) -> Gtk.Widget {
        let widget = gtk_video_new_for_filename(path)
        gtk_video_set_autoplay(OpaquePointer(widget), 0)
        return Gtk.Widget(widget)
    }
    func updateGtkWidget(_ widget: Gtk.Widget, context: Context) { }
    func sizeThatFits(_ proposal: ProposedViewSize, gtkWidget: Gtk.Widget, context: Context) -> ViewSize {
        ViewSize(proposal.width ?? 360, proposal.height ?? 180)
    }
}

struct FolderPreviewPicture: GtkWidgetRepresentable {
    let bytes: Data
    func makeGtkWidget(context: Context) -> Gtk.Widget { Gtk.Widget(gtk_picture_new()) }
    func updateGtkWidget(_ widget: Gtk.Widget, context: Context) {
        bytes.withUnsafeBytes { content in
            guard let data = g_bytes_new(content.baseAddress, UInt(content.count)) else { return }
            defer { g_bytes_unref(data) }
            let texture = gdk_texture_new_from_bytes(data, nil)
            gtk_picture_set_paintable(widget.opaquePointer, texture)
            if let texture { g_object_unref(UnsafeMutableRawPointer(texture)) }
        }
    }
    func sizeThatFits(_ proposal: ProposedViewSize, gtkWidget: Gtk.Widget, context: Context) -> ViewSize {
        ViewSize(proposal.width ?? 220, proposal.height ?? 150)
    }
}
