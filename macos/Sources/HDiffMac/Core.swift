import Foundation
import HDiffCore

enum Core {
    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private struct Response<T: Decodable>: Decodable {
        let value: T?
        let error: String?
    }

    static func encoded(_ value: some Encodable) throws -> Any {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        return try JSONSerialization.jsonObject(with: encoder.encode(value), options: .fragmentsAllowed)
    }

    static func request<T: Decodable & Sendable>(
        _ operation: String,
        _ fields: [String: Any],
        as type: T.Type = T.self
    ) async throws -> T {
        var request = fields
        request["op"] = operation
        let data = try JSONSerialization.data(withJSONObject: request)
        return try await Task.detached(priority: .userInitiated) {
            let payload = String(decoding: data, as: UTF8.self)
            guard let result = payload.withCString({ hdiff_request($0) }) else {
                throw Failure(message: "The comparison engine returned no response.")
            }
            defer { hdiff_release(result) }
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            let response = try decoder.decode(Response<T>.self, from: Data(bytes: result, count: strlen(result)))
            guard let value = response.value else {
                throw Failure(message: response.error ?? "The comparison engine returned an empty response.")
            }
            return value
        }.value
    }
}

enum Input: Encodable, Hashable, Sendable {
    case file(URL)
    case labeledFile(URL, String)
    case text(String, String)
    case image(String, Data)
    case missing(String)

    var name: String {
        switch self {
        case let .file(url): url.lastPathComponent
        case let .labeledFile(_, name): name
        case let .text(name, _): name
        case let .image(name, _), let .missing(name): name
        }
    }

    var path: String? {
        url?.path
    }

    var url: URL? {
        switch self {
        case let .file(url), let .labeledFile(url, _): url
        case .text, .image, .missing: nil
        }
    }

    func encode(to encoder: Encoder) throws {
        switch self {
        case let .file(url):
            try ["kind": "file", "path": url.path].encode(to: encoder)
        case let .labeledFile(url, name):
            try ["kind": "file", "path": url.path, "name": name].encode(to: encoder)
        case let .text(name, text):
            try ["kind": "text", "name": name, "text": text].encode(to: encoder)
        case let .image(name, data):
            try ["kind": "bytes", "name": name, "data": data.base64EncodedString()].encode(to: encoder)
        case let .missing(name):
            try ["kind": "missing", "name": name].encode(to: encoder)
        }
    }
}

enum Pair: Encodable, Sendable {
    case inputs(Input, Input)
    case folder([String], FolderRow)
    case git(RepoRef, GitRow)
    case history(RepoRef, Commit, Commit)

    private enum Keys: String, CodingKey { case kind, a, b, roots, row, repo }

    func encode(to encoder: Encoder) throws {
        var out = encoder.container(keyedBy: Keys.self)
        switch self {
        case let .inputs(a, b):
            try out.encode("inputs", forKey: .kind)
            try out.encode(a, forKey: .a)
            try out.encode(b, forKey: .b)
        case let .folder(roots, row):
            try out.encode("folder", forKey: .kind)
            try out.encode(roots, forKey: .roots)
            try out.encode(row, forKey: .row)
        case let .git(repo, row):
            try out.encode("git", forKey: .kind)
            try out.encode(repo, forKey: .repo)
            try out.encode(row, forKey: .row)
        case let .history(repo, a, b):
            try out.encode("history", forKey: .kind)
            try out.encode(repo, forKey: .repo)
            try out.encode(a, forKey: .a)
            try out.encode(b, forKey: .b)
        }
    }
}

enum ChangeKind: String, Codable, Sendable {
    case same = "Same", modified = "Modified", removed = "Removed", added = "Added"
    var title: String { rawValue }
}

struct ByteRange: Codable, Sendable {
    let start: Int
    let end: Int
}

struct DiffLine: Decodable, Sendable {
    let index: Int
    let text: String
    let emphasis: [ByteRange]
}

struct DiffRow: Decodable, Sendable {
    let left: DiffLine?
    let right: DiffLine?
    let kind: ChangeKind
    let change: Int?
}

struct Hunk: Decodable, Sendable {
    let row: Int
    let left: ByteRange
    let right: ByteRange
    let kind: ChangeKind
}

struct Comparison: Decodable, Sendable {
    enum Kind: String, Decodable, Sendable { case text, image, binary }
    let kind: Kind
    let names: [String]
    var rows: [DiffRow]?
    var changes: [Hunk]?
    var textStamps: [String]?
    var textSizes: [Int]?
    var inserted: Int?
    var deleted: Int?
    var images: [Data]?
    var size: [Int]?
    var offsets: [[Int]]?
    var dimensions: [[Int]]?
    var equal: Bool?
    var firstDifference: Int?
    var sizes: [Int]?
    var samples: [String]?
}

