import AppKit
import SwiftUI

struct TextAppearance: Codable, Equatable {
    enum Font: String, Codable, CaseIterable, Identifiable {
        case system = "System Monospaced", menlo = "Menlo", monaco = "Monaco"
        var id: Self { self }

        func atSize(_ size: Double) -> NSFont {
            if self != .system, let font = NSFont(name: rawValue, size: size) { return font }
            return .monospacedSystemFont(ofSize: size, weight: .regular)
        }
    }

    enum SyntaxTheme: String, Codable, CaseIterable, Identifiable {
        case minimal = "Minimal", system = "System", vibrant = "Vibrant", atomOne = "Atom One"
        case catppuccin = "Catppuccin", dracula = "Dracula", edge = "Edge", equilibrium = "Equilibrium"
        case gruvbox = "Gruvbox Hard", harmonic = "Harmonic", kimbie = "Kimbie", material = "Material"
        case nord = "Nord", paraiso = "Paraiso", plateau = "Plateau", savanna = "Savanna", silk = "Silk"
        case solarized = "Solarized", stackoverflow = "Stackoverflow", sulphurpool = "Sulphurpool"
        case classic = "Classic", muted = "Muted", ocean = "Ocean", mocha = "Mocha", eighties = "Eighties"
        var id: Self { self }
        var title: String { self == .system ? "Default" : rawValue }

        func parserTheme(dark: Bool) -> String {
            switch self {
            case .classic: dark ? "base16-eighties.dark" : "InspiredGitHub"
            case .muted: dark ? "Solarized (dark)" : "Solarized (light)"
            case .ocean: dark ? "base16-ocean.dark" : "base16-ocean.light"
            case .mocha: dark ? "base16-mocha.dark" : "base16-ocean.light"
            case .eighties: dark ? "base16-eighties.dark" : "Solarized (light)"
            default: "hdiff \(title) \(dark ? "Dark" : "Light")"
            }
        }
    }

    var font = Font.system
    var fontSize = 12.0
    var lineSpacing = 4.0
    var tabWidth = 4
    var syntax = true
    private var syntaxLimit: SyntaxLimit?
    var syntaxTheme = SyntaxTheme.system
    private var themeBackground: Bool?
    private var themeWindow: Bool?
    var refreshOnChanges = true

    private static let key = "hdiff.textAppearance"

    enum SyntaxLimit: Int, Codable, CaseIterable, Identifiable {
        case small = 250_000, medium = 500_000, standard = 1_000_000
        case large = 2_000_000, largest = 5_000_000, unlimited = 0
        var id: Self { self }
        var title: String {
            if self == .unlimited { return "No Limit" }
            return ByteCountFormatter.string(fromByteCount: Int64(rawValue), countStyle: .file)
        }
    }

    var syntaxThreshold: SyntaxLimit {
        get { syntaxLimit ?? .standard }
        set { syntaxLimit = newValue }
    }

    static func load() -> Self {
        guard let data = UserDefaults.standard.data(forKey: key) else { return Self() }
        return (try? JSONDecoder().decode(Self.self, from: data)) ?? Self()
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.key)
        }
    }

    var tintEditor: Bool {
        get { themeBackground ?? false }
        set { themeBackground = newValue }
    }

    var tintWindow: Bool {
        get { themeWindow ?? false }
        set { themeWindow = newValue }
    }

    var nsFont: NSFont { font.atSize(fontSize) }
    var lineHeight: Double { ceil(nsFont.ascender - nsFont.descender) + lineSpacing }
    var paragraph: NSMutableParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = lineHeight
        style.maximumLineHeight = lineHeight
        style.tabStops = []
        style.defaultTabInterval = CGFloat(tabWidth) * (" " as NSString).size(withAttributes: [.font: nsFont]).width
        return style
    }
}

enum TextLanguage: Equatable {
    case plain, swift, rust, c, java, python, javascript, shell
    case ruby, markup, json, yaml, sql, css, markdown, go

    private static let additionalLanguages: [String: Self] = ["Kotlin": .java, "Swift": .swift, "TypeScript": .javascript]
    static var additionalChoices: [String] { additionalLanguages.keys.sorted() }

