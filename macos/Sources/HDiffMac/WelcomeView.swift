import AppKit
import HDiffIntake
import SwiftUI

struct WelcomeView: View {
    let workspace: Workspace
    var standalone = false
    var pasteText: (() -> Void)? = nil

    @AppStorage(WorkspacePersistence.keepWelcomeKey) private var keepWelcome = false
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @ViewState private var section: Section = .start
    @ViewState private var tourStep: WelcomeTourStep = .intro
    @ViewState private var dropTarget = false

    private enum Section: String, CaseIterable {
        case recent = "Recents", favorites = "Favorites", repositories = "Repositories"
        case start = "Getting Started", integration = "Integration", blog = "Blog", whatsNew = "What’s New"

        var icon: String {
            switch self {
            case .start: "rectangle.split.2x1"
            case .recent: "clock"
            case .favorites: "star"
            case .repositories: "point.3.connected.trianglepath.dotted"
            case .integration: "terminal"
            case .blog: "text.alignleft"
            case .whatsNew: "sparkle"
            }
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 9) {
                    WelcomeBrandMark(size: 25)
                    Text("hdiff").font(.system(size: 18, weight: .semibold))
                }
                .padding(.horizontal, 11).padding(.bottom, 15)
                ForEach(Section.allCases, id: \.self) { item in
                    Button {
                        section = item
                    } label: {
                        Label(item.rawValue, systemImage: item.icon)
                            .font(.callout)
                            .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                            .padding(.horizontal, 10)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .background(section == item ? Color.primary.opacity(0.10) : .clear,
                                in: RoundedRectangle(cornerRadius: 5))
                    .accessibilityAddTraits(section == item ? .isSelected : [])
                }
                Spacer()
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 17)
            .frame(width: 182)
            .background(.regularMaterial)
            Divider()
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    if section != .start { Text(section.rawValue).font(.title3.weight(.semibold)) }
                    Spacer(minLength: 8)
                    if section == .start {
                        if let pasteText { Button("Paste Text…", action: pasteText) }
                        else { Button("Compare Clipboard") { choose { _ = workspace.pasteAsFile(newTab: true) } } }
                    }
                    Button("Open…") { choose { workspace.chooseFiles() } }
                }
                .padding(.horizontal, 20).frame(height: section == .start ? 42 : 54)
                if section == .start {
                    WelcomeTour(step: $tourStep) { example in
                        choose { workspace.openExample(example) }
                    } showIntegration: {
                        section = .integration
                    } finish: {
                        tourStep = .intro
                        section = .recent
                    }
                } else {
                    Divider()
                    ScrollView {
                        content.padding(20).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .frame(minWidth: 625, minHeight: 410)
        .dropDestination(for: URL.self) { files, _ in
            guard !files.isEmpty else { return false }
            choose { workspace.open(files, in: workspace.incomingTab()) }
            return true
        } isTargeted: { dropTarget = $0 }
        .overlay {
            if dropTarget {
                RoundedRectangle(cornerRadius: 10).strokeBorder(Color.comparisonAccent, lineWidth: 2)
                    .padding(7).allowsHitTesting(false)
            }
        }
    }

    @ViewBuilder private var content: some View {
        switch section {
        case .start:
            EmptyView()
        case .recent, .favorites:
            let records = workspace.recents.filter { section == .recent || $0.favorite }
            if records.isEmpty {
                Text(section == .favorites ? "Mark a recent comparison as a favorite to find it here." :
                     "Comparisons will appear here after you open files or folders.").foregroundStyle(.secondary)
            }
            VStack(spacing: 7) {
                ForEach(records) { recent in
                    HStack {
                        Button {
                            choose { workspace.openRecent(recent) }
                        } label: { row(recent.title, symbol: "rectangle.split.2x1", subtitle: recent.paths.first ?? "") }
                            .buttonStyle(.plain)
                        Button(recent.favorite ? "Remove from Favorites" : "Add to Favorites",
                               systemImage: recent.favorite ? "star.fill" : "star") {
                            workspace.toggleFavorite(recent)
                        }.labelStyle(.iconOnly).buttonStyle(.borderless)
                    }
                    Divider()
                }
            }
        case .repositories:
            if workspace.knownRepositories.isEmpty {
                Text("Open a Git working copy to add it here.").foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 9) {
                ForEach(workspace.knownRepositories, id: \.self) { path in
                    let url = URL(fileURLWithPath: path, isDirectory: true)
                    Button {
                        choose { workspace.openGitChangeset(root: url, a: "HEAD", b: "", parent: nil) }
                    } label: { row(url.lastPathComponent, symbol: Mode.git.icon, subtitle: path) }
                        .buttonStyle(.plain)
                    Divider()
                }
                Button("Add Repository…") {
                    choose {
                        workspace.selectMode(.git)
                        workspace.chooseFiles()
                    }
                }
            }
        case .integration:
            VStack(alignment: .leading, spacing: 14) {
                row("Command Line", symbol: "terminal", subtitle: "Open comparisons and merge outputs from scripts.")
                row("Menu Bar Companion", symbol: "menubar.rectangle", subtitle: "Drop files or send the clipboard when hdiff is closed.")
                row("AppleScript and Shortcuts", symbol: "applescript", subtitle: "Open comparisons from macOS automation.")
                SettingsLink { Label("Open Settings", systemImage: "gearshape") }.buttonStyle(.bordered)
            }
        case .blog:
            VStack(alignment: .leading, spacing: 19) {
                article("Review a branch one commit at a time", symbol: Mode.git.icon,
                        text: "Open a repository, choose a branch in the repository browser, and select a commit. Open its changeset to review just the files changed by that commit.",
                        sample: .git)
                Divider()
                article("Find when a line changed", symbol: "clock.arrow.circlepath",
                        text: "Select a changed file and open File History. Search the messages, authors, or hashes, then choose two revisions to compare.",
                        sample: .history)
            }
        case .whatsNew:
            VStack(alignment: .leading, spacing: 15) {
                if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
                    Text("hdiff \(version)").font(.headline)
                }
                row("Native macOS workspace", symbol: "macwindow", subtitle: "Review comparisons without leaving the file shelf or source paths.")
                row("Linked worktrees", symbol: Mode.git.icon, subtitle: "Compare working copies against a branch or each other.")
                row("Image inspection", symbol: "viewfinder", subtitle: "Inspect pixel values, align revisions, and see differences.")
            }
        }
    }

