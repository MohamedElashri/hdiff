import Foundation

public enum HdiffProject {
    public static let repository = URL(string: "https://github.com/MohamedElashri/hdiff")!
    public static let license = repository.appendingPathComponent("blob/main/LICENCE.md")
    public static let author = "Mohamed Elashri"
    public static let description = "Compare text, images, folders, and Git changes, and resolve merges."
}

public enum ReleaseFormat: String, Sendable {
    case dmg = "hdiff-macos-arm64.dmg"
    case macOSZip = "hdiff-macos-arm64.zip"
    case appImage = "hdiff-linux-x86_64.AppImage"
    case deb = "hdiff-linux-x86_64.deb"
    case rpm = "hdiff-linux-x86_64.rpm"
    case portable = "hdiff-linux-x86_64.tar.gz"
}

public enum ReleaseCheck: Sendable {
    case noRelease
    case upToDate
    case available(GitHubRelease)
}

public struct GitHubRelease: Sendable {
    public let version: String
    public let page: URL
    private let assets: [Payload.Asset]

    private struct Payload: Decodable {
        struct Asset: Decodable, Sendable {
            let name: String
            let browser_download_url: URL
            let digest: String?
        }

        let tag_name: String
        let html_url: URL
        let draft: Bool
        let prerelease: Bool
        let assets: [Asset]
    }

    public static func latest(newerThan installed: String?) async throws -> ReleaseCheck {
        let endpoint = URL(string: "https://api.github.com/repos/MohamedElashri/hdiff/releases/latest")!
        #if os(Linux)
        let scratch = try ReleaseCurl.scratch()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let payload = scratch.appendingPathComponent("release.json")
        let response = try ReleaseCurl.get(endpoint, to: payload, timeout: 15,
                                           accept: "application/vnd.github+json", failure: .checkFailed)
        let data = try Data(contentsOf: payload)
        #else
        var request = URLRequest(url: endpoint, timeoutInterval: 15)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("hdiff", forHTTPHeaderField: "User-Agent")
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let (data, rawResponse) = try await session.data(for: request)
        guard let response = rawResponse as? HTTPURLResponse else { throw ReleaseError.checkFailed }
        #endif
        guard response.url == endpoint else { throw ReleaseError.checkFailed }
        if response.statusCode == 404 { return .noRelease }
        guard response.statusCode == 200 else { throw ReleaseError.checkFailed }
        return try check(data, newerThan: installed)
    }

    static func check(_ data: Data, newerThan installed: String?) throws -> ReleaseCheck {
        let payload = try JSONDecoder().decode(Payload.self, from: data)
        let version = String(payload.tag_name.dropFirst())
        let expectedPage = HdiffProject.repository.appendingPathComponent("releases/tag/\(payload.tag_name)")
        guard !payload.draft, !payload.prerelease, payload.tag_name.hasPrefix("v"), let latest = components(version),
              payload.html_url == expectedPage else { throw ReleaseError.invalidRelease }
        if let installed, let current = components(installed), !current.lexicographicallyPrecedes(latest) {
            return .upToDate
        }
        return .available(.init(version: version, page: expectedPage, assets: payload.assets))
    }

    public func asset(for format: ReleaseFormat) throws -> ReleaseDownload {
        let url = HdiffProject.repository.appendingPathComponent("releases/download/v\(version)/\(format.rawValue)")
        guard let asset = assets.first(where: { $0.name == format.rawValue }), asset.browser_download_url == url,
              let digest = asset.digest, digest.hasPrefix("sha256:") else { throw ReleaseError.missingPackage }
        let checksum = String(digest.dropFirst("sha256:".count))
        guard checksum.utf8.count == 64, checksum.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
        else { throw ReleaseError.missingPackage }
        return .init(format: format, version: version, url: url, checksum: checksum)
    }

    private static func components(_ version: String) -> [UInt64]? {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        let numbers = parts.compactMap { part -> UInt64? in
            guard let number = UInt64(part), String(number) == part else { return nil }
            return number
        }
        return parts.count == 3 && numbers.count == 3 ? numbers : nil
    }
}

public struct ReleaseDownload: Sendable {
    public let format: ReleaseFormat
    public let version: String
    public let checksum: String
    private let url: URL