    static func fallback(for selection: String) -> Self? {
        additionalLanguages[selection]
    }

    static func detect(_ name: String) -> Self {
        let url = URL(fileURLWithPath: name)
        switch url.pathExtension.lowercased() {
        case "swift": return .swift
        case "rs": return .rust
        case "c", "h", "cpp", "cc", "cxx", "hpp", "m", "mm": return .c
        case "java", "kt", "kts": return .java
        case "py", "pyi": return .python
        case "js", "jsx", "ts", "tsx", "mjs", "cjs": return .javascript
        case "sh", "bash", "zsh", "fish": return .shell
        case "rb": return .ruby
        case "html", "htm", "xml", "svg", "xhtml", "plist": return .markup
        case "json", "jsonc": return .json
        case "yaml", "yml": return .yaml
        case "sql": return .sql
        case "css", "scss", "sass": return .css
        case "md", "markdown": return .markdown
        case "go": return .go
        default:
            return ["makefile", "dockerfile"].contains(url.lastPathComponent.lowercased()) ? .shell : .plain
        }
    }

    fileprivate var comments: [String] {
        switch self {
        case .python, .shell, .ruby, .yaml: ["#.*$"]
        case .sql: ["--.*$"]
        case .markup, .markdown, .css, .plain, .json: []
        default: ["//.*$"]
        }
    }

    fileprivate var blockComment: (open: String, close: String, nested: Bool)? {
        switch self {
        case .markup, .markdown: ("<!--", "-->", false)
        case .swift, .rust, .sql: ("/*", "*/", true)
        case .c, .java, .javascript, .css, .go: ("/*", "*/", false)
        default: nil
        }
    }

    fileprivate var keywords: String {
        switch self {
        case .swift: "actor any as async await break case catch class continue defer deinit do else enum extension fallthrough false final for func guard if import init in internal let nil nonisolated open override private protocol public repeat rethrows return self some static struct super switch throws true try typealias var where while"
        case .rust: "as async await break const continue crate dyn else enum extern false fn for if impl in let loop match mod move mut pub ref return self static struct super trait true type unsafe use where while"
        case .c, .java, .javascript, .go:
            "async await bool boolean break case catch char class const continue default delete double else enum export extends false final finally float for func function goto if implements import in int interface let long namespace new nil null package private protected public return short signed static struct switch synchronized throw throws true try typedef typeof undefined unsigned var void while yield"
        case .python: "and as assert async await break class continue def del elif else except False finally for from global if import in is lambda None nonlocal not or pass raise return True try while with yield"
        case .shell: "case do done elif else esac export fi for function if in local readonly return select then unset until while"
        case .ruby: "alias and begin break case class def do else elsif end ensure false for if in module next nil not or redo rescue retry return self super then true undef unless until when while yield"
        case .json, .yaml: "false null true"
        case .sql: "AS ASC BEGIN BY CASE CREATE DELETE DESC DISTINCT ELSE END EXISTS FALSE FROM GROUP HAVING IN INSERT INTO IS JOIN LIMIT NOT NULL OFFSET ON OR ORDER SELECT SET TABLE THEN TRUE UNION UPDATE VALUES WHEN WHERE WITH"
        default: ""
        }
    }
}

struct TextHighlighter {
    struct State: Equatable { var commentDepth = 0 }

    private enum Token: Int, CaseIterable {
        case string, comment, keyword, number, markup

        func color(theme: TextAppearance.SyntaxTheme) -> NSColor {
            switch theme {
            case .classic, .mocha, .eighties:
                switch self {
                case .string: .systemGreen
                case .comment: .secondaryLabelColor
                case .keyword: .systemBlue
                case .number: .systemOrange
                case .markup: .systemPurple
                }
            case .muted, .solarized:
                switch self {
                case .string: .systemBrown
                case .comment: .tertiaryLabelColor
                case .keyword: .systemIndigo
                case .number: .systemTeal
                case .markup: .systemGray
                }
            default:
                switch self {
                case .string: .systemRed
                case .comment: .secondaryLabelColor
                case .keyword: .systemPurple
                case .number: .systemBlue
                case .markup: .systemTeal
                }
            }
        }
    }

