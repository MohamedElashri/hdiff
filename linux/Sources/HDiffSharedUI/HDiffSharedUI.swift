import Foundation
import CGtk
import GtkBackend
import HDiffGtkSnapshot
import SwiftCrossUI

struct WorkspaceLaunch: Sendable {
    var externalMerge = false
    let prepare: @Sendable () throws -> WorkspaceContent
}

@main
struct HDiffSharedUI: App {
    private let launch: WorkspaceLaunch?
    private let store: WorkspaceStore?
    private let session: WorkspaceStore.Session?
    private let startupNotice: String?
    private let incoming: [String]
    private let clipboardAtLaunch: Bool
    private let startupURLs: [URL]
    private let updates: LinuxUpdates
    let backend: GtkBackend

    init() {
        let usage = """
        Usage: hdiff [--check] [A B]
               hdiff --version
               hdiff --no-recovery [A B]
               hdiff --welcome
               hdiff --open [FILE…]
               hdiff --clipboard
               hdiff [--check] --text A B
               hdiff [--check] --stdin [FILE]
               hdiff [--check] --git REPOSITORY [A B]
               hdiff [--check] --history FILE
               hdiff [--check] --commit HASH [WORKING_COPY]
               hdiff --url HDIFF_URL
               hdiff [--check] --changeset LABEL A B [A B…]
               hdiff [--check] --merge BASE A B [--output FILE]
               hdiff [--check] --merge-no-base A B [--output FILE]
        """
        var arguments = Array(CommandLine.arguments.dropFirst())
        if arguments == ["--help"] || arguments == ["-h"] {
            print(usage)
            exit(0)
        }
        let installed = LinuxInstallation.current()
        if arguments == ["--version"] {
            print("hdiff \(installed.version ?? "development") (\(installed.method.label))")
            exit(0)
        }
        let checkOnly = arguments.first == "--check"
        if checkOnly { arguments.removeFirst() }
        let isolated = arguments.first == "--no-recovery"
        if isolated { arguments.removeFirst() }

        // Read the same settings when launched as hdiff or by the Swift package executable name.
        if ProcessInfo.processInfo.processName != "HDiffSharedUI" {
            UserDefaults.standard.addSuite(named: "HDiffSharedUI")
        }
        let request: WorkspaceLaunch?
        do {
            request = try Self.parse(arguments, usage: usage)
            if checkOnly {
                print(try request?.prepare().summary ?? "Welcome")
                exit(0)
            }
        } catch {
            FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
            exit(2)
        }

        var storage: WorkspaceStore?
        var restored: WorkspaceStore.Session?
        var notice: String?
        if !isolated && request?.externalMerge != true && arguments.first != "--changeset" {
            do {
                let candidate = try WorkspaceStore()
                if UserDefaults.standard.string(forKey: WorkspaceStore.restoreKey) != "false" {
                    restored = try candidate.load()
                }
                storage = candidate
            } catch let error as POSIXError where error.code == .EAGAIN {
                // A second process can compare files without racing the primary recovery file.
            } catch {
                notice = "Workspace recovery is unavailable. \(error.localizedDescription)"
            }
        }
        launch = arguments.isEmpty && restored != nil ? nil : request
        clipboardAtLaunch = arguments == ["--clipboard"]
        startupURLs = arguments.first == "--url" ? arguments.dropFirst().compactMap { URL(string: $0) } : []
        session = (arguments == ["--welcome"] || clipboardAtLaunch)
            ? restored.map { .init(entries: $0.entries, selected: nil) } : restored
        store = storage
        startupNotice = notice
        incoming = arguments.first == "--open" && request == nil
            ? arguments.dropFirst().map { URL(fileURLWithPath: $0).path } : []
        updates = LinuxUpdates(installation: installed)
        let identifier = (arguments.isEmpty || !startupURLs.isEmpty) && !isolated
            ? "dev.hdiff.shared-ui" : "dev.hdiff.shared-ui.p\(ProcessInfo.processInfo.processIdentifier)"
        backend = GtkBackend(appIdentifier: identifier)
    }

