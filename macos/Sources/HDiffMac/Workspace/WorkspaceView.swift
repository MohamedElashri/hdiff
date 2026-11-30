import AppKit
import SwiftUI

struct WorkspaceView: View {
    var workspace: Workspace
    @Environment(\.openWindow) private var openWindow
    @Environment(\.colorScheme) private var colorScheme
    @ViewState private var themeResponse: (name: String, colors: SyntaxThemeColors)?
    @ViewState private var showPaste = false
    @ViewState private var pasteA = ""
    @ViewState private var pasteB = ""
    @ViewState private var dropTarget = false

    private var tab: WorkspaceTab { workspace.tab }
    private var isText: Bool { tab.merge != nil || tab.comparison?.kind == .text }
    private var isImage: Bool { tab.comparison?.kind == .image }
    private var hasShelf: Bool { (tab.mode == .files || tab.mode == .folders) && tab.externalChanges.isEmpty }
    private var title: String { tab.hasInputs || !tab.externalChanges.isEmpty ? tab.title : "hdiff" }
    private var themeName: String? {
        let appearance = workspace.textAppearance
        guard appearance.syntax || appearance.tintEditor || appearance.tintWindow else { return nil }
        return appearance.syntaxTheme.parserTheme(dark: colorScheme == .dark)
    }

    private var comparisonTheme: ComparisonTheme? {
        guard let themeResponse, themeResponse.name == themeName else { return nil }
        return ComparisonTheme(colors: themeResponse.colors, tintsWindow: workspace.textAppearance.tintWindow,
                               dark: colorScheme == .dark)
    }

    private var subtitle: String {
        if let merge = tab.merge {
            if merge.unresolved == 0 { return "Merge Resolved" }
            return merge.unresolved == 1 ? "1 Conflict Remaining" : "\(merge.unresolved) Conflicts Remaining"
        }
        if let snapshot = tab.folder, tab.mode == .folders {
            let different = snapshot.rows.filter { $0.kind == .modified }.count
            let equal = snapshot.rows.filter { $0.kind == .same }.count
            return "\(different.formatted()) different, \(equal.formatted()) equal, \((snapshot.rows.count - equal - different).formatted()) unmatched, \(tab.ignoredFolderItems.formatted()) ignored"
        }
        if let repository = tab.repository, tab.mode == .git {
            return "\(repository.rows.count.formatted()) Files"
        }
        if let comparison = tab.comparison {
            if comparison.kind == .text {
                let changes = comparison.changes ?? []
                let categories: [(ChangeKind, String)] = [(.added, "Addition"), (.removed, "Deletion"), (.modified, "Change")]
                let summary = categories.compactMap { kind, name in
                    let count = changes.filter { $0.kind == kind }.count
                    return count == 0 ? nil : "\(count) \(name)\(count == 1 ? "" : "s")"
                }
                return summary.isEmpty ? "No Differences" : summary.joined(separator: ", ")
            }
            if let dimensions = comparison.dimensions?.first, dimensions.count == 2 {
                return "\(dimensions[0]) × \(dimensions[1]) pixels"
            }
        }
        return ""
    }

