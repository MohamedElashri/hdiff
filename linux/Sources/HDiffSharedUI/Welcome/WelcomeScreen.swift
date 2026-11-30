import Foundation
import SwiftCrossUI

struct WelcomeScreen: View {
    private enum Section: String, CaseIterable {
        case start = "Getting Started", recent = "Recents", favorites = "Favorites", repositories = "Repositories"
        case integration = "Integration", articles = "Articles", whatsNew = "What’s New"
    }

    enum Mode: String, CaseIterable, Sendable {
        case files = "Files", folders = "Folders", git = "Git", merge = "Merge", paste = "Paste Text"
    }

    struct Navigation: Equatable {
        let id = UUID()
        let mode: Mode?
    }

    let palette: ComparisonPalette
    var navigation: Navigation? = nil
    let incoming: [String]
    let clipboardAtLaunch: Bool
    let clipboardRequest: Int
    let onClearIncoming: @MainActor @Sendable () -> Void
    let open: @MainActor @Sendable (WorkspaceContent) -> Void
    let openClipboard: @MainActor @Sendable ([SourceInput]) -> Void
    @Binding var library: ComparisonLibrary
    @State private var section = Section.start
    @State private var tour: WelcomeSample?
    @State private var mode = Mode.files
    @State private var first = ""
    @State private var second = ""
    @State private var base = ""
    @State private var notice: String?
    @State private var openingTask: Task<Void, Never>?
    @State private var readStartupClipboard = false

    private var opening: Bool { openingTask != nil }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            palette.rule.frame(width: 1)
            Group {
                switch section {
                case .start:
                    if let tour { tourPage(tour) } else { intake }
                case .recent, .favorites: recentList
                case .repositories: repositoryList
                case .integration:
                    ScrollView(.vertical) { LinuxIntegrationPanel(palette: palette).padding(16) }
                case .articles: articles
                case .whatsNew: whatsNew
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.canvas)
        .onAppear {
            acceptIncoming()
            if clipboardAtLaunch, !readStartupClipboard {
                readStartupClipboard = true
                pasteIntake()
            }
        }
        .onDisappear { openingTask?.cancel() }
        .onChange(of: incoming) { acceptIncoming() }
        .onChange(of: navigation) {
            guard let navigation else { return }
            tour = nil
            if let mode = navigation.mode {
                section = .start
                select(mode)
            } else { section = .recent }
        }
        .onChange(of: clipboardRequest) {
            section = .start
            tour = nil
            pasteIntake()
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(Section.allCases, id: \.self) { item in
                Button {
                    section = item
                    tour = nil
                    notice = nil
                } label: {
                    Text(item.rawValue).font(.system(size: 13)).padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(item == section ? palette.selectedList : palette.card)
                }.buttonStyle(.plain)
            }
            Spacer()
        }
        .padding(12).frame(width: 170).background(palette.card)
    }

