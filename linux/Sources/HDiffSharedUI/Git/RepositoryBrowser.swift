import Foundation
import SwiftCrossUI

struct RepositoryBrowser: View {
    let root: String
    let palette: ComparisonPalette
    let close: @MainActor @Sendable () -> Void
    let open: @MainActor @Sendable (WorkspaceContent) -> Void
    var initialRange: CommitRange? = nil
    @State private var reference: String? = "HEAD"
    @State private var query = ""
    @State private var submittedQuery = ""
    @State private var searchMode: SearchMode? = .filter
    @State private var submittedMode: SearchMode = .filter
    @State private var matches: Set<String> = []
    @State private var page: RepositoryPage?
    @State private var commits: [RepositoryPage.Revision] = []
    @State private var selected: RepositoryPage.Revision?
    @State private var showingParents = false
    @State private var first: String?
    @State private var showingWorktrees = false
    @State private var worktreeTitle: String?
    @State private var notice: String?
    @State private var recent: [RecentGitComparison] = []
    @State private var showingRange = false
    @State private var from = ""
    @State private var to = "HEAD"
    @State private var range: CommitRange?
    @State private var remoteName: String?
    @State private var editingRecent: RecentGitComparison?
    @State private var firstRevision = ""
    @State private var secondRevision = ""
    @State private var pendingPage: UUID?
    @State private var pendingComparison: UUID?

    private enum SearchMode: String, CaseIterable, CustomStringConvertible, Sendable {
        case filter = "Filter", select = "Show in Context"
        var description: String { rawValue }
    }

    struct CommitRange {
        let from: String
        let to: String
    }

