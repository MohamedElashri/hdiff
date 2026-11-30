import AppKit
import HDiffIntake
import SwiftUI

// Use the SwiftUI State property wrapper on SDKs that also declare a State macro.
typealias ViewState<Value> = SwiftUI.State<Value>

@main @MainActor
struct HDiffApp: App {
    @NSApplicationDelegateAdaptor(HDiffApplicationDelegate.self) private var delegate
    @ViewState private var windows = ComparisonWindows()
    @ViewState private var updates = MacUpdates()
    @ViewState private var started = false
    @AppStorage("hdiff.menuBarAccess") private var menuBarAccess = false
    @AppStorage(ApplicationAppearance.key) private var appearance = ApplicationAppearance.system
    @Environment(\.openWindow) private var openWindow
    @FocusedValue(\.hdiffWorkspace) private var focusedWorkspace
    private let launch = LaunchArguments()
    private var workspace: Workspace { focusedWorkspace ?? windows.active }

    var body: some Scene {
        Window("hdiff", id: "workspace") {
            ComparisonWindow(workspace: windows.primary, windows: windows)
                .preferredColorScheme(appearance.colorScheme)
                .onChange(of: menuBarAccess) { _, enabled in delegate.configureQuickAccess(enabled) }
                .onReceive(DistributedNotificationCenter.default().publisher(for: SharedInbox.changed)) { _ in
                    workspace.importSharedItems()
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    workspace.importSharedItems()
                }
                .task {
                    guard !started else { return }
                    started = true
                    let workspace = windows.primary
                    delegate.launch = launch
                    delegate.comparisonWindows = windows
                    delegate.workspace = workspace
                    delegate.configureQuickAccess(menuBarAccess)
                    if launch.files.isEmpty,
                       workspace.tabs.count == 1, !workspace.tab.hasInputs, workspace.tab.requests.isEmpty {
                        WorkspacePersistence.restore(workspace)
                        for id in WorkspacePersistence.restoreWindows(in: windows) {
                            openWindow(id: "comparison", value: id)
                        }
                    }
                    WorkspaceAutomation.attach(workspace)
                    initialize()
                    workspace.importSharedItems()
                }
        }
        .defaultSize(width: 1180, height: 730)
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("About hdiff") { openWindow(id: "about") }
            }
            CommandGroup(replacing: .newItem) {
                Button("New Comparison") { workspace.new() }
                    .keyboardShortcut("n")
                Button("New Comparison Window") { openWindow(id: "comparison", value: windows.add().id) }
                    .keyboardShortcut("n", modifiers: [.command, .option])
                Button("Open…") { workspace.chooseFiles() }
                    .keyboardShortcut("o")
                Button("Open File History…") { workspace.chooseFileHistory() }
                    .keyboardShortcut("o", modifiers: [.command, .control])
                Button("New from Clipboard") { workspace.pasteAsFile(newTab: true) }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
                Menu("Open Recent") {
                    RecentItems(workspace: workspace)
                }.disabled(workspace.recents.isEmpty)
                if let current = workspace.recents.first(where: {
                    $0.paths == [workspace.tab.a?.path, workspace.tab.b?.path].compactMap { $0 }
                }) {
                    Button(current.favorite ? "Remove from Favorites" : "Add to Favorites") {
                        workspace.toggleFavorite(current)
                    }
                }
                Menu("New Comparison Type") {
                    ForEach(Mode.allCases) { mode in
                        Button(mode.rawValue) { workspace.new(mode) }
                    }
                }
                Menu("Open Repository") {
                    ForEach(workspace.knownRepositories, id: \.self) { path in
                        let root = URL(fileURLWithPath: path, isDirectory: true)
                        Button(root.lastPathComponent) {
                            workspace.openGitChangeset(root: root, a: "HEAD", b: "", parent: nil)
                        }.help(path)
                    }
                }.disabled(workspace.knownRepositories.isEmpty)
                Divider()
                Button("Close Comparison") { workspace.requestClose(workspace.tab) }
                    .keyboardShortcut("w")
            }
            CommandGroup(after: .pasteboard) {
                Button("Paste as File") { workspace.pasteAsFile() }
                    .keyboardShortcut("v", modifiers: [.command, .option])
            }
            CommandGroup(replacing: .undoRedo) {
                Button(undoManager?.undoMenuItemTitle ?? "Undo") { undoManager?.undo() }
                    .keyboardShortcut("z")
                    .disabled(!canUndo)
                Button(undoManager?.redoMenuItemTitle ?? "Redo") { undoManager?.redo() }
                    .keyboardShortcut("z", modifiers: [.command, .shift])
                    .disabled(!canRedo)
            }
            CommandGroup(after: .saveItem) {
                if workspace.tab.mode == .merge {
                    Button("Save Merged Output…") { workspace.saveMerge() }
                        .keyboardShortcut("s")
                        .disabled(!workspace.tab.canSaveMerge)
                    Button("Save Merged Copy…") { workspace.saveMerge(asCopy: true) }
                        .keyboardShortcut("s", modifiers: [.command, .shift, .option])
                        .disabled(!workspace.tab.canSaveMerge)
                    if let draft = workspace.tab.merge?.draft {
                        Button("Copy Merged Output") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(draft.text, forType: .string)
                        }
                    }
                } else {
                    Button("Save") { workspace.saveTextEdits() }
                        .keyboardShortcut("s")
                        .disabled(workspace.tab.textChoices.isEmpty || workspace.tab.savingTextEdits)
                }
                Button("Export Patch…") { workspace.exportPatch() }
                    .disabled(workspace.tab.comparison?.kind != .text || workspace.tab.busy || workspace.tab.textProcessing.isActive)
                Button("Export Comparison PDF…") { workspace.exportTextPDF() }
                    .disabled(workspace.tab.comparison?.kind != .text)
                Button("Export Comparison HTML…") { workspace.exportTextHTML() }
                    .disabled(workspace.tab.comparison?.kind != .text)
                Button("Print Comparison…") { workspace.printTextComparison() }
                    .keyboardShortcut("p")
                    .disabled(workspace.tab.comparison?.kind != .text)
            }
            CommandMenu("Comparison") {
                if workspace.tab.merge != nil || workspace.tab.comparison?.kind == .text {
                    ForEach(Array(DiffLayout.allCases.enumerated()), id: \.element) { index, layout in
                        Button(layout.rawValue) { workspace.tab.layout = layout }
                            .keyboardShortcut(KeyEquivalent(Character(String(index + 1))))
                    }
                    if workspace.tab.mode != .merge {
                        Button(workspace.tab.readerMode ? "Exit Reader View" : "Reader View") {
                            workspace.tab.readerMode.toggle()
                        }
                        Menu("Syntax Coloring") {
                            SyntaxColoringChoices(tab: workspace.tab, languages: workspace.library.syntaxLanguages)
                        }
                    }
                    Divider()
                }
                if workspace.tab.mode == .files || workspace.tab.mode == .folders,
                   workspace.tab.externalChanges.isEmpty {
                    Button(workspace.tab.showShelf ? "Hide File Shelf" : "Show File Shelf") {
                        workspace.tab.readerMode = false
                        workspace.tab.showShelf.toggle()
                    }
                }
                if workspace.tab.comparison?.kind == .image {
                    ForEach(Array(ImageMode.allCases.enumerated()), id: \.element) { index, mode in
                        Button(mode.rawValue) { workspace.tab.imageMode = mode }
                            .keyboardShortcut(KeyEquivalent(Character(String(index + 1))))
                    }
                    Divider()
                    Button("Show A") { workspace.tab.blink = false; workspace.tab.imageSide = 0 }
                        .keyboardShortcut(.leftArrow)
                    Button("Show B") { workspace.tab.blink = false; workspace.tab.imageSide = 1 }
                        .keyboardShortcut(.rightArrow)
                    Divider()
                }
                Button("Copy as Patch") { workspace.copyTextPatch() }
                    .disabled(workspace.tab.comparison?.kind != .text || workspace.tab.textProcessing.isActive)
                Button("Find in Comparison…") { workspace.tab.showSearch = true }
                    .keyboardShortcut("f")
                    .disabled(workspace.tab.comparison?.kind != .text)
                Button("Find Next") { workspace.findText(backward: false) }
                    .keyboardShortcut("g")
                    .disabled(workspace.tab.comparison?.kind != .text)
                Button("Find Previous") { workspace.findText(backward: true) }
                    .keyboardShortcut("g", modifiers: [.command, .shift])
                    .disabled(workspace.tab.comparison?.kind != .text)
                Divider()
                Button("Previous Change") { workspace.moveChange(-1) }
                    .keyboardShortcut(.upArrow, modifiers: workspace.tab.mode == .merge ? [.command] : [.command, .option])
                Button("Next Change") { workspace.moveChange(1) }
                    .keyboardShortcut(.downArrow, modifiers: workspace.tab.mode == .merge ? [.command] : [.command, .option])
                Divider()
                Button("Return to Parent Comparison") { workspace.back() }
                    .keyboardShortcut("[", modifiers: [.command])
                    .disabled(workspace.tab.parent == nil)
                Button("Lookup Git Commit…") { workspace.commitLookup = true }
                    .keyboardShortcut("g", modifiers: [.command, .option])
            }
            CommandMenu("Merge") {
                if workspace.tab.mode == .merge {
                    let item = workspace.tab
                    let active = item.merge?.parts.first { $0.index == item.activePart }
                    ForEach(MergeChoice.allCases) { choice in
                        Button(choice.title) { workspace.chooseMerge(choice) }
                            .disabled(item.busy || active == nil || (choice == .base && active?.base == nil))
                    }
                    Divider()
                    Button("Reset Choice") { workspace.chooseMerge(nil) }
                        .disabled(item.busy || item.activePart.flatMap { item.choices[$0] } == nil)
                } else {
                    Button("Copy A to B") { workspace.chooseTextEdit(.a) }
                        .disabled(!workspace.tab.allowsTextChoice(.a))
                    Button("Copy B to A") { workspace.chooseTextEdit(.b) }
                        .disabled(!workspace.tab.allowsTextChoice(.b))
                    Button("Reset Choice") { workspace.chooseTextEdit(nil) }
                        .disabled(workspace.tab.textChoices[workspace.tab.selectedChange] == nil || workspace.tab.savingTextEdits)
                    Divider()
                    Button("Keep Both (A then B)") { workspace.chooseTextEdit(.aThenB) }
                        .disabled(!workspace.tab.allowsTextChoice(.aThenB))
                    Button("Keep Both (B then A)") { workspace.chooseTextEdit(.bThenA) }
                        .disabled(!workspace.tab.allowsTextChoice(.bThenA))
                    Divider()
                    Button("New Merge from Comparison") { workspace.compareFromText() }
                        .disabled(workspace.tab.comparison?.kind != .text || workspace.tab.a == nil || workspace.tab.b == nil)
                }
            }
            CommandGroup(after: .windowArrangement) {
                Button("Move Tab to New Window") { detach(workspace.tab, from: workspace) }
                    .disabled(workspace.tabs.count < 2 || workspace.tab.copying || workspace.tab.savingTextEdits)
                Button("Merge All Comparison Windows") { windows.mergeAll(into: workspace) }
                    .disabled(windows.all.filter { $0.nativeWindow?.isVisible == true }.count < 2)
                Divider()
                Button("Home") { windows.showHome(using: openWindow) }
                    .keyboardShortcut("0", modifiers: [.command, .shift])
            }
        }
        WindowGroup("Comparison", id: "comparison", for: UUID.self) { $id in
            if let id, let workspace = windows.additional.first(where: { $0.id == id }) {
                ComparisonWindow(workspace: workspace, windows: windows)
                    .preferredColorScheme(appearance.colorScheme)
            }
        }
        .defaultSize(width: 1080, height: 690)
        .windowToolbarStyle(.unified)
        .commandsRemoved()
        Window("Welcome to hdiff", id: "welcome") {
            WelcomeView(workspace: windows.primary, standalone: true, homeRequest: windows.homeRequest)
                .preferredColorScheme(appearance.colorScheme)
        }
        .defaultSize(width: 760, height: 540)
        Window("About hdiff", id: "about") {
            AboutHDiff(updates: updates, restart: delegate.restart)
                .frame(minWidth: 350, minHeight: 245)
                .preferredColorScheme(appearance.colorScheme)
        }
        .defaultSize(width: 490, height: 370)
        .windowResizability(.contentMinSize)
        Settings {
            HDiffSettingsView(workspace: windows.primary, menuBarAccess: $menuBarAccess,
                              updates: updates, restart: delegate.restart)
                .preferredColorScheme(appearance.colorScheme)
        }
    }

    private func detach(_ tab: WorkspaceTab, from workspace: Workspace) {
        guard let window = windows.detach(tab, from: workspace) else { return }
        openWindow(id: "comparison", value: window.id)
    }

    private var editsTextChoice: Bool {
        workspace.tab.mode != .merge && workspace.tab.comparison?.kind == .text
            && (workspace.tab.canUndoTextEdit || workspace.tab.canRedoTextEdit || workspace.tab.savingTextEdits)
    }

    private var undoManager: UndoManager? {
        if editsTextChoice { return workspace.tab.textUndoManager }
        return NSApp.keyWindow?.firstResponder?.undoManager ?? NSApp.keyWindow?.undoManager
    }

    private var canUndo: Bool {
        editsTextChoice ? workspace.tab.canUndoTextEdit : undoManager?.canUndo == true
    }

    private var canRedo: Bool {
        editsTextChoice ? workspace.tab.canRedoTextEdit : undoManager?.canRedo == true
    }

    private func initialize() {
        let workspace = windows.primary
        let files = launch.files
        if launch.merge, files.count == 3 {
            let tab = workspace.incomingTab(mode: .merge)
            tab.mode = .merge
            tab.output = launch.output
            workspace.open([files[1], files[0], files[2]], in: tab)
        } else if !launch.merge && !files.isEmpty {
            workspace.open(files, in: workspace.incomingTab())
        } else if launch.merge {
            workspace.tab.error = "Use --merge BASE A B with three files."
        }
    }
}

