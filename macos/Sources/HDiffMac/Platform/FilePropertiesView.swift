import CryptoKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

struct FileSystemProperties: Sendable {
    struct Attribute: Equatable, Sendable {
        let display: String
        let digest: Data?
    }

    let url: URL?
    var details: [String: String] = [:]
    var attributes: [String: Attribute] = [:]
    var canReadAttributes = false

    nonisolated static func read(_ url: URL?) -> Self {
        guard let url, let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else {
            return Self(url: url)
        }
        var result = Self(url: url)
        if let type = attributes[.type] as? FileAttributeType {
            switch type {
            case .typeDirectory: result.details["Kind"] = "Folder"
            case .typeRegular: result.details["Kind"] = "File"
            case .typeSymbolicLink:
                result.details["Kind"] = "Symbolic link"
                result.details["Symbolic Link"] = try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)
            default: result.details["Kind"] = "Special file"
            }
        }
        if let count = (attributes[.size] as? NSNumber)?.uint64Value {
            result.details["Size"] = "\(count.formatted()) bytes"
        }
        result.details["Created"] = (attributes[.creationDate] as? Date)?.formatted()
        result.details["Modified"] = (attributes[.modificationDate] as? Date)?.formatted()
        result.details["Owner"] = attributes[.ownerAccountName] as? String
        result.details["Group"] = attributes[.groupOwnerAccountName] as? String
        if let permissions = (attributes[.posixPermissions] as? NSNumber)?.uint16Value {
            result.details["Permissions"] = String(format: "%04o", permissions)
        }
        if let hidden = try? url.resourceValues(forKeys: [.isHiddenKey]).isHidden {
            result.details["Hidden"] = hidden ? "Yes" : "No"
        }
        if let locked = attributes[.immutable] as? NSNumber {
            result.details["Locked"] = locked.boolValue ? "Yes" : "No"
        }
        if let attrs = extendedAttributes(url) {
            result.canReadAttributes = true
            result.attributes = attrs
        }
        return result
    }

    nonisolated private static func extendedAttributes(_ url: URL) -> [String: Attribute]? {
        let length = listxattr(url.path, nil, 0, XATTR_NOFOLLOW)
        if length == 0 { return [:] }
        guard length > 0 else { return nil }
        var names = [CChar](repeating: 0, count: length)
        let count = listxattr(url.path, &names, names.count, XATTR_NOFOLLOW)
        guard count >= 0 else { return nil }
        var result: [String: Attribute] = [:]
        for name in names.prefix(count).split(separator: 0) {
            let key = String(decoding: name.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            let size = getxattr(url.path, key, nil, 0, 0, XATTR_NOFOLLOW)
            guard size >= 0 else { continue }
            let information = "\(size.formatted()) bytes"
            if size > 65_536 {
                result[key] = Attribute(display: information, digest: nil)
                continue
            }
            var data = Data(count: size)
            let read = data.withUnsafeMutableBytes {
                getxattr(url.path, key, $0.baseAddress, size, 0, XATTR_NOFOLLOW)
            }
            guard read == size else { continue }
            let digest = Data(SHA256.hash(data: data))
            let text = String(data: data, encoding: .utf8)
            let readable = text.map { !$0.isEmpty && $0.count <= 90 && $0.unicodeScalars.allSatisfy {
                !CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0)
            } } ?? false
            let preview = digest.prefix(4).map { String(format: "%02x", $0) }.joined()
            result[key] = Attribute(display: readable ? (text ?? information) : information + " (" + preview + ")", digest: digest)
        }
        return result
    }
}

struct FileTextProperties: Equatable, Sendable {
    let encoding: String
    let lineEndings: String

    nonisolated static func read(_ bytes: Data) -> Self? {
        let format = TextFileFormat(bytes)
        guard let text = format.decode(bytes) else { return nil }
        if format.encoding == .utf8 && text.unicodeScalars.contains(where: { scalar in
            scalar.properties.generalCategory == .control && ![9, 10, 12, 13].contains(scalar.value)
        }) {
            return nil
        }
        return Self(encoding: format.name, lineEndings: endings(in: text))
    }