    private static func parse(_ arguments: [String], usage: String) throws -> WorkspaceLaunch? {
        switch arguments.first {
        case nil:
            return UserDefaults.standard.string(forKey: "linuxStartAtWelcome") == "true"
                ? nil : WorkspaceLaunch { .text(try .sample()) }
        case "--welcome" where arguments.count == 1: return nil
        case "--clipboard" where arguments.count == 1: return nil
        case "--url" where arguments.count >= 2:
            guard arguments.dropFirst().allSatisfy({ URL(string: $0)?.scheme == "hdiff" }) else {
                throw Core.Failure(message: "Provide a valid hdiff link.")
            }
            return nil
        case "--changeset" where arguments.count >= 4:
            let changeset = try ExternalChangeset(label: arguments[1], paths: Array(arguments.dropFirst(2)))
            return WorkspaceLaunch { .external(changeset) }
        case "--text" where arguments.count == 3:
            return WorkspaceLaunch { try .compare(.inputs(.text("Text A", arguments[1]), .text("Text B", arguments[2]))) }
        case "--stdin" where arguments.count == 1 || arguments.count == 2:
            return WorkspaceLaunch {
                let source = SourceInput.text("Standard Input", try ExternalText.read(.standardInput))
                if arguments.count == 2 { return try .compareInputs(source, .file(arguments[1])) }
                return .pending(PendingComparison(inputs: [source]))
            }
        case "--history" where arguments.count == 2:
            return WorkspaceLaunch { .fileHistory(try .load(arguments[1])) }
        case "--commit" where arguments.count == 2 || arguments.count == 3:
            let library = UserDefaults.standard.string(forKey: "linuxComparisonLibrary").flatMap {
                try? JSONDecoder().decode(ComparisonLibrary.self, from: Data($0.utf8))
            }
            let repositories = library?.repositories ?? []
            return WorkspaceLaunch {
                try GitCommitLookup.open(arguments[1], path: arguments.count == 3 ? arguments[2] : nil,
                                         repositories: repositories)
            }
        case "--open" where arguments.count != 3: return nil
        case "--open" where arguments.count == 3:
            guard SourceInput.groups(arguments.dropFirst().map { .file(URL(fileURLWithPath: $0).path) }).count == 1 else { return nil }
            return WorkspaceLaunch { try .open(arguments[1], arguments[2]) }
        case "--pair" where arguments.count == 3:
            let paths = Array(arguments.dropFirst())
            return WorkspaceLaunch {
                let pair = ExternalChangeset.FilePair(a: paths[0], b: paths[1])
                return try pair.comparison()
            }
        case "--git" where arguments.count == 2 || arguments.count == 4:
            let a = arguments.count == 4 ? arguments[2] : "HEAD"
            let b = arguments.count == 4 ? arguments[3] : "Working Copy"
            return WorkspaceLaunch { .git(try .compare(arguments[1], a, b), a, b) }
        case "--merge", "--merge-no-base":
            let hasBase = arguments[0] == "--merge"
            let count = hasBase ? 4 : 3
            guard arguments.count == count || (arguments.count == count + 2 && arguments[count] == "--output") else {
                throw Core.Failure(message: usage)
            }
            let sources = MergeSources(a: .file(arguments[count - 2]), base: hasBase ? .file(arguments[1]) : nil,
                                       b: .file(arguments[count - 1]),
                                       output: arguments.count > count ? URL(fileURLWithPath: arguments[count + 1]).path : nil)
            return WorkspaceLaunch(externalMerge: sources.output != nil) { try .merge(sources) }
        default:
            guard arguments.count == 2, !arguments[0].hasPrefix("--") else { throw Core.Failure(message: usage) }
            return WorkspaceLaunch { try .open(arguments[0], arguments[1]) }
        }
    }

