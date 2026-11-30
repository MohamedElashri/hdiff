import CGtk
import Foundation
import Gtk
import GtkBackend
import HDiffGtkSnapshot
import SwiftCrossUI
import struct SwiftCrossUI.Color

extension ComparisonPair {
    var localPaths: [String?] {
        switch self {
        case let .inputs(a, b): return [a.path, b.path]
        case let .folder(roots, row):
            return [row.left, row.right].enumerated().map { side, type in
                type == "File" ? URL(fileURLWithPath: roots[side]).appendingPathComponent(row.path).path : nil
            }
        case let .git(repo, row):
            guard row.submodule == nil else { return [nil, nil] }
            return [row.a, row.b].enumerated().map { side, path in
                guard let path, let root = repo.workingCopyRoot(side: side) else { return nil }
                return URL(fileURLWithPath: root).appendingPathComponent(path).path
            }
        case .history: return [nil, nil]
        }
    }
}

struct InspectedText {
    let value: String
    let encoding: String

    init?(_ bytes: Data, truncated: Bool = false) {
        let utf8BOM = bytes.starts(with: [0xef, 0xbb, 0xbf])
        if bytes.starts(with: [0xff, 0xfe]) || bytes.starts(with: [0xfe, 0xff]) {
            let little = bytes.first == 0xff
            var body = bytes.dropFirst(2)
            if truncated && !body.count.isMultiple(of: 2) { body = body.dropLast() }
            let format: String.Encoding = little ? .utf16LittleEndian : .utf16BigEndian
            if let text = String(bytes: body, encoding: format) { value = text }
            else if truncated, let text = String(bytes: body.dropLast(2), encoding: format) { value = text }
            else { return nil }
            encoding = little ? "UTF-16 Little Endian" : "UTF-16 Big Endian"
        } else {
            let body = utf8BOM ? bytes.dropFirst(3) : bytes[...]
            let text = (0...(truncated ? min(3, body.count) : 0)).lazy.compactMap {
                String(bytes: body.dropLast($0), encoding: .utf8)
            }.first
            guard let text, !text.unicodeScalars.contains(where: {
                CharacterSet.controlCharacters.contains($0) && ![9, 10, 12, 13].contains($0.value)
            }) else { return nil }
            value = text
            encoding = utf8BOM ? "UTF-8 with BOM" : "UTF-8"
        }
    }

    static func endings(_ text: String) -> String {
        // CR and LF are single ASCII bytes and cannot occur inside a multibyte UTF-8 sequence.
        var lf = 0, crlf = 0, cr = 0
        var previousWasCR = false
        for byte in text.utf8 {
            switch byte {
            case 0x0A:
                if previousWasCR { crlf += 1 } else { lf += 1 }
            case 0x0D: cr += 1
            default: break
            }
            previousWasCR = byte == 0x0D
        }
        let endings = [("LF", lf), ("CRLF", crlf), ("CR", cr - crlf)].compactMap { name, count in
            count == 0 ? nil : "\(name) (\(count.formatted()))"
        }
        return endings.isEmpty ? "None" : endings.joined(separator: ", ")
    }
}

struct FileFacts: Sendable {
    enum Field: String, CaseIterable, Sendable {
        case location = "Path", type = "Type", size = "Size", dimensions = "Dimensions", range = "Dynamic Range"
        case profile = "Color Profile"
        case encoding = "Encoding", endings = "Line Endings", modified = "Modified", created = "Created"
        case permissions = "Permissions", owner = "Owner", group = "Group", symlink = "Link Target", attributes = "Extended Attributes"
    }
    var fields: [Field: String] = [:]

