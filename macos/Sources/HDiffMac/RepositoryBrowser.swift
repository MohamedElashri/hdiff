import AppKit
import SwiftUI

private enum GitEndpoint {
    static let head = "HEAD"
    static let index = "Git Index"
    static let empty = "Empty Tree"
    static let worktree = "Working Copy"
}

private struct RepositoryLocation: Decodable, Sendable { let root: String }

struct GitHostedRemote: Codable, Identifiable, Sendable {
    enum Provider: String, Codable, Sendable {
        case github, gitlab, bitbucket

        var title: String {
            switch self {
            case .github: "GitHub"
            case .gitlab: "GitLab"
            case .bitbucket: "Bitbucket"
            }
        }
    }

    struct RelatedLink: Identifiable {
        let title: String
        let url: URL
        var id: URL { url }
    }

    let name: String
    let base: URL
    let provider: Provider
    var id: String { name }

    func commitURL(_ hash: String) -> URL {
        let path = provider == .gitlab ? "-/commit" : provider == .bitbucket ? "commits" : "commit"
        return base.appending(path: path).appending(path: hash)
    }

    func branchURL(_ branch: String) -> URL {
        let path = provider == .gitlab ? "-/tree" : provider == .bitbucket ? "src" : "tree"
        return base.appending(path: path).appending(path: branch)
    }

    func links(in text: String) -> [RelatedLink] {
        guard let pattern = try? NSRegularExpression(pattern: #"(?<![\w#])(?:#[0-9]+|[a-fA-F0-9]{7,64})(?!\w)"#) else { return [] }
        var seen: Set<URL> = []
        return pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            guard let range = Range(match.range, in: text) else { return nil }
            let reference = String(text[range])
            let link: RelatedLink
            if reference.hasPrefix("#") {
                let path = provider == .gitlab ? "-/issues" : "issues"
                link = RelatedLink(title: "Issue \(reference)", url: base.appending(path: path).appending(path: String(reference.dropFirst())))
            } else {
                link = RelatedLink(title: "Commit \(reference.prefix(8))", url: commitURL(reference))
            }
            return seen.insert(link.url).inserted ? link : nil
        }
    }

    static func preferred(in root: String, from remotes: [Self]) -> Self? {
        let name = UserDefaults.standard.string(forKey: preferenceKey(for: root))
        return remotes.first { $0.name == name } ?? remotes.first
    }

    func makePreferred(in root: String) {
        UserDefaults.standard.set(name, forKey: Self.preferenceKey(for: root))
    }

    private static func preferenceKey(for root: String) -> String { "hdiff.hostedRemote.\(root)" }
}

private struct BrowserSnapshot: Decodable, Sendable {
    struct Status: Decodable, Sendable {
        let all: Int
        let staged: Int
        let unstaged: Int
    }

    let root: String
    let branch: String?
    let head: String?
    let status: Status
    let references: [BrowserReference]
    let hostedRemotes: [GitHostedRemote]
    let worktrees: [BrowserWorktree]
    let commits: [BrowserCommit]
    let cursor: String?
    let hasMore: Bool
    let nextSkip: Int
    let matchingCommitIds: [String]
}

private struct BrowserWorktree: Decodable, Identifiable, Sendable {
    let root: String
    let head: String?
    let branch: String?
    let available: Bool

    var id: String { root }
    var url: URL { URL(fileURLWithPath: root, isDirectory: true) }
    var endpoint: String { GitWorktreeEndpoint.revision(at: root) }
    var title: String {
        let name = url.lastPathComponent
        if let branch { return "\(name) · \(branch)" }
        if let head { return "\(name) · \(head.prefix(8))" }
        return name
    }
}

private struct BrowserReference: Decodable, Identifiable, Sendable {
    let id: String
    let target: String

    var name: String { String(id.split(separator: "/", maxSplits: 2).last ?? Substring(id)) }
    var kind: String { String(id.split(separator: "/", maxSplits: 2).dropFirst().first ?? "") }
}

private struct BrowserCommit: Decodable, Identifiable, Sendable {
    let id: String
    let parents: [String]
    let author: String
    let email: String
    let date: String
    let subject: String
    let body: String