    nonisolated static func endings(in text: String) -> String {
        var lf = false
        var crlf = false
        var cr = false
        var pendingCR = false
        for byte in text.utf8 {
            if byte == 10 {
                if pendingCR { crlf = true } else { lf = true }
                pendingCR = false
            } else {
                cr = cr || pendingCR
                pendingCR = byte == 13
            }
            if lf && crlf && cr { break }
        }
        cr = cr || pendingCR
        let styles = [(lf, "LF"), (crlf, "CRLF"), (cr, "CR")].compactMap { $0.0 ? $0.1 : nil }
        if styles.isEmpty { return "None" }
        return styles.count == 1 ? styles[0] : "Mixed (\(styles.joined(separator: ", ")))"
    }
}

private enum FilePropertyField: String, CaseIterable, Identifiable, Sendable {
    case name = "Name", size = "Size", type = "Type", modified = "Modified", created = "Created"
    case permissions = "Permissions", attributes = "Ext. Attributes", encoding = "Encoding", lineEndings = "Line Endings"
    case dimensions = "Dimensions", profile = "Color Profile"
    var id: Self { self }
}

struct FilePropertiesRequest: Sendable {
    fileprivate enum Side: Sendable {
        case input(Input), snapshot(String), missing

        var name: String {
            switch self {
            case let .input(input): input.name
            case let .snapshot(name): name
            case .missing: "Missing"
            }
        }
    }

    fileprivate struct Identity: Hashable {
        let revision: UUID
        let sources: [String]
        let paths: [String?]
    }

    fileprivate let sides: [Side]
    fileprivate let pair: Pair?
    fileprivate let kind: Comparison.Kind?
    fileprivate let dimensions: [[Int]]?
    fileprivate let sizes: [Int]?
    fileprivate let identity: Identity

    @MainActor init?(tab: WorkspaceTab) {
        let pair = tab.mode == .merge ? nil : tab.pair
        let names = tab.comparison?.names ?? []
        let sides: [Side]
        switch pair {
        case let .inputs(a, b):
            sides = [Self.side(a), Self.side(b)]
        case let .folder(_, row):
            sides = [0, 1].map { index in
                if let url = pair?.workingFile(side: index) { return .input(.file(url)) }
                let entry = index == 0 ? row.left : row.right
                return entry == nil ? .missing : .snapshot(row.name)
            }
        case let .git(_, row):
            sides = [row.a, row.b].enumerated().map { index, path in
                guard let path else { return .missing }
                if let url = pair?.workingFile(side: index) { return .input(.file(url)) }
                let name = names.indices.contains(index) ? names[index] : URL(fileURLWithPath: path).lastPathComponent
                return .snapshot(name)
            }
        case let .history(_, a, b):
            sides = [a, b].enumerated().map { index, commit in
                guard let path = commit.path else { return .missing }
                let name = names.indices.contains(index) ? names[index] : URL(fileURLWithPath: path).lastPathComponent
                return .snapshot(name)
            }
        case nil:
            guard tab.a != nil || tab.b != nil else { return nil }
            sides = [Self.side(tab.a), Self.side(tab.b)]
        }
        self.sides = sides
        self.pair = pair
        kind = tab.merge == nil ? tab.comparison?.kind : .text
        dimensions = tab.comparison?.dimensions
        sizes = tab.comparison?.sizes
        identity = Identity(
            revision: tab.revision, sources: sides.map(\.name),
            paths: sides.map { if case let .input(input) = $0 { input.path } else { nil } }
        )
    }

    private static func side(_ input: Input?) -> Side {
        guard let input else { return .missing }
        if case .missing = input { return .missing }
        return .input(input)
    }