    var body: some Scene {
        WindowGroup("hdiff") {
            Workspace(launch: launch, store: store, session: session, startupNotice: startupNotice, incoming: incoming,
                      clipboardAtLaunch: clipboardAtLaunch, updates: updates, startupURLs: startupURLs)
        }
        .defaultSize(width: 1180, height: 730)
        .commands {
            CommandMenu("File") {
                Button("New Comparison") { WorkspaceMenu.send(GDK_KEY_n) }
                Button("Open Files…") { WorkspaceMenu.send(GDK_KEY_o) }
                Button("Open Recent") { WorkspaceMenu.send(.recent) }
                Button("Open File History…") { WorkspaceMenu.send(GDK_KEY_o, WindowKey.control | WindowKey.shift) }
                Button("New from Clipboard") { WorkspaceMenu.send(GDK_KEY_n, WindowKey.control | WindowKey.shift) }
                Button("Save") { WorkspaceMenu.send(GDK_KEY_s) }
                Button("Save Merged Copy…") { WorkspaceMenu.send(GDK_KEY_s, WindowKey.control | WindowKey.shift) }
                Button("Export Patch…") { WorkspaceMenu.send(.comparison(.savePatch)) }
                Button("Export Comparison HTML…") { WorkspaceMenu.send(.comparison(.exportReport(html: true))) }
                Button("Export Comparison PDF…") { WorkspaceMenu.send(.comparison(.exportReport(html: false))) }
                Button("Print Comparison…") { WorkspaceMenu.send(GDK_KEY_p) }
                Button("Close Comparison") { WorkspaceMenu.send(GDK_KEY_w) }
            }
            CommandMenu("New") {
                Button("Compare Files") { WorkspaceMenu.send(.new(.files)) }
                Button("Compare Folders") { WorkspaceMenu.send(.new(.folders)) }
                Button("Review Git Changes") { WorkspaceMenu.send(.new(.git)) }
                Button("Resolve a Merge") { WorkspaceMenu.send(.new(.merge)) }
                Button("Compare Pasted Text") { WorkspaceMenu.send(.new(.paste)) }
            }
            CommandMenu("Edit") {
                Button("Add Clipboard to Comparison") { WorkspaceMenu.send(GDK_KEY_v, WindowKey.control | WindowKey.alt) }
                Button("Undo Staged Edit") { WorkspaceMenu.send(GDK_KEY_z) }
                Button("Redo Staged Edit") { WorkspaceMenu.send(GDK_KEY_z, WindowKey.control | WindowKey.shift) }
                Button("Settings") { WorkspaceMenu.send(GDK_KEY_comma) }
            }
            CommandMenu("Comparison") {
                Button("Find in Comparison") { WorkspaceMenu.send(GDK_KEY_f) }
                Button("Find Next") { WorkspaceMenu.send(GDK_KEY_g) }
                Button("Find Previous") { WorkspaceMenu.send(GDK_KEY_g, WindowKey.control | WindowKey.shift) }
                Button("Copy as Patch") { WorkspaceMenu.send(.comparison(.copyPatch)) }
                Button("Previous Change") { WorkspaceMenu.send(GDK_KEY_Up, WindowKey.alt) }
                Button("Next Change") { WorkspaceMenu.send(GDK_KEY_Down, WindowKey.alt) }
                Button("Return to Parent Comparison") { WorkspaceMenu.send(GDK_KEY_bracketleft) }
                Button("Lookup Git Commit…") { WorkspaceMenu.send(GDK_KEY_g, WindowKey.control | WindowKey.alt) }
            }
            CommandMenu("Merge") {
                Button("Keep A") { WorkspaceMenu.send(.comparison(.mergeChoice(.a))) }
                Button("Keep Base") { WorkspaceMenu.send(.comparison(.mergeChoice(.base))) }
                Button("Keep B") { WorkspaceMenu.send(.comparison(.mergeChoice(.b))) }
                Button("Keep A Then B") { WorkspaceMenu.send(.comparison(.mergeChoice(.aThenB))) }
                Button("Keep B Then A") { WorkspaceMenu.send(.comparison(.mergeChoice(.bThenA))) }
                Button("Keep Neither") { WorkspaceMenu.send(.comparison(.mergeChoice(.neither))) }
                Button("Reset Choice") { WorkspaceMenu.send(.comparison(.mergeChoice(nil))) }
                Button("Copy Merged Output") { WorkspaceMenu.send(.comparison(.copyOutput)) }
            }
            CommandMenu("Window") {
                Button("New Comparison Window") { WorkspaceMenu.send(GDK_KEY_n, WindowKey.control | WindowKey.alt) }
                Button("Previous Tab") { WorkspaceMenu.send(GDK_KEY_Page_Up) }
                Button("Next Tab") { WorkspaceMenu.send(GDK_KEY_Page_Down) }
                Button("Move Tab to New Window") { WorkspaceMenu.send(.detach) }
                Button("Merge All Comparison Windows") { WorkspaceMenu.send(.mergeWindows) }
                Button("Home") { WorkspaceMenu.send(GDK_KEY_0, WindowKey.control | WindowKey.shift) }
            }
            CommandMenu("Help") {
                Button("About hdiff") { WorkspaceMenu.send(.about) }
            }
        }
        WindowGroup("hdiff", id: "comparison") {
            AdditionalWorkspace(store: store, updates: updates)
        }
        .defaultSize(width: 1180, height: 730)
        .defaultLaunchBehavior(.suppressed)
        Window("About hdiff", id: "about") {
            LinuxAbout(updates: updates)
                .frame(minWidth: 350, minHeight: 245)
                .inspectWindow { hdiff_window_set_menubar_hidden($0.widgetPointer, 1) }
        }
        .defaultSize(width: 490, height: 370)
    }
}

private struct AdditionalWorkspace: View {
    let store: WorkspaceStore?
    let updates: LinuxUpdates
    @State private var window: WorkspaceStore.SavedWindow?

    var body: some View {
        Group {
            if let window {
                Workspace(launch: nil, store: store, session: window.session, startupNotice: nil,
                          incoming: [], clipboardAtLaunch: false, updates: updates, windowID: window.id)
            } else {
                Color.clear
            }
        }
        .onAppear {
            if window == nil {
                window = store?.nextWindow() ?? .init(id: UUID(), entries: [], selected: nil)
            }
        }
    }
}