    fileprivate init(format: ReleaseFormat, version: String, url: URL, checksum: String) {
        self.format = format
        self.version = version
        self.url = url
        self.checksum = checksum
    }

    public func verify(_ file: URL) throws {
        guard try Self.sha256(file) == checksum else { throw ReleaseError.checksumMismatch }
    }

    public func save(in downloads: URL) async throws -> URL {
        let files = FileManager.default
        let directory = downloads.appendingPathComponent("hdiff \(version)", isDirectory: true)
        let destination = directory.appendingPathComponent(format.rawValue)
        if files.fileExists(atPath: destination.path) {
            guard try Self.sha256(destination) == checksum else {
                throw ReleaseError.fileExists
            }
            return destination
        }
        #if os(Linux)
        let scratch = try ReleaseCurl.scratch()
        defer { try? files.removeItem(at: scratch) }
        let temporary = scratch.appendingPathComponent("package")
        let response = try ReleaseCurl.get(url, to: temporary, timeout: 600,
                                           accept: "application/octet-stream", failure: .downloadFailed)
        #else
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 600
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        let (temporary, rawResponse) = try await session.download(from: url)
        defer { try? files.removeItem(at: temporary) }
        guard let response = rawResponse as? HTTPURLResponse else { throw ReleaseError.downloadFailed }
        #endif
        guard response.statusCode == 200, response.url?.scheme == "https",
              let host = response.url?.host, ["github.com", "release-assets.githubusercontent.com", "objects.githubusercontent.com"]
                .contains(host) else { throw ReleaseError.downloadFailed }
        try verify(temporary)
        try Task.checkCancellation()
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        try files.moveItem(at: temporary, to: destination)
        return destination
    }

    static func sha256(_ file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let output = Pipe()
        let process = Process()
        #if os(macOS)
        process.executableURL = URL(fileURLWithPath: "/usr/bin/shasum")
        process.arguments = ["-a", "256"]
        #else
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sha256sum")
        #endif
        process.standardInput = handle
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0, let digest = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isWhitespace).first
        else { throw ReleaseError.downloadFailed }
        return String(digest)
    }
}

#if os(Linux)
private enum ReleaseCurl {
    struct Response {
        let statusCode: Int
        let url: URL?
    }

    static func scratch() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        return directory
    }

    // Ubuntu and Fedora supply different libcurl ABIs. Use the system executable on either distribution.
    static func get(_ url: URL, to file: URL, timeout: Int, accept: String, failure: ReleaseError) throws -> Response {
        let executable = URL(fileURLWithPath: "/usr/bin/curl")
        guard FileManager.default.isExecutableFile(atPath: executable.path) else { throw ReleaseError.curlUnavailable }
        let output = Pipe()
        let process = Process()
        process.executableURL = executable
        process.arguments = [
            "--disable", "--silent", "--location", "--max-redirs", "5",
            "--proto", "=https", "--proto-redir", "=https", "--connect-timeout", "15", "--max-time", String(timeout),
            "--user-agent", "hdiff", "--header", "Accept: \(accept)", "--output", file.path,
            "--write-out", "%{response_code}\n%{url_effective}\n", "--", url.absoluteString,
        ]
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let response = String(decoding: data, as: UTF8.self).split(separator: "\n", maxSplits: 1)
        guard process.terminationStatus == 0, response.count == 2, let status = Int(response[0]) else {
            throw failure
        }
        return Response(statusCode: status, url: URL(string: response[1].trimmingCharacters(in: .newlines)))
    }
}
#endif

private enum ReleaseError: LocalizedError {
    case checkFailed, invalidRelease, missingPackage, downloadFailed, checksumMismatch, fileExists, curlUnavailable

    var errorDescription: String? {
        switch self {
        case .checkFailed: "GitHub couldn’t return the latest release. Try again later."
        case .invalidRelease: "GitHub returned unexpected release information."
        case .missingPackage: "This release has no verified package for your installation."
        case .downloadFailed: "The update couldn’t be downloaded or verified."
        case .checksumMismatch: "The downloaded package failed SHA-256 verification."
        case .fileExists: "A file with a different checksum already exists in the update folder in Downloads."
        case .curlUnavailable: "Install curl to check for and download updates on Linux."
        }
    }
}
