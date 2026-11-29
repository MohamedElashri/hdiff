import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum HdiffProject {
    public static let repository = URL(string: "https://github.com/MohamedElashri/hdiff")!
    public static let license = repository.appendingPathComponent("blob/main/LICENCE.md")
    public static let author = "Mohamed Elashri"
    public static let description = "Compare text, images, folders, and Git changes, and resolve merges."
}

public enum ReleaseFormat: String, Sendable {
    case dmg = "hdiff-macos-arm64.dmg"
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
        var request = URLRequest(url: endpoint, timeoutInterval: 15)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("hdiff", forHTTPHeaderField: "User-Agent")
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.url == endpoint else { throw ReleaseError.checkFailed }
        if http.statusCode == 404 { return .noRelease }
        guard http.statusCode == 200 else { throw ReleaseError.checkFailed }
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
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 600
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        let (temporary, response) = try await session.download(from: url)
        defer { try? files.removeItem(at: temporary) }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, http.url?.scheme == "https",
              let host = http.url?.host, ["github.com", "release-assets.githubusercontent.com", "objects.githubusercontent.com"]
                .contains(host) else { throw ReleaseError.downloadFailed }
        guard try Self.sha256(temporary) == checksum else { throw ReleaseError.checksumMismatch }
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

private enum ReleaseError: LocalizedError {
    case checkFailed, invalidRelease, missingPackage, downloadFailed, checksumMismatch, fileExists

    var errorDescription: String? {
        switch self {
        case .checkFailed: "GitHub couldn’t return the latest release. Try again later."
        case .invalidRelease: "GitHub returned unexpected release information."
        case .missingPackage: "This release has no verified package for your installation."
        case .downloadFailed: "The update couldn’t be downloaded or verified."
        case .checksumMismatch: "The downloaded package failed SHA-256 verification."
        case .fileExists: "A file with a different checksum already exists in the update folder in Downloads."
        }
    }
}
