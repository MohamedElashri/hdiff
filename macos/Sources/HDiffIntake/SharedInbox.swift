import Foundation

public struct SharedInbox: Sendable {
    public static let changed = Notification.Name("org.hdiff.sharedInbox.changed")

    public enum Item: Sendable {
        case file(URL)
        case data(String, Data)
    }

    public struct Entry: Codable, Sendable {
        let index: Int
        let name: String
    }

    private struct Manifest: Codable {
        let entries: [Entry]
        let label: String?
    }

    public let root: URL

    public init(root: URL) {
        self.root = root
    }

    public init?(bundle: Bundle = .main) {
        guard let group = bundle.object(forInfoDictionaryKey: "HDiffAppGroup") as? String,
              let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else { return nil }
        self.init(root: url.appendingPathComponent("Comparison Inbox", isDirectory: true))
    }

    public func enqueue(_ items: [Item], label: String? = nil) throws {
        guard !items.isEmpty else { throw IntakeFailure("Select something to compare.") }
        let manager = FileManager.default
        try manager.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let id = UUID().uuidString
        let incoming = root.appendingPathComponent("writing-" + id, isDirectory: true)
        let ready = root.appendingPathComponent(id, isDirectory: true)
        try manager.createDirectory(at: incoming, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            let entries = try items.enumerated().map { index, item in
                let container = incoming.appendingPathComponent(String(index), isDirectory: true)
                try manager.createDirectory(at: container, withIntermediateDirectories: false)
                let filename: String
                switch item {
                case let .file(source):
                    filename = Self.safeName(source.lastPathComponent)
                    let scoped = source.startAccessingSecurityScopedResource()
                    defer { if scoped { source.stopAccessingSecurityScopedResource() } }
                    try manager.copyItem(at: source, to: container.appendingPathComponent(filename))
                case let .data(name, data):
                    filename = Self.safeName(name)
                    try data.write(to: container.appendingPathComponent(filename), options: .atomic)
                }
                return Entry(index: index, name: filename)
            }
            let manifest = Manifest(entries: entries, label: label)
            try JSONEncoder().encode(manifest).write(to: incoming.appendingPathComponent("manifest.json"), options: .atomic)
            try manager.moveItem(at: incoming, to: ready)
        } catch {
            try? manager.removeItem(at: incoming)
            throw error
        }
    }

    public func importPending() -> [Result<SharedImport, Error>] {
        let manager = FileManager.default
        guard let directories = try? manager.contentsOfDirectory(at: root, includingPropertiesForKeys: [.creationDateKey],
                                                                  options: [.skipsHiddenFiles]) else { return [] }
        return directories.filter { UUID(uuidString: $0.lastPathComponent) != nil }
            .sorted { created($0) < created($1) }
            .map { directory in Result { try importOne(directory) } }
    }

    private func created(_ directory: URL) -> Date {
        (try? directory.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
    }

    private func importOne(_ pending: URL) throws -> SharedImport {
        let manager = FileManager.default
        let claimed = root.appendingPathComponent("reading-" + pending.lastPathComponent, isDirectory: true)
        try manager.moveItem(at: pending, to: claimed)
        let destination = IntakeDirectory(id: UUID())
        do {
            let manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: claimed.appendingPathComponent("manifest.json")))
            try destination.create()
            let urls = try manifest.entries.map { entry in
                guard entry.index >= 0, Self.safeName(entry.name) == entry.name else {
                    throw IntakeFailure("The shared comparison contains an invalid file name.")
                }
                let index = String(entry.index)
                let original = claimed.appendingPathComponent(index, isDirectory: true).appendingPathComponent(entry.name)
                let folder = destination.url.appendingPathComponent(index, isDirectory: true)
                try manager.createDirectory(at: folder, withIntermediateDirectories: false)
                let copy = folder.appendingPathComponent(entry.name)
                try manager.copyItem(at: original, to: copy)
                return copy
            }
            try? manager.removeItem(at: claimed)
            return SharedImport(directory: destination, files: urls, label: manifest.label)
        } catch {
            destination.remove()
            try? manager.moveItem(at: claimed, to: pending)
            throw error
        }
    }

    private static func safeName(_ name: String) -> String {
        let name = name.replacingOccurrences(of: "\0", with: "").split(separator: "/").last.map(String.init) ?? ""
        return name.isEmpty || name == "." || name == ".." ? "Attachment" : name
    }
}

public struct SharedImport: Sendable {
    public let directory: IntakeDirectory
    public let files: [URL]
    public let label: String?
}