    var body: some View {
        VStack(spacing: 0) {
            WorkspaceHeading(title: initialRange == nil ? "Repository Browser" : "Changeset Commits",
                             detail: summary, palette: palette) {
                TextField("Search commits", text: $query).onSubmit { reload() }.frame(width: 160)
                Picker(of: SearchMode.allCases, selection: $searchMode).frame(width: 140)
                Button("Search") { reload() }
                Button("Back to Changes") { close() }
            }
            HStack(spacing: 8) {
                Picker(of: references, selection: Binding { reference } set: { reference = $0; reload() })
                    .frame(width: 220)
                Button("Working Copy") { compare("HEAD", "Working Copy") }
                Button("Staged Changes") { compare("HEAD", "Git Index") }
                Button("Unstaged Changes") { compare("Git Index", "Working Copy") }
                Button(showingRange ? "Hide Commit Range" : "Commit Range") { showingRange.toggle() }
                if !linkedWorktrees.isEmpty {
                    Button(showingWorktrees ? "Hide Worktrees" : "Worktrees") { showingWorktrees.toggle() }
                }
                Spacer(minLength: 0)
            }
            .padding(8)
            if showingRange {
                HStack(spacing: 8) {
                    TextField("Exclude commits reachable from", text: $from).frame(width: 220)
                    TextField("Through revision", text: $to).frame(width: 160)
                    Button("List Commits") { setRange() }.disabled(from.isEmpty || to.isEmpty)
                    if let range {
                        Button("Compare Range") { compare(range.from, range.to) }
                        Button("Clear Range") { reload(rangeOverride: .some(nil)) }
                    }
                    Spacer()
                }.padding(8)
            }
            if !recent.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 7) {
                        Text("Recent Comparisons").font(.system(size: 11)).foregroundColor(palette.muted)
                        ForEach(Array(recent.prefix(6)), id: \.self) { item in
                            Button(item.title) { compare(item.a, item.b, in: item.root) }
                                .contextActions([
                                    .init(title: "Invert Comparison") { compare(item.b, item.a, in: item.root) },
                                    .init(title: "Edit Endpoints") {
                                        editingRecent = item
                                        firstRevision = item.a
                                        secondRevision = item.b
                                    },
                                    .init(title: "Remove from Recents") { item.remove(); reloadRecent() },
                                ])
                        }
                    }.padding(.horizontal, 8)
                }.frame(height: 37)
            }
            if let editingRecent {
                HStack(spacing: 7) {
                    TextField("Revision A", text: $firstRevision).frame(width: 210)
                    TextField("Revision B", text: $secondRevision).frame(width: 210)
                    Button("Compare") {
                        let a = firstRevision.trimmingCharacters(in: .whitespacesAndNewlines)
                        let b = secondRevision.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !a.isEmpty, !b.isEmpty else { return }
                        compare(a, b, in: editingRecent.root)
                        self.editingRecent = nil
                    }
                    Button("Cancel") { self.editingRecent = nil }
                    Spacer(minLength: 0)
                }.padding(8)
            }
            if showingWorktrees, !linkedWorktrees.isEmpty {
                palette.rule.frame(height: 1)
                worktreeActions
            }
            palette.rule.frame(height: 1)
            HStack(spacing: 0) {
                WorkspaceRows(rows: commits, width: 380, palette: palette, rowHeight: 26) { commit, width in
                    Button { selected = commit; showingParents = false } label: {
                        HStack(spacing: 7) {
                            Text(String(commit.id.prefix(8))).font(comparisonCodeFont).foregroundColor(palette.muted)
                            Text(commit.subject).font(.system(size: 12, weight: matches.contains(commit.id) ? .semibold : .regular)).lineLimit(1)
                            if matches.contains(commit.id) && submittedMode == .select {
                                Circle().fill(palette.accent).frame(width: 6, height: 6).help("Search match")
                            }
                            Spacer(minLength: 2)
                        }
                        .padding(.horizontal, 8)
                        .frame(width: max(0, width - 12), height: 26)
                        .background(selected?.id == commit.id ? palette.selectedList : palette.canvas)
                    }
                    .buttonStyle(.plain)
                    .contextActions([
                        .init(title: "Compare with Previous") { compare(commit.parents.first ?? "Empty Tree", commit.id) },
                        .init(title: "Copy Commit Hash") { copyText(commit.id) },
                        .init(title: "Select as A") { first = commit.id; selected = commit },
                    ] + (commit.parents.count > 1 ? commit.parents.map { parent in
                        .init(title: "Compare with Parent \(parent.prefix(8))") { compare(parent, commit.id) }
                    } : []))
                }
                .frame(width: 380)
                palette.rule.frame(width: 1)
                details
            }
            if pendingPage != nil || pendingComparison != nil { ProgressView().padding(5) }
            if let notice { WorkspaceNotice(message: notice, palette: palette) { self.notice = nil } }
            if page?.hasMore == true {
                palette.rule.frame(height: 1)
                Button("Load Older Commits") { reload(append: true) }.disabled(pendingPage != nil).padding(6)
            }
        }
        .onDisappear { pendingPage = nil; pendingComparison = nil }
        .onAppear {
            guard page == nil else { return }
            if let initialRange {
                from = initialRange.from
                to = initialRange.to
                showingRange = true
                reload(rangeOverride: .some(initialRange))
            } else { reload() }
        }
    }

    private var references: [String] { ["HEAD"] + (page?.references.map(\.id).filter { $0 != "HEAD" } ?? []) }

    private var linkedWorktrees: [RepositoryPage.Worktree] {
        guard let page else { return [] }
        return page.worktrees.filter { $0.root != page.root }
    }

    private func pickerLabel(_ worktree: RepositoryPage.Worktree) -> String {
        // Worktrees in different parent directories can share both name and revision.
        if linkedWorktrees.filter({ $0.title == worktree.title }).count > 1 { return worktree.root }
        return worktree.title
    }

    private var worktreeActions: some View {
        let worktree = linkedWorktrees.first { pickerLabel($0) == worktreeTitle } ?? linkedWorktrees.first
        let reference = reference ?? "HEAD"
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Picker(of: linkedWorktrees.map { pickerLabel($0) },
                       selection: Binding { worktree.map { pickerLabel($0) } } set: { worktreeTitle = $0 })
                    .frame(width: 260)
                if let worktree {
                    Text(worktree.root).font(.system(size: 11)).lineLimit(1).foregroundColor(palette.muted)
                        .help(worktree.root)
                    if !worktree.available { Text("Unavailable").font(.system(size: 11)) }
                }
                Spacer(minLength: 0)
            }
            if let worktree {
                HStack(spacing: 8) {
                    Button("Open Working Copy Changes") { compare("HEAD", "Working Copy", in: worktree.root) }
                    Button("Open Staged Changes") { compare("HEAD", "Git Index", in: worktree.root) }
                    Button("Open Unstaged Changes") { compare("Git Index", "Working Copy", in: worktree.root) }
                }
                .disabled(!worktree.available)
                HStack(spacing: 8) {
                    if let head = worktree.head {
                        Button("Compare HEAD to \(reference)") { compare(reference, head) }
                    }
                    Button("Compare Working Copy to \(reference)") { compare(reference, worktree.endpoint) }
                    Button("Compare Working Copies") { compare("Working Copy", worktree.endpoint) }
                    DesktopFileButton(title: "Reveal in Files", path: worktree.root) { notice = $0 }
                }
                .disabled(!worktree.available)
            }
        }
        .padding(8)
    }

    private var summary: String {
        guard let page else { return pathName(root) }
        let branch = page.branch ?? "Detached HEAD"
        return "\(branch) · \(page.status.staged) staged · \(page.status.unstaged) unstaged"
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let selected {
                Text(selected.subject).font(.system(size: 18, weight: .bold))
                Text("\(selected.author) · \(selected.date)").foregroundColor(palette.muted)
                Text(selected.id).font(comparisonCodeFont).textSelectionEnabled()
                HStack {
                    Button("Compare with Previous") { compare(selected.parents.first ?? "Empty Tree", selected.id) }
                    if selected.parents.count > 1 {
                        Button("Compare with Parent") { showingParents.toggle() }
                    }
                    Button(first == nil ? "Select as A" : "Compare With A") {
                        if let first { compare(first, selected.id) } else { first = selected.id }
                    }
                    if first != nil { Button("Clear A") { first = nil } }
                }
                if showingParents && selected.parents.count > 1 {
                    ScrollView(.horizontal) {
                        HStack(spacing: 6) {
                            ForEach(selected.parents, id: \.self) { parent in
                                Button(String(parent.prefix(8))) { compare(parent, selected.id) }.help(parent)
                            }
                        }
                    }
                    .frame(height: 36)
                }
                if let remotes = page?.hostedRemotes, !remotes.isEmpty {
                    HStack {
                        if remotes.count > 1 {
                            Picker(of: remotes.map(\.name), selection: Binding {
                                remoteName ?? remotes.first?.name
                            } set: { remoteName = $0 }).frame(width: 130)
                        }
                        if let remote = remotes.first(where: { $0.name == remoteName }) ?? remotes.first,
                           let url = remote.commitURL(selected.id) {
                            Button("Open Commit on \(remote.name)") {
                                Task { @MainActor in
                                    do { try await Task.detached { try DesktopFiles.openWeb(url) }.value }
                                    catch { notice = error.localizedDescription }
                                }
                            }
                        }
                    }
                }
                if let remote = page?.hostedRemotes.first(where: { $0.name == remoteName }) ?? page?.hostedRemotes.first {
                    let links = remote.relatedLinks(selected.subject + "\n" + selected.body)
                    if !links.isEmpty {
                        ScrollView(.horizontal) {
                            HStack(spacing: 6) {
                                ForEach(links, id: \.1) { title, url in
                                    Button(title) {
                                        Task {
                                            do { try await Task.detached { try DesktopFiles.openWeb(url) }.value }
                                            catch { notice = error.localizedDescription }
                                        }
                                    }
                                }
                            }
                        }.frame(height: 30)
                    }
                }
                ScrollView(.vertical) {
                    Text(selected.body).textSelectionEnabled()
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                Text("Select a commit").foregroundColor(palette.muted)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func setRange() {
        let low = from.trimmingCharacters(in: .whitespacesAndNewlines)
        let high = to.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !low.isEmpty, !high.isEmpty else { return }
        reload(rangeOverride: .some(CommitRange(from: low, to: high)))
    }

    private func reload(append: Bool = false, rangeOverride: CommitRange?? = nil) {
        guard !append || pendingPage == nil else { return }
        let search = append ? submittedQuery : query
        let mode = append ? submittedMode : searchMode ?? .filter
        let requestedRange = rangeOverride ?? range
        let endpoint = requestedRange?.to ?? reference ?? "HEAD"
        let exclusion = requestedRange?.from
        let cursor = append ? page?.cursor : nil
        let skip = append ? page?.nextSkip ?? 0 : 0
        let request = UUID()
        pendingPage = request
        Task {
            defer { if pendingPage == request { pendingPage = nil } }
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try RepositoryPage.load(root: root, reference: endpoint, query: search, exclude: exclusion,
                                            after: cursor, skip: skip, surrounding: mode == .select)
                }.value
                guard pendingPage == request else { return }
                let found = Set(result.matchingCommitIds)
                if append {
                    let existing = Set(commits.map(\.id))
                    commits.append(contentsOf: result.commits.filter { !existing.contains($0.id) })
                    matches.formUnion(found)
                } else {
                    commits = result.commits
                    matches = found
                    selected = mode == .select ? commits.first { found.contains($0.id) } : nil
                }
                page = result
                range = requestedRange
                reloadRecent()
                submittedQuery = search
                submittedMode = mode
                notice = nil
            } catch { if pendingPage == request { notice = error.localizedDescription } }
        }
    }

    private func compare(_ a: String, _ b: String, in checkout: String? = nil) {
        let repository = checkout ?? root
        let request = UUID()
        pendingComparison = request
        Task {
            defer { if pendingComparison == request { pendingComparison = nil } }
            do {
                let snapshot = try await Task.detached(priority: .userInitiated) {
                    try RepositorySnapshot.compare(repository, a, b)
                }.value
                guard pendingComparison == request else { return }
                RecentGitComparison(root: snapshot.reference.root, a: a, b: b).remember()
                reloadRecent()
                open(.git(snapshot, a, b))
            } catch { if pendingComparison == request { notice = error.localizedDescription } }
        }
    }

    private func reloadRecent() {
        let roots = Set([root] + linkedWorktrees.filter(\.available).map(\.root))
        recent = RecentGitComparison.load().filter { roots.contains($0.root) }
    }
}