enum ImageAlignment: String, CaseIterable, Identifiable, Sendable {
    case topLeft = "TopLeft", top = "Top", topRight = "TopRight"
    case left = "Left", center = "Center", right = "Right"
    case bottomLeft = "BottomLeft", bottom = "Bottom", bottomRight = "BottomRight"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .topLeft: "Top Left"
        case .topRight: "Top Right"
        case .bottomLeft: "Bottom Left"
        case .bottomRight: "Bottom Right"
        default: rawValue
        }
    }
}

struct ImageDetails: Decodable, Sendable {
    let size: [Int]
    let offsets: [[Int]]
    let pixels: [[UInt8]?]?
    let mask: Data?
    let changed: Int?
    let compared: Int?
}

enum EntryKind: String, Codable, Sendable {
    case file = "File", directory = "Directory", link = "Link", other = "Other"
}

struct FolderRow: Codable, Identifiable, Sendable {
    let path: String
    let left: EntryKind?
    let right: EntryKind?
    let sizes: [Int?]
    let modified: [UInt64?]?
    let kind: ChangeKind
    let error: String?
    var id: String { path }
    var canPreview: Bool { [left, right].allSatisfy { $0 == nil || $0 == .file } }
}

struct FolderSnapshot: Decodable, Sendable {
    let roots: [String]
    let rows: [FolderRow]
}

struct CopyItem: Encodable, Sendable {
    let path: String
    let from: Int
    let deletions: [String]?
}
struct CopyResult: Decodable, Sendable { let path: String; let error: String? }

struct RepoRef: Codable, Sendable {
    let root: String
    let resolvedA: String
    let resolvedB: String?
    let workingTreeHead: String?

    func workingCopyRoot(side: Int) -> String? {
        switch side {
        case 0:
            return resolvedA == "Working Copy" ? root : GitWorktreeEndpoint.path(in: resolvedA)
        case 1:
            guard let resolvedB else { return root }
            return GitWorktreeEndpoint.path(in: resolvedB)
        default:
            return nil
        }
    }
}

enum GitWorktreeEndpoint {
    private static let prefix = "Working Copy at ["

    static func revision(at path: String) -> String { "\(prefix)\(path)]" }

    static func path(in revision: String) -> String? {
        guard revision.hasPrefix(prefix), revision.hasSuffix("]") else { return nil }
        return String(revision.dropFirst(prefix.count).dropLast())
    }
}

struct GitRow: Codable, Identifiable, Sendable {
    let a: String?
    let b: String?
    let kind: ChangeKind
    let submodule: GitSubmoduleChange?
    var id: String { b ?? a ?? "" }
    var renamed: Bool { a != nil && b != nil && a != b }
}

struct RepoSnapshot: Decodable, Sendable {
    let root: String
    let resolvedA: String
    let resolvedB: String?
    let workingTreeHead: String?
    let rows: [GitRow]
    let metadataRoots: [String]?
    let hostedRemotes: [GitHostedRemote]?
    var reference: RepoRef {
        RepoRef(root: root, resolvedA: resolvedA, resolvedB: resolvedB, workingTreeHead: workingTreeHead)
    }
    var workingCopyRoots: [String] { [0, 1].compactMap { reference.workingCopyRoot(side: $0) } }
}

struct Commit: Codable, Identifiable, Sendable {
    let id: String
    let date: String
    let subject: String
    let path: String?
    let author: String?
    let email: String?
    let body: String?
}

enum MergeChoice: String, CaseIterable, Identifiable, Codable, Sendable {
    case a = "A", b = "B", base = "Base", aThenB = "AThenB", bThenA = "BThenA", neither = "Neither"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .a: "Keep A"
        case .b: "Keep B"
        case .base: "Keep Base"
        case .aThenB: "Keep A Then B"
        case .bThenA: "Keep B Then A"
        case .neither: "Keep Neither"
        }
    }
}

struct MergePick: Encodable, Sendable { let index: Int; let choice: MergeChoice }

struct MergePart: Codable, Equatable, Identifiable, Sendable {
    let index: Int
    let a: String
    let base: String?
    let b: String
    var id: Int { index }

    func sameAlternatives(as other: Self) -> Bool {
        a == other.a && base == other.base && b == other.b
    }
}

struct Draft: Codable, Sendable {
    var text: String
    var needsReview: Bool
    let generated: String
}

struct MergeResult: Decodable, Sendable {
    let parts: [MergePart]
    let unresolved: Int
    var draft: Draft
    let regions: [MergeRegion]?
}

enum MergeResponse: Decodable, Sendable {
    case text(MergeResult)
    case image

    private enum Keys: String, CodingKey { case image }

    init(from decoder: Decoder) throws {
        let payload = try decoder.container(keyedBy: Keys.self)
        if try payload.decodeIfPresent(Bool.self, forKey: .image) == true {
            self = .image
        } else {
            self = .text(try MergeResult(from: decoder))
        }
    }
}

struct TextResponse: Decodable, Sendable { let text: String }
struct EmptyResponse: Decodable, Sendable {}