    fileprivate func inspect() async -> [FilePropertyRecord] {
        var records = await Task.detached(priority: .utility) {
            sides.enumerated().map { index, side in
                let dims = dimensions.flatMap { $0.indices.contains(index) ? $0[index] : nil }
                let size = sizes.flatMap { $0.indices.contains(index) ? $0[index] : nil }
                return FilePropertyRecord.read(side, kind: kind, dimensions: dims, byteCount: size)
            }
        }.value
        guard !Task.isCancelled, kind == .text, let pair,
              sides.contains(where: { if case .snapshot = $0 { true } else { false } }) else { return records }
        struct Sources: Decodable, Sendable { let texts: [String]? }
        let loaded: Sources? = try? await Core.request("text_sources", ["pair": try Core.encoded(pair)])
        if let texts = loaded?.texts {
            for (index, side) in sides.enumerated() where texts.indices.contains(index) {
                if case .snapshot = side {
                    records[index].values[.lineEndings] = FileTextProperties.endings(in: texts[index])
                }
            }
        }
        return records
    }
}

private struct FilePropertyRecord: Sendable {
    var values: [FilePropertyField: String] = [:]
    var attributes: [String: FileSystemProperties.Attribute] = [:]

    nonisolated static func read(_ side: FilePropertiesRequest.Side, kind: Comparison.Kind?, dimensions: [Int]?,
                                 byteCount: Int?) -> Self {
        var record = Self()
        record.values[.name] = side.name
        switch side {
        case .missing:
            return record
        case let .snapshot(name):
            record.values[.type] = type(ofName: name, kind: kind)
            record.values[.size] = byteCount.map(size)
        case let .input(input):
            switch input {
            case let .text(_, text):
                record.values[.type] = "Plain Text"
                record.values[.size] = size(text.utf8.count)
                record.values[.encoding] = "UTF-8"
                record.values[.lineEndings] = FileTextProperties.endings(in: text)
            case let .image(_, data):
                record.values[.type] = "Image"
                record.values[.size] = size(data.count)
                record.addImageInfo(CGImageSourceCreateWithData(data as CFData, nil))
            case .file, .labeledFile:
                if let url = input.url { record.readFile(url, kind: kind) }
            case .missing:
                return record
            }
        }
        if record.values[.dimensions] == nil, let dimensions, dimensions.count == 2,
           dimensions.allSatisfy({ $0 > 0 }) {
            record.values[.dimensions] = "\(dimensions[0].formatted()) × \(dimensions[1].formatted()) pixels"
        }
        return record
    }

    nonisolated private mutating func readFile(_ url: URL, kind: Comparison.Kind?) {
        let file = FileSystemProperties.read(url)
        values[.name] = url.lastPathComponent
        values[.size] = file.details["Size"]
        values[.modified] = file.details["Modified"]
        values[.created] = file.details["Created"]
        values[.permissions] = file.details["Permissions"]
        attributes = file.attributes
        if file.canReadAttributes {
            values[.attributes] = attributes.isEmpty ? "None" : attributes.count.formatted()
        }

        let resource = try? url.resourceValues(forKeys: [.contentTypeKey, .localizedTypeDescriptionKey])
        let type = resource?.contentType
        values[.type] = resource?.localizedTypeDescription ?? type?.localizedDescription
            ?? file.details["Kind"] ?? Self.type(ofName: url.lastPathComponent, kind: kind)
        let target = url.resolvingSymlinksInPath()
        guard (try? target.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return }
        if kind == .image || type?.conforms(to: .image) == true {
            addImageInfo(CGImageSourceCreateWithURL(target as CFURL, nil))
        } else if kind != .binary, let bytes = try? Data(contentsOf: target, options: .mappedIfSafe),
                  let format = FileTextProperties.read(bytes) {
            values[.encoding] = format.encoding
            values[.lineEndings] = format.lineEndings
        }
    }

