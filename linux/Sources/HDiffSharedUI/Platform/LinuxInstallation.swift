import Foundation
import HDiffReleaseSupport

struct LinuxInstallation: Sendable {
    enum Method: String, Sendable {
        case installer, portable, appimage, deb, rpm, source

        var label: String {
            switch self {
            case .installer: "User-local installer"
            case .portable: "Portable archive"
            case .appimage: "AppImage"
            case .deb: "DEB package"
            case .rpm: "RPM package"
            case .source: "Source build"
            }
        }

        var releaseFormat: ReleaseFormat? {
            switch self {
            case .installer, .portable: .portable
            case .appimage: .appImage
            case .deb: .deb
            case .rpm: .rpm
            case .source: nil
            }
        }

        var instructions: String {
            switch self {
            case .installer: "Update verified. Install it into your existing user-local installation."
            case .portable: "Archive verified. Extract it into a new directory and launch hdiff from there."
            case .appimage: "AppImage verified. Quit hdiff, then use the downloaded AppImage in place of your current one."
            case .deb: "DEB verified. Open it with your software installer, or run sudo apt install ./hdiff-linux-x86_64.deb from its folder."
            case .rpm: "RPM verified. Open it with your software installer, or run sudo dnf install ./hdiff-linux-x86_64.rpm from its folder."
            case .source: "Update your checkout and rebuild, or download a package from the release notes."
            }
        }
    }

    let version: String?
    let method: Method
    let directory: URL
    var icon: URL { directory.appendingPathComponent("hdiff.png") }

    static func current() -> Self {
        let path = (try? FileManager.default.destinationOfSymbolicLink(atPath: "/proc/self/exe")) ?? CommandLine.arguments[0]
        let directory = URL(fileURLWithPath: path).deletingLastPathComponent()
        return .init(directory: directory)
    }

    init(directory: URL) {
        self.directory = directory
        let file = directory.appendingPathComponent("hdiff-build-info")
        let lines = (try? String(contentsOf: file, encoding: .utf8))?.split(whereSeparator: \.isNewline) ?? []
        version = lines.first.map(String.init)
        method = lines.dropFirst().first.flatMap { Method(rawValue: String($0)) } ?? .source
    }

    func updatedExecutable(version: String) -> URL? {
        let installed = Self(directory: directory)
        let executable = directory.appendingPathComponent("hdiff")
        guard version != self.version, installed.version == version, installed.method == method,
              FileManager.default.isExecutableFile(atPath: executable.path) else { return nil }
        return executable
    }

    func install(_ package: URL, checksum: String) throws {
        let root = directory.deletingLastPathComponent().deletingLastPathComponent()
        let script = root.appendingPathComponent("install.sh")
        let prefixFile = directory.appendingPathComponent("hdiff-install-prefix")
        guard method == .installer, let version,
              let prefix = try? String(contentsOf: prefixFile, encoding: .utf8), prefix.hasPrefix("/"),
              URL(fileURLWithPath: prefix).appendingPathComponent("lib/hdiff/target/release")
                .resolvingSymlinksInPath().standardizedFileURL.path == directory.standardizedFileURL.path,
              FileManager.default.isExecutableFile(atPath: script.path) else {
            throw Core.Failure(message: "Couldn’t locate the user-local hdiff installer.")
        }
        let output = Pipe()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [script.path, "--archive", package.path, checksum]
        var environment = ProcessInfo.processInfo.environment
        environment["HDIFF_INSTALL_PREFIX"] = prefix
        environment["HDIFF_UPDATE_FROM"] = version
        process.environment = environment
        process.standardOutput = FileHandle.nullDevice
        process.standardError = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let detail = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw Core.Failure(message: detail.isEmpty ? "The update couldn’t be installed." : detail)
        }
    }
}
