import Foundation
import SwiftCrossUI

struct TextAppearance: Codable, Equatable, Sendable {
    enum Theme: String, CaseIterable, Codable, Sendable {
        case minimal = "Minimal", standard = "Default", vibrant = "Vibrant", atomOne = "Atom One"
        case catppuccin = "Catppuccin", dracula = "Dracula", edge = "Edge", equilibrium = "Equilibrium"
        case gruvbox = "Gruvbox Hard", harmonic = "Harmonic", kimbie = "Kimbie", material = "Material"
        case nord = "Nord", paraiso = "Paraiso", plateau = "Plateau", savanna = "Savanna", silk = "Silk"
        case solarized = "Solarized", stackoverflow = "Stackoverflow", sulphurpool = "Sulphurpool"
        case classic = "Classic", muted = "Muted", ocean = "Ocean", mocha = "Mocha", eighties = "Eighties"

        func parserName(dark: Bool) -> String {
            switch self {
            case .classic: return dark ? "base16-eighties.dark" : "InspiredGitHub"
            case .muted: return dark ? "Solarized (dark)" : "Solarized (light)"
            case .ocean: return dark ? "base16-ocean.dark" : "base16-ocean.light"
            case .mocha: return dark ? "base16-mocha.dark" : "base16-ocean.light"
            case .eighties: return dark ? "base16-eighties.dark" : "Solarized (light)"
            default: return "hdiff \(rawValue) \(dark ? "Dark" : "Light")"
            }
        }
    }

    enum ColoringLimit: Int, CaseIterable, Codable, Sendable {
        case small = 250_000, medium = 500_000, standard = 1_000_000
        case large = 2_000_000, largest = 5_000_000, unlimited = 0

        var title: String {
            self == .unlimited ? "No Limit" : ByteCountFormatter.string(fromByteCount: Int64(rawValue), countStyle: .file)
        }
    }

    var syntax = true
    var syntaxThreshold = ColoringLimit.standard
    var theme = Theme.standard
    var tintEditor = false
    var tintWindow = false
    var fontSize = 12
    var lineSpacing = 4
    // Optional persisted keys keep preferences written by earlier previews readable.
    private var preferredFamily: String?
    private var preferredTabWidth: Int?
    private var automaticRefresh: Bool?

    static let systemFamily = "System Monospaced"

    var fontFamily: String {
        get { preferredFamily ?? Self.systemFamily }
        set { preferredFamily = newValue == Self.systemFamily ? nil : newValue }
    }

    var tabWidth: Int {
        get { min(max(preferredTabWidth ?? 4, 2), 12) }
        set { preferredTabWidth = newValue }
    }

    var refreshOnChanges: Bool {
        get { automaticRefresh ?? true }
        set { automaticRefresh = newValue }
    }

    func pausesAutomaticColoring(byteCounts: [Int]) -> Bool {
        let limit = syntaxThreshold.rawValue
        return limit > 0 && byteCounts.contains { $0 >= limit }
    }
}

struct SyntaxThemeColors: Decodable, Sendable {
    let background: UInt32?
    let foreground: UInt32?

    @MainActor private static var cache: [String: Self] = [:]

    @MainActor
    static func load(_ name: String) throws -> Self {
        if let colors = cache[name] { return colors }
        let colors: Self = try Core.call("syntax_theme", ["theme": name])
        cache[name] = colors
        return colors
    }
}

private struct TextAppearanceKey: EnvironmentKey {
    static let defaultValue = TextAppearance()
}

private struct TextThemeColorsKey: EnvironmentKey {
    static let defaultValue: SyntaxThemeColors? = nil
}

extension EnvironmentValues {
    var textAppearance: TextAppearance {
        get { self[TextAppearanceKey.self] }
        set { self[TextAppearanceKey.self] = newValue }
    }

    var textThemeColors: SyntaxThemeColors? {
        get { self[TextThemeColorsKey.self] }
        set { self[TextThemeColorsKey.self] = newValue }
    }
}
