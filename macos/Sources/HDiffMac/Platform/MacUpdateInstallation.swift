import Darwin
import Foundation
import HDiffReleaseSupport

enum MacUpdateInstallation {
    static func canInstall(in bundle: URL) -> Bool {
        let parent = bundle.deletingLastPathComponent()
        return bundle.pathExtension == "app" && FileManager.default.isWritableFile(atPath: parent.path)
            && (try? parent.resourceValues(forKeys: [.volumeSupportsSwapRenamingKey]).volumeSupportsSwapRenaming) == true
    }

    static func install(_ file: URL, asset: ReleaseDownload, at bundle: URL, replacing version: String?) throws {
        let files = FileManager.default
        let parent = bundle.deletingLastPathComponent()
        guard asset.format == .macOSZip, canInstall(in: bundle) else {
            throw Failure("This app can’t be replaced here. Download the disk image to update manually.")
        }
        let lock = parent.appendingPathComponent(".\(bundle.lastPathComponent).update.lock")
        do { try files.createDirectory(at: lock, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]) }
        catch { throw Failure("Couldn’t prepare the update in this folder. Download the disk image to update manually.") }
        defer { try? files.removeItem(at: lock) }

        let archive = lock.appendingPathComponent("update.zip")
        try files.copyItem(at: file, to: archive)
        let properties = try archive.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard properties.isRegularFile == true, properties.isSymbolicLink != true else {
            throw Failure("The downloaded update isn’t a regular file.")
        }
        try asset.verify(archive)

        let contents = lock.appendingPathComponent("contents", isDirectory: true)
        try files.createDirectory(at: contents, withIntermediateDirectories: false)
        try run("/usr/bin/ditto", ["-x", "-k", archive.path, contents.path],
                failure: "Couldn’t extract the verified update.")
        let replacement = contents.appendingPathComponent("hdiff.app", isDirectory: true)
        guard try replacement.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true,
              matches(replacement, version: asset.version),
              files.isExecutableFile(atPath: replacement.appendingPathComponent("Contents/MacOS/hdiff").path) else {
            throw Failure("The archive doesn’t contain the expected hdiff version.")
        }
        try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", replacement.path],
                failure: "The updated app’s code signature couldn’t be verified.")
        guard let version, matches(bundle, version: version) else {
            throw Failure("The installation has changed. Reopen hdiff and check for updates again.")
        }
        // Both bundles are on the same volume. A failed exchange leaves the installed app in place.
        guard renamex_np(replacement.path, bundle.path, UInt32(RENAME_SWAP)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    private static func matches(_ bundle: URL, version: String) -> Bool {
        guard let data = try? Data(contentsOf: bundle.appendingPathComponent("Contents/Info.plist")),
              let info = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] else {
            return false
        }
        return info["CFBundleIdentifier"] as? String == "org.hdiff.app"
            && info["CFBundleShortVersionString"] as? String == version
    }

    private static func run(_ executable: String, _ arguments: [String], failure: String) throws {
        let command = Process()
        command.executableURL = URL(fileURLWithPath: executable)
        command.arguments = arguments
        command.standardOutput = FileHandle.nullDevice
        command.standardError = FileHandle.nullDevice
        try command.run()
        command.waitUntilExit()
        guard command.terminationStatus == 0 else { throw Failure(failure) }
    }

    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }
}