    var body: some View {
        VStack(spacing: 0) {
            if workspace.tabs.count > 1 || !tab.requests.isEmpty {
                tabStrip
                Divider()
            }
            tabContent(tab).id(tab.id)
            if let message = tab.error ?? tab.notice {
                Divider()
                HStack {
                    Image(systemName: tab.error == nil ? "checkmark.circle" : "exclamationmark.triangle")
                        .foregroundStyle(tab.error == nil ? Color.secondary : Color.orange)
                    Text(message).textSelection(.enabled)
                    Spacer()
                    Button("Dismiss", systemImage: "xmark") { tab.error = nil; tab.notice = nil }
                        .labelStyle(.iconOnly).buttonStyle(.borderless)
                }
                .font(.callout)
                .padding(.horizontal, 14).padding(.vertical, 7)
                .comparisonBar()
            }
        }
        .background(Color(nsColor: comparisonTheme?.chrome ?? .windowBackgroundColor))
        .environment(\.comparisonPalette, workspace.changePalette)
        .environment(\.comparisonTheme, comparisonTheme)
        .toolbarBackground(comparisonTheme?.chrome.map { AnyShapeStyle(Color(nsColor: $0)) } ?? AnyShapeStyle(.bar),
                           for: .windowToolbar)
        .toolbarBackground(comparisonTheme?.chrome == nil ? .automatic : .visible, for: .windowToolbar)
        .task(id: themeName) {
            guard let name = themeName else { return }
            if let colors = try? await SyntaxThemeColors.request(name), !Task.isCancelled {
                themeResponse = (name, colors)
            }
        }
        .navigationTitle(title)
        .navigationSubtitle(subtitle)
        .toolbar {
            ToolbarItem(placement: .navigation) {
                ComparisonIconButton(title: "Home", symbol: "house") {
                    workspace.windows?.showHome(using: openWindow)
                }
            }
            ToolbarItem(placement: .navigation) {
                if tab.parent != nil {
                    ComparisonIconButton(title: "Parent Comparison", symbol: "chevron.left") { workspace.back() }
                } else if !tab.hasInputs && tab.externalChanges.isEmpty {
                    Menu {
                        ForEach(Mode.allCases) { mode in
                            Button { workspace.selectMode(mode) } label: { Label(mode.rawValue, systemImage: mode.icon) }
                        }
                    } label: { Label("Comparison Type", systemImage: tab.mode.icon) }
                        .menuStyle(.borderlessButton).fixedSize()
                }
            }
            ToolbarItem(placement: .primaryAction) {
                let fileProperties = FilePropertiesRequest(tab: tab)
                HStack(spacing: 7) {
                    if isText {
                        ComparisonPill {
                            ForEach(DiffLayout.allCases) { mode in
                                ComparisonIconButton(title: mode.rawValue, symbol: mode.symbol, active: tab.layout == mode) {
                                    tab.layout = mode
                                }
                            }
                        }
                    } else if isImage {
                        ComparisonPill {
                            ForEach(ImageMode.allCases) { mode in
                                ComparisonIconButton(title: mode.rawValue, symbol: mode.symbol, active: tab.imageMode == mode) {
                                    tab.imageMode = mode
                                }
                            }
                        }
                    } else if tab.mode == .folders, tab.folder != nil {
                        FolderTitleControls(tab: tab)
                    }

                    if isText && tab.mode != .merge {
                        ComparisonIconButton(title: "Change List", symbol: "sidebar.trailing", active: tab.showChanges) {
                            tab.readerMode = false
                            tab.showChanges.toggle()
                        }
                    }

                    if hasShelf || isText || isImage || fileProperties != nil {
                        ComparisonPill {
                            if hasShelf {
                                ComparisonIconButton(title: "File Shelf", symbol: "rectangle.topthird.inset.filled", active: tab.showShelf) {
                                    tab.readerMode = false
                                    tab.showShelf.toggle()
                                }
                            }
                            if let fileProperties {
                                FilePropertiesButton(request: fileProperties).id(tab.id)
                            }
                            if isText && tab.mode != .merge {
                                TextShareButton(workspace: workspace, tab: tab).frame(width: 23, height: 23)
                            } else if isImage {
                                ComparisonIconButton(title: "Pixel Comparison", symbol: "eyedropper", active: tab.inspect) {
                                    tab.inspect.toggle()
                                }
                            }
                        }
                    }
                    ComparisonPill {
                        if tab.mode == .files {
                            ComparisonIconButton(title: "Add from Clipboard", symbol: "document.on.clipboard") {
                                if !workspace.pasteAsFile() { openPaste() }
                            }
                        }
                        ComparisonIconButton(title: "Add Files…", symbol: "doc.badge.plus") { workspace.chooseFiles() }
                            .disabled(tab.copying)
                        if !tab.hasInputs {
                            ComparisonIconButton(title: "New Comparison", symbol: "plus") { workspace.new() }
                        }
                    }
                }
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard !urls.isEmpty, !tab.copying else { return false }
            workspace.open(urls, in: tab)
            return true
        } isTargeted: { dropTarget = $0 }
        .overlay {
            if dropTarget {
                RoundedRectangle(cornerRadius: 9).strokeBorder(Color.accentColor, lineWidth: 2)
                    .padding(7).allowsHitTesting(false)
            }
        }
        .sheet(isPresented: $showPaste) { pasteSheet }
        .sheet(isPresented: Binding(get: { workspace.commitLookup }, set: { workspace.commitLookup = $0 })) {
            CommitLookup(workspace: workspace)
        }
        .confirmationDialog("Close comparison?", isPresented: Binding(
            get: { workspace.closeConfirmation != nil }, set: { if !$0 { workspace.closeConfirmation = nil } }
        )) {
            if let item = workspace.tabs.first(where: { $0.id == workspace.closeConfirmation }),
               !item.textChoices.isEmpty {
                Button("Save and Close") {
                    workspace.closeConfirmation = nil
                    workspace.saveTextEdits(in: item, closeWhenSaved: true)
                }
            }
            Button("Discard Changes and Close", role: .destructive) {
                if let id = workspace.closeConfirmation { workspace.close(id) }
                workspace.closeConfirmation = nil
            }
        } message: { Text("This tab has unsaved changes.") }

    }

    private var tabStrip: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 2) {
                ForEach(workspace.tabs) { item in
                    let selected = workspace.selected == item.id
                    HStack(spacing: 7) {
                        Button {
                            workspace.selected = item.id
                        } label: {
                            Label(item.title, systemImage: item.mode.icon)
                                .lineLimit(1).truncationMode(.middle).frame(maxWidth: 210)
                        }
                        .buttonStyle(.borderless)
                        .help(item.title)
                        Button("Close Tab", systemImage: "xmark") {
                            workspace.requestClose(item)
                        }
                        .labelStyle(.iconOnly).font(.system(size: 9, weight: .semibold)).buttonStyle(.borderless)
                        .foregroundStyle(.secondary).disabled(item.copying)
                    }
                    .font(.system(size: 12))
                    .padding(.horizontal, 9).padding(.vertical, 6)
                    .background(selected ? Color.accentColor.opacity(0.13) : .clear, in: RoundedRectangle(cornerRadius: 5))
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .contextMenu {
                        Button("Move Tab to New Window") {
                            if let destination = workspace.windows?.detach(item, from: workspace) {
                                openWindow(id: "comparison", value: destination.id)
                            }
                        }
                        .disabled(workspace.tabs.count < 2 || item.copying || item.savingTextEdits)
                    }
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 3)
        }
        .scrollIndicators(.hidden)
        .comparisonBar()
    }

    @ViewBuilder
    private func tabContent(_ item: WorkspaceTab) -> some View {
        VStack(spacing: 0) {
            if item.showShelf, !item.readerMode, item.externalChanges.isEmpty, item.mode == .files || item.mode == .folders {
                FileShelf(workspace: workspace, tab: item)
                Divider()
            }
            review(item)
        }
    }

    @ViewBuilder
    private func review(_ item: WorkspaceTab) -> some View {
        switch item.mode {
        case .files:
            if !item.externalChanges.isEmpty {
                ExternalChangesReview(workspace: workspace, tab: item)
            } else {
                fileReview(item)
            }
        case .folders:
            sourceStrip(item)
            Divider()
            FolderReview(workspace: workspace, tab: item)
        case .git:
            GitReview(workspace: workspace, tab: item)
        case .merge:
            if item.merge == nil {
                sourceStrip(item)
                Divider()
            }
            MergeReview(workspace: workspace, tab: item)
        }
    }

    @ViewBuilder
    private func fileReview(_ item: WorkspaceTab) -> some View {
        if !item.readerMode, item.a != nil || item.b != nil || item.comparison != nil {
            sourceStrip(item)
            Divider()
        }
        if let comparison = item.comparison {
            ComparisonReview(workspace: workspace, tab: item, comparison: comparison)
        } else if item.updatingPreview {
            LoadingView(text: "Comparing files…")
        } else if !item.hasInputs {
            WelcomeView(workspace: workspace, pasteText: openPaste)
        } else {
            EmptyState(icon: "rectangle.split.2x1", title: "Add a second file") {
                Button("Open Files…") { workspace.chooseFiles() }.buttonStyle(.borderedProminent)
                Button("Paste Text…") { openPaste() }
            }
        }
    }

    private func sourceStrip(_ item: WorkspaceTab) -> some View {
        HStack(spacing: 0) {
            SourceButton(input: item.a, side: "A", fallback: item.comparison?.names.first,
                         fileHistory: openFileHistory) { workspace.chooseFiles(side: 0) }
            if item.mode == .merge && !item.imageConflict {
                SourceButton(input: item.base, side: "Base", placeholder: "Choose a base…") { workspace.chooseFiles(base: true) }
                if item.base != nil {
                    ComparisonIconButton(title: "Remove Base", symbol: "xmark.circle") { workspace.clearMergeBase() }
                }
            } else {
                ComparisonIconButton(title: "Swap A & B", symbol: "arrow.left.arrow.right.circle.fill") { workspace.swap() }
                    .disabled(item.a == nil || item.b == nil || item.copying)
            }
            SourceButton(input: item.b, side: "B", fallback: item.comparison?.names.dropFirst().first,
                         fileHistory: openFileHistory) { workspace.chooseFiles(side: 1) }
        }
        .padding(.horizontal, 7)
        .frame(height: 26)
        .comparisonBar()
    }

    private func openFileHistory(_ file: URL) {
        workspace.receiveRepositoryLink("history", parameters: [], file: file)
    }

    private func openPaste() {
        pasteA = ""
        pasteB = ""
        showPaste = true
    }

    private var pasteSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Compare Pasted Text").font(.headline)
            HStack(spacing: 12) {
                VStack(alignment: .leading) {
                    Text("A").font(.caption).foregroundStyle(.secondary)
                    TextEditor(text: $pasteA).font(.system(.body, design: .monospaced))
                        .accessibilityLabel("Text A").border(Color(nsColor: .separatorColor))
                }
                VStack(alignment: .leading) {
                    Text("B").font(.caption).foregroundStyle(.secondary)
                    TextEditor(text: $pasteB).font(.system(.body, design: .monospaced))
                        .accessibilityLabel("Text B").border(Color(nsColor: .separatorColor))
                }
            }
            HStack {
                Spacer()
                Button("Cancel") { showPaste = false }.keyboardShortcut(.cancelAction)
                Button("Compare") { workspace.paste(pasteA, pasteB); showPaste = false }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18).frame(width: 680, height: 370)
    }
}

