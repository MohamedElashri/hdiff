import AppKit
import SwiftUI

struct ComparisonReview: View {
    let workspace: Workspace
    @Bindable var tab: WorkspaceTab
    let comparison: Comparison
    @Environment(\.colorScheme) private var colorScheme
    @ViewState private var syntaxResponse: (TextSyntaxJob, TextSyntaxPresentation)?

    private var editableSides: Set<Int> {
        Set([0, 1].filter { tab.pair?.workingFile(side: $0) != nil })
    }

    private var languages: [TextLanguage] {
        guard syntaxJob != nil else { return [] }
        if let selection = tab.syntaxLanguage {
            return TextLanguage.fallback(for: selection).map { [$0, $0] } ?? []
        }
        return sourceNames.map(TextLanguage.detect)
    }

    private var sourceNames: [String] {
        comparison.names.enumerated().map { side, name in tab.pair?.workingFile(side: side)?.lastPathComponent ?? name }
    }

    private var automaticSyntaxPaused: Bool {
        let limit = workspace.textAppearance.syntaxThreshold.rawValue
        guard limit > 0 else { return false }
        if let sizes = comparison.textSizes { return sizes.contains { $0 >= limit } }
        return (comparison.rows?.count ?? 0) >= 12_000
    }

    private var syntaxJob: TextSyntaxJob? {
        guard comparison.kind == .text, sourceNames.count == 2 else { return nil }
        if let language = tab.syntaxLanguage {
            guard !language.isEmpty else { return nil }
        } else {
            guard workspace.textAppearance.syntax, !automaticSyntaxPaused else { return nil }
        }
        return TextSyntaxJob(revision: tab.revision,
                             theme: workspace.textAppearance.syntaxTheme.parserTheme(dark: colorScheme == .dark),
                             language: tab.syntaxLanguage, choices: tab.textChoices)
    }

    private var comparisonAppearance: TextAppearance {
        var appearance = workspace.textAppearance
        appearance.syntax = syntaxJob != nil
        return appearance
    }

