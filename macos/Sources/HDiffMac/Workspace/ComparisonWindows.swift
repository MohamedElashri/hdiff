import AppKit
import SwiftUI

@MainActor @Observable
final class ComparisonWindows {
    let primary: Workspace
    private(set) var additional: [Workspace] = []
    private(set) var activeID: UUID?
    private(set) var homeRequest: UUID?

    init() {
        primary = Workspace()
        primary.windows = self
    }

    var all: [Workspace] { [primary] + additional }
    var active: Workspace { all.first { $0.id == activeID } ?? primary }

    func showHome(using openWindow: OpenWindowAction) {
        homeRequest = UUID()
        openWindow(id: "welcome")
    }

    @discardableResult
    func add(id: UUID = UUID(), tab: WorkspaceTab? = nil) -> Workspace {
        if let existing = additional.first(where: { $0.id == id }) { return existing }
        let workspace = Workspace(id: id, library: primary.library, tab: tab)
        workspace.windows = self
        additional.append(workspace)
        return workspace
    }

    func activate(_ workspace: Workspace) {
        activeID = workspace.id
        WorkspaceAutomation.attach(workspace)
    }

    func focusTab(_ id: UUID) {
        guard let workspace = all.first(where: { $0.tabs.contains(where: { $0.id == id }) }) else { return }
        workspace.selected = id
        workspace.nativeWindow?.makeKeyAndOrderFront(nil)
        activate(workspace)
    }

    func detach(_ item: WorkspaceTab, from source: Workspace) -> Workspace? {
        guard source.tabs.count > 1, !item.copying, !item.savingTextEdits,
              let index = source.tabs.firstIndex(where: { $0.id == item.id }) else { return nil }
        return add(tab: source.removeTab(at: index))
    }

    func mergeAll(into destination: Workspace) {
        guard !all.flatMap(\.tabs).contains(where: { $0.copying || $0.savingTextEdits }) else { return }
        let sources = all.filter { $0 !== destination }
        for source in sources {
            let tabs = source.tabs.filter { $0.hasInputs || !$0.requests.isEmpty || !$0.externalChanges.isEmpty }
            for item in tabs { item.owner = destination }
            if !tabs.isEmpty {
                if destination.tabs.count == 1, !destination.tab.hasInputs,
                   destination.tab.requests.isEmpty, destination.tab.externalChanges.isEmpty {
                    destination.tabs.removeAll()
                }
                destination.tabs.append(contentsOf: tabs)
                if !destination.tabs.contains(where: { $0.id == destination.selected }) {
                    destination.selected = destination.tabs[0].id
                }
                source.tabs.removeAll { item in tabs.contains(where: { $0.id == item.id }) }
            }
            if source.tabs.isEmpty { source.new() }
            if source === primary {
                source.nativeWindow?.orderOut(nil)
            } else {
                source.nativeWindow?.close()
                if additional.contains(where: { $0 === source }) { closed(source) }
            }
        }
        destination.nativeWindow?.makeKeyAndOrderFront(nil)
        activate(destination)
    }

    func closed(_ workspace: Workspace) {
        workspace.nativeWindow = nil
        let isPrimary = workspace === primary
        guard additional.contains(where: { $0 === workspace }) ||
              isPrimary && additional.contains(where: { $0.nativeWindow?.isVisible == true }) else { return }
        for item in workspace.tabs { workspace.finishRequests(for: item) }
        let closed = Set(workspace.tabs.map(\.id))
        if isPrimary {
            workspace.tabs.removeAll()
            workspace.new()
        } else {
            additional.removeAll { $0 === workspace }
        }
        for window in all {
            for item in window.tabs where item.parent.map(closed.contains) == true { item.parent = nil }
        }
        if activeID == workspace.id {
            let remaining = all.first { $0.nativeWindow?.isKeyWindow == true }
                ?? all.first { $0.nativeWindow?.isVisible == true }
            activate(remaining ?? primary)
        }
    }

    func allowClose(_ workspace: Workspace) -> Bool {
        guard !workspace.tabs.contains(where: { $0.copying || $0.savingTextEdits }) else { return false }
        guard workspace.tabs.contains(where: \.hasUnsavedWork) else { return true }
        let alert = NSAlert()
        alert.messageText = "Close window with unsaved changes?"
        alert.informativeText = "Save the staged changes or merge drafts you want to keep before closing this window."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Discard and Close")
        if alert.runModal() != .alertSecondButtonReturn { return false }
        for item in workspace.tabs where item.hasUnsavedWork {
            item.textChoices.removeAll()
            item.forgetTextUndo()
            item.choices.removeAll()
            item.merge = nil
            item.keepImage = item.savedImage
        }
        return true
    }
}

struct HDiffWorkspaceFocus: FocusedValueKey {
    typealias Value = Workspace
}

extension FocusedValues {
    var hdiffWorkspace: Workspace? {
        get { self[HDiffWorkspaceFocus.self] }
        set { self[HDiffWorkspaceFocus.self] = newValue }
    }
}

struct ComparisonWindow: View {
    let workspace: Workspace
    let windows: ComparisonWindows

    var body: some View {
        WorkspaceView(workspace: workspace)
            .background(ComparisonWindowMount(workspace: workspace, windows: windows).allowsHitTesting(false))
            .focusedSceneValue(\.hdiffWorkspace, workspace)
            .frame(minWidth: 780, minHeight: 520)
    }
}

private struct ComparisonWindowMount: NSViewRepresentable {
    let workspace: Workspace
    let windows: ComparisonWindows

    func makeNSView(context: Context) -> Mount {
        Mount(workspace: workspace, windows: windows)
    }

    func updateNSView(_ view: Mount, context: Context) {}

    final class Mount: NSView {
        let bridge: WindowDelegate

        init(workspace: Workspace, windows: ComparisonWindows) {
            bridge = WindowDelegate(workspace: workspace, windows: windows)
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            bridge.bind(window)
        }
    }
}

@MainActor
private final class WindowDelegate: NSObject, NSWindowDelegate {
    private weak var workspace: Workspace?
    private weak var windows: ComparisonWindows?
    nonisolated(unsafe) private weak var original: (any NSWindowDelegate)?

    init(workspace: Workspace, windows: ComparisonWindows) {
        self.workspace = workspace
        self.windows = windows
    }

    func bind(_ window: NSWindow) {
        guard let workspace, let windows else { return }
        workspace.nativeWindow = window
        if window.delegate !== self {
            original = window.delegate
            window.delegate = self
        }
        let frameName = workspace === windows.primary ? "HDiffComparisonWindow" : "HDiffComparisonWindow-\(workspace.id)"
        if window.frameAutosaveName != frameName {
            window.setFrameAutosaveName(frameName)
            window.setFrameUsingName(frameName)
        }
        if window.isKeyWindow { windows.activate(workspace) }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        original?.windowDidBecomeKey?(notification)
        if let workspace { windows?.activate(workspace) }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard original?.windowShouldClose?(sender) != false else { return false }
        if let workspace, let windows { return windows.allowClose(workspace) }
        return true
    }

    func windowWillClose(_ notification: Notification) {
        if let workspace { windows?.closed(workspace) }
        original?.windowWillClose?(notification)
    }

    override nonisolated func responds(to selector: Selector!) -> Bool {
        super.responds(to: selector) || original?.responds(to: selector) == true
    }

    override nonisolated func forwardingTarget(for selector: Selector!) -> Any? {
        if original?.responds(to: selector) == true { return original }
        return super.forwardingTarget(for: selector)
    }
}
