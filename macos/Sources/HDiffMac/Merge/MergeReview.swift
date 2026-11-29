import AppKit
import SwiftUI

struct MergeRegion: Decodable, Equatable, Sendable {
    let index: Int?
    let a: String
    let output: String
    let b: String
}

struct MergeReview: View {
    let workspace: Workspace
    @Bindable var tab: WorkspaceTab
    @ViewState private var basePreview: Int?
    @ViewState private var editing = false
    @ViewState private var gitContext: MergeGitContext?

    private var changeName: String { tab.base == nil ? "Change" : "Conflict" }
    private var gitRequestID: UUID? {
        tab.requests.last { request in
            guard request.action == .merge, request.files.count == 2 else { return false }
            return matches(tab.a, path: request.files[0]) && matches(tab.b, path: request.files[1])
        }?.id
    }

    private func matches(_ input: Input?, path: String) -> Bool {
        if case .missing? = input { return path == "/dev/null" }
        return input?.path == path
    }

    var body: some View {
        Group { review }
            .task(id: gitRequestID) {
                gitContext = nil
                guard gitRequestID != nil, let output = tab.output else { return }
                let context = await Task.detached(priority: .utility) {
                    MergeGitContext.read(output: output)
                }.value
                if !Task.isCancelled { gitContext = context }
            }
    }

    @ViewBuilder private var review: some View {
        if tab.imageConflict, let comparison = tab.comparison, comparison.kind == .image {
            imageReview(comparison)
        } else if let merge = tab.merge {
            VStack(spacing: 0) {
                contextShelf
                let names = [tab.a?.name ?? "Version A",
                             tab.output?.lastPathComponent ?? "Merged Output",
                             tab.b?.name ?? "Version B"]
                MergeSurface(
                    content: MergeDisplayContent(regions: merge.regions ?? fallbackRegions(merge),
                                                 choices: tab.choices, draft: merge.draft,
                                                 busy: tab.busy, editable: merge.unresolved == 0),
                    activePart: tab.activePart, jump: tab.jump, editing: editing, wrap: tab.wrap, numbers: tab.numbers,
                    appearance: workspace.textAppearance, names: names,
                    paths: [tab.a?.path, tab.output?.path, tab.b?.path],
                    palette: workspace.changePalette,
                    select: { tab.activePart = $0 },
                    keep: { index, side in choose(side == 0 ? .a : .b, at: index) },
                    edit: beginEditing,
                    updateDraft: { tab.merge?.draft.text = $0 },
                    chooseFile: { workspace.chooseFiles(side: $0 == 0 ? 0 : 1) },
                    layout: tab.layout, navigate: moveChange
                )
                .accessibilityLabel("\(tab.layout.rawValue) merge")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                Divider()
                controls(merge)
            }
            .onChange(of: merge.unresolved) { _, unresolved in
                if unresolved > 0 { editing = false }
            }
            .onChange(of: tab.choices) { _, _ in editing = false }
        } else if tab.busy || tab.updatingPreview {
            LoadingView(text: "Preparing merge…")
        } else {
            EmptyState(icon: "arrow.triangle.merge", title: "Choose versions to merge") {
                Button("Open Files…") { workspace.chooseFiles() }
            }
        }
    }

    private func imageReview(_ comparison: Comparison) -> some View {
        VStack(spacing: 0) {
            contextShelf
            ImageReview(workspace: workspace, tab: tab, comparison: comparison)
            Divider()
            HStack {
                Picker("Keep Version", selection: $tab.keepImage) {
                    Text("Choose Version").tag(nil as Int?)
                    Text("Keep A").tag(0 as Int?)
                    Text("Keep B").tag(1 as Int?)
                }.fixedSize().disabled(tab.busy)
                Spacer()
                Button("Save…") { workspace.saveMerge() }
                    .buttonStyle(.borderedProminent).disabled(!tab.canSaveMerge)
            }.padding(10).comparisonBar()
        }
    }

    @ViewBuilder private var contextShelf: some View {
        if let gitContext {
            MergeContextShelf(context: gitContext, unified: tab.layout == .unified && !tab.imageConflict,
                              accent: Color(nsColor: workspace.changePalette.conflictColor)) { commit in
                workspace.openGitCommit(root: gitContext.repository, revision: commit.id, parent: tab.id)
            }
            Divider()
        }
    }

