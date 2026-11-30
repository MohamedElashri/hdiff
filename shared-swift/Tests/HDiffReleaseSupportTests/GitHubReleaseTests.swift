import Foundation
import XCTest
@testable import HDiffReleaseSupport

final class GitHubReleaseTests: XCTestCase {
    private let checksum = String(repeating: "a", count: 64)

    private func release(tag: String = "v0.10.0", prerelease: Bool = false,
                         host: String = "github.com", digest: String? = nil, format: ReleaseFormat = .deb) -> Data {
        let repository = "https://\(host)/MohamedElashri/hdiff"
        return Data("""
        {
          "tag_name": "\(tag)",
          "html_url": "\(repository)/releases/tag/\(tag)",
          "draft": false,
          "prerelease": \(prerelease),
          "assets": [{
            "name": "\(format.rawValue)",
            "browser_download_url": "\(repository)/releases/download/\(tag)/\(format.rawValue)",
            "digest": "sha256:\(digest ?? checksum)"
          }]
        }
        """.utf8)
    }

    func testStableReleaseUsesNumericVersionAndExactPackage() throws {
        guard case .available(let update) = try GitHubRelease.check(release(), newerThan: "0.9.2") else {
            return XCTFail("Expected an update")
        }
        XCTAssertEqual(update.version, "0.10.0")
        XCTAssertEqual(try update.asset(for: .deb).checksum, checksum)
        XCTAssertThrowsError(try update.asset(for: .rpm))
        for version in ["0.10.0", "1.0.0"] {
            guard case .upToDate = try GitHubRelease.check(release(), newerThan: version) else {
                return XCTFail("Unexpected update for \(version)")
            }
        }
    }

    func testUnexpectedReleaseAndMissingDigestAreRejected() throws {
        XCTAssertThrowsError(try GitHubRelease.check(release(host: "example.invalid"), newerThan: "0.9.2"))
        XCTAssertThrowsError(try GitHubRelease.check(release(tag: "v0.10.0-rc1"), newerThan: "0.9.2"))
        XCTAssertThrowsError(try GitHubRelease.check(release(prerelease: true), newerThan: "0.9.2"))
        guard case .available(let update) = try GitHubRelease.check(release(digest: "invalid"), newerThan: "0.9.2") else {
            return XCTFail("Expected release information")
        }
        XCTAssertThrowsError(try update.asset(for: .deb))
    }

    func testSHA256ReadsExactFileBytes() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("sample file")
        try Data("abc".utf8).write(to: file)
        XCTAssertEqual(try ReleaseDownload.sha256(file), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    func testMacUpdateArchiveUsesTheReleaseChecksum() throws {
        let digest = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        guard case .available(let update) = try GitHubRelease.check(release(digest: digest, format: .macOSZip), newerThan: nil) else {
            return XCTFail("Expected an update")
        }
        let asset = try update.asset(for: .macOSZip)
        XCTAssertEqual(asset.checksum, digest)
        #if os(macOS)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("changed".utf8).write(to: file)
        XCTAssertThrowsError(try asset.verify(file))
        #endif
    }
}
