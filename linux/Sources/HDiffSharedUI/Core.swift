import Foundation
import HDiffCore

enum Core {
    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private struct Request: Encodable {
        let fields: [String: any Encodable]

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: Key.self)
            for (name, value) in fields {
                try container.encode(value, forKey: Key(stringValue: name))
            }
        }

        private struct Key: CodingKey {
            let stringValue: String
            var intValue: Int? { nil }
            init(stringValue: String) { self.stringValue = stringValue }
            init?(intValue: Int) { return nil }
        }
    }

    private struct Response<Value: Decodable>: Decodable {
        let value: Value?
        let error: String?
    }

    struct Empty: Decodable {}

    static func call<Value: Decodable>(_ op: String, _ fields: [String: any Encodable]) throws -> Value {
        var fields = fields
        fields["op"] = op
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let payload = String(decoding: try encoder.encode(Request(fields: fields)), as: UTF8.self)
        guard let pointer = payload.withCString({ hdiff_request($0) }) else {
            throw Failure(message: "The hdiff engine returned no response.")
        }
        defer { hdiff_release(pointer) }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let envelope = try decoder.decode(Response<Value>.self, from: Data(bytes: pointer, count: strlen(pointer)))
        guard let value = envelope.value else {
            throw Failure(message: envelope.error ?? "The hdiff engine returned no result.")
        }
        return value
    }

    static func save(_ text: String, to path: String) throws {
        let _: Empty = try call("save", ["path": path, "text": text])
    }
}

struct SourceInput: Codable, Equatable, Sendable {
    enum Category: Hashable, Sendable {
        case folder, image, file
    }

    let kind: String
    let path: String?
    let name: String?
    let text: String?
    var data: Data? = nil

    static func file(_ path: String) -> Self {
        Self(kind: "file", path: URL(fileURLWithPath: path).path, name: nil, text: nil)
    }

    static func text(_ name: String, _ text: String) -> Self {
        Self(kind: "text", path: nil, name: name, text: text)
    }

    static func image(_ data: Data) -> Self {
        Self(kind: "bytes", path: nil, name: "Clipboard.png", text: nil, data: data)
    }

    static func missing(_ name: String) -> Self {
        Self(kind: "missing", path: nil, name: name, text: nil)
    }

    var category: Category {
        if data != nil { return .image }
        guard let path else { return .file }
        let url = URL(fileURLWithPath: path)
        if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { return .folder }
        let images: Set<String> = ["png", "jpg", "jpeg", "webp", "gif", "bmp", "tif", "tiff",
                                   "ico", "pnm", "ppm", "pgm", "pbm", "pam", "hdr", "heic", "heif", "avif"]
        return images.contains(url.pathExtension.lowercased()) ? .image : .file
    }

    static func groups(_ inputs: [Self]) -> [[Self]] {
        var order: [Category] = []
        var groups: [Category: [Self]] = [:]
        let peer = inputs.first { $0.kind != "missing" }?.category ?? .file
        for input in inputs {
            let category = input.kind == "missing" ? peer : input.category
            if groups[category] == nil { order.append(category) }
            groups[category, default: []].append(input)
        }
        return order.compactMap { groups[$0] }
    }
}

extension Array where Element: Equatable {
    func assigningComparisonSide(_ input: Element, to side: Int) -> Self {
        var pair = self
        if pair[1 - side] == input { pair.swapAt(0, 1) }
        else { pair[side] = input }
        return pair
    }
}

enum ComparisonPair: Codable, Sendable {
    case inputs(SourceInput, SourceInput)
    case folder([String], FolderRow)
    case git(RepositoryReference, GitRow)
    case history(RepositoryReference, GitCommit, GitCommit)

    var sources: [SourceInput]? {
        if case let .inputs(a, b) = self { return [a, b] }
        return nil
    }

    var reversed: Self? {
        if case let .inputs(a, b) = self { return .inputs(b, a) }
        if case let .history(repo, a, b) = self { return .history(repo, b, a) }
        return nil
    }