    init(path: String?, text: String? = nil, dimensions: [Int]? = nil, hdr: Bool? = nil, size: Int? = nil) {
        if let size { fields[.size] = "\(size.formatted()) bytes" }
        if let dimensions, dimensions.count == 2 { fields[.dimensions] = "\(dimensions[0]) × \(dimensions[1])" }
        if let hdr { fields[.range] = hdr ? "HDR" : "SDR" }
        if let text { fields[.endings] = InspectedText.endings(text) }
        guard let path else { return }
        fields[.location] = path
        if dimensions != nil, let profile = hdiff_image_profile(path) {
            fields[.profile] = String(cString: profile)
            g_free(profile)
        }
        if let info = try? FileManager.default.attributesOfItem(atPath: path) {
            let type = info[.type] as? FileAttributeType
            if let size = (info[.size] as? NSNumber)?.uint64Value { fields[.size] = "\(size.formatted()) bytes" }
            fields[.created] = (info[.creationDate] as? Date)?.formatted()
            fields[.modified] = (info[.modificationDate] as? Date)?.formatted()
            fields[.owner] = info[.ownerAccountName] as? String
            fields[.group] = info[.groupOwnerAccountName] as? String
            fields[.permissions] = (info[.posixPermissions] as? NSNumber).map { String(format: "%04o", $0.uint32Value) }
            if type == .typeSymbolicLink { fields[.symlink] = try? FileManager.default.destinationOfSymbolicLink(atPath: path) }
            if type == .typeDirectory { fields[.type] = "Folder" }
            else if let kind = g_content_type_guess(path, nil, 0, nil) {
                defer { g_free(kind) }
                if let description = g_content_type_get_description(kind) {
                    fields[.type] = String(cString: description)
                    g_free(description)
                }
            }
            if text != nil, type == .typeRegular, let file = try? FileHandle(forReadingFrom: URL(fileURLWithPath: path)) {
                defer { try? file.close() }
                if let bytes = try? file.read(upToCount: 4096) {
                    fields[.encoding] = InspectedText(bytes, truncated: true)?.encoding
                }
            }
        }
        guard let file = g_file_new_for_path(path) else { return }
        defer { g_object_unref(UnsafeMutableRawPointer(file)) }
        if let details = g_file_query_info(file, "xattr::*", G_FILE_QUERY_INFO_NOFOLLOW_SYMLINKS, nil, nil) {
            defer { g_object_unref(UnsafeMutableRawPointer(details)) }
            if let names = g_file_info_list_attributes(details, "xattr") {
                defer { g_strfreev(names) }
                var result: [String] = []
                var index = 0
                while let name = names[index], index < 40 {
                    let key = String(cString: name).replacingOccurrences(of: "xattr::", with: "")
                    if let value = g_file_info_get_attribute_as_string(details, name) {
                        let text = String(cString: value)
                        g_free(value)
                        result.append("\(key) = \(text.prefix(256))\(text.count > 256 ? "…" : "")")
                    } else { result.append(key) }
                    index += 1
                }
                if !result.isEmpty { fields[.attributes] = result.sorted().joined(separator: "\n") }
            }
        }
    }
}

struct FileComparisonRequest: Sendable {
    var names: [String]
    var pair: ComparisonPair
    var revision: UUID? = nil
    var readsText = false
    var paths: [String?]? = nil
    var dimensions: [[Int]]? = nil
    var extended: [Bool]? = nil
    var sizes: [Int]? = nil

    func inspect() -> [FileFacts] {
        struct Texts: Decodable { let texts: [String]? }
        let result: Texts? = readsText ? try? Core.call("text_sources", ["pair": pair]) : nil
        let paths = paths ?? pair.localPaths
        return (0..<2).map { side in
            FileFacts(path: at(paths, side) ?? nil, text: at(result?.texts, side), dimensions: at(dimensions, side),
                      hdr: at(extended, side), size: at(sizes, side))
        }
    }

    private func at<T>(_ list: [T]?, _ index: Int) -> T? {
        guard let list, list.indices.contains(index) else { return nil }
        return list[index]
    }
}

struct FileComparisonPanel: View {
    private struct Inspection {
        let revision: UUID?
        let rows: [FileFactRow]
    }

    let request: FileComparisonRequest
    let palette: ComparisonPalette
    let close: @MainActor @Sendable () -> Void
    @State private var inspection: Inspection?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Files Info").font(.system(size: 14, weight: .semibold))
                Spacer()
                Button("Close") {
                    // Keep focus on a persistent control while removing selectable labels.
                    WorkspaceMenu.activeWindow?.focusTabBar()
                    close()
                }
            }
            HStack(spacing: 8) {
                Color.clear.frame(width: 105, height: 1)
                ForEach(Array(request.names.enumerated()), id: \.offset) { side, name in
                    HStack(spacing: 5) {
                        SideBadge(side: side, palette: palette)
                        Text(name).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            if let inspection {
                FileFactsTable()
                    .environment(\.fileFactsTable, FileFactsTable.Model(rows: inspection.rows, dark: palette.dark))
                    .frame(maxWidth: .infinity)
            } else {
                Text("Reading file properties…").font(.system(size: 12)).foregroundColor(palette.muted)
            }
        }
        .padding(8).background(palette.card)
        .taskWhilePageVisible(id: request.revision) {
            let request = request
            if let inspection, inspection.revision == request.revision { return }
            let result = await Task.detached(priority: .utility) {
                let facts = request.inspect()
                return FileFacts.Field.allCases.compactMap { field -> FileFactRow? in
                    let left = facts[0].fields[field]
                    let right = facts[1].fields[field]
                    guard left != nil || right != nil else { return nil }
                    return FileFactRow(field: field, left: left, right: right)
                }
            }.value
            if !Task.isCancelled { inspection = Inspection(revision: request.revision, rows: result) }
        }
    }
}