    private var intake: some View {
        VStack(spacing: 13) {
            Spacer(minLength: 10)
            ChromeIcon.blocks.outline(palette.accent).frame(width: 42, height: 38)
                .background(RoundedRectangle(cornerRadius: 9).fill(palette.inactiveBadge))
            Text("Welcome to hdiff").font(.system(size: 26, weight: .bold))
            HStack(spacing: 5) {
                ForEach(Mode.allCases, id: \.self) { choice in
                    Button(choice.rawValue) { select(choice) }.disabled(mode == choice)
                }
            }
            if mode == .paste {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text("Text A")
                            Spacer(minLength: 0)
                            Button("Paste A") { paste(0) }
                        }
                        TextEditor(text: $first).frame(width: 260, height: 110)
                    }
                    .frame(width: 260)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text("Text B")
                            Spacer(minLength: 0)
                            Button("Paste B") { paste(1) }
                        }
                        TextEditor(text: $second).frame(width: 260, height: 110)
                    }
                    .frame(width: 260)
                }
            } else {
                pathField(mode == .git ? "Repository" : "A", path: $first, directories: mode == .git || mode == .folders)
                if mode == .merge { pathField("Base", path: $base, directories: false) }
                if mode != .git { pathField("B", path: $second, directories: mode == .folders) }
            }
            HStack {
                Button("Open Example") {
                    openSample(.text)
                }.disabled(opening)
                Button("Take the Tour") { tour = .text }
                Button(opening ? "Opening…" : (mode == .merge ? "Review Merge" : "Compare")) { start() }
                    .disabled(opening || (mode == .paste ? (first.isEmpty && second.isEmpty) :
                        (first.isEmpty || (mode != .git && second.isEmpty))))
            }
            if let notice { Text(notice).font(.system(size: 12)).lineLimit(3) }
            Spacer(minLength: 10)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.canvas)
    }

    private func tourPage(_ sample: WelcomeSample) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            WorkspaceHeading(title: sample.rawValue, detail: "Getting Started", palette: palette) {
                Button("Back to Welcome") { tour = nil }
            }
            HStack(spacing: 5) {
                ForEach(WelcomeSample.allCases, id: \.self) { page in
                    Button(page.rawValue) { tour = page }.disabled(page == sample)
                }
            }.padding(.horizontal, 16)
            Text(sample.description).padding(.horizontal, 16)
            HStack(spacing: 8) {
                Button("Open Sample") { openSample(sample) }.disabled(opening)
                if let index = WelcomeSample.allCases.firstIndex(of: sample) {
                    if index > 0 { Button("Previous") { tour = WelcomeSample.allCases[index - 1] } }
                    if index + 1 < WelcomeSample.allCases.count { Button("Next") { tour = WelcomeSample.allCases[index + 1] } }
                    else { Button("Integration") { section = .integration } }
                }
            }.padding(.horizontal, 16)
            if let notice { WorkspaceNotice(message: notice, palette: palette) { self.notice = nil } }
            Spacer()
        }
    }

    private var recentList: some View {
        let items = section == .favorites ? library.recents.filter(\.favorite) : library.recents
        return VStack(spacing: 0) {
            WorkspaceHeading(title: section.rawValue, detail: "\(items.count) comparisons", palette: palette) {}
            if let notice { WorkspaceNotice(message: notice, palette: palette) { self.notice = nil } }
            if items.isEmpty {
                Text(section == .favorites ? "Mark a recent comparison as a favorite to keep it here."
                     : "File and folder comparisons appear here after you open them.")
                    .foregroundColor(palette.muted).padding(16)
            }
            ScrollView(.vertical) {
                VStack(spacing: 4) {
                    ForEach(items, id: \.id) { recent in
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(recent.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                                Text(recent.paths.joined(separator: "   ·   "))
                                    .font(.system(size: 11)).foregroundColor(palette.muted).lineLimit(1)
                            }
                            Spacer(minLength: 5)
                            Button("Open") { openRecent(recent) }.disabled(opening)
                            Button(recent.favorite ? "Remove Favorite" : "Add Favorite") { library.toggleFavorite(recent) }
                            Button("Remove") { library.recents.removeAll { $0.id == recent.id } }
                        }.padding(8).background(palette.card)
                    }
                }.padding(12)
            }.frame(maxHeight: .infinity)
        }
    }

    private var repositoryList: some View {
        VStack(spacing: 0) {
            WorkspaceHeading(title: "Repositories", detail: "\(library.repositories.count) saved", palette: palette) {
                PathPickerButton(enabled: !opening, title: "Add Repository", directories: true, onPick: { addRepository($0, open: false) }) {
                    Text("Add Repository…").padding(5)
                }
            }
            if let notice { WorkspaceNotice(message: notice, palette: palette) { self.notice = nil } }
            ScrollView(.vertical) {
                VStack(spacing: 5) {
                    ForEach(library.repositories, id: \.self) { root in
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(pathName(root)).font(.system(size: 13, weight: .semibold))
                                Text(root).font(.system(size: 11)).foregroundColor(palette.muted).lineLimit(1)
                            }
                            Spacer(minLength: 5)
                            Button("Open") { addRepository(root, open: true) }.disabled(opening)
                            Button("Remove") { library.repositories.removeAll { $0 == root } }
                        }.padding(8).background(palette.card)
                    }
                }.padding(12)
            }.frame(maxHeight: .infinity)
        }
    }

    private var whatsNew: some View {
        VStack(alignment: .leading, spacing: 10) {
            WorkspaceHeading(title: "What’s New", detail: "hdiff on Linux", palette: palette) {}
            Text("Continuous text review, staged edits, image registration, repository browsing, and merge recovery.")
                .padding(.horizontal, 16)
            Button("Open the Release Notes Example") { openSample(.text) }
                .disabled(opening).padding(.horizontal, 16)
            Spacer()
        }
    }

    private var articles: some View {
        VStack(alignment: .leading, spacing: 10) {
            WorkspaceHeading(title: "Articles", detail: "Comparison workflows", palette: palette) {}
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(WelcomeSample.allCases, id: \.self) { sample in
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(sample.rawValue).font(.system(size: 14, weight: .semibold))
                                Text(sample.description).font(.system(size: 12)).foregroundColor(palette.muted)
                            }
                            Spacer()
                            Button("Open Guide") { section = .start; tour = sample }
                        }.padding(8).background(palette.card)
                    }
                }.padding(12)
            }
        }
    }

    private func addRepository(_ path: String, open shouldOpen: Bool) {
        prepare({ try RepositorySnapshot.compare(path) }) { snapshot in
            library.remember(repository: snapshot.reference.root)
            if shouldOpen { open(.git(snapshot, "HEAD", "Working Copy")) }
        }
    }

    private func openRecent(_ recent: ComparisonLibrary.Recent) {
        guard recent.paths.count == 2 else {
            notice = "This recent comparison does not have two paths."
            return
        }
        let a = recent.paths[0], b = recent.paths[1]
        prepare({ try WorkspaceContent.open(a, b) }, then: open)
    }

    private func openSample(_ sample: WelcomeSample) {
        prepare({ try sample.open() }, then: open)
    }

    private func pathField(_ label: String, path: Binding<String>, directories: Bool) -> some View {
        HStack(spacing: 7) {
            Text(label).untruncatedLabel().frame(width: 68, alignment: .trailing)
            TextField(label == "Base" ? "Optional base file" : "Enter a path", text: path).frame(width: 350)
            PathPickerButton(title: "Choose \(label)", directories: directories, onPick: { path.wrappedValue = $0 }) {
                Text("Browse…").padding(5)
            }
        }
    }

    private func select(_ choice: Mode) {
        mode = choice
        first = ""
        second = ""
        base = ""
        notice = nil
        onClearIncoming()
    }

    private func acceptIncoming() {
        guard let path = incoming.first else { return }
        section = .start
        tour = nil
        var directory: ObjCBool = false
        _ = FileManager.default.fileExists(atPath: path, isDirectory: &directory)
        mode = directory.boolValue ? .folders : .files
        first = path
        second = ""
        base = ""
        notice = nil
    }

    private func paste(_ side: Int) {
        Task { @MainActor in
            let text = await readClipboardText()
            guard mode == .paste else { return }
            guard let text else { notice = "The clipboard does not contain text."; return }
            if side == 0 { first = text } else { second = text }
            notice = nil
        }
    }

    private func pasteIntake() {
        Task { @MainActor in
            let sources = await readClipboardInputs()
            if sources.count == 1, let text = sources[0].text {
                select(.paste)
                first = text
            } else {
                openClipboard(sources)
            }
        }
    }

    private func start() {
        let mode = mode, first = first, second = second, base = base
        prepare({
            switch mode {
            case .files: try .open(first, second)
            case .folders: .folders(try .compare([first, second]))
            case .git: .git(try .compare(first), "HEAD", "Working Copy")
            case .paste: try .compare(.inputs(.text("Pasted Text A", first), .text("Pasted Text B", second)))
            case .merge:
                try .merge(MergeSources(a: .file(first), base: base.isEmpty ? nil : .file(base),
                                       b: .file(second), output: nil))
            }
        }, then: open)
    }

    private func prepare<Value: Sendable>(_ work: @escaping @Sendable () throws -> Value,
                                          then finish: @escaping @MainActor (Value) -> Void) {
        guard !opening else { return }
        notice = nil
        openingTask = Task { @MainActor in
            defer { openingTask = nil }
            do {
                let result = try await Task.detached(priority: .userInitiated, operation: work).value
                guard !Task.isCancelled else { return }
                finish(result)
            } catch {
                if !Task.isCancelled { notice = error.localizedDescription }
            }
        }
    }
}