    var title: String { subject.isEmpty ? "(No Subject)" : subject }
    var shortID: String { String(id.prefix(8)) }
    var parsedDate: Date? { try? Date(date, strategy: .iso8601) }
    var shortDate: String {
        parsedDate?.formatted(.dateTime.year().month(.abbreviated).day()) ?? date
    }

}

private struct BrowserHistoryRequest: Equatable {
    let reference: String
    let reload: UUID
    let query: String
    let surrounding: Bool
}

private struct GitRecent: Codable, Identifiable {
    let root: String
    let a: String
    let b: String
    let path: String?
    let title: String

    var id: [String] { [root, a, b, path ?? ""] }

    private static let key = "hdiff.recentGitComparisons"

    static func load() -> [Self] {
        guard let data = UserDefaults.standard.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([Self].self, from: data)) ?? []
    }

    static func save(_ values: [Self]) {
        if let data = try? JSONEncoder().encode(Array(values.prefix(100))) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    static func label(for endpoint: String) -> String {
        let value = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty || value.localizedCaseInsensitiveCompare("Working Tree") == .orderedSame {
            return GitEndpoint.worktree
        }
        if let path = GitWorktreeEndpoint.path(in: value) {
            return "\(GitEndpoint.worktree) · \(URL(fileURLWithPath: path).lastPathComponent)"
        }
        if value.hasPrefix("refs/") {
            return value.split(separator: "/", maxSplits: 2).last.map(String.init) ?? value
        }
        if value.hasPrefix("Parent of ") {
            return "Parent of \(label(for: String(value.dropFirst("Parent of ".count))))"
        }
        return value.count > 8 && value.allSatisfy(\.isHexDigit) ? String(value.prefix(8)) : value
    }
}

struct RepositoryBrowser: View {
    let workspace: Workspace
    let parent: WorkspaceTab
    let root: URL
    let range: (from: String, to: String)?

    @Environment(\.dismiss) private var dismiss
    @ViewState private var snapshot: BrowserSnapshot?
    @ViewState private var commits: [BrowserCommit] = []
    @ViewState private var selection: Set<String> = []
    @ViewState private var reference: String
    @ViewState private var query = ""
    @ViewState private var filterCommits = true
    @ViewState private var reload = UUID()
    @ViewState private var request = UUID()
    @ViewState private var displayedRequest: BrowserHistoryRequest?
    @ViewState private var busy = false
    @ViewState private var error: String?
    @ViewState private var showCompare = false
    @ViewState private var comparisonRoot: URL?
    @ViewState private var preferredRemote: GitHostedRemote?
    @ViewState private var from = GitEndpoint.head
    @ViewState private var to = ""
    @ViewState private var recent: [GitRecent] = []

    init(workspace: Workspace, parent: WorkspaceTab, root: URL, range: (from: String, to: String)? = nil) {
        self.workspace = workspace
        self.parent = parent
        self.root = root
        self.range = range
        _reference = ViewState(initialValue: range?.to ?? GitEndpoint.head)
    }