    private enum Key: String, CodingKey { case kind, a, b, roots, repo, row }

    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: Key.self)
        switch try box.decode(String.self, forKey: .kind) {
        case "inputs": self = .inputs(try box.decode(SourceInput.self, forKey: .a),
                                     try box.decode(SourceInput.self, forKey: .b))
        case "folder": self = .folder(try box.decode([String].self, forKey: .roots),
                                      try box.decode(FolderRow.self, forKey: .row))
        case "git": self = .git(try box.decode(RepositoryReference.self, forKey: .repo),
                                try box.decode(GitRow.self, forKey: .row))
        case "history": self = .history(try box.decode(RepositoryReference.self, forKey: .repo),
                                        try box.decode(GitCommit.self, forKey: .a),
                                        try box.decode(GitCommit.self, forKey: .b))
        default: throw Core.Failure(message: "Unknown comparison type.")
        }
    }

    func encode(to encoder: Encoder) throws {
        var box = encoder.container(keyedBy: Key.self)
        switch self {
        case let .inputs(a, b):
            try box.encode("inputs", forKey: .kind)
            try box.encode(a, forKey: .a)
            try box.encode(b, forKey: .b)
        case let .folder(roots, row):
            try box.encode("folder", forKey: .kind)
            try box.encode(roots, forKey: .roots)
            try box.encode(row, forKey: .row)
        case let .git(repo, row):
            try box.encode("git", forKey: .kind)
            try box.encode(repo, forKey: .repo)
            try box.encode(row, forKey: .row)
        case let .history(repo, a, b):
            try box.encode("history", forKey: .kind)
            try box.encode(repo, forKey: .repo)
            try box.encode(a, forKey: .a)
            try box.encode(b, forKey: .b)
        }
    }
}

struct FolderRow: Codable, Identifiable, Sendable {
    let path: String
    let left: String?
    let right: String?
    let sizes: [UInt64?]
    let modified: [UInt64?]?
    let kind: DiffDocument.Row.Kind
    let error: String?
    var id: String { path }
    var canPreview: Bool { [left, right].allSatisfy { $0 == nil || $0 == "File" } }
    var parents: [String] {
        var parent = path[...]
        var result: [String] = []
        while let slash = parent.lastIndex(of: "/") {
            parent = parent[..<slash]
            result.append(String(parent))
        }
        return result
    }
}

/// A scan has one hierarchy ordering, independent of UI filtering and expansion.
struct PathOutline<Row: Sendable>: Sendable {
    struct Entry: Sendable {
        let row: Row
        let parents: [String]
    }

    let revision = UUID()
    let entries: [Entry]

    init(_ rows: [Row], path: (Row) -> String) {
        entries = rows.map { row in
            (row, path(row).split(separator: "/"))
        }.sorted {
            $0.1.lexicographicallyPrecedes($1.1)
        }.map { row, components in
            var parents: [String] = []
            for component in components.dropLast() {
                parents.append(parents.last.map { $0 + "/" + component } ?? String(component))
            }
            return Entry(row: row, parents: parents)
        }
    }
}

struct FolderSnapshot: Sendable {
    let roots: [String]
    let rows: [FolderRow]
    let rules: [FolderIgnoreRule]
    let hideHidden: Bool
    let skipAbove: UInt64?
    let outline: PathOutline<FolderRow>
    let changeCount: Int
    let files: FileSnapshot

    private struct Scan: Decodable {
        let roots: [String]
        let rows: [FolderRow]
    }

    static func compare(_ roots: [String], hideHidden: Bool = true, rules: [FolderIgnoreRule] = FolderIgnoreRule.load(),
                        skipAbove: UInt64? = nil) throws -> Self {
        let patterns = try rules.filter(\.enabled).map { try NSRegularExpression(pattern: $0.pattern) }
        var fields: [String: any Encodable] = ["roots": roots, "hide_hidden": hideHidden]
        if let skipAbove { fields["skip_above"] = skipAbove }
        if !patterns.isEmpty {
            let paths: [[String]] = try Core.call("folder_paths", ["roots": roots])
            fields["exclude"] = Set(paths.flatMap { $0 }).filter { path in
                let range = NSRange(path.startIndex..., in: path)
                return patterns.contains { $0.firstMatch(in: path, range: range) != nil }
            }
        }
        let scan: Scan = try Core.call("folders", fields)
        let watchPaths = scan.roots.enumerated().flatMap { side, root in
            [root] + scan.rows.compactMap { row -> String? in
                guard (side == 0 ? row.left : row.right) != nil else { return nil }
                return root + "/" + row.path
            }
        }
        return Self(roots: scan.roots, rows: scan.rows, rules: rules, hideHidden: hideHidden, skipAbove: skipAbove,
                    outline: PathOutline(scan.rows, path: \.path), changeCount: scan.rows.count(where: { $0.kind != .same }),
                    files: FileSnapshot(paths: watchPaths))
    }