struct LaunchArguments {
    let files: [URL]
    let output: URL?
    let merge: Bool
    private let initialized = ContinuousClock.now

    init() {
        var arguments = Array(CommandLine.arguments.dropFirst()).filter { !$0.hasPrefix("-psn_") }
        func take(_ option: String) -> URL? {
            guard let index = arguments.firstIndex(of: option), index + 1 < arguments.count else { return nil }
            let value = arguments[index + 1]
            arguments.removeSubrange(index...index + 1)
            return URL(fileURLWithPath: value).standardizedFileURL
        }
        output = take("--output")
        merge = arguments.first == "--merge"
        if merge { arguments.removeFirst() }
        if arguments.first == "--" { arguments.removeFirst() }
        files = arguments.map { URL(fileURLWithPath: $0).standardizedFileURL }
    }

    func isDuplicateFileOpen(_ url: URL) -> Bool {
        guard url.isFileURL, initialized.duration(to: .now) < .seconds(2) else { return false }
        let path = url.standardizedFileURL.path
        return files.contains { $0.path == path }
    }
}

struct QuickAccess: View {
    let workspace: Workspace
    let close: () -> Void
    @ViewState private var isTargeted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            Label("Drop Files to Compare", systemImage: "tray.and.arrow.down")
                .font(.callout.weight(.medium))
                .frame(maxWidth: .infinity, minHeight: 55)
                .background(isTargeted ? Color.accentColor.opacity(0.15) : Color(nsColor: .controlBackgroundColor),
                            in: RoundedRectangle(cornerRadius: 8))
                .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.secondary.opacity(0.4),
                                                                           style: StrokeStyle(dash: [4, 3])) }
                .dropDestination(for: URL.self) { files, _ in
                    let files = files.filter(\.isFileURL)
                    guard !files.isEmpty else { return false }
                    workspace.open(files, in: workspace.incomingTab())
                    showWorkspace()
                    return true
                } isTargeted: { isTargeted = $0 }
            Button("New from Clipboard") { workspace.pasteAsFile(newTab: true); showWorkspace() }
            Button("Add Clipboard to Comparison") { workspace.pasteAsFile(); showWorkspace() }
            Menu("Recent Comparisons") {
                ForEach(workspace.recents.prefix(12)) { recent in
                    Button(recent.title) { workspace.openRecent(recent); showWorkspace() }
                }
            }.disabled(workspace.recents.isEmpty)
            Divider()
            Button("Open hdiff") { showWorkspace() }
        }
        .padding(14).frame(width: 240)
    }

    private func showWorkspace() {
        close()
        NSApp.windows.first(where: { $0.identifier?.rawValue == "workspace" || $0.isMainWindow })?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

@MainActor
final class QuickAccessItem: NSObject {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let popover = NSPopover()

    init(workspace: Workspace) {
        super.init()
        let image = NSImage(systemSymbolName: "rectangle.split.2x1", accessibilityDescription: "hdiff")
        statusItem.button?.image = image
        statusItem.button?.target = self
        statusItem.button?.action = #selector(toggle)
        popover.behavior = .transient
        popover.contentViewController = NSHostingController(rootView: QuickAccess(workspace: workspace) { [weak self] in
            self?.popover.performClose(nil)
        })
    }

    func remove() {
        popover.performClose(nil)
        NSStatusBar.system.removeStatusItem(statusItem)
    }

    @objc private func toggle() {
        guard let button = statusItem.button else { return }
        if popover.isShown { popover.performClose(nil) }
        else { popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY) }
    }
}
