import AppKit
import SwiftUI

struct SyntaxThemeColors: Decodable, Equatable, Sendable {
    let background: UInt32?
    let foreground: UInt32?
    let tokens: [UInt32]?

    static func request(_ name: String) async throws -> Self {
        try await Core.request("syntax_theme", ["theme": name])
    }
}

struct ComparisonTheme: Equatable {
    let colors: SyntaxThemeColors
    let tintsWindow: Bool
    var dark = false

    var chrome: NSColor? {
        guard let canvas else { return nil }
        let base = NSColor(srgbHex: dark ? 0x252529 : 0xf5f5f7)
        return canvas.blended(withFraction: 0.28, of: base) ?? canvas
    }

    var canvas: NSColor? {
        guard tintsWindow, let background = colors.background else { return nil }
        return NSColor(srgbHex: background)
    }
}

enum ApplicationAppearance: String, CaseIterable, Identifiable {
    case system = "System", light = "Light", dark = "Dark"
    static let key = "hdiff.appearance"

    var id: Self { self }
    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

private struct ComparisonThemeKey: EnvironmentKey {
    static let defaultValue: ComparisonTheme? = nil
}

extension EnvironmentValues {
    var comparisonTheme: ComparisonTheme? {
        get { self[ComparisonThemeKey.self] }
        set { self[ComparisonThemeKey.self] = newValue }
    }
}

private struct ComparisonBar: ViewModifier {
    @Environment(\.comparisonTheme) private var theme

    func body(content: Content) -> some View {
        content.background {
            if let color = theme?.chrome {
                Color(nsColor: color)
            } else {
                Rectangle().fill(.bar)
            }
        }
    }
}

extension View {
    func comparisonBar() -> some View { modifier(ComparisonBar()) }
}