struct EmptyState<Actions: View>: View {
    let icon: String
    let title: String
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        VStack(spacing: 13) {
            Image(systemName: icon).font(.system(size: 32, weight: .light)).foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(title).font(.title3.weight(.medium))
            HStack(spacing: 8, content: actions)
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct LoadingView: View {
    let text: String
    var body: some View {
        VStack(spacing: 9) { ProgressView().controlSize(.small); Text(text).foregroundStyle(.secondary) }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct SourceButton: View {
    let input: Input?
    let side: String
    var placeholder = "Choose a file…"
    var fallback: String? = nil
    var fileHistory: ((URL) -> Void)? = nil
    let action: () -> Void

    var body: some View {
        GeometryReader { geometry in
            HStack(spacing: 4) {
                ComparisonBadge(value: side, active: input != nil || fallback != nil)
                if let folder = input?.url?.deletingLastPathComponent(), folder.path != "/" {
                    let parents = parentFolders(of: folder)
                    let visible = visibleFolders(in: parents, width: geometry.size.width)
                    let overflow = parents.dropLast(visible.count)
                    if !overflow.isEmpty {
                        Menu {
                            ForEach(overflow, id: \.path) { parent in
                                Menu(parent.lastPathComponent) { PathActions(input: .file(parent)) }
                            }
                        } label: { Image(systemName: "ellipsis").frame(minWidth: 10).accessibilityLabel("Enclosing Folders") }
                            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    }
                    ForEach(visible, id: \.path) { parent in
                        Menu { PathActions(input: .file(parent)) } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "folder.fill")
                                if geometry.size.width > 190 { Text(parent.lastPathComponent).lineLimit(1).truncationMode(.middle) }
                            }
                            .frame(maxWidth: 108)
                            .foregroundStyle(.secondary)
                        }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize(horizontal: true, vertical: false)
                        .help(parent.path)
                        Image(systemName: "chevron.right").font(.system(size: 8)).foregroundStyle(.tertiary)
                    }
                }
                if let input {
                    Menu {
                        PathActions(input: input)
                        if let file = input.url, !file.hasDirectoryPath, let fileHistory {
                            Button("Show File History") { fileHistory(file) }
                        }
                        Divider()
                        Button("Choose a Different File…", action: action)
                    } label: { fileLabel(input.name, folder: input.url?.hasDirectoryPath == true) }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden)
                    .help(input.path ?? input.name)
                } else {
                    Button(action: action) {
                        fileLabel(fallback ?? placeholder, folder: false)
                            .foregroundStyle(fallback == nil ? .secondary : .primary)
                    }.buttonStyle(.borderless)
                }
                Spacer(minLength: 0)
            }
            .frame(height: geometry.size.height, alignment: .center)
        }
        .font(.system(size: 10.5))
    }

    private func fileLabel(_ name: String, folder: Bool) -> some View {
        HStack(spacing: 4) {
            Image(systemName: folder ? "folder" : "doc.text").foregroundStyle(.secondary)
            Text(name).lineLimit(1).truncationMode(.middle)
        }
    }

    private func parentFolders(of directory: URL) -> [URL] {
        var folder = directory
        var folders: [URL] = []
        while folder.path != "/" && !folder.path.isEmpty {
            folders.append(folder)
            folder.deleteLastPathComponent()
        }
        return folders.reversed()
    }

    private func visibleFolders(in parents: [URL], width: CGFloat) -> [URL] {
        var budget = max(22, width * 0.48 - 25)
        var result: [URL] = []
        for parent in parents.reversed() {
            let label = (parent.lastPathComponent as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 10.5)])
            let cost = min(108, label.width + 14) + 13
            guard result.isEmpty || cost <= budget else { break }
            result.append(parent)
            budget -= cost
        }
        return result.reversed()
    }
}
