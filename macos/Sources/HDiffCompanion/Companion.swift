import AppKit
import Carbon
import HDiffIntake

@main
struct Companion {
    @MainActor
    static func main() {
        let application = NSApplication.shared
        let controller = CompanionController()
        application.delegate = controller
        application.setActivationPolicy(.accessory)
        withExtendedLifetime(controller) { application.run() }
    }
}

@MainActor
private final class CompanionController: NSObject, NSApplicationDelegate {
    private enum Shortcut: UInt32, CaseIterable {
        case dropWindow = 1, finder, newClipboard, addClipboard, commit

        var key: UInt32 {
            switch self {
            case .dropWindow: UInt32(kVK_ANSI_D)
            case .finder: UInt32(kVK_ANSI_F)
            case .newClipboard: UInt32(kVK_ANSI_N)
            case .addClipboard: UInt32(kVK_ANSI_V)
            case .commit: UInt32(kVK_ANSI_G)
            }
        }

        var keyLabel: String {
            switch self {
            case .dropWindow: "D"
            case .finder: "F"
            case .newClipboard: "N"
            case .addClipboard: "V"
            case .commit: "G"
            }
        }

        var title: String {
            switch self {
            case .dropWindow: "Show or Hide Drop Window"
            case .finder: "Compare Finder Selection"
            case .newClipboard: "Compare Clipboard in New Tab"
            case .addClipboard: "Add Clipboard to Front Comparison"
            case .commit: "Open Clipboard Commit"
            }
        }

        var binding: CompanionShortcut {
            CompanionShortcut(key: key, modifiers: UInt32(controlKey | optionKey | cmdKey), label: "⌃⌥⌘" + keyLabel)
        }
    }

    private enum DropAppearance: Int, CaseIterable {
        case manual, atWindow, atPointer

        var title: String {
            switch self {
            case .manual: "Manually"
            case .atWindow: "When Dragging, at the Last Position"
            case .atPointer: "When Dragging, Near the Pointer"
            }
        }
    }

    private let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private var dropWindow: NSPanel?
    private let menu = NSMenu()
    private var registered: [Shortcut: EventHotKeyRef] = [:]
    private var handler: EventHandlerRef?
    private let defaults = UserDefaults.standard
    private var dragMonitor: Any?
    private var initialDragChange = 0
    private var dragGeneration = UUID()
    private var automaticallyOpened = false
    private var savedDropFrame: NSRect?

    private var dropAppearance: DropAppearance {
        DropAppearance(rawValue: defaults.integer(forKey: "dropAppearance")) ?? .manual
    }

    private var shortcutBindings: [Shortcut: CompanionShortcut] {
        let saved = defaults.data(forKey: "shortcutBindings")
            .flatMap { try? JSONDecoder().decode([String: CompanionShortcut].self, from: $0) } ?? [:]
        return Dictionary(uniqueKeysWithValues: Shortcut.allCases.map { shortcut in
            (shortcut, saved[String(shortcut.rawValue)] ?? shortcut.binding)
        })
    }

    private var hostBundle: URL {
        Bundle.main.bundleURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMenu()
        if let button = status.button {
            button.image = NSImage(systemSymbolName: "rectangle.split.2x1", accessibilityDescription: "hdiff Companion")
            button.toolTip = "hdiff Companion"
            button.target = self
            button.action = #selector(showStatusMenu)
            let input = DropSurface(frame: button.bounds, receive: receiveDrop)
            input.autoresizingMask = [.width, .height]
            input.click = { [weak self] in self?.showStatusMenu() }
            button.addSubview(input)
        }
        status.isVisible = defaults.object(forKey: "showStatusIcon") == nil || defaults.bool(forKey: "showStatusIcon")
        if defaults.bool(forKey: "globalShortcuts") { installShortcuts(shortcutBindings) }
        if registered[.dropWindow] == nil { status.isVisible = true }
        configureDragMonitor()
    }

    func applicationWillTerminate(_ notification: Notification) {
        removeShortcuts()
        if let dragMonitor { NSEvent.removeMonitor(dragMonitor) }
    }

