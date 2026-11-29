import Foundation
import SwiftCrossUI

struct GitWorkingPath: Sendable {
    let root: URL
    let relative: String

    init(file: String) throws {
        let url = URL(fileURLWithPath: file).standardizedFileURL
        let directory = url.deletingLastPathComponent().resolvingSymlinksInPath()
        guard let root = LocalGit.root(containing: directory) else {
            throw Core.Failure(message: "Choose a file inside a Git working copy.")
        }
        let path = directory.appendingPathComponent(url.lastPathComponent).path
        let prefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
        guard path.hasPrefix(prefix), path.count > prefix.count else {
            throw Core.Failure(message: "The file is outside the Git working copy.")
        }
        self.root = root
        relative = String(path.dropFirst(prefix.count))
    }
}

struct GitFileHistory: Sendable {
    let path: String
    let reference: RepositoryReference
    let revisions: [GitCommit]
    private let row: GitRow

    var title: String { pathName(path) }

    static func load(_ path: String) throws -> Self {
        let location = try GitWorkingPath(file: path)
        guard let head = LocalGit.run(["rev-parse", "--verify", "HEAD"], in: location.root)?
            .trimmingCharacters(in: .newlines), GitCommitLookup.isHash(head) else {
            throw Core.Failure(message: "This working copy does not have a Git commit yet.")
        }
        let reference = RepositoryReference(root: location.root.path, resolvedA: head, resolvedB: head, workingTreeHead: head)
        let row = GitRow(a: location.relative, b: location.relative, kind: .same, submodule: nil)
        let revisions = try reference.fileHistory(row, query: "")
        return Self(path: location.root.appendingPathComponent(location.relative).path,
                    reference: reference, revisions: revisions, row: row)
    }

    func search(_ query: String, limit: Int) throws -> [GitCommit] {
        try reference.fileHistory(row, query: query, limit: limit)
    }
}

enum GitCommitLookup {
    static func isHash(_ hash: String) -> Bool {
        (7...64).contains(hash.utf8.count) && hash.utf8.allSatisfy {
            (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
        }
    }

    static func open(_ hash: String, path: String? = nil, repositories: [String] = []) throws -> WorkspaceContent {
        let hash = hash.lowercased()
        guard isHash(hash) else { throw Core.Failure(message: "Enter a Git commit hash of 7 to 64 hexadecimal characters.") }
        let roots: [String]
        if let path, !path.isEmpty {
            let url = URL(fileURLWithPath: path).standardizedFileURL
            var directory: ObjCBool = false
            _ = FileManager.default.fileExists(atPath: url.path, isDirectory: &directory)
            if directory.boolValue {
                guard let root = LocalGit.root(containing: url) else {
                    throw Core.Failure(message: "Choose a Git working copy.")
                }
                roots = [root.path]
            } else {
                roots = [try GitWorkingPath(file: url.path).root.path]
            }
        } else { roots = repositories }
        for root in roots {
            let directory = URL(fileURLWithPath: root, isDirectory: true)
            guard let id = LocalGit.run(["rev-parse", "--verify", "--end-of-options", "\(hash)^{commit}"], in: directory)?
                .trimmingCharacters(in: .newlines), isHash(id) else { continue }
            return try changeset(root, id)
        }
        if roots.isEmpty { throw Core.Failure(message: "Open a Git repository or choose a working copy to search.") }
        throw Core.Failure(message: "Commit \(hash) was not found in the selected repositories.")
    }

    static func changeset(_ root: String, _ id: String) throws -> WorkspaceContent {
        let parent = "Parent of \(id)"
        return .git(try .compare(root, parent, id), parent, id)
    }
}

struct HistoryRevisionList: View {
    let revisions: [GitCommit]
    let width: Double
    let palette: ComparisonPalette
    @Binding var first: GitCommit?
    let comparePrevious: @MainActor @Sendable (GitCommit) -> Void
    let compare: @MainActor @Sendable (GitCommit, GitCommit) -> Void