    private func controls(_ merge: MergeResult) -> some View {
        let selected = merge.parts.first { $0.index == tab.activePart }
        return HStack(spacing: 9) {
            Picker("Merge Layout", selection: $tab.layout) {
                ForEach(DiffLayout.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().controlSize(.small).frame(width: 153)

            Menu {
                Toggle("Wrap Lines", isOn: $tab.wrap)
                Toggle("Show Line Numbers", isOn: $tab.numbers)
            } label: {
                Label("View Options", systemImage: "slider.horizontal.3").labelStyle(.iconOnly)
            }.menuStyle(.borderlessButton).fixedSize().help("View options")

            Menu {
                Button(tab.base == nil ? "Choose Base…" : "Change Base…") { workspace.chooseFiles(base: true) }
                if tab.base != nil { Button("Remove Base") { workspace.clearMergeBase() } }
            } label: {
                Label("Merge Base", systemImage: "point.3.connected.trianglepath.dotted").labelStyle(.iconOnly)
            }.menuStyle(.borderlessButton).fixedSize().help(tab.base?.name ?? "Optional merge base")

            button(editing ? "Finish Editing Output" : "Edit Output", editing ? "checkmark.circle" : "pencil") {
                if editing { editing = false }
                else { beginEditing() }
            }.disabled(merge.unresolved != 0 || tab.busy)

            Spacer(minLength: 8)

            if let part = selected {
                HStack(spacing: 5) {
                    if let base = part.base {
                        baseAction(side: 0, base: base, branch: part.a)
                    }
                    choiceButton(.a, symbol: "arrow.right.circle", part: part)
                    Menu {
                        if part.base != nil {
                            Button(MergeChoice.base.title) { choose(.base, at: part.index) }
                        }
                        ForEach([MergeChoice.aThenB, .bThenA, .neither]) { option in
                            Button(option.title) { choose(option, at: part.index) }
                        }
                    } label: {
                        Label("More Choices", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
                    }.menuStyle(.borderlessButton).fixedSize().help("More merge choices")
                    button("Undo Choice", "arrow.uturn.backward") { choose(nil, at: part.index) }
                        .disabled(tab.choices[part.index] == nil)
                    choiceButton(.b, symbol: "arrow.left.circle", part: part)
                    if let base = part.base {
                        baseAction(side: 1, base: base, branch: part.b)
                    }
                }.disabled(tab.busy)
            }

            Spacer(minLength: 8)

            if tab.busy { ProgressView().controlSize(.small) }
            if merge.draft.needsReview {
                Button("Confirm Edits") { workspace.confirmDraft(tab) }.disabled(tab.busy)
            }
            status(merge)
            if !merge.parts.isEmpty {
                button("Previous \(changeName)", "chevron.up") { moveChange(-1) }
                button("Next \(changeName)", "chevron.down") { moveChange(1) }
            }
            Button("Save…") { workspace.saveMerge() }
                .buttonStyle(.borderedProminent).controlSize(.small).disabled(!tab.canSaveMerge)
        }
        .font(.callout).buttonStyle(.borderless)
        .padding(.horizontal, 10).frame(height: 34).comparisonBar()
    }

    @ViewBuilder private func status(_ merge: MergeResult) -> some View {
        let ready = merge.unresolved == 0 && !merge.draft.needsReview
        let color: Color = ready ? .green : Color(nsColor: workspace.changePalette.conflictColor)
        if merge.draft.needsReview {
            Label("Draft Needs Review", systemImage: "exclamationmark.circle.fill").foregroundStyle(color)
        } else if merge.parts.isEmpty {
            Label("Merge Ready", systemImage: "checkmark.circle.fill")
                .labelStyle(.titleAndIcon).foregroundStyle(color)
        } else {
            let index = merge.parts.firstIndex { $0.index == tab.activePart } ?? 0
            Menu {
                ForEach(Array(merge.parts.enumerated()), id: \.element.index) { offset, part in
                    Button {
                        tab.activePart = part.index
                        tab.jump += 1
                    } label: {
                        Label("\(changeName) \(offset + 1)", systemImage: tab.choices[part.index] == nil
                              ? "exclamationmark.circle" : "checkmark.circle")
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    Text("\(changeName) \(index + 1) of \(merge.parts.count)")
                        .monospacedDigit()
                    Image(systemName: merge.unresolved == 0 ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                        .foregroundStyle(color)
                }
                .foregroundStyle(.secondary)
            }
            .menuStyle(.borderlessButton).fixedSize()
            .help(merge.unresolved == 0 ? "All conflicts resolved" : "\(merge.unresolved) unresolved")
        }
    }

    private func button(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(title, systemImage: symbol, action: action).labelStyle(.iconOnly).help(title)
    }

    private func choiceButton(_ choice: MergeChoice, symbol: String, part: MergePart) -> some View {
        let picked = tab.choices[part.index] == choice
        return Button(choice.title, systemImage: picked ? "checkmark.circle.fill" : symbol) {
            let alternate: MergeChoice = choice == .a ? .aThenB : .bThenA
            choose(NSEvent.modifierFlags.contains(.option) ? alternate : choice, at: part.index)
        }
        .labelStyle(.iconOnly).help(picked ? choice.title + " (selected)" : choice.title + " (Option-click for " + alternateName(choice) + ")")
        .foregroundStyle(picked ? .green : .primary)
        .accessibilityAddTraits(picked ? .isSelected : [])
    }

    private func alternateName(_ choice: MergeChoice) -> String {
        choice == .a ? "A then B" : "B then A"
    }

    private func moveChange(_ delta: Int) {
        workspace.moveChange(delta)
    }

    private func baseAction(side: Int, base: String, branch: String) -> some View {
        button(side == 0 ? "Compare Base to A" : "Compare Base to B", "point.3.connected.trianglepath.dotted") {
            basePreview = side
        }
        .popover(isPresented: Binding(get: { basePreview == side }, set: { if !$0 { basePreview = nil } })) {
            MergeBasePreview(base: base, branch: branch, side: side) { openBaseComparison(side) }
        }
    }

    private func beginEditing() {
        guard tab.merge?.unresolved == 0, !tab.busy else { return }
        editing = true
    }

    private func choose(_ choice: MergeChoice?, at index: Int) {
        workspace.chooseMerge(choice, at: index, in: tab)
    }

    private func openBaseComparison(_ side: Int) {
        guard let base = tab.base, let branch = side == 0 ? tab.a : tab.b else { return }
        basePreview = nil
        let child = workspace.new(parent: tab.id)
        child.label = side == 0 ? "Base to A" : "Base to B"
        workspace.offer([base, branch], to: child)
    }

    private func fallbackRegions(_ merge: MergeResult) -> [MergeRegion] {
        merge.parts.map { part in
            let output: String
            switch tab.choices[part.index] {
            case .a: output = part.a
            case .b: output = part.b
            case .base: output = part.base ?? ""
            case .aThenB: output = part.a + part.b
            case .bThenA: output = part.b + part.a
            case .neither, nil: output = ""
            }
            return MergeRegion(index: part.index, a: part.a, output: output, b: part.b)
        }
    }
}

private struct MergeContextShelf: View {
    let context: MergeGitContext
    let unified: Bool
    let accent: Color
    let openChangeset: (MergeGitCommit) -> Void

    var body: some View {
        HStack(spacing: 0) {
            if unified {
                HStack(spacing: 0) {
                    side(context.left, label: "A")
                    Divider()
                    side(context.right, label: "B")
                }.frame(maxWidth: .infinity)
                Divider()
                summary
            } else {
                side(context.left, label: "A")
                Divider()
                summary
                Divider()
                side(context.right, label: "B")
            }
        }
        .frame(height: 44).comparisonBar()
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(context.operation).font(.system(size: 11, weight: .semibold)).foregroundStyle(accent)
            Text(context.summary).font(.system(size: 10)).foregroundStyle(.secondary)
        }
        .lineLimit(1).truncationMode(.middle)
        .padding(.horizontal, 8).frame(maxWidth: .infinity, alignment: .leading)
        .help(context.path)
    }

    @ViewBuilder private func side(_ commit: MergeGitCommit?, label: String) -> some View {
        if let commit {
            MergeContextCommit(commit: commit, label: label, openChangeset: openChangeset)
        } else {
            Text("Version \(label)").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                .padding(.horizontal, 8).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct MergeContextCommit: View {
    let commit: MergeGitCommit
    let label: String
    let openChangeset: (MergeGitCommit) -> Void
    @ViewState private var details = false

    var body: some View {
        Button { details.toggle() } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text(commit.author.isEmpty ? "Version \(label)" : commit.author)
                        .font(.system(size: 11, weight: .semibold))
                    Spacer(minLength: 2)
                    Text(commit.id.prefix(8)).font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                Text(commit.subject).font(.system(size: 10)).foregroundStyle(.secondary)
            }
            .lineLimit(1).padding(.horizontal, 8).frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).help("Version \(label) from \(commit.name)")
        .popover(isPresented: $details) {
            VStack(alignment: .leading, spacing: 8) {
                Text(commit.subject).font(.headline).textSelection(.enabled)
                Text(commit.id).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                HStack {
                    if let email {
                        Link(commit.author, destination: email)
                    } else {
                        Text(commit.author)
                    }
                    Spacer()
                    if let date = commit.date {
                        Text(date, format: .dateTime.year().month().day()).foregroundStyle(.secondary)
                    }
                }
                if commit.message != commit.subject {
                    ScrollView {
                        Text(commit.message).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(maxHeight: 160)
                }
                Button("Open Changeset") {
                    details = false
                    openChangeset(commit)
                }.buttonStyle(.borderedProminent)
            }.padding(12).frame(width: 345)
        }
    }

    private var email: URL? {
        guard !commit.email.isEmpty else { return nil }
        var components = URLComponents()
        components.scheme = "mailto"
        components.path = commit.email
        return components.url
    }
}