    struct Copy: Encodable, Sendable {
        let path: String
        let from: Int
        var deletions: [String]? = nil
    }

    struct CopyResult: Decodable, Sendable {
        let path: String
        let error: String?
    }
}

struct RepositoryReference: Codable, Sendable {
    let root: String
    let resolvedA: String
    let resolvedB: String?
    let workingTreeHead: String?

    func workingCopyRoot(side: Int) -> String? {
        let endpoint = side == 0 ? resolvedA : (resolvedB ?? "Working Copy")
        if endpoint == "Working Copy" { return root }
        let prefix = "Working Copy at ["
        guard endpoint.hasPrefix(prefix), endpoint.hasSuffix("]") else { return nil }
        return String(endpoint.dropFirst(prefix.count).dropLast())
    }

    func fileHistory(_ row: GitRow, query: String, limit: Int = 100) throws -> [GitCommit] {
        try Core.call("history", ["repo": self, "row": row, "limit": limit, "query": query])
    }

    func previousFileRevision(_ revision: GitCommit) throws -> GitCommit {
        guard let path = revision.path else {
            throw Core.Failure(message: "This revision has no file path.")
        }
        let endpoint = Self(root: root, resolvedA: revision.id, resolvedB: revision.id, workingTreeHead: nil)
        let row = GitRow(a: path, b: path, kind: .same, submodule: nil)
        guard let previous = try endpoint.fileHistory(row, query: "", limit: 2).first(where: { $0.id != revision.id }) else {
            throw Core.Failure(message: "There is no earlier revision of this file.")
        }
        return previous
    }

}

struct GitRow: Codable, Identifiable, Sendable {
    let a: String?
    let b: String?
    let kind: DiffDocument.Row.Kind
    let submodule: Submodule?

    struct Submodule: Codable, Sendable {
        let a: Revision?
        let b: Revision?
        let checkout: String?
    }

    struct Revision: Codable, Sendable {
        let commit: String
        let dirty: Bool
    }

    var id: String { b ?? a ?? "" }
    var title: String {
        if let a, let b, a != b { return "\(a) → \(b)" }
        return id
    }
}

struct GitCommit: Codable, Identifiable, Sendable {
    let id: String
    let date: String
    let subject: String
    let path: String?
    let author: String?
    let email: String?
    let body: String?
}

struct RepositorySnapshot: Decodable, Sendable {
    let reference: RepositoryReference
    let rows: [GitRow]
    let metadataRoots: [String]
    let outline: PathOutline<GitRow>

    private enum Key: String, CodingKey { case rows, metadataRoots }

    init(from decoder: Decoder) throws {
        reference = try RepositoryReference(from: decoder)
        let values = try decoder.container(keyedBy: Key.self)
        rows = try values.decode([GitRow].self, forKey: .rows)
        outline = PathOutline(rows, path: \.id)
        metadataRoots = try values.decodeIfPresent([String].self, forKey: .metadataRoots) ?? []
    }

    static func compare(_ root: String, _ a: String = "HEAD", _ b: String = "Working Copy") throws -> Self {
        try Core.call("git", ["root": root, "a": a, "b": b])
    }

    func history(_ row: GitRow, query: String, limit: Int = 100) throws -> [GitCommit] {
        try reference.fileHistory(row, query: query, limit: limit)
    }
}

struct RepositoryPage: Decodable, Sendable {
    struct Remote: Decodable, Identifiable, Sendable {
        let name: String
        let base: URL
        let provider: String
        var id: String { name }