    var body: some View {
        WorkspaceRows(rows: revisions, width: width, palette: palette, rowHeight: 39) { revision, available in
            Button {
                if let first, first.id != revision.id,
                   let firstIndex = revisions.firstIndex(where: { $0.id == first.id }),
                   let secondIndex = revisions.firstIndex(where: { $0.id == revision.id }) {
                    self.first = nil
                    compare(revisions[max(firstIndex, secondIndex)], revisions[min(firstIndex, secondIndex)])
                } else {
                    first = first == nil ? revision : nil
                }
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(revision.subject).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    Text([String(revision.id.prefix(8)), revision.author, revision.date].compactMap { $0 }
                        .filter { !$0.isEmpty }.joined(separator: "  "))
                        .font(.system(size: 11)).foregroundColor(palette.muted).lineLimit(1)
                }
                .padding(.horizontal, 7)
                .frame(width: max(0, available - 12), height: 39, alignment: .leading)
                .background(first?.id == revision.id ? palette.selectedList : palette.canvas)
            }
            .buttonStyle(.plain)
            .help(revision.body ?? revision.subject)
            .contextActions([
                .init(title: "Compare with Previous", enabled: revision.path != nil) { comparePrevious(revision) },
                .init(title: "Copy Commit Hash") { copyText(revision.id) },
            ])
        }
    }


}

struct GitFileHistoryScreen: View {
    let history: GitFileHistory
    let width: Double
    let palette: ComparisonPalette
    let open: @MainActor @Sendable (WorkspaceContent) -> Void
    @State private var revisions: [GitCommit]
    @State private var first: GitCommit?
    @State private var query = ""
    @State private var submittedQuery = ""
    @State private var limit = 100
    @State private var searching = false
    @State private var notice: String?

    init(history: GitFileHistory, width: Double, palette: ComparisonPalette,
         open: @escaping @MainActor @Sendable (WorkspaceContent) -> Void) {
        self.history = history
        self.width = width
        self.palette = palette
        self.open = open
        _revisions = State(wrappedValue: history.revisions)
    }

    var body: some View {
        VStack(spacing: 0) {
            WorkspaceHeading(title: history.title, detail: "File History", palette: palette) {
                Text(pathName(history.reference.root)).foregroundColor(palette.muted).lineLimit(1)
            }
            HStack(spacing: 8) {
                TextField("Search file history", text: $query).onSubmit { if !searching { search() } }.frame(width: 230)
                Button("Search") { search() }.disabled(searching)
                Text(first == nil ? "Select two revisions" : "Select the second revision").foregroundColor(palette.muted)
                Spacer(minLength: 5)
                if let first {
                    Button("Copy Commit Hash") { copyText(first.id) }
                    Button("Open Changeset") {
                        let root = history.reference.root
                        perform { try GitCommitLookup.changeset(root, first.id) }
                    }
                }
            }
            .padding(8)
            palette.rule.frame(height: 1)
            if revisions.isEmpty {
                Text("No revisions found.").foregroundColor(palette.muted).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HistoryRevisionList(revisions: revisions, width: width, palette: palette, first: $first, comparePrevious: { revision in
                    let reference = history.reference
                    perform { try .compare(.history(reference, reference.previousFileRevision(revision), revision)) }
                }) { a, b in
                    let reference = history.reference
                    perform { try .compare(.history(reference, a, b)) }
                }
                if revisions.count >= limit {
                    Button("Load Older Revisions") { search(older: true) }.disabled(searching).padding(6)
                }
            }
            if let notice { WorkspaceNotice(message: notice, palette: palette) { self.notice = nil } }
        }
    }

    private func perform(_ operation: @escaping @Sendable () throws -> WorkspaceContent) {
        Task {
            do { open(try await Task.detached(priority: .userInitiated) { try operation() }.value) }
            catch { notice = error.localizedDescription }
        }
    }

    private func search(older: Bool = false) {
        let query = older ? submittedQuery : query
        let limit = older ? limit + 50 : 100
        searching = true
        Task { @MainActor in
            defer { searching = false }
            do {
                revisions = try await Task.detached(priority: .userInitiated) { try history.search(query, limit: limit) }.value
                self.limit = limit
                submittedQuery = query
                if !older { first = nil }
                notice = nil
            } catch { notice = error.localizedDescription }
        }
    }
}
