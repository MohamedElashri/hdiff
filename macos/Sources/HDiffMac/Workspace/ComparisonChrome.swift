import AppKit
import SwiftUI

extension NSColor {
    convenience init(srgbHex value: UInt32) {
        self.init(srgbRed: CGFloat((value >> 16) & 255) / 255,
                  green: CGFloat((value >> 8) & 255) / 255,
                  blue: CGFloat(value & 255) / 255, alpha: 1)
    }
}

struct ChangePalette: Codable, Equatable {
    var addition: UInt32 = 0x35B75F
    var deletion: UInt32 = 0xE86760
    var change: UInt32 = 0x438FE4
    var conflict: UInt32 = 0xDDA333
    var intensity = 0.8
    var monochrome = false

    private static let key = "hdiff.changePalette"

    static func load() -> Self {
        guard let data = UserDefaults.standard.data(forKey: key) else { return Self() }
        return (try? JSONDecoder().decode(Self.self, from: data)) ?? Self()
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.key)
        }
    }

    static let classic = Self()
    static let cool = Self(addition: 0x49A998, deletion: 0xDB796F, change: 0x8675EA, conflict: 0xD5A344)
    static let highContrast = Self(addition: 0x24A859, deletion: 0xD64739, change: 0x1782ED, conflict: 0xEE991D, intensity: 1)

    func color(_ kind: ChangeKind) -> NSColor {
        if monochrome, kind != .same { return NSColor(srgbHex: change) }
        switch kind {
        case .added: return NSColor(srgbHex: addition)
        case .removed: return NSColor(srgbHex: deletion)
        case .modified: return NSColor(srgbHex: change)
        case .same: return .secondaryLabelColor
        }
    }

    var conflictColor: NSColor { NSColor(srgbHex: monochrome ? change : conflict) }

    static func hex(_ color: Color) -> UInt32? {
        guard let color = NSColor(color).usingColorSpace(.sRGB) else { return nil }
        let r = UInt32((min(max(color.redComponent, 0), 1) * 255).rounded())
        let g = UInt32((min(max(color.greenComponent, 0), 1) * 255).rounded())
        let b = UInt32((min(max(color.blueComponent, 0), 1) * 255).rounded())
        return (r << 16) | (g << 8) | b
    }
}

extension Color {
    static let comparisonAccent = Color(nsColor: NSColor(srgbHex: 0x9C60D2))
}

private struct ComparisonPaletteKey: EnvironmentKey {
    static let defaultValue = ChangePalette.classic
}

extension EnvironmentValues {
    var comparisonPalette: ChangePalette {
        get { self[ComparisonPaletteKey.self] }
        set { self[ComparisonPaletteKey.self] = newValue }
    }
}

struct ComparisonIconButton: View {
    let title: String
    let symbol: String
    var active = false
    var width: CGFloat = 25
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .symbolRenderingMode(.monochrome)
                .foregroundStyle(active ? Color.comparisonAccent : Color.secondary)
                .frame(width: width, height: 23)
                .contentShape(Rectangle())
                .accessibilityLabel(title)
        }
        .buttonStyle(ComparisonIconStyle(active: active))
        .opacity(enabled ? 1 : 0.36)
        .help(title)
    }
}

private struct ComparisonIconStyle: ButtonStyle {
    let active: Bool
    @ViewState private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background {
                Capsule().fill(Color(nsColor: .labelColor)
                    .opacity(configuration.isPressed ? 0.15 : active ? 0.09 : hovering ? 0.065 : 0))
            }
            .onHover { hovering = $0 }
    }
}

struct ComparisonPill<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        HStack(spacing: 2, content: content)
            .padding(2)
            .background(.regularMaterial, in: Capsule())
            .overlay { Capsule().strokeBorder(.primary.opacity(0.09), lineWidth: 0.6) }
    }
}

struct ComparisonBadge: View {
    let value: String
    var active = true

    var body: some View {
        Text(value).font(.system(size: 9, weight: .semibold))
            .foregroundStyle(active ? Color.comparisonAccent : .secondary)
            .frame(minWidth: 15, minHeight: 14)
            .background(active ? Color.comparisonAccent.opacity(0.19) : .secondary.opacity(0.10),
                        in: RoundedRectangle(cornerRadius: 3))
    }
}

struct ChangePaletteSettings: View {
    @Binding var palette: ChangePalette

    var body: some View {
        Form {
            Section("Change Colors") {
                Menu("Presets") {
                    Button("Classic") { palette = .classic }
                    Button("Cool") { palette = .cool }
                    Button("High Contrast") { palette = .highContrast }
                }
                colorPicker("Additions", key: \.addition)
                colorPicker("Deletions", key: \.deletion)
                colorPicker("Changes", key: \.change)
                colorPicker("Conflicts", key: \.conflict)
                Slider(value: $palette.intensity, in: 0.15...1) {
                    Text("Intensity")
                }
                Toggle("Use a single change color", isOn: $palette.monochrome)
            }
        }
        .formStyle(.grouped)
        .onChange(of: palette) { _, value in value.save() }
    }

    private func colorPicker(_ label: String, key: WritableKeyPath<ChangePalette, UInt32>) -> some View {
        ColorPicker(label, selection: Binding(
            get: { Color(nsColor: NSColor(srgbHex: palette[keyPath: key])) },
            set: { if let value = ChangePalette.hex($0) { palette[keyPath: key] = value } }
        ), supportsOpacity: false)
    }
}