    var body: some View {
        Group {
            switch comparison.kind {
            case .text: textReview
            case .image: ImageReview(workspace: workspace, tab: tab, comparison: comparison)
            case .binary: binaryReview
            }
        }
        .task {
            if comparison.kind == .text { await workspace.library.loadSyntaxCatalog() }
        }
        .task(id: syntaxJob) {
            guard let job = syntaxJob, let rows = comparison.rows else { return }
            let names = sourceNames
            let prepared = NativeDiffView.previewing(rows, edits: job.choices)
            if let coloring = try? await TextSyntaxColoring.request(
                rows: prepared, names: names, language: job.language, theme: job.theme
            ), !Task.isCancelled {
                syntaxResponse = (job, TextSyntaxPresentation(coloring: coloring))
            }
        }
        .task(id: watchedFiles) {
            let files = watchedFiles
            guard !files.isEmpty else { return }
            let initial = files.map(FileVersion.init)
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(800)) } catch { return }
                if files.map(FileVersion.init) != initial {
                    workspace.refreshTextPreview(tab)
                    return
                }
            }
        }
    }

    private var watchedFiles: [URL] {
        guard tab.mode == .files, workspace.textAppearance.refreshOnChanges else { return [] }
        return [0, 1].compactMap { tab.pair?.workingFile(side: $0) }
    }

    private var textReview: some View {
        VStack(spacing: 0) {
            if tab.showSearch {
                SearchBar(workspace: workspace, tab: tab)
                Divider()
            }
            if comparison.rows?.isEmpty != false {
                EmptyState(icon: "checkmark.circle", title: "Both files are empty") {}
            } else {
                HSplitView {
                    DiffSurface(viewport: tab.viewport, revision: tab.revision, rows: comparison.rows ?? [], layout: tab.layout,
                                wrap: tab.wrap, numbers: tab.numbers, collapse: tab.collapse,
                                invisibleCharacters: tab.invisibleCharacters,
                                editLine: { workspace.openTextEditor(in: tab, side: $0, line: $1) },
                                editableSides: tab.textChoices.isEmpty ? editableSides : [],
                                selectedChange: tab.selectedChange, jump: tab.jump, search: tab.search, find: tab.find,
                                searchSide: tab.searchSide, findBackward: tab.findBackward,
                                appearance: comparisonAppearance, languages: languages,
                                palette: workspace.changePalette, onNavigate: { workspace.moveChange($0) },
                                editSelection: { workspace.openTextEditor(in: tab, side: $0, location: $1) },
                                stagedEdits: tab.textChoices, onSelectChange: { tab.selectedChange = $0 },
                                syntax: syntaxResponse?.0 == syntaxJob ? syntaxResponse?.1 : nil)
                        .frame(minWidth: 260, idealWidth: 700, maxWidth: .infinity, maxHeight: .infinity)
                        .accessibilityLabel("Text comparison")
                    if tab.showChanges, !tab.readerMode, let changes = comparison.changes {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 2) {
                                Text("Changes").font(.headline).padding(.horizontal, 8).padding(.bottom, 4)
                                ForEach(Array(changes.enumerated()), id: \.offset) { index, change in
                                    Button { workspace.jumpTo(index, in: tab) } label: {
                                        HStack {
                                            Circle().fill(Color(nsColor: workspace.changePalette.color(change.kind)))
                                                .frame(width: 6, height: 6)
                                            Text(change.kind.title)
                                            if tab.textChoices[index] != nil {
                                                Image(systemName: "checkmark.circle.fill")
                                                    .foregroundStyle(Color.comparisonAccent)
                                                    .accessibilityLabel("Staged")
                                            }
                                            Spacer()
                                            Text("\((change.right.end > change.right.start ? change.right.start : change.left.start) + 1)")
                                                .monospacedDigit().foregroundStyle(.secondary)
                                        }
                                        .padding(.horizontal, 7).padding(.vertical, 5)
                                        .contentShape(Rectangle())
                                        .background(tab.selectedChange == index ? Color.accentColor.opacity(0.15) : .clear,
                                                    in: RoundedRectangle(cornerRadius: 4))
                                    }.buttonStyle(.plain)
                                }
                            }
                            .padding(8)
                        }
                        .frame(minWidth: 145, idealWidth: 175, maxWidth: 300, maxHeight: .infinity)
                        .comparisonBar()
                    }
                }
            }
            Divider()
            textToolbar
        }
        .onChange(of: tab.whitespace) { _, _ in workspace.rerunComparison(tab) }
        .onChange(of: tab.textProcessing) { _, _ in workspace.rerunComparison(tab) }
        .onChange(of: tab.layout) { _, _ in if tab.jump > 0 { tab.jump += 1 } }
        .onChange(of: tab.wrap) { _, _ in if tab.jump > 0 { tab.jump += 1 } }
        .onChange(of: tab.collapse) { _, _ in if tab.jump > 0 { tab.jump += 1 } }
    }

    private var textToolbar: some View {
        HStack(spacing: 5) {
            ComparisonIconButton(title: tab.readerMode ? "Exit Reader View" : "Reader View",
                                 symbol: "eyeglasses", active: tab.readerMode) { tab.readerMode.toggle() }
            if !tab.readerMode {
                Menu {
                    SyntaxColoringChoices(tab: tab, languages: workspace.library.syntaxLanguages)
                } label: {
                    Image(systemName: "paintbrush")
                        .foregroundStyle(syntaxJob == nil ? Color.secondary : Color.comparisonAccent)
                        .accessibilityLabel("Syntax Coloring")
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help(automaticSyntaxPaused && tab.syntaxLanguage == nil
                      ? "Automatic coloring is paused for this large comparison. Choose a language to highlight it."
                      : "Syntax Coloring")
                ComparisonIconButton(title: "Wrap Lines", symbol: "arrow.turn.down.left", active: tab.wrap) { tab.wrap.toggle() }
                ComparisonIconButton(title: "Line Numbers", symbol: "list.number", active: tab.numbers) { tab.numbers.toggle() }
                ComparisonIconButton(title: "Collapse Unchanged Lines", symbol: "rectangle.compress.vertical",
                                     active: tab.collapse) { tab.collapse.toggle() }
                ComparisonIconButton(title: "Find", symbol: "magnifyingglass", active: tab.showSearch) { tab.showSearch.toggle() }
                TextProcessingControls(tab: tab).disabled(!tab.textChoices.isEmpty)
                Menu {
                    Picker("Invisible Characters", selection: $tab.invisibleCharacters) {
                        ForEach(InvisibleCharacters.allCases) { Text($0.rawValue).tag($0) }
                    }
                    Divider()
                    Button("Save Patch File…") { workspace.exportPatch(in: tab) }
                        .disabled(tab.textProcessing.isActive)
                    Button("Copy Patch to Clipboard") { workspace.copyTextPatch(in: tab) }
                        .disabled(tab.textProcessing.isActive)
                    Button("Export as PDF…") { workspace.exportTextPDF(in: tab) }
                    Button("Export as HTML…") { workspace.exportTextHTML(in: tab) }
                    Button("Print…") { workspace.printTextComparison(in: tab) }
                    Divider()
                    Button("Refresh Comparison") { workspace.rerunComparison(tab) }
                } label: { Image(systemName: "gearshape").accessibilityLabel("Text View Options") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Text View Options")
            }
            Spacer(minLength: 9)
            if !tab.readerMode {
                if editableSides.contains(0) { editorMenu(0) }
                if !editableSides.isEmpty || tab.mode == .files && tab.a != nil && tab.b != nil {
                    textEditControls
                }
                if editableSides.contains(1) { editorMenu(1) }
            }
            Spacer(minLength: 9)
            if !tab.textChoices.isEmpty {
                Button(tab.savingTextEdits ? "Saving…" : "Save Changes") { workspace.saveTextEdits(in: tab) }
                    .controlSize(.small)
                    .disabled(tab.savingTextEdits)
                    .help("Save \(tab.textChoices.count) staged text changes")
            }
            if let count = comparison.changes?.count, count > 0 {
                Text("Change \(tab.selectedChange + 1) of \(count)")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                ComparisonIconButton(title: "Previous Change", symbol: "chevron.up") { workspace.moveChange(-1) }
                ComparisonIconButton(title: "Next Change", symbol: "chevron.down") { workspace.moveChange(1) }
            } else {
                Text("No Differences").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 11)
        .frame(height: 31)
        .comparisonBar()
    }

    private var textEditControls: some View {
        let choice = tab.textChoices[tab.selectedChange]
        return HStack(spacing: 3) {
            ComparisonIconButton(title: "Copy A to B", symbol: "arrowtriangle.right.fill",
                                 active: choice == .a || choice == .aThenB) {
                workspace.chooseTextEdit(NSEvent.modifierFlags.contains(.option) ? .aThenB : .a, in: tab)
            }.disabled(!tab.allowsTextChoice(.a))
            Menu {
                Button("Keep Both (A then B)") { workspace.chooseTextEdit(.aThenB, in: tab) }
                    .disabled(!tab.allowsTextChoice(.aThenB))
                Button("Keep Both (B then A)") { workspace.chooseTextEdit(.bThenA, in: tab) }
                    .disabled(!tab.allowsTextChoice(.bThenA))
                Divider()
                Button("Reset All Choices") { workspace.resetTextEdits(in: tab) }
                    .disabled(tab.textChoices.isEmpty || tab.savingTextEdits)
                if tab.a != nil, tab.b != nil {
                    Button("New Merge from Comparison") { workspace.compareFromText() }
                }
            } label: {
                Image(systemName: "ellipsis").accessibilityLabel("Text Merge Options")
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Text Merge Options")
            ComparisonIconButton(title: "Reset Choice", symbol: "xmark.circle") {
                workspace.chooseTextEdit(nil, in: tab)
            }.disabled(choice == nil || tab.savingTextEdits)
            ComparisonIconButton(title: "Copy B to A", symbol: "arrowtriangle.left.fill",
                                 active: choice == .b || choice == .bThenA) {
                workspace.chooseTextEdit(NSEvent.modifierFlags.contains(.option) ? .bThenA : .b, in: tab)
            }.disabled(!tab.allowsTextChoice(.b))
        }
    }

    private func editorMenu(_ side: Int) -> some View {
        Menu {
            ForEach(TextEditorApp.allCases.filter(\.available), id: \.self) { editor in
                Button(editor.title) {
                    editor.savePreference()
                    workspace.openTextEditor(in: tab, side: side, editor: editor)
                }
            }
        } label: {
            Image(systemName: "square.and.pencil").accessibilityLabel(side == 0 ? "Edit A" : "Edit B")
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help(side == 0 ? "Edit A" : "Edit B")
    }

    private var binaryReview: some View {
        VStack(spacing: 12) {
            Image(systemName: "doc.zipper").font(.system(size: 29)).foregroundStyle(.secondary)
            Text(comparison.equal == true ? "Identical binary files" : "Binary files differ").font(.title3)
            if let sizes = comparison.sizes, sizes.count == 2 {
                Text("\(sizes[0].formatted()) bytes in A  ·  \(sizes[1].formatted()) bytes in B")
                    .foregroundStyle(.secondary)
            }
            if comparison.equal == false, let offset = comparison.firstDifference, let samples = comparison.samples {
                Text("First difference at byte \(offset + 1)").foregroundStyle(.secondary)
                ForEach(Array(samples.enumerated()), id: \.offset) { i, sample in
                    Text("\(i == 0 ? "A" : "B")   \(sample)").font(.system(.body, design: .monospaced))
                }
            }
        }
        .textSelection(.enabled).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct SearchBar: View {
    let workspace: Workspace
    @Bindable var tab: WorkspaceTab
    @FocusState private var focused: Bool

    var body: some View {
        HStack {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Find in comparison", text: $tab.search).textFieldStyle(.roundedBorder)
                .focused($focused).onSubmit { workspace.findText(in: tab, backward: false) }
            if tab.layout != .unified {
                Picker("Search Side", selection: $tab.searchSide) {
                    ForEach(TextSearchSide.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 60)
            }
            Button("Find Previous", systemImage: "chevron.up") { workspace.findText(in: tab, backward: true) }
                .labelStyle(.iconOnly).help("Find previous").disabled(tab.search.isEmpty)
            Button("Find Next", systemImage: "chevron.down") { workspace.findText(in: tab, backward: false) }
                .labelStyle(.iconOnly).help("Find next").disabled(tab.search.isEmpty)
            Button("Done") { tab.showSearch = false }
        }
        .padding(.horizontal, 12).padding(.vertical, 6).comparisonBar()
        .onAppear { focused = true }
    }
}

struct GitReview: View {
    let workspace: Workspace
    @Bindable var tab: WorkspaceTab
    @ViewState private var showRepository = false
    @ViewState private var showRange = false
    @ViewState private var watcher: FolderWatcher?
    @ViewState private var liveUpdate = true
    @ViewState private var editRevisions = false
    @ViewState private var showFileList = true

    var body: some View {
        VStack(spacing: 0) {
            gitControls
            Divider()
            if let repo = tab.repository {
                HSplitView {
                    if showFileList {
                        ChangesetFileList(tab: tab, rows: repo.rows, select: { workspace.selectGitRow($0, in: tab) }) { row in
                            guard workspace.canChangeTextInputs(tab) else { return }
                            workspace.selectGitRow(row.id, in: tab)
                            tab.showHistory = true
                            workspace.loadHistory(tab)
                        } openSubmodule: { submodule in
                            guard let checkout = submodule.checkout else { return }
                            let a = submodule.a.map { $0.dirty ? "Working Copy" : $0.commit } ?? "Empty Tree"
                            let b = submodule.b.map { $0.dirty ? "" : $0.commit } ?? "Empty Tree"
                            workspace.openGitChangeset(root: URL(fileURLWithPath: checkout, isDirectory: true),
                                                       a: a, b: b, parent: tab.id)
                        }
                        .frame(minWidth: 150, idealWidth: 215, maxWidth: 390)
                    }
                    PreviewReview(workspace: workspace, tab: tab)
                        .frame(minWidth: 340, maxWidth: .infinity, maxHeight: .infinity)
                    if tab.showHistory {
                        VStack(alignment: .leading, spacing: 0) {
                            Text("File History").font(.headline).padding(9)
                            Divider()
                            List(tab.history) { commit in
                                Button { workspace.commitPicked(commit) } label: {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(commit.subject).lineLimit(2)
                                        HStack(spacing: 6) {
                                            Text(commit.id.prefix(8)).monospaced()
                                            if let author = commit.author, !author.isEmpty { Text(author).lineLimit(1) }
                                            Text(commit.date).monospacedDigit()
                                        }.font(.caption).foregroundStyle(.secondary)
                                    }
                                    .padding(.vertical, 4).frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                                    .background(tab.selectedCommit == commit.id ? Color.accentColor.opacity(0.16) : .clear,
                                                in: RoundedRectangle(cornerRadius: 4))
                                }
                                .buttonStyle(.plain)
                                .contextMenu { historyActions(commit, repo: repo) }
                            }.overlay {
                                if tab.history.isEmpty {
                                    Text(tab.historyQuery.isEmpty ? "Select a file with recorded history" : "No matching commits").foregroundStyle(.secondary)
                                        .font(.callout).padding(12)
                                }
                            }
                            if tab.history.count >= tab.historyLimit {
                                Button("Load Older") { tab.historyLimit += 50; workspace.loadHistory(tab) }.padding(8)
                            }
                            TextField("Search File History", text: $tab.historyQuery)
                                .textFieldStyle(.roundedBorder).padding(6)
                        }.frame(minWidth: 155, idealWidth: 200, maxWidth: 320)
                    }
                }
            } else if tab.busy {
                LoadingView(text: "Reading Git changes…")
            } else {
                EmptyState(icon: "point.3.connected.trianglepath.dotted", title: "Open a Git repository") {
                    Button("Open Repository…") { workspace.chooseFiles() }
                }
            }
        }
        .onChange(of: tab.selection) { _, _ in workspace.previewSelected(tab) }
        .onChange(of: tab.showHistory) { _, visible in if visible { workspace.loadHistory(tab) } }
        .task(id: tab.historyQuery) {
            guard tab.showHistory else { return }
            do { try await Task.sleep(for: .milliseconds(240)) }
            catch { return }
            tab.historyLimit = 50
            workspace.loadHistory(tab)
        }
        .onChange(of: liveRoots, initial: true) { _, roots in
            watcher = roots.isEmpty ? nil : FolderWatcher(roots: roots) {
                workspace.refreshTextPreview(tab)
            }
        }
        .onDisappear { watcher = nil }
        .sheet(isPresented: $showRepository) {
            if let root = tab.gitRoot { RepositoryBrowser(workspace: workspace, parent: tab, root: root) }
        }
        .sheet(isPresented: $showRange) {
            if let root = tab.gitRoot, let repo = tab.repository?.reference {
                RepositoryBrowser(workspace: workspace, parent: tab, root: root,
                                  range: (repo.resolvedA, repo.resolvedB ?? repo.workingTreeHead ?? "Empty Tree"))
            }
        }
    }

    private var gitControls: some View {
        HStack(spacing: 7) {
            Button {
                workspace.chooseFiles()
            } label: {
                Label(tab.gitRoot?.lastPathComponent ?? "Open Repository…", systemImage: "folder.fill")
                    .lineLimit(1)
            }
            .buttonStyle(.borderless)
            .help(tab.gitRoot?.path ?? "Open Repository")
            if tab.gitRoot != nil {
                Button {
                    editRevisions.toggle()
                } label: {
                    HStack(spacing: 4) {
                        revisionBadge(tab.refA.isEmpty ? "HEAD" : tab.refA)
                        Image(systemName: "arrow.right").font(.system(size: 8)).foregroundStyle(.secondary)
                        revisionBadge(tab.refB.isEmpty ? "Working Copy" : tab.refB)
                    }
                }
                .buttonStyle(.borderless)
                .help("Compare Revisions")
                .disabled(!tab.textChoices.isEmpty || tab.savingTextEdits)
                .popover(isPresented: $editRevisions) {
                    VStack(alignment: .leading, spacing: 9) {
                        TextField("From Revision", text: $tab.refA).textFieldStyle(.roundedBorder)
                        TextField("Working Copy", text: $tab.refB).textFieldStyle(.roundedBorder)
                        Button("Compare") {
                            editRevisions = false
                            workspace.refreshGit(tab)
                        }
                        .keyboardShortcut(.defaultAction)
                        .disabled(tab.busy)
                    }.padding(13).frame(width: 240)
                }
            }
            Spacer(minLength: 4)
            if tab.busy { ProgressView().controlSize(.mini) }
            if tab.repository != nil {
                ComparisonIconButton(title: "File List", symbol: "sidebar.leading", active: showFileList) { showFileList.toggle() }
                ComparisonIconButton(title: "File History", symbol: "clock.arrow.circlepath", active: tab.showHistory) { tab.showHistory.toggle() }
                    .disabled(tab.selection == nil)
            }
            Menu {
                Button("Browse Repository…") { showRepository = true }
                Button("Changeset Commits…") { showRange = true }.disabled(tab.repository == nil)
                Toggle("Live Working Copy Updates", isOn: $liveUpdate)
                Button("Refresh") { workspace.refreshGit(tab) }.disabled(tab.busy)
            } label: { Image(systemName: "ellipsis.circle").accessibilityLabel("Repository Options") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().disabled(tab.gitRoot == nil)
        }.font(.system(size: 11)).padding(.horizontal, 9).frame(height: 28).comparisonBar()
    }

    private func revisionBadge(_ title: String) -> some View {
        let display = GitWorktreeEndpoint.path(in: title)
            .map { URL(fileURLWithPath: $0).lastPathComponent } ?? title
        return Text(display).lineLimit(1).font(.system(size: 10, weight: .medium))
            .padding(.horizontal, 5).padding(.vertical, 2)
            .background(Color.comparisonAccent.opacity(0.14), in: RoundedRectangle(cornerRadius: 3))
    }

    private var liveRoots: [String] {
        guard liveUpdate, let repo = tab.repository,
              !repo.workingCopyRoots.isEmpty || repo.resolvedA == "Git Index" || repo.resolvedB == "Git Index" else { return [] }
        return Array(Set([repo.root] + repo.workingCopyRoots + (repo.metadataRoots ?? []))).sorted()
    }

    @ViewBuilder
    private func historyActions(_ commit: Commit, repo: RepoSnapshot) -> some View {
        if let index = tab.history.firstIndex(where: { $0.id == commit.id }), index + 1 < tab.history.count {
            Button("Compare with Previous") {
                let target = workspace.new(parent: tab.id)
                workspace.compare(.history(repo.reference, tab.history[index + 1], commit), in: target)
            }
        }
        Button("Open Changeset") {
            workspace.openGitCommit(root: URL(fileURLWithPath: repo.root), revision: commit.id, parent: tab.id)
        }
        Button("Copy Commit Hash") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(commit.id, forType: .string)
        }
        if let remote = GitHostedRemote.preferred(in: repo.root, from: repo.hostedRemotes ?? []) {
            Link("Open Commit on \(remote.provider.title)", destination: remote.commitURL(commit.id))
            let links = remote.links(in: "\(commit.subject)\n\(commit.body ?? "")")
            if !links.isEmpty {
                Menu("Related Links") { ForEach(links) { item in Link(item.title, destination: item.url) } }
            }
        }
    }
}

private struct FileVersion: Equatable {
    let inode: UInt64?
    let change: timespec?
    let bytes: Int64?

    init(_ url: URL) {
        var info = stat()
        let exists = stat(url.path, &info) == 0
        inode = exists ? info.st_ino : nil
        change = exists ? info.st_ctimespec : nil
        bytes = exists ? info.st_size : nil
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.inode == rhs.inode && lhs.bytes == rhs.bytes &&
            lhs.change?.tv_sec == rhs.change?.tv_sec && lhs.change?.tv_nsec == rhs.change?.tv_nsec
    }
}

struct PreviewReview: View {
    let workspace: Workspace
    let tab: WorkspaceTab

    var body: some View {
        if let comparison = tab.comparison {
            VStack(spacing: 0) {
                if !tab.readerMode {
                    HStack(spacing: 8) {
                        revisionPath(0, comparison: comparison)
                        Divider().frame(height: 14)
                        revisionPath(1, comparison: comparison)
                        ComparisonIconButton(title: "Open Comparison in New Tab", symbol: "rectangle.on.rectangle") {
                            workspace.previewInTab()
                        }
                    }
                    .font(.system(size: 10.5)).padding(.horizontal, 7).frame(height: 26).comparisonBar()
                    Divider()
                }
                ComparisonReview(workspace: workspace, tab: tab, comparison: comparison)
            }
        } else if tab.updatingPreview {
            LoadingView(text: "Loading comparison…")
        } else {
            EmptyState(icon: "doc.text.magnifyingglass", title: "Select a file to compare") {}
        }
    }

    private func revisionPath(_ side: Int, comparison: Comparison) -> some View {
        let name = comparison.names.indices.contains(side) ? comparison.names[side] : "Missing"
        return HStack(spacing: 4) {
            ComparisonBadge(value: side == 0 ? "A" : "B")
            Image(systemName: "doc.text").foregroundStyle(.secondary)
            Text(name).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .help(name)
    }
}

struct StatusLabel: View {
    let kind: ChangeKind
    @Environment(\.comparisonPalette) private var palette
    var body: some View {
        Label(kind.title, systemImage: symbol).foregroundStyle(color)
    }
    private var symbol: String {
        switch kind {
        case .same: "equal"
        case .modified: "circle.lefthalf.filled"
        case .removed: "minus.circle"
        case .added: "plus.circle"
        }
    }
    private var color: Color { Color(nsColor: palette.color(kind)) }
}