    nonisolated private mutating func addImageInfo(_ image: CGImageSource?) {
        guard let image else { return }
        if let identifier = CGImageSourceGetType(image), let type = UTType(identifier as String) {
            values[.type] = type.localizedDescription ?? values[.type]
        }
        guard let properties = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any] else { return }
        if let width = properties[kCGImagePropertyPixelWidth] as? Int,
           let height = properties[kCGImagePropertyPixelHeight] as? Int {
            values[.dimensions] = "\(width.formatted()) × \(height.formatted()) pixels"
        }
        values[.profile] = properties[kCGImagePropertyProfileName] as? String
    }

    nonisolated private static func size(_ count: Int) -> String { "\(count.formatted()) bytes" }

    nonisolated private static func type(ofName name: String, kind: Comparison.Kind?) -> String? {
        let filenameExtension = URL(fileURLWithPath: name).pathExtension
        if !filenameExtension.isEmpty, let type = UTType(filenameExtension: filenameExtension)?.localizedDescription {
            return type
        }
        switch kind {
        case .text: return "Text"
        case .image: return "Image"
        case .binary: return "Binary File"
        case nil: return nil
        }
    }
}

struct FilePropertiesButton: View {
    let request: FilePropertiesRequest
    @ViewState private var showing = false

    var body: some View {
        ComparisonIconButton(title: "Files Info", symbol: "info.circle", active: showing) { showing.toggle() }
            .popover(isPresented: $showing, arrowEdge: .top) {
                FilePropertiesView(request: request)
            }
    }
}

private struct FilePropertiesView: View {
    let request: FilePropertiesRequest
    @Environment(\.dismiss) private var dismiss
    @ViewState private var records: [FilePropertyRecord] = []
    @ViewState private var showAttributes = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("File Properties").font(.headline)
                Spacer()
                Button("Close", systemImage: "xmark") { dismiss() }
                    .labelStyle(.iconOnly).buttonStyle(.borderless).foregroundStyle(.secondary)
            }
            if records.count == 2 {
                report
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Reading file properties…").font(.callout).foregroundStyle(.secondary)
                }.frame(height: 110)
            }
        }.padding(14).frame(width: 535)
            .task(id: request.identity) {
                records = []
                let next = await request.inspect()
                if !Task.isCancelled { records = next }
            }
    }

    private var attributeKeys: [String] {
        Set(records.flatMap { $0.attributes.keys }).sorted()
    }

    private var report: some View {
        VStack(alignment: .leading, spacing: 8) {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 9, verticalSpacing: 6) {
                GridRow {
                    Text("")
                    heading("A")
                    heading("B")
                }
                Divider().gridCellColumns(3)
                ForEach(FilePropertyField.allCases.filter { field in
                    (field != .dimensions && field != .profile) || records.contains { $0.values[field] != nil }
                }) { field in
                    let a = records[0].values[field]
                    let b = records[1].values[field]
                    let different = field == .attributes ? records[0].attributes != records[1].attributes : a != b
                    GridRow {
                        Text(field.rawValue).font(.caption).foregroundStyle(.secondary)
                        value(a, different: a != nil && b != nil && different)
                        value(b, different: a != nil && b != nil && different)
                    }
                }
            }
            if !attributeKeys.isEmpty {
                DisclosureGroup("Extended Attributes", isExpanded: $showAttributes) {
                    ScrollView {
                        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 9, verticalSpacing: 6) {
                            ForEach(attributeKeys, id: \.self) { key in
                                let a = records[0].attributes[key], b = records[1].attributes[key]
                                GridRow {
                                    Text(key).font(.caption).lineLimit(2).truncationMode(.middle)
                                        .frame(width: 94, alignment: .leading).help(key)
                                    value(a?.display, different: a != b)
                                    value(b?.display, different: a != b)
                                }
                            }
                        }.padding(.top, 5)
                    }.frame(maxHeight: 132)
                }.font(.caption)
            }
        }.textSelection(.enabled)
    }

    private func heading(_ name: String) -> some View {
        Text(name).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            .frame(width: 189, alignment: .leading)
    }

    private func value(_ value: String?, different: Bool) -> some View {
        Text(value ?? "—")
            .font(.caption.monospacedDigit())
            .lineLimit(2).truncationMode(.middle)
            .foregroundStyle(value == nil ? Color.secondary : different ? .comparisonAccent : .primary)
            .frame(width: 189, alignment: .leading)
            .help(value ?? "Unavailable")
    }
}
