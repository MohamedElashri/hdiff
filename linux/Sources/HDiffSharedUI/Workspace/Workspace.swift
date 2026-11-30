import CGtk
import Foundation
import Gtk
import GtkBackend
import HDiffGtkSnapshot
import SwiftCrossUI

struct Workspace: View {
    private struct Navigation {
        var selection: UUID?
        var welcome: WelcomeScreen.Navigation?
    }

    @State var tabs: [WorkspaceTab] = []
    @State private var navigation = Navigation()
    var selection: UUID? {
        get { navigation.selection }
        nonmutating set {
            if navigation.selection != newValue { navigation.selection = newValue }
        }
    }
    @State private var dirtyTabs: Set<UUID> = []
    @State private var savingTabs: Set<UUID> = []
    @State var records: [UUID: WorkspaceRecord] = [:]
    @State private var shelves: [UUID: [ShelfItem]] = [:]
    @State private var tabViews: [UUID: WorkspaceTabOptions] = [:]
    @State private(set) var gitTextEdits: [String: Int] = [:]
    @State var shortcut: WorkspaceShortcut?
    @State private var clipboardRequest = 0
    @State private var openingFile = false
    @State var loadingComparisons = 0
    @State var pendingNamedInputs: [IntakeKey: [SourceInput]] = [:]
    @State private var showingGitTools = false
    @State private var lookingUpGit = false
    @State private var gitHash = ""
    @State private var lookupRepository = ""
    @Environment(\.chooseFile) private var chooseFile
    @State var incoming: [String]
    @State private var closingTab: UUID?
    @State private var saveAndCloseTab: UUID?
    @State private var confirmingWindowClose = false
    @State private var allowWindowClose = false
    @State var notice: String?
    @State private var closedExternalMergeSaved = false
    @State private var externalMergeTab: UUID?
    private let store: WorkspaceStore?
    private let windowID: UUID?
    private let updates: LinuxUpdates
    @Environment(\.openWindow) private var openWindow
    @State private var restoredWindows = false
    private let clipboardAtLaunch: Bool
    private let launch: WorkspaceLaunch?
    private let launchSession: WorkspaceStore.Session?
    @State var starting: Bool
    @State private var startupStarted = false
    @State var startupURLs: [URL]
    @AppStorage(WorkspaceStore.restoreKey) private var restoresWorkspace = true
    @AppStorage("linuxTextAppearance") private var textAppearance = TextAppearance()
    @AppStorage("linuxComparisonLibrary") var library = ComparisonLibrary()
    @AppStorage("linuxKeepWelcomeWindow") private var keepWelcomeWindow = false
    @AppStorage("linuxNewComparisonPreferences") private(set) var comparisonDefaults = NewComparisonPreferences()
    @AppStorage("linuxCanvasPreferences") private var imageCanvasPreferences = ImageCanvasPreferences()
    @AppStorage("linuxComparisonColors") private var comparisonColors = ComparisonColors()
    @AppStorage("linuxFollowDesktopAppearance") private var followDesktop = false
    @State var showingTextSettings = false
    @State private var showingAboutSettings = false
    @State private var showingWindows = false
    @AppStorage("linuxDarkAppearance") private var dark = false
    @State var windowGuard = WorkspaceWindowGuard()
    @State private var liveWindow = WorkspaceStore.LiveWindow()

    init(launch: WorkspaceLaunch?, store: WorkspaceStore?, session: WorkspaceStore.Session?, startupNotice: String?,
         incoming: [String], clipboardAtLaunch: Bool, updates: LinuxUpdates,
         startupURLs: [URL] = [], windowID: UUID? = nil) {
        self.store = store
        self.windowID = windowID
        self.updates = updates
        self.clipboardAtLaunch = clipboardAtLaunch
        self.launch = launch
        launchSession = session
        _starting = State(wrappedValue: launch != nil || !(session?.entries.isEmpty ?? true))
        _startupURLs = State(wrappedValue: startupURLs)
        _incoming = State(wrappedValue: incoming)
        _notice = State(wrappedValue: startupNotice)
    }

    private struct Startup: Sendable {
        let tabs: [WorkspaceTab]
        let records: [UUID: WorkspaceRecord]
        let selection: UUID?
        let initial: WorkspaceTab?
        let notice: String?
    }

    private nonisolated static func prepareStartup(_ launch: WorkspaceLaunch?, session: WorkspaceStore.Session?) throws -> Startup {
        var tabs: [WorkspaceTab] = []
        var records: [UUID: WorkspaceRecord] = [:]
        var skipped = 0
        var skippedEdits = false
        for entry in session?.entries ?? [] where records[entry.id] == nil {
            guard let (content, updatedRecord) = try? entry.record.reopened() else { skipped += 1; continue }
            let record: WorkspaceRecord
            if case .draft = content {
                record = WorkspaceRecord(content)
            } else if case let .imageMerge(sources, recovery) = entry.record,
                      let recovery, recovery.files != recovery.files.current() {
                record = .imageMerge(sources)
            } else if case let .comparison(pair, text?, image) = entry.record, let staged = text.staged {
                if case let .text(document) = content, staged.stamps == document.textStamps {
                    record = entry.record
                } else {
                    var options = text
                    options.staged = nil
                    record = .comparison(pair, text: options, image: image)
                    skippedEdits = true
                }
            } else {
                record = updatedRecord
            }
            tabs.append(WorkspaceTab(id: entry.id, content: content, restored: record, parent: entry.parent,
                                     restoredShelf: entry.shelf, label: entry.label, restoredView: entry.view))
            records[entry.id] = record
        }
        let tab = try launch.map { WorkspaceTab(content: try $0.prepare(), restored: nil) }
        if let tab { tabs.append(tab) }
        let selected = WorkspaceTabOrder(ids: tabs.map(\.id)).restore(session?.selected)
        let recoveryNotice = skippedEdits ? "Some staged choices could not be restored because the files changed." : nil
        return Startup(tabs: tabs, records: records, selection: tab?.id ?? selected, initial: tab,
                       notice: recoveryNotice ?? (skipped > 0 ? "Some comparisons could not be reopened because their inputs are unavailable." : nil))
    }