    private var resolvedRoot: URL { snapshot.map { URL(fileURLWithPath: $0.root, isDirectory: true) } ?? root }
    private var selectedCommits: [BrowserCommit] { commits.filter { selection.contains($0.id) } }
    private var historyRequest: BrowserHistoryRequest {
        BrowserHistoryRequest(reference: reference, reload: reload,
                              query: query.trimmingCharacters(in: .whitespacesAndNewlines), surrounding: !filterCommits)
    }
    private var references: [BrowserReference] { snapshot?.references ?? [] }
    private var worktrees: [BrowserWorktree] { snapshot?.worktrees ?? [] }
    private var branch: String {
        snapshot?.branch ?? snapshot?.head.map { "Detached HEAD \($0.prefix(8))" } ?? GitEndpoint.head
    }
    private var referenceTitle: String {
        reference == GitEndpoint.head ? branch : references.first { $0.id == reference }?.name ?? reference
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(range == nil ? resolvedRoot.lastPathComponent : "Changeset Commits").font(.headline)
                    Text(range.map { "\(GitRecent.label(for: $0.from)) → \(GitRecent.label(for: $0.to))" } ?? resolvedRoot.path)
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                Button("Reveal in Finder", systemImage: "folder") {
                    NSWorkspace.shared.activateFileViewerSelecting([resolvedRoot])
                }.labelStyle(.iconOnly).help("Reveal in Finder")
                Button("Open in Terminal", systemImage: "terminal", action: openTerminal)
                    .labelStyle(.iconOnly).help("Open in Terminal")
                Button("Refresh", systemImage: "arrow.clockwise") { reload = UUID() }
                    .labelStyle(.iconOnly).help("Refresh")
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding(14).comparisonBar()
            Divider()
            if let snapshot, range == nil {
                workingCopy(snapshot)
                Divider()
            }
            if range == nil, !recent.isEmpty {
                recentComparisons
                Divider()
            }
            historyToolbar
            Divider()
            HSplitView {
                historyList.frame(minWidth: 300, idealWidth: 380, maxWidth: .infinity)
                details.frame(minWidth: 270, idealWidth: 300, maxWidth: .infinity, maxHeight: .infinity)
            }.frame(maxHeight: .infinity)
            Divider()
            HStack {
                if let error {
                    Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red)
                        .lineLimit(1).help(error)
                } else {
                    let count = query.isEmpty || !filterCommits ? "\(commits.count) commits" : "\(commits.count) matching commits"
                    Text(count).foregroundStyle(.secondary)
                }
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                if snapshot?.hasMore == true {
                    let searching = !historyRequest.query.isEmpty
                    Button(searching ? "Find More Matches" : "Load Older Commits") {
                        Task { await load(reset: false) }
                    }.disabled(busy || displayedRequest != historyRequest)
                }
            }.font(.callout).padding(10).comparisonBar()
        }
        .frame(minWidth: 720, idealWidth: 860, minHeight: 460, idealHeight: 590)
        .task(id: historyRequest) {
            if !historyRequest.query.isEmpty {
                do { try await Task.sleep(for: .milliseconds(240)) }
                catch { return }
            }
            await load(reset: true)
        }
    }

    private func workingCopy(_ snapshot: BrowserSnapshot) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Label(branch, systemImage: "arrow.triangle.branch").font(.callout.weight(.semibold)).lineLimit(1)
                Text(snapshot.status.all == 0 ? "No working copy changes" : "Working Copy Changes")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            let base = snapshot.head == nil ? GitEndpoint.empty : GitEndpoint.head
            let linked = worktrees.filter { $0.root != snapshot.root }
            if !linked.isEmpty {
                Menu("Worktrees", systemImage: "rectangle.split.3x1") {
                    ForEach(linked) { worktree in worktreeActions(worktree) }
                }.fixedSize()
            }
            Button("All (\(snapshot.status.all))") { open(base, "") }.disabled(snapshot.status.all == 0)
            Button("Staged (\(snapshot.status.staged))") { open(base, GitEndpoint.index) }
                .disabled(snapshot.status.staged == 0)
            Button("Unstaged (\(snapshot.status.unstaged))") { open(GitEndpoint.index, "") }
                .disabled(snapshot.status.unstaged == 0)
        }.padding(.horizontal, 14).padding(.vertical, 9)
    }

    private func worktreeActions(_ worktree: BrowserWorktree) -> some View {
        Menu(worktree.title) {
            Text(worktree.root)
            Divider()
            Button("Open Working Copy Changes") { open(GitEndpoint.head, "", in: worktree.url) }
            Button("Open Staged Changes") { open(GitEndpoint.head, GitEndpoint.index, in: worktree.url) }
            Button("Open Unstaged Changes") { open(GitEndpoint.index, "", in: worktree.url) }
            Divider()
            if let head = worktree.head {
                Button("Compare HEAD to \(referenceTitle)") { open(reference, head) }
            }
            Button("Compare Working Copy to \(referenceTitle)") { open(reference, worktree.endpoint) }
            Button("Compare Working Copies") { open(GitEndpoint.worktree, worktree.endpoint) }
            Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([worktree.url]) }
        }.disabled(!worktree.available)
    }

    private var recentComparisons: some View {
        HStack(spacing: 10) {
            Text("Recent Comparisons").font(.callout.weight(.semibold)).fixedSize()
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    ForEach(recent) { record in
                        let title = record.root == resolvedRoot.path ? record.title : "\(URL(fileURLWithPath: record.root).lastPathComponent) · \(record.title)"
                        Button(title) { open(record) }
                            .lineLimit(1).frame(maxWidth: 250).help(title)
                            .contextMenu {
                                Button("Open Comparison") { open(record) }
                                Button("Invert and Open") { open(record, inverted: true) }
                                if record.path == nil {
                                    Button("Edit and Open…") {
                                        from = record.a
                                        to = record.b
                                        comparisonRoot = URL(fileURLWithPath: record.root, isDirectory: true)
                                        showCompare = true
                                    }
                                }
                                Button("Remove from Recent Comparisons") { remove(record) }
                            }
                    }
                }
            }.scrollIndicators(.hidden)
        }.padding(.horizontal, 14).padding(.vertical, 7)
    }

    private var historyToolbar: some View {
        HStack(spacing: 8) {
            if range == nil {
                Menu(referenceTitle) {
                    Button("Current Revision") { reference = GitEndpoint.head }
                    referenceGroups { reference = $0 }
                }.menuStyle(.borderlessButton).fixedSize().help("Show commits for a branch or tag")
            } else {
                Text("Commit History").font(.callout.weight(.semibold))
            }
            Spacer(minLength: 8)
            Picker("Search Mode", selection: $filterCommits) {
                Text("Filter").tag(true)
                Text("Select").tag(false)
            }.labelsHidden().pickerStyle(.segmented).fixedSize()
            TextField("Search commits", text: $query)
                .textFieldStyle(.roundedBorder).frame(minWidth: 125, idealWidth: 175, maxWidth: 220)
            Button("Custom Comparison", systemImage: "arrow.left.arrow.right") {
                comparisonRoot = nil
                showCompare.toggle()
            }.disabled(snapshot == nil).popover(isPresented: $showCompare, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 10) {
                    endpoint("From", value: $from)
                    endpoint("To", value: $to)
                    Button("Open Comparison") { open(from, to, in: comparisonRoot) }
                        .buttonStyle(.borderedProminent).disabled(from.trimmingCharacters(in: .whitespaces).isEmpty)
                }.padding(14)
            }
        }.padding(.horizontal, 14).padding(.vertical, 7)
    }

    private var historyList: some View {
        List(commits, selection: $selection) { commit in
            VStack(alignment: .leading, spacing: 4) {
                Text(commit.title).lineLimit(2)
                HStack(spacing: 7) {
                    Text(commit.shortID).font(.caption.monospaced())
                    Text(commit.author).lineLimit(1)
                    Spacer(minLength: 2)
                    Text(commit.shortDate).monospacedDigit()
                }.font(.caption).foregroundStyle(.secondary)
            }.padding(.vertical, 4).tag(commit.id)
        }.listStyle(.sidebar)
            .contextMenu(forSelectionType: String.self) { identifiers in
                let commits = self.commits.filter { identifiers.contains($0.id) }
                if let commit = commits.first, commits.count == 1 {
                    Button("Open Changeset") { openCommit(commit) }
                    Button("Copy Commit Hash") { copyHash(commit.id) }
                    if let remote = preferredRemote {
                        Link("Open Commit on \(remote.provider.title)", destination: remote.commitURL(commit.id))
                    }
                } else if commits.count == 2 {
                    Button("Compare Selected Commits") { compare(commits) }
                }
            } primaryAction: { identifiers in
                let commits = self.commits.filter { identifiers.contains($0.id) }
                if let commit = commits.first, commits.count == 1 { openCommit(commit) }
                if commits.count == 2 { compare(commits) }
            }
            .overlay {
                if commits.isEmpty {
                    if busy { LoadingView(text: "Reading commit history…") }
                    else { Text(query.isEmpty ? "No commits" : "No matching commits").foregroundStyle(.secondary) }
                }
            }
    }

    @ViewBuilder private var details: some View {
        if let commit = selectedCommits.first, selectedCommits.count == 1 {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(commit.title).font(.headline).textSelection(.enabled)
                    LabeledContent("Author", value: commit.email.isEmpty ? commit.author : "\(commit.author) <\(commit.email)>")
                    LabeledContent("Date", value: commit.parsedDate?.formatted(date: .abbreviated, time: .shortened) ?? commit.date)
                    LabeledContent("Commit", value: commit.id).font(.caption.monospaced())
                    if !commit.parents.isEmpty {
                        LabeledContent("Parents", value: commit.parents.map { String($0.prefix(8)) }.joined(separator: ", "))
                    }
                    let matching = references.filter { $0.target == commit.id }
                    if !matching.isEmpty { LabeledContent("References", value: matching.map(\.name).joined(separator: ", ")) }
                    if !commit.body.isEmpty {
                        Divider()
                        Text(commit.body).font(.callout).textSelection(.enabled)
                    }
                    HStack {
                        Button("Open Changeset") { openCommit(commit) }.buttonStyle(.borderedProminent)
                        if commit.parents.count > 1 {
                            Menu("Compare with Parent") {
                                ForEach(commit.parents, id: \.self) { parent in
                                    Button(String(parent.prefix(8))) { open(parent, commit.id) }
                                }
                            }.fixedSize()
                        }
                        Button("Copy Hash") { copyHash(commit.id) }
                    }
                    if let remote = preferredRemote { hostingLinks(for: commit, remote: remote, references: matching) }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(16)
            }
        } else if selectedCommits.count == 2 {
            EmptyState(icon: "arrow.left.arrow.right", title: "Compare two commits") {
                Button("Open Comparison") { compare(selectedCommits) }.buttonStyle(.borderedProminent)
            }
        } else {
            EmptyState(icon: "point.3.connected.trianglepath.dotted", title: "Select a commit") {}
        }
    }

    private func hostingLinks(for commit: BrowserCommit, remote: GitHostedRemote, references: [BrowserReference]) -> some View {
        HStack(spacing: 8) {
            Link("Open Commit on \(remote.provider.title)", destination: remote.commitURL(commit.id))
            let links = remote.links(in: "\(commit.title)\n\(commit.body)")
            let branches = references.filter { $0.kind == "heads" }
            if !links.isEmpty || !branches.isEmpty {
                Menu("Related Links") {
                    ForEach(links) { item in Link(item.title, destination: item.url) }
                    ForEach(branches) { branch in Link(branch.name, destination: remote.branchURL(branch.name)) }
                }.fixedSize()
            }
            if let snapshot, snapshot.hostedRemotes.count > 1 {
                Menu("Repository Remote", systemImage: "gearshape") {
                    ForEach(snapshot.hostedRemotes) { candidate in
                        Button("\(candidate.name) · \(candidate.provider.title)") {
                            candidate.makePreferred(in: snapshot.root)
                            preferredRemote = candidate
                        }
                    }
                }.labelStyle(.iconOnly).fixedSize()
            }
        }.font(.callout)
    }

    private func endpoint(_ title: String, value: Binding<String>) -> some View {
        HStack(spacing: 8) {
            Text(title).frame(width: 37, alignment: .leading)
            TextField(title == "To" ? GitEndpoint.worktree : "Revision", text: value)
                .textFieldStyle(.roundedBorder).frame(width: 200).accessibilityLabel(title)
            Menu("Choose Revision") {
                Button(GitEndpoint.worktree) { value.wrappedValue = GitEndpoint.worktree }
                let linked = worktrees.filter { $0.available && $0.root != (comparisonRoot ?? resolvedRoot).path }
                if !linked.isEmpty {
                    Menu("Linked Working Copies") {
                        ForEach(linked) { worktree in Button(worktree.title) { value.wrappedValue = worktree.endpoint } }
                    }
                }
                Button("Current Revision") { value.wrappedValue = GitEndpoint.head }
                Button("Git Index") { value.wrappedValue = GitEndpoint.index }
                referenceGroups { value.wrappedValue = $0 }
            }.fixedSize()
        }
    }

    @ViewBuilder private func referenceGroups(_ choose: @escaping (String) -> Void) -> some View {
        ForEach(["heads", "remotes", "tags"], id: \.self) { kind in
            let group = references.filter { $0.kind == kind }
            if !group.isEmpty {
                Menu(kind == "heads" ? "Branches" : kind == "remotes" ? "Remote Branches" : "Tags") {
                    ForEach(group) { ref in Button(ref.name) { choose(ref.id) } }
                }
            }
        }
    }

    private func open(_ a: String, _ b: String, in checkout: URL? = nil) {
        dismiss()
        workspace.openGitChangeset(root: checkout ?? resolvedRoot, a: a, b: b, parent: parent.id)
    }

    private func open(_ record: GitRecent, inverted: Bool = false) {
        dismiss()
        let a = inverted ? (record.b.isEmpty ? GitEndpoint.worktree : record.b) : record.a
        let b = inverted ? record.a : record.b
        let checkout = URL(fileURLWithPath: record.root, isDirectory: true)
        workspace.openGitChangeset(root: checkout, a: a, b: b, parent: parent.id, path: record.path)
    }

    private func remove(_ record: GitRecent) {
        GitRecent.save(GitRecent.load().filter { $0.id != record.id })
        recent.removeAll { $0.id == record.id }
    }

    private func openCommit(_ commit: BrowserCommit) {
        dismiss()
        workspace.openGitCommit(root: resolvedRoot, revision: commit.id, parent: parent.id)
    }

    private func compare(_ commits: [BrowserCommit]) {
        guard commits.count == 2 else { return }
        open(commits[1].id, commits[0].id)
    }

    private func copyHash(_ hash: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(hash, forType: .string)
    }

    private func openTerminal() {
        guard let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else { return }
        NSWorkspace.shared.open([resolvedRoot], withApplicationAt: terminal,
                                configuration: NSWorkspace.OpenConfiguration(), completionHandler: nil)
    }

    @MainActor private func load(reset: Bool) async {
        let current = historyRequest
        if !reset, displayedRequest != current { return }
        let token = UUID()
        request = token
        busy = true
        error = nil
        if reset {
            commits = []
            selection = []
        }
        var parameters: [String: Any] = ["root": resolvedRoot.path, "reference": current.reference,
                                         "skip": reset ? 0 : snapshot?.nextSkip ?? 0, "surrounding": current.surrounding]
        if !current.query.isEmpty { parameters["query"] = current.query }
        if let exclude = range?.from { parameters["exclude"] = exclude }
        if !reset, let cursor = snapshot?.cursor { parameters["after"] = cursor }
        defer { if request == token { busy = false } }
        do {
            let result: BrowserSnapshot = try await Core.request("repository_browser", parameters)
            guard request == token, historyRequest == current, !Task.isCancelled else { return }
            displayedRequest = current
            snapshot = result
            preferredRemote = GitHostedRemote.preferred(in: result.root, from: result.hostedRemotes)
            commits.append(contentsOf: result.commits)
            let worktreePaths = Set([result.root] + result.worktrees.filter(\.available).map(\.root))
            recent = Array(GitRecent.load().filter { worktreePaths.contains($0.root) }.prefix(8))
            selection.formUnion(result.matchingCommitIds)
        } catch {
            guard request == token, !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
    }
}

