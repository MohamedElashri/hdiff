import CGtk
import Foundation

struct ComparisonLibrary: Codable, Equatable {
    struct Recent: Codable, Equatable, Identifiable {
        let paths: [String]
        var favorite = false
        var id: [String] { paths }
        var title: String { paths.map(pathName).joined(separator: " | ") }
    }

    var recents: [Recent] = []
    var repositories: [String] = []

    mutating func remember(_ content: WorkspaceContent) {
        let pair: ComparisonPair
        switch content {
        case let .text(document): pair = document.pair
        case let .image(document): pair = document.pair
        case let .binary(_, source, _): pair = source
        case let .folders(snapshot): remember(paths: snapshot.roots); return
        case let .git(snapshot, _, _): remember(repository: snapshot.reference.root); return
        case let .fileHistory(history): remember(repository: history.reference.root); return
        default: return
        }
        if let paths = pair.sources?.compactMap(\.path), paths.count == 2 { remember(paths: paths) }
    }

    mutating func remember(repository: String) {
        guard !Self.examplePath(repository) else { return }
        repositories.removeAll { $0 == repository }
        repositories.insert(repository, at: 0)
    }

    mutating func toggleFavorite(_ recent: Recent) {
        guard let index = recents.firstIndex(where: { $0.id == recent.id }) else { return }
        recents[index].favorite.toggle()
    }

    private mutating func remember(paths: [String]) {
        guard paths.count == 2, !paths.contains(where: Self.examplePath) else { return }
        let favorite = recents.first { $0.paths == paths }?.favorite == true
        recents.removeAll { $0.paths == paths }
        recents.insert(Recent(paths: paths, favorite: favorite), at: 0)
        if recents.filter({ !$0.favorite }).count > 24,
           let oldest = recents.lastIndex(where: { !$0.favorite }) { recents.remove(at: oldest) }
    }

    private static func examplePath(_ path: String) -> Bool {
        URL(fileURLWithPath: path).pathComponents.contains { $0.hasPrefix("hdiff-tour-") }
    }
}

enum WelcomeSample: String, CaseIterable {
    case text = "Text", merge = "Merge", images = "Images", folders = "Folders", git = "Changesets", history = "File History"

    var description: String {
        switch self {
        case .text: "Review individual changes, jump between hunks, and stage edits to writable files."
        case .merge: "Resolve competing edits from A and B against a common base, then review the merged output."
        case .images: "Compare two renditions with Split or Difference, or sample the same pixel on both sides."
        case .folders: "Expand a folder outline, inspect changed files, and review staged copy operations."
        case .git: "Review a repository’s working copy, index, branches, and commits."
        case .history: "Compare two revisions of a file and review how it changed across commits."
        }
    }

    func open() throws -> WorkspaceContent {
        if self == .text { return .text(try .sample()) }
        if self == .merge {
            let base = SourceInput.text("Base.txt", "Release plan\nPublish on Friday.\nRun validation.\n")
            let a = SourceInput.text("A.txt", "Release plan\nPublish on Thursday.\nRun validation.\n")
            let b = SourceInput.text("B.txt", "Release plan\nPublish on Monday.\nRun validation.\n")
            return try .merge(MergeSources(a: a, base: base, b: b, output: nil))
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("hdiff-tour-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        do {
            switch self {
            case .images:
                let paths = [root.appendingPathComponent("Design A.png"), root.appendingPathComponent("Design B.png")]
                for (side, path) in paths.enumerated() { try makeImage(side, at: path) }
                return try .open(paths[0].path, paths[1].path)
            case .folders:
                let roots = try ["Before", "After"].map { name in
                    let folder = root.appendingPathComponent(name, isDirectory: true)
                    let notes = folder.appendingPathComponent("Notes", isDirectory: true)
                    try FileManager.default.createDirectory(at: notes, withIntermediateDirectories: true)
                    try "# Release\n\(name) the review.\n".write(to: notes.appendingPathComponent("Plan.md"), atomically: true, encoding: .utf8)
                    return folder
                }
                try "Checklist\n".write(to: roots[1].appendingPathComponent("Checklist.txt"), atomically: true, encoding: .utf8)
                return try .open(roots[0].path, roots[1].path)
            case .git, .history:
                return try makeRepository(root)
            case .text, .merge:
                preconditionFailure("The in-memory samples are handled above.")
            }
        } catch {
            try? FileManager.default.removeItem(at: root)
            throw error
        }
    }

    private func makeImage(_ side: Int, at path: URL) throws {
        guard let surface = cairo_image_surface_create(CAIRO_FORMAT_ARGB32, 640, 390), let cr = cairo_create(surface) else {
            throw Core.Failure(message: "Could not create the sample image.")
        }
        defer { cairo_destroy(cr); cairo_surface_destroy(surface) }
        cairo_set_source_rgb(cr, 0.09, 0.14, 0.22)
        cairo_paint(cr)
        cairo_set_source_rgb(cr, 0.42, 0.72, 0.72)
        cairo_arc(cr, Double(278 + 28 * side), 186, 112, 0, 2 * Double.pi)
        cairo_fill(cr)
        cairo_set_source_rgb(cr, side == 0 ? 0.71 : 0.83, 0.56, 0.93)
        cairo_rectangle(cr, 300, 173, 181, 132)
        cairo_fill(cr)
        guard cairo_surface_write_to_png(surface, path.path) == CAIRO_STATUS_SUCCESS else {
            throw Core.Failure(message: "Could not save the sample image.")
        }
    }

    private func makeRepository(_ root: URL) throws -> WorkspaceContent {
        func git(_ arguments: [String]) throws {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = ["git", "-c", "core.hooksPath=/dev/null", "-c", "commit.gpgsign=false",
                                 "-c", "user.name=hdiff Example", "-c", "user.email=example@invalid"] + arguments
            process.currentDirectoryURL = root
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw Core.Failure(message: "Could not create the Git sample. Check that Git is installed.") }
        }
        try git(["init", "--quiet", "--template=", "-b", "main"])
        let file = root.appendingPathComponent("Plan.md")
        for (change, message) in [("Draft the plan", "Draft plan"), ("Review the plan", "Prepare review")] {
            try "# Release plan\n\(change).\n".write(to: file, atomically: true, encoding: .utf8)
            try git(["add", "--", "Plan.md"])
            try git(["commit", "--quiet", "-m", message])
        }
        try "# Release plan\nReview the plan.\nShare the checklist.\n".write(to: file, atomically: true, encoding: .utf8)
        let comparison = try RepositorySnapshot.compare(root.path)
        if self == .history, let row = comparison.rows.first {
            let commits = try comparison.history(row, query: "")
            if commits.count >= 2 { return try .compare(.history(comparison.reference, commits[1], commits[0])) }
        }
        return .git(comparison, "HEAD", "Working Copy")
    }
}