private struct FileFactRow: Equatable, Sendable {
    let field: FileFacts.Field
    let left: String?
    let right: String?
}

private struct FileFactsTableKey: EnvironmentKey {
    static let defaultValue = FileFactsTable.Model(rows: [], dark: false)
}

private extension EnvironmentValues {
    var fileFactsTable: FileFactsTable.Model {
        get { self[FileFactsTableKey.self] }
        set { self[FileFactsTableKey.self] = newValue }
    }
}

private struct FileFactsTable: GtkWidgetRepresentable {
    struct Model: Sendable {
        let rows: [FileFactRow]
        let dark: Bool
    }

    final class Coordinator {
        let table = Gtk.Box(spacing: 3)
        var content: Model?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeGtkWidget(context: Context) -> Gtk.ScrolledWindow {
        let scroll = Gtk.ScrolledWindow()
        scroll.setScrollBarPresence(hasVerticalScrollBar: true, hasHorizontalScrollBar: false)
        scroll.setChild(context.coordinator.table)
        gtk_widget_add_css_class(scroll.widgetPointer, "hdiff-facts")
        _ = Self.installStyles
        return scroll
    }

    func updateGtkWidget(_ scroll: Gtk.ScrolledWindow, context: Context) {
        let content = context.environment.fileFactsTable
        let previous = context.coordinator
        if previous.content?.dark != content.dark {
            gtk_widget_remove_css_class(scroll.widgetPointer, content.dark ? "hdiff-facts-light" : "hdiff-facts-dark")
            gtk_widget_add_css_class(scroll.widgetPointer, content.dark ? "hdiff-facts-dark" : "hdiff-facts-light")
        }
        if previous.content?.rows != content.rows {
            previous.table.removeAll()
            for row in content.rows {
                previous.table.add(makeRow(row))
            }
        }
        previous.content = content
    }

    func sizeThatFits(_ proposal: ProposedViewSize, gtkWidget: Gtk.ScrolledWindow, context: Context) -> ViewSize {
        ViewSize(proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 0, 130)
    }

    private func makeRow(_ row: FileFactRow) -> Gtk.Box {
        let box = Gtk.Box(orientation: .horizontal, spacing: 8)
        let heading = Gtk.Label(string: row.field.rawValue)
        heading.xalign = 0
        heading.yalign = 0
        heading.ellipsize = .end
        gtk_widget_set_size_request(heading.widgetPointer, 105, -1)
        gtk_widget_add_css_class(heading.widgetPointer, "hdiff-fact-heading")
        box.add(heading)

        let values = Gtk.Box(orientation: .horizontal, spacing: 8)
        gtk_box_set_homogeneous(UnsafeMutableRawPointer(values.widgetPointer).assumingMemoryBound(to: GtkBox.self), 1)
        gtk_widget_set_hexpand(values.widgetPointer, 1)
        for value in [row.left, row.right] {
            let label = Gtk.Label(string: value ?? "—")
            label.selectable = true
            label.xalign = 0
            label.yalign = 0
            label.wrap = true
            label.lineWrapMode = .wordCharacter
            if row.field != .attributes {
                label.lines = 2
                label.ellipsize = .end
            }
            gtk_widget_add_css_class(label.widgetPointer, "hdiff-fact-value")
            if row.left != row.right { gtk_widget_add_css_class(label.widgetPointer, "hdiff-fact-changed") }
            values.add(label)
        }
        box.add(values)
        return box
    }

    private static let installStyles: Void = {
        guard let display = gdk_display_get_default(), let provider = gtk_css_provider_new() else { return }
        defer { g_object_unref(UnsafeMutableRawPointer(provider)) }
        let variants = [false, true].map { dark in
            let palette = ComparisonPalette(dark: dark)
            let theme = dark ? "hdiff-facts-dark" : "hdiff-facts-light"
            return """
            .\(theme) .hdiff-fact-heading { color: \(cssColor(palette.mutedRGB)); }
            .\(theme) .hdiff-fact-value { color: \(cssColor(palette.textRGB)); }
            .\(theme) .hdiff-fact-changed { background-color: \(cssColor(palette.selectedListRGB)); }
            """
        }.joined(separator: "\n")
        gtk_css_provider_load_from_string(provider, """
            .hdiff-facts label { font-size: 11px; }
            .hdiff-facts .hdiff-fact-value { padding: 0 3px; }
            """ + "\n" + variants)
        gtk_style_context_add_provider_for_display(display, OpaquePointer(provider), UInt32(GTK_STYLE_PROVIDER_PRIORITY_APPLICATION))
    }()

    private static func cssColor(_ rgb: UInt32) -> String {
        String(format: "#%06x", rgb)
    }
}