    private func article(_ title: String, symbol: String, text: String, sample: WelcomeExample) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Label(title, systemImage: symbol).font(.headline)
            Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Button("Open Sample") { choose { workspace.openExample(sample) } }
        }
    }

    private func row(_ title: String, symbol: String, subtitle: String) -> some View {
        HStack(spacing: 11) {
            Image(systemName: symbol).font(.system(size: 17, weight: .medium)).foregroundStyle(Color.comparisonAccent)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.callout.weight(.medium)).lineLimit(1)
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer()
        }.padding(.vertical, 5).contentShape(Rectangle())
    }

    private func choose(_ action: () -> Void) {
        if standalone { openWindow(id: "workspace") }
        action()
        if standalone && !keepWelcome && !NSEvent.modifierFlags.contains(.option) {
            dismissWindow(id: "welcome")
        }
    }
}

enum WelcomeExample: String, CaseIterable, Identifiable {
    case text, merge, images, folders, git, history
    var id: Self { self }

    var title: String {
        switch self {
        case .text: "Compare Text"
        case .images: "Compare Images"
        case .folders: "Compare Folders"
        case .merge: "Merge Text"
        case .git: "Compare Changesets"
        case .history: "File History"
        }
    }

    var symbol: String {
        switch self {
        case .text: "doc.text"
        case .images: "photo.on.rectangle"
        case .folders: Mode.folders.icon
        case .merge: Mode.merge.icon
        case .git: Mode.git.icon
        case .history: "clock.arrow.circlepath"
        }
    }

    var description: String {
        switch self {
        case .text: "Review additions, deletions, and changed words."
        case .images: "Compare two revisions of a simple graphic."
        case .folders: "Find new and changed files in two folder trees."
        case .merge: "Choose between edits made from a common base."
        case .git: "Review the changed files in a Git working copy or revision."
        case .history: "Find earlier versions of a file and compare two revisions."
        }
    }
}

