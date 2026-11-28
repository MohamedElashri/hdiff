import AppKit
import Foundation
import HDiffIntake

@main
struct Control {
    @MainActor
    static func main() async {
        let arguments = Array(CommandLine.arguments.dropFirst())
        if (arguments.isEmpty && !Arguments.stdinHasDataSource) || arguments == ["--help"] || arguments == ["-h"] {
            print("""
                Usage: hdiffctl [--diff] [--wait|--no-wait] [--label LABEL] A B [FILE ...]
                       hdiffctl --merge [--base BASE] --output OUTPUT A B
                       hdiffctl --changeset --filelist [--relative-path PATH] A B [...]
                       hdiffctl --partial-changeset [--UUID UUID] [--relative-path PATH] A B
                       hdiffctl --git-difftool --relative-path PATH A B
                       hdiffctl --mark-changeset-as-closed UUID

                Use - for standard input, or --no-stdin to ignore a pipe.
                Add --snapshot or --no-snapshot after a file to override temporary-file detection.
                Merges wait for a saved result by default. Comparisons return after launch.
                """)
            return
        }
        let executable = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
        let bundle = executable.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        if arguments == ["--version"] {
            let version = Bundle(url: bundle)?.infoDictionary?["CFBundleShortVersionString"] ?? "development"
            print("hdiffctl \(version)")
            return
        }
        let directory = IntakeDirectory(id: UUID())
        do {
            let command = try Arguments(arguments)
            guard Bundle(url: bundle)?.object(forInfoDictionaryKey: "CFBundleExecutable") as? String == "hdiff" else {
                throw IntakeFailure("Run hdiffctl from inside hdiff.app, or use a symlink to that executable.")
            }
            try directory.create()
            let request = try command.request(in: directory)
            try directory.publish(request)
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = request.action != .finishChangeset
            let app = try await NSWorkspace.shared.open([directory.launchURL], withApplicationAt: bundle,
                                                        configuration: configuration)
            if command.gitBatch {
                // Git can exit before LaunchServices delivers its last URL. Keep the
                // batch's parent alive until the workspace has taken each request.
                let deadline = ContinuousClock.now.advanced(by: .seconds(20))
                while directory.isPending {
                    guard !app.isTerminated, ContinuousClock.now < deadline else {
                        throw IntakeFailure("hdiff did not open the Git comparison request.")
                    }
                    try await Task.sleep(for: .milliseconds(30))
                }
            }
            guard request.wait else { return }
            while true {
                if let status = directory.result() {
                    directory.remove()
                    exit(status)
                }
                if app.isTerminated {
                    directory.remove()
                    throw IntakeFailure("hdiff closed before the request finished.")
                }
                try await Task.sleep(for: .milliseconds(120))
            }
        } catch {
            directory.remove()
            FileHandle.standardError.write(Data("hdiffctl: \(error.localizedDescription)\n".utf8))
            exit(2)
        }
    }
}
