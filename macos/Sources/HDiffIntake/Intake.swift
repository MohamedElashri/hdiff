import Darwin
import Foundation

public struct IntakeRequest: Codable {
    public enum Action: String, Codable {
        case diff, addToFront, merge, changeset, partialChangeset, finishChangeset
    }

    public struct Entry: Codable, Identifiable {
        public let id: UUID
        public let path: String?
        public let files: [String]

        public init(path: String? = nil, files: [String]) {
            id = UUID()
            self.path = path
            self.files = files
        }

        public var title: String {
            if let path, !path.isEmpty { return path }
            return files.first(where: { $0 != "/dev/null" }).map {
                URL(fileURLWithPath: $0).lastPathComponent
            } ?? "Change"
        }
    }

    public let id: UUID
    public let action: Action
    public let label: String?
    public let wait: Bool
    public let group: String?
    public let parentProcess: Int32?
    public let files: [String]
    public let entries: [Entry]
    public let base: String?
    public let output: String?
    public let groupComplete: Bool?

    public init(id: UUID, action: Action, label: String?, wait: Bool, group: String?,
                parentProcess: Int32?, files: [String], entries: [Entry], base: String?, output: String?,
                groupComplete: Bool? = nil) {
        self.id = id
        self.action = action
        self.label = label
        self.wait = wait
        self.group = group
        self.parentProcess = parentProcess
        self.files = files
        self.entries = entries
        self.base = base
        self.output = output
        self.groupComplete = groupComplete
    }
}

public struct IntakeFailure: LocalizedError {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

public struct IntakeDirectory: Sendable {
    public let id: UUID
    public var url: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("org.hdiff.request.\(id.uuidString)", isDirectory: true)
    }

    public init(id: UUID) { self.id = id }

    public func create() throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
    }

    public var launchURL: URL {
        var components = URLComponents()
        components.scheme = "hdiff"
        components.host = "request"
        components.path = "/\(id.uuidString)"
        return components.url!
    }

    private var manifest: URL { url.appendingPathComponent("request.json") }

    public var isPending: Bool { FileManager.default.fileExists(atPath: manifest.path) }

    public func publish(_ request: IntakeRequest) throws {
        try JSONEncoder().encode(request).write(to: manifest, options: .atomic)
    }

    public func consume() throws -> IntakeRequest {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_uid == geteuid(),
              info.st_mode & S_IFMT == S_IFDIR, info.st_mode & 0o077 == 0 else {
            throw IntakeFailure("The command-line request is unavailable.")
        }
        guard lstat(manifest.path, &info) == 0, info.st_uid == geteuid(),
              info.st_mode & S_IFMT == S_IFREG, info.st_size <= 16 * 1024 * 1024 else {
            throw IntakeFailure("The command-line request is invalid or has already been opened.")
        }
        let request = try JSONDecoder().decode(IntakeRequest.self, from: Data(contentsOf: manifest))
        guard request.id == id else { throw IntakeFailure("The command-line request identifier is invalid.") }
        try FileManager.default.removeItem(at: manifest)
        return request
    }

    public func finish(success: Bool, waiting: Bool) {
        if waiting {
            try? Data((success ? "0" : "1").utf8).write(to: url.appendingPathComponent("result"), options: .atomic)
        } else {
            remove()
        }
    }

    public func result() -> Int32? {
        guard let value = try? String(contentsOf: url.appendingPathComponent("result"), encoding: .utf8) else { return nil }
        return Int32(value)
    }

    public func remove() {
        try? FileManager.default.removeItem(at: url)
    }
}
