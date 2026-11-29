import Foundation
import Glibc

enum ExternalText {
    static func validIdentifier(_ value: String) -> Bool {
        (1...80).contains(value.utf8.count) && value.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }
    }

    static func read(_ stream: FileHandle) throws -> String {
        let maximum = 8 * 1024 * 1024
        var data = Data()
        while data.count <= maximum {
            let block = try stream.read(upToCount: min(65_536, maximum + 1 - data.count)) ?? Data()
            if block.isEmpty { break }
            data.append(block)
        }
        guard data.count <= maximum, let text = String(data: data, encoding: .utf8), !text.utf8.contains(0) else {
            throw Core.Failure(message: "Shared text must be UTF-8, contain no NUL bytes, and be at most 8 MiB.")
        }
        return text
    }

    static func take(_ token: String) throws -> String {
        guard UUID(uuidString: token) != nil, !token.contains("/") else {
            throw Core.Failure(message: "The shared text link is invalid.")
        }
        let runtime = ProcessInfo.processInfo.environment["XDG_RUNTIME_DIR"].flatMap { $0.hasPrefix("/") ? $0 : nil } ?? "/tmp"
        let directory = runtime + "/hdiff-intake-" + String(getuid())
        let folder = Glibc.open(directory, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard folder >= 0 else { throw Core.Failure(message: "This shared text is no longer available.") }
        defer { _ = Glibc.close(folder) }
        var status = stat()
        guard fstat(folder, &status) == 0, status.st_uid == getuid(), status.st_mode & 0o077 == 0 else {
            throw Core.Failure(message: "The shared text directory must be private.")
        }
        let file = openat(folder, token, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard file >= 0 else { throw Core.Failure(message: "This shared text is no longer available.") }
        let stream = FileHandle(fileDescriptor: file, closeOnDealloc: true)
        defer { try? stream.close() }
        guard fstat(file, &status) == 0, status.st_uid == getuid(), status.st_nlink == 1,
              status.st_mode & S_IFMT == S_IFREG, status.st_mode & 0o077 == 0,
              unlinkat(folder, token, 0) == 0 else {
            throw Core.Failure(message: "The shared text file is invalid or has already been used.")
        }
        return try read(stream)
    }
}
