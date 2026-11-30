import Glibc
import SwiftCrossUI

/// File identity and ctime detect in-place edits, atomic saves, and replacement at the same path.
struct FileSnapshot: Codable, Equatable, Sendable {
    private struct Version: Codable, Equatable, Sendable {
        let device: UInt64
        let inode: UInt64
        let bytes: Int64
        let seconds: Int
        let nanoseconds: Int

        init?(_ path: String) {
            var info = stat()
            guard stat(path, &info) == 0 else { return nil }
            device = UInt64(info.st_dev)
            inode = UInt64(info.st_ino)
            bytes = Int64(info.st_size)
            seconds = info.st_ctim.tv_sec
            nanoseconds = info.st_ctim.tv_nsec
        }
    }

    let paths: [String]
    private let versions: [Version?]

    init?(_ pair: ComparisonPair) {
        let paths = pair.sources?.compactMap(\.path) ?? []
        guard !paths.isEmpty else { return nil }
        self.init(paths: paths)
    }

    init(paths: [String]) {
        self.paths = paths
        versions = paths.map(Version.init)
    }

    func current() -> Self { Self(paths: paths) }
}

extension View {
    @MainActor
    func onFileChanges(_ snapshot: FileSnapshot?, perform: @escaping @MainActor () async -> Void) -> some View {
        taskWhilePageVisible(id: snapshot) {
            guard var last = snapshot else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(800)) } catch { return }
                let previous = last
                let current = await Task.detached(priority: .utility) { previous.current() }.value
                if Task.isCancelled { return }
                guard current != last else { continue }
                last = current
                await perform()
            }
        }
    }
}