    private let tokens: NSRegularExpression?
    private let colors: [NSColor]
    private let blockComment: (open: String, close: String, nested: Bool)?
    let language: TextLanguage

    init(language: TextLanguage, theme: TextAppearance.SyntaxTheme, palette: SyntaxThemeColors? = nil) {
        self.language = language
        colors = Token.allCases.map { token in
            if let tokens = palette?.tokens, tokens.indices.contains(token.rawValue) {
                return NSColor(srgbHex: tokens[token.rawValue])
            }
            return token.color(theme: theme)
        }
        blockComment = language.blockComment
        if language == .plain {
            tokens = nil
            return
        }
        let quote = #""(?:\\.|[^"\\])*""#
        let apostrophe = #"'(?:\\.|[^'\\])*'"#
        let keywords = language.keywords.split(separator: " ").joined(separator: "|")
        let matching: [[String]] = [
            [quote, apostrophe],
            language.comments + (blockComment.map { [NSRegularExpression.escapedPattern(for: $0.open)] } ?? []),
            keywords.isEmpty ? [] : ["\\b(?:\(keywords))\\b"],
            [#"\b(?:0x[\da-fA-F]+|\d+(?:\.\d+)?(?:[eE][+-]?\d+)?)\b"#],
            language == .markup ? [#"</?[\w:-]+"#]
                : (language == .markdown ? [#"^#{1,6} .*"#, #"`[^`]+`"#, #"\*\*[^*]+\*\*"#] : []),
        ]
        // A single match consumes comments and quoted strings before their contents can be colored as keywords.
        let pattern = matching.map { "(" + ($0.isEmpty ? "(?!)" : $0.joined(separator: "|")) + ")" }
            .joined(separator: "|")
        let options: NSRegularExpression.Options = language == .sql ? .caseInsensitive : []
        tokens = try? NSRegularExpression(pattern: pattern, options: options)
    }

    func decorate(_ fragment: NSMutableAttributedString, state: inout State) {
        guard let tokens, fragment.length <= 16_384 else { return }
        let length = max(0, fragment.length - 1)
        guard length > 0 else { return }
        let body = fragment.string as NSString
        var depth = state.commentDepth
        var cursor = 0
        if depth > 0, let blockComment {
            cursor = consumeComment(body, to: length, from: 0, delimiter: blockComment, depth: &depth)
            fragment.addAttribute(.foregroundColor, value: colors[Token.comment.rawValue],
                                  range: NSRange(location: 0, length: cursor))
        }
        while cursor < length {
            var consumedBlock = false
            tokens.enumerateMatches(in: fragment.string, options: .withoutAnchoringBounds,
                                   range: NSRange(location: cursor, length: length - cursor)) { match, _, stop in
                guard let match else { return }
                for token in Token.allCases where match.range(at: token.rawValue + 1).location != NSNotFound {
                    var range = match.range
                    if token == .comment, let blockComment, body.substring(with: range) == blockComment.open {
                        depth = 1
                        cursor = consumeComment(body, to: length, from: NSMaxRange(range), delimiter: blockComment, depth: &depth)
                        range.length = cursor - range.location
                        consumedBlock = true
                        stop.pointee = true
                    }
                    fragment.addAttribute(.foregroundColor, value: colors[token.rawValue], range: range)
                    break
                }
            }
            if !consumedBlock { break }
        }
        state.commentDepth = depth
    }

    private func consumeComment(_ body: NSString, to limit: Int, from position: Int,
                                delimiter: (open: String, close: String, nested: Bool),
                                depth: inout Int) -> Int {
        var cursor = position
        while cursor < limit, depth > 0 {
            let search = NSRange(location: cursor, length: limit - cursor)
            let close = body.range(of: delimiter.close, range: search)
            let open = delimiter.nested ? body.range(of: delimiter.open, range: search).location : NSNotFound
            if open < close.location {
                depth += 1
                cursor = open + delimiter.open.utf16.count
            } else if close.location != NSNotFound {
                depth -= 1
                cursor = NSMaxRange(close)
            } else {
                cursor = limit
            }
        }
        return cursor
    }
}

struct HDiffSettingsView: View {
    @Bindable var workspace: Workspace
    @Binding var menuBarAccess: Bool

    var body: some View {
        TabView {
            WorkspacePreferences()
                .tabItem { Label("General", systemImage: "gearshape") }
            Form {
                Section("Comparison") {
                    Toggle("Automatically refresh after external edits", isOn: $workspace.textAppearance.refreshOnChanges)
                    Toggle("Highlight syntax", isOn: $workspace.textAppearance.syntax)
                    Picker("Automatic Syntax Coloring Limit", selection: $workspace.textAppearance.syntaxThreshold) {
                        ForEach(TextAppearance.SyntaxLimit.allCases) { Text($0.title).tag($0) }
                    }.disabled(!workspace.textAppearance.syntax)
                    Picker("Syntax Theme", selection: $workspace.textAppearance.syntaxTheme) {
                        ForEach(TextAppearance.SyntaxTheme.allCases) { Text($0.title).tag($0) }
                    }
                    Toggle("Use syntax theme background in comparisons", isOn: $workspace.textAppearance.tintEditor)
                    Toggle("Tint comparison windows with the syntax theme", isOn: $workspace.textAppearance.tintWindow)
                }
                Section("Text") {
                    Picker("Font", selection: $workspace.textAppearance.font) {
                        ForEach(TextAppearance.Font.allCases) { Text($0.rawValue).tag($0) }
                    }
                    Stepper("Font size \(Int(workspace.textAppearance.fontSize)) pt",
                            value: $workspace.textAppearance.fontSize, in: 9...32)
                    Stepper("Line spacing \(Int(workspace.textAppearance.lineSpacing)) pt",
                            value: $workspace.textAppearance.lineSpacing, in: 0...12)
                    Stepper("Tab width \(workspace.textAppearance.tabWidth)", value: $workspace.textAppearance.tabWidth, in: 2...12)
                }
            }
            .formStyle(.grouped)
            .tabItem { Label("Text", systemImage: "doc.text") }
            ImagePreferences()
                .tabItem { Label("Images", systemImage: "photo") }
            ChangePaletteSettings(palette: $workspace.changePalette)
                .tabItem { Label("Colors", systemImage: "paintpalette") }
            Form {
                Toggle("Show hdiff in the menu bar", isOn: $menuBarAccess)
                CompanionSettings()
                IntegrationSettings()
            }
            .formStyle(.grouped)
            .tabItem { Label("Integration", systemImage: "terminal") }
            ScrollView {
                AboutHDiff()
                    .padding(.horizontal, 24)
                    .padding(.vertical, 14)
                    .frame(maxWidth: .infinity)
            }
            .tabItem { Label("About", systemImage: "info.circle") }
        }
        .frame(width: 525, height: 395)
        .onChange(of: workspace.textAppearance) { _, appearance in appearance.save() }
    }
}

private struct IntegrationSettings: View {
    private var command: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/hdelta")
    }

    var body: some View {
        Section("Command Line Tool") {
            Text(command.path).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
            Button("Copy Command Path") { copy(command.path) }
            Button("Copy Git Configuration") {
                let escaped = "'" + command.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
                copy("""
                    git config difftool.hdiff.cmd '\(escapedForSingleQuotes(escaped + " --git-difftool --no-stdin --relative-path \"$MERGED\" -- \"$LOCAL\" \"$REMOTE\""))'
                    git config mergetool.hdiff.cmd '\(escapedForSingleQuotes(escaped + " --merge --base \"$BASE\" --output \"$MERGED\" \"$LOCAL\" \"$REMOTE\""))'
                    git config mergetool.hdiff.trustExitCode true
                    """)
            }
            Button("Copy Mercurial Configuration") {
                copy("""
                    [merge-tools]
                    hdiff.executable = \(command.path)
                    hdiff.args = --merge --base $base --output $output -- $local $other
                    hdiff.gui = true
                    hdiff.binary = true
                    """)
            }
        }
    }

    private func escapedForSingleQuotes(_ value: String) -> String {
        value.replacingOccurrences(of: "'", with: "'\\''")
    }

    private func copy(_ value: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
    }
}