        func commitURL(_ commit: String) -> URL? {
            guard base.scheme == "https", base.user == nil, base.password == nil,
                  commit.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
            let segments: [String]
            switch provider {
            case "github": segments = ["commit"]
            case "gitlab": segments = ["-", "commit"]
            case "bitbucket": segments = ["commits"]
            default: return nil
            }
            return (segments + [commit]).reduce(base) { $0.appendingPathComponent($1) }
        }

        func relatedLinks(_ message: String) -> [(String, URL)] {
            guard base.scheme == "https", base.user == nil, base.password == nil else { return [] }
            guard let pattern = try? NSRegularExpression(pattern: #"(?i)(?:\b(pull request|merge request|PR|MR|issue)\s*)?([#!])([1-9][0-9]{0,9})\b"#) else { return [] }
            var seen: Set<URL> = []
            return pattern.matches(in: message, range: NSRange(message.startIndex..., in: message)).compactMap { match in
                guard let marker = Range(match.range(at: 2), in: message),
                      let digits = Range(match.range(at: 3), in: message) else { return nil }
                let word = Range(match.range(at: 1), in: message).map { message[$0].lowercased() }
                let request = message[marker] == "!" || ["pr", "mr", "pull request", "merge request"].contains(word ?? "")
                let segments: [String]
                switch provider {
                case "github": segments = [request ? "pull" : "issues"]
                case "gitlab": segments = ["-", request ? "merge_requests" : "issues"]
                case "bitbucket": segments = [request ? "pull-requests" : "issues"]
                default: return nil
                }
                let url = (segments + [String(message[digits])]).reduce(base) { $0.appendingPathComponent($1) }
                guard seen.insert(url).inserted else { return nil }
                return ("\(request ? "Review" : "Issue") \(message[marker])\(message[digits])", url)
            }.prefix(12).map { $0 }
        }

    }
    struct Reference: Decodable, Sendable {
        let id: String
        let target: String
    }

    struct Revision: Decodable, Identifiable, Sendable {
        let id: String
        let parents: [String]
        let author: String
        let date: String
        let subject: String
        let body: String
    }

    struct Status: Decodable, Sendable {
        let all: Int
        let staged: Int
        let unstaged: Int
    }

    struct Worktree: Decodable, Identifiable, Sendable {
        let root: String
        let head: String?
        let branch: String?
        let available: Bool

        var id: String { root }
        var endpoint: String { "Working Copy at [\(root)]" }
        var title: String {
            let name = pathName(root)
            let revision = branch ?? head.map { String($0.prefix(8)) }
            return revision.map { "\(name) · \($0)" } ?? name
        }
    }

    let root: String
    let branch: String?
    let references: [Reference]
    let commits: [Revision]
    let cursor: String?
    let status: Status
    let worktrees: [Worktree]
    let hostedRemotes: [Remote]
    let hasMore: Bool
    let nextSkip: Int
    let matchingCommitIds: [String]

    static func load(root: String, reference: String, query: String, exclude: String? = nil,
                     after: String? = nil, skip: Int = 0, surrounding: Bool = false) throws -> Self {
        var fields: [String: any Encodable] = ["root": root, "reference": reference, "query": query, "skip": skip, "surrounding": surrounding]
        if let after { fields["after"] = after }
        if let exclude { fields["exclude"] = exclude }
        return try Core.call("repository_browser", fields)
    }
}

struct RecentGitComparison: Codable, Equatable, Identifiable {
    let root: String
    let a: String
    let b: String
    var id: Self { self }
    var title: String { "\(a) ↔ \(b)" }
    private static let key = "linuxRecentGitComparisons"

    static func load() -> [Self] {
        guard let data = UserDefaults.standard.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([Self].self, from: data)) ?? []
    }

    @discardableResult
    func remember() -> [Self] {
        let records = [self] + Self.load().filter { $0 != self }.prefix(39)
        Self.save(records)
        return records
    }

    func remove() { Self.save(Self.load().filter { $0 != self }) }

    private static func save(_ records: [Self]) {
        if let data = try? JSONEncoder().encode(records) {
            UserDefaults.standard.set(data, forKey: Self.key)
            UserDefaults.standard.synchronize()
        }
    }
}

extension RecentGitComparison: Hashable {}