extension Workspace {
    func repositoryRoot(containing url: URL) async throws -> URL {
        let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        let directory = isDirectory ? url : url.deletingLastPathComponent()
        let result: RepositoryLocation = try await Core.request("repository_root", ["root": directory.path])
        return URL(fileURLWithPath: result.root, isDirectory: true)
    }

    @discardableResult
    func openGitCommit(root: URL, revision: String, parent: UUID?) -> WorkspaceTab {
        openGitChangeset(root: root, a: "Parent of \(revision)", b: revision, parent: parent)
    }

    @discardableResult
    func openGitChangeset(root: URL, a: String, b: String, parent: UUID?, path: String? = nil) -> WorkspaceTab {
        let child = parent == nil ? incomingTab(mode: .git) : new(.git, parent: parent)
        child.gitRoot = root
        child.refA = a
        child.refB = b
        child.gitPath = path
        child.showHistory = path != nil
        refreshGit(child)
        return child
    }

    func rememberGitComparison(_ snapshot: RepoSnapshot, a: String, b: String, path: String?) {
        guard !snapshot.rows.isEmpty else { return }
        let label = "\(GitRecent.label(for: a)) ↔ \(GitRecent.label(for: b))"
        let title = path.map { "\(URL(fileURLWithPath: $0).lastPathComponent) · \(label)" } ?? label
        let record = GitRecent(root: snapshot.root, a: snapshot.resolvedA, b: snapshot.resolvedB ?? "", path: path, title: title)
        var records = GitRecent.load()
        records.removeAll { $0.id == record.id }
        records.insert(record, at: 0)
        GitRecent.save(records)
    }
}