    private func finishStartup() async {
        guard !startupStarted else { return }
        startupStarted = true
        if starting {
            let launch = launch
            let session = launchSession
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try Self.prepareStartup(launch, session: session)
                }.value
                guard !Task.isCancelled else { return }
                tabs = result.tabs
                records = result.records
                selection = incoming.isEmpty ? result.selection : nil
                dirtyTabs = Set(result.records.filter { $0.value.dirty }.keys)
                dirtyTabs.formUnion(result.tabs.filter { $0.restoredView?.inlineText?.options.staged != nil }.map(\.id))
                if let first = result.initial {
                    if launch?.externalMerge == true { externalMergeTab = first.id }
                    library.remember(first.content)
                }
                if notice == nil { notice = result.notice }
                starting = false
            } catch {
                FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
                exit(2)
            }
        }
        checkpoint()
        if incoming.count > 1 {
            let paths = incoming
            incoming = []
            _ = receive(paths)
        }
        let urls = startupURLs
        startupURLs = []
        urls.forEach(receiveURL)
        guard windowID == nil, !restoredWindows, let store, store.pendingCount > 0 else { return }
        restoredWindows = true
        try? await Task.sleep(for: .milliseconds(150))
        if Task.isCancelled { return }
        for _ in 0..<store.pendingCount { openWindow(id: "comparison") }
    }

    private var themeColors: SyntaxThemeColors? {
        guard textAppearance.tintWindow || textAppearance.tintEditor else { return nil }
        return try? SyntaxThemeColors.load(textAppearance.theme.parserName(dark: effectiveDark))
    }

    private var effectiveDark: Bool { followDesktop ? desktopUsesDarkAppearance() : dark }

    var palette: ComparisonPalette {
        ComparisonPalette(dark: effectiveDark, windowTint: textAppearance.tintWindow ? themeColors?.background : nil,
                          colors: comparisonColors)
    }

    var body: some View {
        AllocatedGeometry { size in
            if starting {
                HStack {
                    ProgressView()
                    Text(launch != nil ? "Opening Comparison…" : "Reopening Comparisons…")
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                windowContents(width: max(size.width, 880))
            }
        }
        .frame(minWidth: 880, minHeight: 500)
        .foregroundColor(palette.text)
        .background(palette.canvas)
        .environment(\.colorScheme, effectiveDark ? .dark : .light)
        .environment(\.textAppearance, textAppearance)
        .environment(\.textThemeColors, themeColors)
        .environment(\.imageCanvasPreferences, imageCanvasPreferences)
        .environment(\.comparisonColors, comparisonColors)
        .inspectWindow { window in
            hdiff_window_set_theme(window.widgetPointer, effectiveDark ? 1 : 0)
            hdiff_window_set_menubar_hidden(window.widgetPointer, showingTextSettings && showingAboutSettings ? 1 : 0)
            store?.register(liveWindow, id: windowID)
            liveWindow.snapshot = { !starting && savingTabs.isEmpty && closingTab == nil && !confirmingWindowClose ? currentSession : nil }
            liveWindow.didTransfer = {
                tabs = []
                records = [:]
                shelves = [:]
                tabViews = [:]
                dirtyTabs = []
                selection = nil
                allowWindowClose = true
                windowGuard.close()
            }
            windowGuard.attach(window.widgetPointer, keyHandler: handleKey) {
                if starting {
                    if launch?.externalMerge == true { exit(1) }
                    store?.unregister(liveWindow, id: windowID)
                    liveWindow.snapshot = nil
                    liveWindow.didTransfer = nil
                    windowGuard.clearHandlers()
                    return false
                }
                if !savingTabs.isEmpty { return true }
                if !allowWindowClose && !dirtyTabs.isEmpty {
                    confirmingWindowClose = true
                    return true
                }
                if let externalMergeTab, !externalMergeIsSaved(externalMergeTab) { exit(1) }
                checkpoint()
                store?.unregister(liveWindow, id: windowID)
                liveWindow.snapshot = nil
                liveWindow.didTransfer = nil
                windowGuard.clearHandlers()
                return false
            }
            windowGuard.incomingURL = { receiveURL($0) }
            windowGuard.hasChangeset = { externalChangesetIndex($0) != nil }
            windowGuard.commandHandler = { performMenu($0) }
            windowGuard.checkpointForRestart = {
                guard !starting, loadingComparisons == 0, savingTabs.isEmpty, closingTab == nil,
                      !confirmingWindowClose, externalMergeTab.map(externalMergeIsSaved) != false else {
                    throw Core.Failure(message: "Finish the current comparison or save before restarting hdiff.")
                }
                let canRestore = store != nil && restoresWorkspace
                guard dirtyTabs.isEmpty || canRestore else {
                    throw Core.Failure(message: "Save your changes before restarting hdiff.")
                }
                if canRestore, !checkpoint() {
                    throw Core.Failure(message: "Workspace recovery couldn’t be saved. Try again before restarting.")
                }
            }
        }
        .onChange(of: effectiveDark) {
            if let window = windowGuard.nativeWindow {
                hdiff_window_set_theme(window, effectiveDark ? 1 : 0)
            }
        }
        .onChange(of: restoresWorkspace) { checkpoint() }
        .onChange(of: showingTextSettings) {
            if !showingTextSettings && showingAboutSettings { showingAboutSettings = false }
        }
        .onChange(of: selection) { windowGuard.keepKeyboardFocus() }
        .onFileDrop { !starting && receive($0) }
        .onOpenURL { url in
            if let handler = WorkspaceMenu.window(for: url)?.incomingURL { handler(url) }
            else { receiveURL(url) }
        }
        .task { await finishStartup() }
    }

    private func windowContents(width: Double) -> some View {
        VStack(spacing: 0) {
            workspaceToolbar
            if tabs.count > 1 || (selection == nil && !tabs.isEmpty) { tabBar }
            if showingWindows { windowActions }
            if showingGitTools { gitTools }
            if loadingComparisons > 0 {
                HStack { ProgressView(); Text("Opening Comparison…"); Spacer(minLength: 0) }.padding(6)
            }
            if confirmingWindowClose || closingTab != nil {
                closeConfirmation
            }
            if let notice { WorkspaceNotice(message: notice, palette: palette) { self.notice = nil } }
            ZStack(alignment: .topLeading) {
                WorkspacePage(visible: selection == nil && !showingTextSettings) {
                    WelcomeScreen(palette: palette, navigation: navigation.welcome, incoming: incoming, clipboardAtLaunch: clipboardAtLaunch,
                                  clipboardRequest: clipboardRequest, onClearIncoming: { if !incoming.isEmpty { incoming = [] } },
                                  open: { openFromWelcome($0) },
                                  openClipboard: { acceptInputs($0) }, library: $library)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                ForEach(tabs, id: \.id) { tab in
                    WorkspacePage(visible: selection == tab.id && !showingTextSettings) {
                        tabContent(tab, width: width)
                            .environment(\.workspaceShortcut, shortcut?.target == tab.id ? shortcut : nil)
                            .environment(\.shelfMove, { moveShelfItem($0, from: tab.id) })
                            .environment(\.shelfRemove, { removeShelfItem($0, from: tab.id) })
                            .environment(\.shelfOpenOtherInputs, { acceptInputs($0) })
                            .environment(\.workspaceTabOptions, viewOptions(for: tab))
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                if showingTextSettings {
                    AllocatedGeometry { _ in
                        LinuxSettings(appearance: $textAppearance, defaults: $comparisonDefaults,
                                      images: $imageCanvasPreferences, colors: $comparisonColors,
                                      restoresWorkspace: $restoresWorkspace, useDesktopAppearance: $followDesktop, dark: $dark,
                                      palette: palette, canRestore: store != nil, updates: updates,
                                      showingAbout: $showingAboutSettings,
                                      close: { showingTextSettings = false })
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var workspaceToolbar: some View {
        HStack(spacing: 6) {
            ChromeButton(title: "Home", icon: .home, palette: palette,
                         enabled: !starting && closingTab == nil && !confirmingWindowClose) {
                showWelcome(.home)
            }
            if activeParent != nil {
                ChromeButton(title: "Return to Parent Comparison", icon: .left, palette: palette) { returnToParent() }
            }
            Spacer(minLength: 2)
            ControlPill(palette: palette) {
                ChromeButton(title: "Git Tools", icon: .find, palette: palette, active: showingGitTools) { showingGitTools.toggle() }
                ChromeButton(title: "Settings", icon: .settings, palette: palette, active: showingTextSettings) { showingTextSettings.toggle() }
                ChromeButton(title: effectiveDark ? "Light Appearance" : "Dark Appearance", icon: .appearance, palette: palette) {
                    dark = !effectiveDark
                    followDesktop = false
                }
            }
            ControlPill(palette: palette) {
                ChromeButton(title: "New Comparison", icon: .open, palette: palette, active: selection == nil) {
                    showWelcome(.new(.files))
                }.inspect { widget in windowGuard.tabBarFocus = widget }
                if store != nil {
                    Button { openWindow(id: "comparison") } label: {
                        Text("+").untruncatedLabel().frame(width: 23, height: 23)
                    }.buttonStyle(.plain).help("New Comparison Window")
                    Button("Windows") { showingWindows.toggle() }.buttonStyle(.plain).padding(.horizontal, 5)
                        .help("Comparison Window Actions")
                }
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 32)
        .background(palette.chrome)
    }

    private var tabBar: some View {
        VStack(spacing: 0) {
            ScrollView(.horizontal) {
                HStack(spacing: 4) {
                    ForEach(tabs, id: \.id) { tab in
                        HStack(spacing: 3) {
                            Button {
                                selection = tab.id
                                showingTextSettings = false
                                checkpoint()
                            } label: {
                                HStack(spacing: 5) {
                                    tabIcon(tab.content).outline(palette.muted).frame(width: 12, height: 12)
                                    Text(tabTitle(tab)).font(.system(size: 11)).lineLimit(1).frame(maxWidth: 205)
                                }.padding(.leading, 5).frame(minHeight: 23)
                            }.buttonStyle(.plain).help(tabTitle(tab))
                            Button { requestClose(tab.id) } label: {
                                Text(dirtyTabs.contains(tab.id) ? "●" : "×")
                                    .untruncatedLabel().frame(width: 19, height: 22)
                            }.buttonStyle(.plain).disabled(savingTabs.contains(tab.id)).help("Close Tab")
                        }
                        .background(RoundedRectangle(cornerRadius: 5).fill(selection == tab.id ? palette.selectedList : Color.clear))
                        .contextActions([
                            .init(title: "Move Tab to New Window", enabled: store != nil && !savingTabs.contains(tab.id)) {
                                detachTab(tab.id)
                            },
                            .init(title: "Close Tab", enabled: !savingTabs.contains(tab.id)) { requestClose(tab.id) }
                        ])
                    }
                }.padding(.horizontal, 7)
            }.frame(height: 27)
            palette.rule.frame(height: 1)
        }
        .background(palette.chrome)
    }

    private func tabIcon(_ content: WorkspaceContent) -> ChromeIcon {
        switch content {
        case .folders, .git, .external: return .open
        case .merge, .imageMerge, .draft: return .mergeBase
        case .text, .image: return .blocks
        case .pending, .fileHistory, .binary: return .file
        }
    }

    private func showWelcome(_ destination: WelcomeScreen.Navigation.Destination) {
        if showingTextSettings { showingTextSettings = false }
        if !incoming.isEmpty { incoming = [] }
        navigation = Navigation(welcome: .init(destination: destination))
        checkpoint()
    }

    private func performMenu(_ command: WorkspaceMenu.Command) {
        guard !starting, closingTab == nil, !confirmingWindowClose else { return }
        switch command {
        case let .new(mode): showWelcome(.new(mode))
        case .recent: showWelcome(.recent)
        case .detach: detachTab()
        case .mergeWindows: mergeWindows()
        case .about: openWindow(id: "about")
        case let .comparison(action):
            if let selection, !showingTextSettings {
                shortcut = WorkspaceShortcut(target: selection, action: action)
            }
        }
    }

    private var windowActions: some View {
        HStack(spacing: 8) {
            Button("Move Tab to New Window") { detachTab() }
                .disabled(selection == nil || selection.map { savingTabs.contains($0) } == true)
            Button("Merge All Windows") { mergeWindows() }
                .disabled(store?.otherWindows(windowID).isEmpty != false || !savingTabs.isEmpty)
            Spacer(minLength: 0)
            Button("Close") { showingWindows = false }
        }
        .padding(6).background(palette.card)
    }

    private var gitTools: some View {
        HStack(spacing: 8) {
            Button("Open File History…") { chooseFileHistory() }.disabled(openingFile || lookingUpGit)
            TextField("Git commit hash", text: $gitHash).onSubmit { lookupCommit() }.frame(width: 162)
            Button("Lookup Commit") { lookupCommit() }
                .disabled(lookingUpGit || !GitCommitLookup.isHash(gitHash.trimmingCharacters(in: .whitespacesAndNewlines)))
            PathPickerButton(title: "Choose Git Working Copy", directories: true, onPick: { lookupRepository = $0 }) {
                Text(lookupRepository.isEmpty ? "Choose Repository…" : pathName(lookupRepository)).lineLimit(1).padding(4)
            }
            if !lookupRepository.isEmpty { Button("Use Known Repositories") { lookupRepository = "" } }
            Spacer(minLength: 0)
            Button("Close") { showingGitTools = false }
        }
        .padding(6)
        .background(palette.card)
    }

    private func chooseFileHistory() {
        guard !openingFile && !lookingUpGit else { return }
        openingFile = true
        Task { @MainActor in
            defer { openingFile = false }
            guard let url = await chooseFile(title: "Open File History") else { return }
            openFileHistory(url.path)
        }
    }

    func openFileHistory(_ path: String, from parent: UUID? = nil) {
        guard !lookingUpGit else { return }
        lookingUpGit = true
        Task { @MainActor in
            defer { lookingUpGit = false }
            do {
                let history = try await Task.detached(priority: .userInitiated) { try GitFileHistory.load(path) }.value
                showingGitTools = false
                open(.fileHistory(history), from: parent)
            } catch { notice = error.localizedDescription }
        }
    }

    private func lookupCommit() {
        guard !lookingUpGit else { return }
        let hash = gitHash.trimmingCharacters(in: .whitespacesAndNewlines)
        let root = lookupRepository
        let repositories = library.repositories
        lookingUpGit = true
        Task { @MainActor in
            defer { lookingUpGit = false }
            do {
                let content = try await Task.detached(priority: .userInitiated) {
                    try GitCommitLookup.open(hash, path: root, repositories: repositories)
                }.value
                showingGitTools = false
                open(content)
            } catch { notice = error.localizedDescription }
        }
    }

    private var closeConfirmation: some View {
        HStack {
            Text("Discard the unsaved changes?")
            Spacer()
            Button("Keep Editing") { confirmingWindowClose = false; closingTab = nil }
            if let closingTab, hasStagedText(closingTab) {
                Button("Save and Close") {
                    selection = closingTab
                    saveAndCloseTab = closingTab
                    self.closingTab = nil
                    shortcut = WorkspaceShortcut(target: closingTab, action: .save)
                }
            }
            if confirmingWindowClose, store != nil, restoresWorkspace {
                Button("Keep Changes and Close") {
                    if checkpoint() {
                        allowWindowClose = true
                        windowGuard.close()
                    }
                }
            }
            Button(confirmingWindowClose ? "Discard and Close Window" : "Discard and Close Tab") {
                if confirmingWindowClose {
                    for id in dirtyTabs { close(id, saving: false) }
                    allowWindowClose = true
                    windowGuard.close()
                } else if let tab = closingTab {
                    close(tab)
                    closingTab = nil
                }
            }
        }
        .padding(8)
        .background(palette.card)
    }

    func inlineActions(for tab: WorkspaceTab) -> InlineReviewActions {
        InlineReviewActions(active: selection == tab.id && !showingTextSettings, saving: { saving in
            if saving { savingTabs.insert(tab.id) }
            else {
                savingTabs.remove(tab.id)
                if saveAndCloseTab == tab.id { saveAndCloseTab = nil }
            }
        }, saved: { pair in
            if case let .git(repo, _) = pair { gitTextEdits[repo.root, default: 0] += 1 }
            guard saveAndCloseTab == tab.id else { return false }
            saveAndCloseTab = nil
            close(tab.id)
            return true
        }, history: { openFileHistory($0, from: tab.id) }, merge: { sources in
            loadComparison({ try .merge(sources) }) { open($0, from: tab.id) }
        }, openComparison: { pair in
            loadComparison({ try .compare(pair) }) { open($0, from: tab.id) }
        })
    }

    private func inlineStaged(_ id: UUID) -> Bool {
        let view = tabViews[id] ?? tabs.first(where: { $0.id == id })?.restoredView
        return view?.inlineText?.options.staged != nil
    }

    private func hasStagedText(_ id: UUID) -> Bool {
        if case let .comparison(_, options?, _)? = records[id], options.staged != nil { return true }
        return inlineStaged(id)
    }

    func setSaving(_ saving: Bool, for tab: UUID) {
        if saving { savingTabs.insert(tab) } else { savingTabs.remove(tab) }
    }

    private func setDirty(_ tab: UUID, _ dirty: Bool) {
        if dirty { dirtyTabs.insert(tab) } else { dirtyTabs.remove(tab) }
    }

    private func externalMergeIsSaved(_ id: UUID) -> Bool {
        switch records[id] {
        case let .merge(_, recovery?): return recovery.savedText == recovery.draft.text
        case let .imageMerge(_, recovery?): return recovery.saved != nil && recovery.saved == recovery.kept
        default: return closedExternalMergeSaved
        }
    }

    private func openFromWelcome(_ content: WorkspaceContent) {
        guard keepWelcomeWindow, windowID == nil, let store else { open(content); return }
        let tab = WorkspaceTab(content: content, restored: nil)
        let record = WorkspaceRecord(content)
        do {
            try store.detach(.init(id: tab.id, record: record),
                             source: .init(id: windowID, session: currentSession), enabled: restoresWorkspace)
            library.remember(content)
            incoming = []
            openWindow(id: "comparison")
        } catch {
            open(content)
            notice = error.localizedDescription
        }
    }

    func open(_ content: WorkspaceContent, from parent: UUID? = nil,
                      items: [ShelfItem]? = nil, label: String? = nil) {
        let tab = WorkspaceTab(content: content, restored: nil, parent: parent, restoredShelf: items, label: label)
        library.remember(content)
        windowGuard.focusTabBar()
        tabs.append(tab)
        selection = tab.id
        incoming = []
        checkpoint()
    }

    func compareShelf(_ a: SourceInput, _ b: SourceInput, from parent: UUID) {
        loadComparison({ try .compareInputs(a, b) }) { open($0, from: parent) }
    }

    func finishPending(_ tab: WorkspaceTab, a: SourceInput, b: SourceInput) {
        loadComparison({ try .compareInputs(a, b) }) { content in
            guard tabs.contains(where: { $0.id == tab.id }) else { return }
            open(content, from: tab.parent, items: shelf(for: tab).wrappedValue, label: tab.label)
            close(tab.id)
        }
    }

    func loadComparison(_ prepare: @escaping @Sendable () throws -> WorkspaceContent,
                                finished: @escaping @MainActor (WorkspaceContent) -> Void) {
        loadingComparisons += 1
        Task { @MainActor in
            defer { loadingComparisons -= 1 }
            do { finished(try await Task.detached(priority: .userInitiated, operation: prepare).value) }
            catch { notice = error.localizedDescription }
        }
    }

    func shelf(for tab: WorkspaceTab) -> Binding<[ShelfItem]> {
        Binding { shelves[tab.id] ?? tab.restoredShelf ?? [] } set: { items in
            guard tabs.contains(where: { $0.id == tab.id }) else { return }
            shelves[tab.id] = items
            checkpoint()
        }
    }

    private func viewOptions(for tab: WorkspaceTab) -> Binding<WorkspaceTabOptions> {
        let defaultView = WorkspaceTabOptions(shelfVisible: comparisonDefaults.showsShelf(
            for: tab.content, items: shelves[tab.id] ?? tab.restoredShelf ?? []))
        return Binding { tabViews[tab.id] ?? tab.restoredView ?? defaultView } set: { value in
            let previous = tabViews[tab.id] ?? tab.restoredView ?? defaultView
            guard tabs.contains(where: { $0.id == tab.id }), value != previous else { return }
            tabViews[tab.id] = value
            windowGuard.viewCheckpoint?.cancel()
            if previous.inlineText?.options.staged != value.inlineText?.options.staged {
                setDirty(tab.id, records[tab.id]?.dirty == true || inlineStaged(tab.id))
                checkpoint()
                return
            }
            windowGuard.viewCheckpoint = Task { @MainActor in
                do { try await Task.sleep(for: .milliseconds(220)) } catch { return }
                checkpoint()
            }
        }
    }

    private func moveShelfItem(_ item: ShelfItem, from id: UUID) {
        if removeShelfItem(item, from: id, moving: true) {
            open(.pending(PendingComparison(inputs: [item.source])), items: [item])
        }
    }

    @discardableResult
    private func removeShelfItem(_ item: ShelfItem, from id: UUID, moving: Bool = false) -> Bool {
        guard !dirtyTabs.contains(id), !savingTabs.contains(id),
              let index = tabs.firstIndex(where: { $0.id == id }) else { return false }
        let tab = tabs[index]
        let remaining = shelf(for: tab).wrappedValue.filter { $0.id != item.id }
        let active: [SourceInput]
        switch records[id] {
        case let .comparison(pair, _, _): active = pair.sources ?? []
        case let .folders(paths, _, _, _): active = paths.map(SourceInput.file)
        default: active = tab.content.shelfSources ?? []
        }
        if case .pending = tab.content {
            shelves[id] = remaining
        } else if active.contains(item.source) {
            if moving && remaining.isEmpty {
                close(id, saving: false)
            } else {
                let batch = PendingComparison(inputs: remaining.map(\.source),
                    assignments: active.map { $0 == item.source || $0.kind == "missing" ? nil : $0 })
                tabs[index] = WorkspaceTab(id: id, content: .pending(batch), restored: nil,
                                           parent: tab.parent, restoredShelf: remaining, label: tab.label)
                records.removeValue(forKey: id)
                shelves[id] = remaining
            }
        } else {
            shelves[id] = remaining
        }
        checkpoint()
        return true
    }

    private func tabTitle(_ tab: WorkspaceTab) -> String {
        if let label = tab.label { return label }
        let items = shelves[tab.id] ?? tab.restoredShelf ?? []
        let record = records[tab.id] ?? WorkspaceRecord(tab.content)
        let inputs: [SourceInput]
        switch record {
        case let .comparison(pair, _, _):
            guard let sources = pair.sources else { return tab.content.title }
            inputs = sources
        case let .folders(roots, _, _, _): inputs = roots.map(SourceInput.file)
        default: return tab.content.title
        }
        return inputs.map { source in
            items.first { $0.source == source }?.displayName ?? source.name ?? source.path.map(pathName) ?? "Text"
        }.joined(separator: " | ")
    }

    private var activeParent: UUID? {
        guard let tab = tabs.first(where: { $0.id == selection }), let parent = tab.parent,
              tabs.contains(where: { $0.id == parent }) else { return nil }
        return parent
    }

    private func returnToParent() {
        guard let parent = activeParent else { return }
        windowGuard.focusTabBar()
        selection = parent
        showingTextSettings = false
        checkpoint()
    }

    private var currentSession: WorkspaceStore.Session {
        .init(entries: tabs.map {
            WorkspaceStore.Entry(id: $0.id, record: records[$0.id] ?? WorkspaceRecord($0.content), parent: $0.parent,
                                 shelf: shelves[$0.id] ?? $0.restoredShelf, label: $0.label,
                                 view: tabViews[$0.id] ?? $0.restoredView)
        }, selected: selection)
    }

    private func transferredTab(_ entry: WorkspaceStore.Entry) throws -> WorkspaceTab {
        let (content, record) = try entry.record.reopened()
        if case let .comparison(_, options?, _) = entry.record, let staged = options.staged {
            guard case let .text(document) = content, document.textStamps == staged.stamps else {
                throw Core.Failure(message: "Save or reset the staged choices before moving this tab. Its inputs changed on disk.")
            }
        }
        return WorkspaceTab(id: entry.id, content: content, restored: record, parent: entry.parent,
                            restoredShelf: entry.shelf, label: entry.label, restoredView: entry.view)
    }

    private func detachTab(_ requested: UUID? = nil) {
        guard let store, let id = requested ?? selection, tabs.contains(where: { $0.id == id }),
              !savingTabs.contains(id), closingTab == nil, !confirmingWindowClose else { return }
        let session = currentSession
        guard let index = session.entries.firstIndex(where: { $0.id == id }) else { return }
        do {
            var entries = session.entries
            let entry = entries.remove(at: index)
            let moved = try transferredTab(entry)
            let remaining = selection == id ? (entries.isEmpty ? nil : entries[min(index, entries.count - 1)].id) : selection
            try store.detach(.init(id: moved.id, record: moved.restored ?? entry.record, parent: moved.parent,
                                   shelf: entry.shelf, label: entry.label, view: entry.view),
                             source: .init(id: windowID, session: .init(entries: entries, selected: remaining)),
                             enabled: restoresWorkspace)
            close(id, saving: false)
            showingWindows = false
            openWindow(id: "comparison")
        } catch { notice = error.localizedDescription }
    }

    private func mergeWindows() {
        guard let store, savingTabs.isEmpty, closingTab == nil, !confirmingWindowClose else { return }
        let others = store.otherWindows(windowID)
        guard !others.isEmpty else { return }
        do {
            let current = currentSession
            var known = Set(current.entries.map(\.id))
            var incoming: [WorkspaceTab] = []
            for other in others {
                guard let session = other.window.snapshot?() else {
                    throw Core.Failure(message: "Finish the active operation in the other window before merging windows.")
                }
                var identifiers: [UUID: UUID] = [:]
                for entry in session.entries {
                    let id = known.contains(entry.id) ? UUID() : entry.id
                    identifiers[entry.id] = id
                    known.insert(id)
                }
                for entry in session.entries {
                    let parent = entry.parent.map { identifiers[$0] ?? $0 }
                    incoming.append(try transferredTab(.init(id: identifiers[entry.id] ?? entry.id, record: entry.record,
                                                               parent: parent, shelf: entry.shelf, label: entry.label, view: entry.view)))
                }
            }
            let combined = current.entries + incoming.map {
                WorkspaceStore.Entry(id: $0.id, record: $0.restored ?? WorkspaceRecord($0.content), parent: $0.parent,
                                     shelf: $0.restoredShelf, label: $0.label, view: $0.restoredView)
            }
            let selected = selection ?? incoming.first?.id
            let empty = WorkspaceStore.Session(entries: [], selected: nil)
            let updates = [WorkspaceStore.WindowUpdate(id: windowID, session: .init(entries: combined, selected: selected))]
                + others.map { WorkspaceStore.WindowUpdate(id: $0.id, session: empty) }
            try store.saveWindows(updates, enabled: restoresWorkspace)
            for tab in incoming {
                let record = tab.restored ?? WorkspaceRecord(tab.content)
                records[tab.id] = record
                setDirty(tab.id, record.dirty || tab.restoredView?.inlineText?.options.staged != nil)
            }
            windowGuard.focusTabBar()
            tabs.append(contentsOf: incoming)
            selection = selected
            showingWindows = false
            for other in others { other.window.didTransfer?() }
        } catch { notice = error.localizedDescription }
    }

    private func close(_ id: UUID, saving: Bool = true) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        if selection == id { windowGuard.focusTabBar() }
        if id == externalMergeTab { closedExternalMergeSaved = externalMergeIsSaved(id) }
        tabs.remove(at: index)
        dirtyTabs.remove(id)
        savingTabs.remove(id)
        records.removeValue(forKey: id)
        shelves.removeValue(forKey: id)
        tabViews.removeValue(forKey: id)
        selection = WorkspaceTabOrder(ids: tabs.map(\.id)).afterClosing(id, at: index, selection: selection)
        if saving {
            if id == externalMergeTab {
                allowWindowClose = true
                windowGuard.close()
            } else { checkpoint() }
        }
    }

    private func requestClose(_ id: UUID) {
        guard !savingTabs.contains(id) else { return }
        if dirtyTabs.contains(id) { closingTab = id } else { close(id) }
    }

    private func handleKey(_ event: WindowKey) -> Bool {
        guard !starting else { return false }
        let control = WindowKey.control
        let shift = WindowKey.shift
        let alt = WindowKey.alt
        let key = event.key
        let modifiers = event.modifiers
        if key == GDK_KEY_Escape, modifiers == 0 {
            if confirmingWindowClose || closingTab != nil {
                confirmingWindowClose = false
                closingTab = nil
                return true
            }
            if showingTextSettings { showingTextSettings = false; return true }
            if showingGitTools { showingGitTools = false; return true }
        }
        guard !confirmingWindowClose, closingTab == nil else { return false }
        switch (key, modifiers) {
        case (GDK_KEY_n, control | alt):
            guard store != nil else { return false }
            openWindow(id: "comparison")
        case (GDK_KEY_n, control), (GDK_KEY_n, control | shift), (GDK_KEY_v, control | alt):
            if key == GDK_KEY_v, !showingTextSettings, let selection, let tab = tabs.first(where: { $0.id == selection }),
               tab.content.shelfSources != nil {
                Task { @MainActor in acceptInputs(await readClipboardInputs(), addToFront: true) }
                return true
            }
            windowGuard.focusTabBar()
            selection = nil
            incoming = []
            showingTextSettings = false
            if key == GDK_KEY_v || modifiers == control | shift { clipboardRequest += 1 }
            checkpoint()
        case (GDK_KEY_o, control):
            if !openingFile {
                openingFile = true
                Task { @MainActor in
                    defer { openingFile = false }
                    _ = receive(await chooseLocalFiles(title: "Open Files", parent: windowGuard.nativeWindow))
                }
            }
        case (GDK_KEY_o, control | shift):
            chooseFileHistory()
        case (GDK_KEY_g, control | alt):
            showingGitTools.toggle()
        case (GDK_KEY_bracketleft, control):
            guard activeParent != nil else { return false }
            returnToParent()
        case (GDK_KEY_0, control | shift):
            windowGuard.focusTabBar()
            showWelcome(.home)
        case (GDK_KEY_w, control):
            if let selection { requestClose(selection) } else { windowGuard.close() }
        case (GDK_KEY_comma, control):
            showingTextSettings.toggle()
        case (GDK_KEY_Page_Up, control), (GDK_KEY_Page_Down, control):
            guard !tabs.isEmpty else { return false }
            let forward = key == GDK_KEY_Page_Down
            windowGuard.focusTabBar()
            selection = WorkspaceTabOrder(ids: tabs.map(\.id)).adjacent(to: selection, forward: forward)
            showingTextSettings = false
            checkpoint()
        default:
            return comparisonKey(event)
        }
        return true
    }

    private func textShortcut(_ event: WindowKey) -> WorkspaceShortcut.Action? {
        let control = WindowKey.control
        let shift = WindowKey.shift
        let alt = WindowKey.alt
        switch (event.key, event.modifiers) {
        case (GDK_KEY_f, control): return .find
        case (GDK_KEY_g, control), (GDK_KEY_F3, 0): return .findStep(1)
        case (GDK_KEY_g, control | shift), (GDK_KEY_F3, shift): return .findStep(-1)
        case (GDK_KEY_Escape, 0): return .dismiss
        case (GDK_KEY_z, control) where !event.editing: return .undo
        case (GDK_KEY_z, control | shift) where !event.editing,
             (GDK_KEY_y, control) where !event.editing: return .redo
        case (GDK_KEY_Up, control | alt), (GDK_KEY_Up, alt): return .change(-1)
        case (GDK_KEY_Down, control | alt), (GDK_KEY_Down, alt): return .change(1)
        case (GDK_KEY_s, control): return .save
        case (GDK_KEY_p, control): return .printComparison
        case (GDK_KEY_1...GDK_KEY_3, control): return .layout(Int(event.key - GDK_KEY_1))
        default: return nil
        }
    }

    private func comparisonKey(_ event: WindowKey) -> Bool {
        guard !showingTextSettings, let selection, let tab = tabs.first(where: { $0.id == selection }) else { return false }
        let hasText: Bool
        if case .text = tab.content { hasText = true }
        else { hasText = (tabViews[tab.id] ?? tab.restoredView)?.inlineText != nil }
        if hasText, let action = textShortcut(event) {
            shortcut = WorkspaceShortcut(target: selection, action: action)
            return true
        }
        let control = WindowKey.control
        let shift = WindowKey.shift
        let alt = WindowKey.alt
        let hasImage: Bool
        switch tab.content {
        case .image, .imageMerge: hasImage = true
        default: hasImage = (tabViews[tab.id] ?? tab.restoredView)?.inlineImage != nil
        }
        let action: WorkspaceShortcut.Action
        switch (tab.content, event.key, event.modifiers) {
        case (.merge, GDK_KEY_Up, control) where !event.editing,
             (.merge, GDK_KEY_Up, control | alt), (.merge, GDK_KEY_Up, alt): action = .change(-1)
        case (.merge, GDK_KEY_Down, control) where !event.editing,
             (.merge, GDK_KEY_Down, control | alt), (.merge, GDK_KEY_Down, alt): action = .change(1)
        case (.merge, GDK_KEY_s, control),
             (.imageMerge, GDK_KEY_s, control), (.draft, GDK_KEY_s, control): action = .save
        case (.merge, GDK_KEY_s, control | shift), (.imageMerge, GDK_KEY_s, control | shift): action = .saveCopy
        case (.merge, GDK_KEY_1...GDK_KEY_3, control):
            action = .layout(Int(event.key - GDK_KEY_1))
        case (_, GDK_KEY_1...GDK_KEY_5, control) where hasImage:
            action = .layout(Int(event.key - GDK_KEY_1))
        case (_, GDK_KEY_Left, 0) where hasImage && !event.editing: action = .imageSide(0)
        case (_, GDK_KEY_Right, 0) where hasImage && !event.editing: action = .imageSide(1)
        case (.folders, GDK_KEY_Up, 0) where !event.editing: action = .folderMove(-1)
        case (.folders, GDK_KEY_Down, 0) where !event.editing: action = .folderMove(1)
        case (.folders, GDK_KEY_Left, 0) where !event.editing: action = .folderSide(0)
        case (.folders, GDK_KEY_Right, 0) where !event.editing: action = .folderSide(1)
        case (.folders, GDK_KEY_Return, 0) where !event.editing: action = .folderOpen
        case (.folders, GDK_KEY_space, 0) where !event.editing: action = .folderPreview
        case (.folders, GDK_KEY_i, control): action = .folderProperties
        case (_, GDK_KEY_l, control | alt) where hasImage: action = .pixelLock
        default: return false
        }
        shortcut = WorkspaceShortcut(target: selection, action: action)
        return true
    }

    func update(_ id: UUID, _ record: WorkspaceRecord) {
        guard tabs.contains(where: { $0.id == id }) else { return }
        records[id] = record
        setDirty(id, record.dirty || inlineStaged(id))
        checkpoint()
    }

    @discardableResult
    func checkpoint() -> Bool {
        guard !starting, let store else { return false }
        do {
            try store.save(currentSession, window: windowID, enabled: restoresWorkspace)
            return true
        } catch {
            notice = "Workspace recovery could not be saved. \(error.localizedDescription)"
            return false
        }
    }
}