@MainActor
extension Workspace {
    func openExample(_ example: WelcomeExample) {
        switch example {
        case .text:
            offer([
                .text("Release Notes A.md", WelcomeSampleContent.releaseA.joined(separator: "\n") + "\n"),
                .text("Release Notes B.md", WelcomeSampleContent.releaseB.joined(separator: "\n") + "\n"),
            ], to: incomingTab())
        case .merge:
            let target = incomingTab(mode: .merge, label: "Merge Example")
            target.layout = .unified
            target.base = .text("Base.txt", "Release Schedule\n\(WelcomeSampleContent.mergeBase)\n")
            target.a = .text("Local.txt", "Release Schedule\n\(WelcomeSampleContent.mergeA)\n")
            target.b = .text("Incoming.txt", "Release Schedule\n\(WelcomeSampleContent.mergeB)\n")
            resetMerge(target)
        case .images:
            do {
                let a = try sampleImage(.a)
                let b = try sampleImage(.b)
                offer([.image("Artboard A.png", a), .image("Artboard B.png", b)], to: incomingTab())
            } catch { tab.error = error.localizedDescription }
        case .folders:
            let fixture = IntakeDirectory(id: UUID())
            do {
                try fixture.create()
                let roots = try ["Folder A", "Folder B"].map { name -> URL in
                    let folder = fixture.url.appendingPathComponent(name, isDirectory: true)
                    let docs = folder.appendingPathComponent("Documentation", isDirectory: true)
                    try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
                    try Data("Draft in \(name)\n".utf8).write(to: docs.appendingPathComponent("Readme.txt"))
                    return folder
                }
                try Data("New reference\n".utf8).write(to: roots[1].appendingPathComponent("Reference.txt"))
                let target = incomingTab(mode: .folders)
                target.ownedSnapshots.append(fixture)
                open(roots, in: target)
            } catch { fixture.remove(); tab.error = error.localizedDescription }
        case .git, .history:
            let origin = tab
            let fixture = IntakeDirectory(id: UUID())
            Task {
                do {
                    let root = try await Task.detached(priority: .userInitiated) {
                        try fixture.create()
                        let root = fixture.url.appendingPathComponent("Sample Repository", isDirectory: true)
                        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                        func git(_ arguments: [String]) throws {
                            let process = Process()
                            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
                            process.currentDirectoryURL = root
                            process.arguments = ["-c", "core.hooksPath=/dev/null", "-c", "commit.gpgsign=false",
                                                 "-c", "user.name=hdiff Example", "-c", "user.email=example@localhost"] + arguments
                            process.standardOutput = FileHandle.nullDevice
                            process.standardError = FileHandle.nullDevice
                            try process.run()
                            process.waitUntilExit()
                            guard process.terminationStatus == 0 else { throw IntakeFailure("Git could not create the example repository.") }
                        }
                        try git(["init", "-q"])
                        let file = root.appendingPathComponent("Notes.md")
                        try Data("# Notes\n\(WelcomeSampleContent.notesA)\n".utf8).write(to: file)
                        try git(["add", "Notes.md"])
                        try git(["commit", "-qm", "Add first draft"])
                        try Data("# Notes\n\(WelcomeSampleContent.notesB)\n".utf8).write(to: file)
                        try git(["add", "Notes.md"])
                        try git(["commit", "-qm", "Prepare review draft"])
                        try Data("# Notes\n\(WelcomeSampleContent.notesWorking)\n".utf8).write(to: file)
                        try Data("Check the heading\nVerify links\n".utf8)
                            .write(to: root.appendingPathComponent("Checklist.txt"))
                        return root
                    }.value
                    let target = openGitChangeset(root: root, a: "HEAD", b: "", parent: nil,
                                                  path: example == .history ? "Notes.md" : nil)
                    target.label = example == .history ? "File History Sample" : "Changeset Sample"
                    if example == .git { target.selection = "Notes.md" }
                    target.ownedSnapshots.append(fixture)
                } catch {
                    fixture.remove()
                    origin.error = error.localizedDescription
                }
            }
        }
    }

    private func sampleImage(_ revision: WelcomeImageRevision) throws -> Data {
        let drawing = revision.artwork
        guard let tiff = drawing.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
              let png = bitmap.representation(using: .png, properties: [:]) else {
            throw IntakeFailure("The sample images could not be created.")
        }
        return png
    }
}
