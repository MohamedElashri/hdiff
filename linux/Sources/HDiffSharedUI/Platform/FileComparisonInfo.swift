import CGtk
import Foundation
import HDiffGtkSnapshot
import SwiftCrossUI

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
        var counts: [String: Int] = [:]
        for character in text {
            switch character {
            case "\r\n": counts["CRLF", default: 0] += 1
            case "\n": counts["LF", default: 0] += 1
            case "\r": counts["CR", default: 0] += 1
            default: break
            }
        }
        return counts.isEmpty ? "None" : ["LF", "CRLF", "CR"].compactMap { ending in
            counts[ending].map { "\(ending) (\($0.formatted()))" }
        }.joined(separator: ", ")
    }
}

struct FileFacts: Sendable {
    enum Field: String, CaseIterable {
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
    let request: FileComparisonRequest
    let palette: ComparisonPalette
    let close: @MainActor @Sendable () -> Void
    @State private var results: [FileFacts]?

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
            if let results {
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(FileFacts.Field.allCases.filter { field in results.contains { $0.fields[field] != nil } }, id: \.self) { field in
                            property(field, results: results)
                        }
                    }
                }.frame(height: 130)
            } else {
                Text("Reading file properties…").font(.system(size: 12)).foregroundColor(palette.muted)
            }
        }
        .padding(8).background(palette.card)
        .task(id: request.revision) {
            let request = request
            let result = await Task.detached(priority: .utility) { request.inspect() }.value
            if !Task.isCancelled { results = result }
        }
    }

    private func property(_ field: FileFacts.Field, results: [FileFacts]) -> some View {
        let different = results[0].fields[field] != results[1].fields[field]
        return HStack(alignment: .top, spacing: 8) {
            Text(field.rawValue).font(.system(size: 11)).foregroundColor(palette.muted).frame(width: 105, alignment: .leading)
            ForEach([0, 1], id: \.self) { side in
                Text(results[side].fields[field] ?? "—").font(.system(size: 11))
                    .lineLimit(field == .attributes ? nil : 2).textSelectionEnabled()
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 3)
                    .background(different ? palette.selectedList : palette.card)
            }
        }
    }
}