    private func buildMenu() {
        menu.autoenablesItems = false
        for shortcut in Shortcut.allCases {
            let item = NSMenuItem(title: shortcut.title, action: #selector(runItem(_:)), keyEquivalent: "")
            item.target = self
            item.tag = Int(shortcut.rawValue)
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let host = NSMenuItem(title: "Open hdiff", action: #selector(openHost), keyEquivalent: "")
        host.target = self
        menu.addItem(host)
        let settings = NSMenuItem(title: "Settings…", action: #selector(showSettings), keyEquivalent: "")
        settings.target = self
        menu.addItem(settings)
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit Companion", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        quit.target = NSApp
        menu.addItem(quit)
    }

    @objc private func showStatusMenu() {
        if defaults.bool(forKey: "clickShowsWindow") {
            toggleDropWindow()
        } else if let button = status.button {
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.minY - 3), in: button)
        }
    }

    @objc private func runItem(_ item: NSMenuItem) {
        if let shortcut = Shortcut(rawValue: UInt32(item.tag)) { run(shortcut) }
    }

    private func run(_ shortcut: Shortcut) {
        switch shortcut {
        case .dropWindow: toggleDropWindow()
        case .finder: compareFinderSelection()
        case .newClipboard: send(NSPasteboard.general, toFront: false)
        case .addClipboard: send(NSPasteboard.general, toFront: true)
        case .commit:
            guard let hash = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  (7...64).contains(hash.count), hash.utf8.allSatisfy({
                      (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
                  }) else {
                notify("Copy a Git commit hash to the clipboard first.")
                return
            }
            var link = URLComponents()
            link.scheme = "hdiff"
            link.host = "commit"
            link.queryItems = [URLQueryItem(name: "hash", value: hash)]
            if let url = link.url { open([url]) }
        }
    }

    private func toggleDropWindow() {
        if automaticallyOpened { hideAutomaticDropWindow() }
        if let dropWindow, dropWindow.isVisible {
            dropWindow.orderOut(nil)
            return
        }
        showDropWindow()
    }

    private func showDropWindow(near pointer: NSPoint? = nil) {
        if dropWindow == nil {
            let window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 270, height: 136),
                                 styleMask: [.titled, .closable, .utilityWindow, .nonactivatingPanel],
                                 backing: .buffered, defer: false)
            window.title = "hdiff Companion"
            window.isReleasedWhenClosed = false
            window.hidesOnDeactivate = false
            window.level = .floating
            window.setFrameAutosaveName("HDiffCompanionDropWindow")
            let surface = DropSurface(frame: window.contentView?.bounds ?? .zero, receive: receiveDrop)
            let label = NSTextField(labelWithString: "Drop files, images, or text")
            label.font = .systemFont(ofSize: 14, weight: .medium)
            label.textColor = .secondaryLabelColor
            label.translatesAutoresizingMaskIntoConstraints = false
            surface.addSubview(label)
            let actions = NSButton(image: NSImage(systemSymbolName: "ellipsis.circle",
                                                  accessibilityDescription: "Companion Actions") ?? NSImage(),
                                   target: self, action: #selector(showWindowMenu(_:)))
            actions.isBordered = false
            actions.translatesAutoresizingMaskIntoConstraints = false
            surface.addSubview(actions)
            NSLayoutConstraint.activate([
                label.centerXAnchor.constraint(equalTo: surface.centerXAnchor),
                label.centerYAnchor.constraint(equalTo: surface.centerYAnchor),
                actions.topAnchor.constraint(equalTo: surface.topAnchor, constant: 8),
                actions.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -8),
            ])
            window.contentView = surface
            if !window.setFrameUsingName("HDiffCompanionDropWindow") { window.center() }
            dropWindow = window
        }
        if let window = dropWindow, let pointer,
           let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) }) {
            savedDropFrame = window.frame
            let frame = screen.visibleFrame
            let width = window.frame.width
            let height = window.frame.height
            let x = min(max(pointer.x + 12, frame.minX), frame.maxX - width)
            let y = min(max(pointer.y - height - 10, frame.minY), frame.maxY - height)
            window.setFrameOrigin(NSPoint(x: x, y: y))
        }
        dropWindow?.orderFrontRegardless()
    }

    private func configureDragMonitor() {
        if let dragMonitor { NSEvent.removeMonitor(dragMonitor) }
        dragMonitor = nil
        hideAutomaticDropWindow()
        guard dropAppearance != .manual else { return }
        initialDragChange = NSPasteboard(name: .drag).changeCount
        dragMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) {
            [weak self] event in
            MainActor.assumeIsolated { self?.trackDrag(event) }
        }
    }

    private func trackDrag(_ event: NSEvent) {
        let board = NSPasteboard(name: .drag)
        switch event.type {
        case .leftMouseDown:
            dragGeneration = UUID()
            hideAutomaticDropWindow()
            initialDragChange = board.changeCount
        case .leftMouseDragged:
            guard !automaticallyOpened, dropWindow?.isVisible != true,
                  board.changeCount != initialDragChange,
                  board.availableType(from: [.fileURL, .string, .png, .tiff]) != nil else { return }
            automaticallyOpened = true
            showDropWindow(near: dropAppearance == .atPointer ? NSEvent.mouseLocation : nil)
        case .leftMouseUp:
            guard automaticallyOpened else { return }
            let generation = dragGeneration
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(150))
                if self?.dragGeneration == generation { self?.hideAutomaticDropWindow() }
            }
        default:
            break
        }
    }

    private func hideAutomaticDropWindow() {
        guard automaticallyOpened else { return }
        automaticallyOpened = false
        dropWindow?.orderOut(nil)
        if let savedDropFrame { dropWindow?.setFrame(savedDropFrame, display: false) }
        savedDropFrame = nil
    }

    @objc private func showWindowMenu(_ sender: NSButton) {
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.minY), in: sender)
    }

    @objc private func showSettings() {
        let alert = NSAlert()
        alert.messageText = "Companion Settings"
        alert.informativeText = "Click a shortcut to record a new key combination. Press Delete to clear it."
        let icon = NSButton(checkboxWithTitle: "Show menu bar icon", target: nil, action: nil)
        icon.state = status.isVisible ? .on : .off
        let click = NSButton(checkboxWithTitle: "Click the icon to toggle the drop window", target: nil, action: nil)
        click.state = defaults.bool(forKey: "clickShowsWindow") ? .on : .off
        let shortcuts = NSButton(checkboxWithTitle: "Enable global shortcuts", target: nil, action: nil)
        shortcuts.state = defaults.bool(forKey: "globalShortcuts") ? .on : .off
        let appearance = NSPopUpButton()
        appearance.addItems(withTitles: DropAppearance.allCases.map(\.title))
        appearance.selectItem(at: dropAppearance.rawValue)
        let showDrop = NSStackView(views: [NSTextField(labelWithString: "Show Drop Window"), appearance])
        let previous = shortcutBindings
        let recorders = Shortcut.allCases.map { shortcut in
            ShortcutRecorder(command: shortcut.title, binding: previous[shortcut] ?? shortcut.binding)
        }
        let rows = zip(Shortcut.allCases, recorders).map { shortcut, recorder in
            let label = NSTextField(labelWithString: shortcut.title)
            let row = NSStackView(views: [label, NSView(), recorder])
            row.translatesAutoresizingMaskIntoConstraints = false
            row.widthAnchor.constraint(equalToConstant: 358).isActive = true
            recorder.widthAnchor.constraint(equalToConstant: 104).isActive = true
            return row
        }
        let stack = NSStackView(views: [icon, click, showDrop, shortcuts] + rows)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.frame = NSRect(x: 0, y: 0, width: 365, height: 275)
        alert.accessoryView = stack
        alert.addButton(withTitle: "Apply")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        removeShortcuts()
        guard alert.runModal() == .alertFirstButtonReturn else {
            if defaults.bool(forKey: "globalShortcuts") { installShortcuts(previous) }
            return
        }
        let enable = shortcuts.state == .on
        let bindings = Dictionary(uniqueKeysWithValues: zip(Shortcut.allCases, recorders.map(\.binding)))
        let chords = bindings.values.compactMap(\.chord)
        if Set(chords).count != chords.count {
            if defaults.bool(forKey: "globalShortcuts") { installShortcuts(previous) }
            notify("Each command needs a different shortcut.")
            return
        }
        if enable { installShortcuts(bindings) }
        if let encoded = try? JSONEncoder().encode(Dictionary(uniqueKeysWithValues: bindings.map({
            (String($0.key.rawValue), $0.value)
        }))) {
            defaults.set(encoded, forKey: "shortcutBindings")
        }
        let visible = icon.state == .on || registered[.dropWindow] == nil
        defaults.set(enable, forKey: "globalShortcuts")
        defaults.set(visible, forKey: "showStatusIcon")
        defaults.set(click.state == .on, forKey: "clickShowsWindow")
        defaults.set(appearance.indexOfSelectedItem, forKey: "dropAppearance")
        status.isVisible = visible
        configureDragMonitor()
        if enable && registered.count != chords.count {
            notify("Some shortcuts are already in use. The menu bar still provides those commands.")
        }
    }

    private func installShortcuts(_ shortcuts: [Shortcut: CompanionShortcut]) {
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let result = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var identifier = EventHotKeyID()
            let result = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                           EventParamType(typeEventHotKeyID), nil,
                                           MemoryLayout<EventHotKeyID>.size, nil, &identifier)
            guard result == noErr, let shortcut = Shortcut(rawValue: identifier.id) else { return OSStatus(eventNotHandledErr) }
            MainActor.assumeIsolated {
                Unmanaged<CompanionController>.fromOpaque(context).takeUnretainedValue().run(shortcut)
            }
            return noErr
        }, 1, &eventType, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard result == noErr else { return }
        for (shortcut, binding) in shortcuts {
            guard let key = binding.key else { continue }
            var reference: EventHotKeyRef?
            let code = RegisterEventHotKey(key, binding.modifiers,
                                           EventHotKeyID(signature: 0x48444946, id: shortcut.rawValue),
                                           GetApplicationEventTarget(), 0, &reference)
            if code == noErr { registered[shortcut] = reference }
        }
    }

    private func removeShortcuts() {
        for reference in registered.values { UnregisterEventHotKey(reference) }
        registered.removeAll()
        if let handler { RemoveEventHandler(handler) }
        handler = nil
    }

    private func compareFinderSelection() {
        let source = """
            tell application id "com.apple.finder"
                set paths to {}
                repeat with entry in (get selection)
                    set end of paths to POSIX path of (entry as alias)
                end repeat
                return paths
            end tell
            """
        var error: NSDictionary?
        let result = NSAppleScript(source: source)?.executeAndReturnError(&error)
        if let error {
            notify(error[NSAppleScript.errorMessage] as? String ?? "Finder selection is unavailable.")
            return
        }
        guard let result, result.numberOfItems > 0 else {
            notify("Select files or folders in Finder first.")
            return
        }
        let files = (1...result.numberOfItems).compactMap { result.atIndex($0)?.stringValue }
        publish(files: files, data: nil, toFront: false)
    }

    private func receiveDrop(_ board: NSPasteboard) -> Bool {
        let accepted = send(board, toFront: false)
        if accepted { hideAutomaticDropWindow() }
        return accepted
    }

    @discardableResult
    private func send(_ board: NSPasteboard, toFront: Bool) -> Bool {
        if let files = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !files.isEmpty {
            publish(files: files.map(\.path), data: nil, toFront: toFront)
            return true
        }
        for (type, filename) in [(NSPasteboard.PasteboardType.png, "Pasted Image.png"), (.tiff, "Pasted Image.tiff")] {
            if let data = board.data(forType: type), !data.isEmpty {
                publish(files: [], data: (filename, data), toFront: toFront)
                return true
            }
        }
        if let text = board.string(forType: .string), !text.isEmpty {
            publish(files: [], data: ("Pasted Text.txt", Data(text.utf8)), toFront: toFront)
            return true
        }
        notify("Choose files, text, or an image to compare.")
        return false
    }

    private func publish(files: [String], data: (String, Data)?, toFront: Bool) {
        let directory = IntakeDirectory(id: UUID())
        do {
            try directory.create()
            var paths = files
            if let (name, bytes) = data {
                let snapshot = directory.url.appendingPathComponent(name)
                try bytes.write(to: snapshot, options: .atomic)
                paths.append(snapshot.path)
            }
            let request = IntakeRequest(id: directory.id, action: toFront ? .addToFront : .diff,
                                        label: nil, wait: false, group: nil, parentProcess: nil,
                                        files: paths, entries: [], base: nil, output: nil)
            try directory.publish(request)
            open([directory.launchURL], cleanup: directory)
        } catch {
            directory.remove()
            notify(error.localizedDescription)
        }
    }

    @objc private func openHost() { open([]) }

    private func open(_ urls: [URL], cleanup: IntakeDirectory? = nil) {
        let bundle = hostBundle
        Task {
            do {
                let configuration = NSWorkspace.OpenConfiguration()
                if urls.isEmpty {
                    _ = try await NSWorkspace.shared.openApplication(at: bundle, configuration: configuration)
                } else {
                    _ = try await NSWorkspace.shared.open(urls, withApplicationAt: bundle, configuration: configuration)
                }
            } catch {
                cleanup?.remove()
                notify(error.localizedDescription)
            }
        }
    }

    private func notify(_ message: String) {
        let alert = NSAlert()
        alert.messageText = "hdiff Companion"
        alert.informativeText = message
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
}

@MainActor
private final class DropSurface: NSView {
    let receive: (NSPasteboard) -> Bool
    var click: (() -> Void)?
    private var active = false

    init(frame: NSRect, receive: @escaping (NSPasteboard) -> Bool) {
        self.receive = receive
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL, .string, .png, .tiff])
    }

    required init?(coder: NSCoder) { nil }

    override func mouseDown(with event: NSEvent) { click?() }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        active = true
        needsDisplay = true
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        active = false
        needsDisplay = true
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        active = false
        needsDisplay = true
        return receive(sender.draggingPasteboard)
    }

    override func draw(_ rect: NSRect) {
        guard active else { return }
        NSColor.controlAccentColor.withAlphaComponent(0.25).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 2), xRadius: 4, yRadius: 4).fill()
    }
}
