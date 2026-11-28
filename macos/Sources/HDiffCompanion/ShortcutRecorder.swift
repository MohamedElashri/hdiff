import AppKit
import Carbon

struct CompanionShortcut: Codable {
    let key: UInt32?
    let modifiers: UInt32
    let label: String

    struct Chord: Hashable {
        let key: UInt32
        let modifiers: UInt32
    }

    var chord: Chord? { key.map { Chord(key: $0, modifiers: modifiers) } }

    static let clear = CompanionShortcut(key: nil, modifiers: 0, label: "None")

    init(key: UInt32?, modifiers: UInt32, label: String) {
        self.key = key
        self.modifiers = modifiers
        self.label = label
    }

    init?(event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard !flags.intersection([.control, .option, .command]).isEmpty else { return nil }
        var modifiers: UInt32 = 0
        var label = ""
        if flags.contains(.control) { modifiers |= UInt32(controlKey); label += "⌃" }
        if flags.contains(.option) { modifiers |= UInt32(optionKey); label += "⌥" }
        if flags.contains(.shift) { modifiers |= UInt32(shiftKey); label += "⇧" }
        if flags.contains(.command) { modifiers |= UInt32(cmdKey); label += "⌘" }
        let keyName: String
        switch Int(event.keyCode) {
        case kVK_LeftArrow: keyName = "←"
        case kVK_RightArrow: keyName = "→"
        case kVK_UpArrow: keyName = "↑"
        case kVK_DownArrow: keyName = "↓"
        case kVK_Space: keyName = "Space"
        case kVK_Return, kVK_ANSI_KeypadEnter: keyName = "↵"
        case kVK_Tab: keyName = "⇥"
        case kVK_Delete: keyName = "⌫"
        case kVK_ForwardDelete: keyName = "⌦"
        default:
            guard let characters = event.charactersIgnoringModifiers, !characters.isEmpty,
                  characters.unicodeScalars.allSatisfy({ !$0.properties.isDefaultIgnorableCodePoint &&
                      !CharacterSet.controlCharacters.contains($0) && $0.properties.generalCategory != .privateUse })
            else { return nil }
            keyName = characters.uppercased()
        }
        self.init(key: UInt32(event.keyCode), modifiers: modifiers, label: label + keyName)
    }
}

final class ShortcutRecorder: NSButton {
    private(set) var binding: CompanionShortcut
    private var recording = false

    init(command: String, binding: CompanionShortcut) {
        self.binding = binding
        super.init(frame: .zero)
        bezelStyle = .rounded
        controlSize = .small
        target = self
        action = #selector(begin)
        setAccessibilityLabel(command + " Shortcut")
        showBinding()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }

    @objc private func begin() {
        window?.makeFirstResponder(self)
        recording = true
        title = "Press Keys…"
        setAccessibilityValue(title)
    }

    override func keyDown(with event: NSEvent) {
        if !capture(event) { super.keyDown(with: event) }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        capture(event) || super.performKeyEquivalent(with: event)
    }

    override func resignFirstResponder() -> Bool {
        showBinding()
        return super.resignFirstResponder()
    }

    private func showBinding() {
        recording = false
        title = binding.label
        setAccessibilityValue(title)
    }

    private func capture(_ event: NSEvent) -> Bool {
        guard recording else { return false }
        guard !event.isARepeat else { return true }
        let key = Int(event.keyCode)
        if key == kVK_Escape {
            showBinding()
        } else if (key == kVK_Delete || key == kVK_ForwardDelete),
                  event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty {
            binding = .clear
            showBinding()
        } else if let shortcut = CompanionShortcut(event: event) {
            binding = shortcut
            showBinding()
        } else {
            NSSound.beep()
        }
        return true
    }
}
