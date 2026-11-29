import Foundation
import SwiftCrossUI

enum SyntaxChoice: Codable, Equatable, Sendable {
    case automatic, none, language(String)

    var language: String? {
        if case let .language(name) = self { return name }
        return nil
    }
}

struct TextSyntaxJob: Equatable, Sendable {
    let revision: UUID
    let theme: String
    let language: String?
}

struct TextSyntaxColoring: Decodable, Sendable {
    struct Run: Decodable, Sendable {
        let start: Int
        let length: Int
        let rgb: UInt32
    }

    struct Side: Decodable, Sendable {
        let lines: [[Run]]
    }

    struct Foreground: Equatable, Sendable {
        let range: DiffDocument.ByteRange
        let rgb: UInt32
    }

    private struct Input: Encodable {
        let name: String
        var text = ""
    }

    struct Catalog: Decodable, Sendable {
        let languages: [String]

        static func load() throws -> [String] {
            let catalog: Self = try Core.call("syntax_catalog", [:])
            return Set(catalog.languages + FallbackSyntax.allCases.map(\.rawValue)).sorted {
                $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
            }
        }
    }

    var sides: [Side?]
    let tokens: [UInt32]?

    static func load(_ document: DiffDocument, job: TextSyntaxJob) throws -> Self {
        var texts = ["", ""]
        for row in document.rows {
            if let line = row.left { texts[0].append(line.text) }
            if let line = row.right { texts[1].append(line.text) }
        }
        return try load(names: document.names, texts: texts, theme: job.theme, language: job.language)
    }

    static func load(names: [String], texts: [String], theme: String, language: String? = nil) throws -> Self {
        let inputs = zip(names, texts).map { Input(name: $0, text: $1) }
        let fallbacks = inputs.map { FallbackSyntax.select(language: language, name: $0.name) }
        var request: [String: any Encodable] = ["inputs": inputs, "theme": theme]
        if let language = language { request["language"] = language }

        var result: Self = try Core.call("highlight_syntax", request)
        for (side, fallback) in fallbacks.enumerated() {
            guard let fallback else { continue }
            let lines = inputs[side].text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
            let colors = result.tokens.flatMap { $0.count >= 4 ? $0 : nil } ?? FallbackSyntax.defaultColors(theme: theme)
            result.sides[side] = Side(lines: try fallback.highlight(lines, colors: colors))
        }
        return result
    }

    func foregrounds(side: Int, line: DiffDocument.Row.Line, text: String) -> [Foreground] {
        foregrounds(side: side, index: line.index, text: text)
    }

    func foregrounds(side: Int, index: Int, text: String) -> [Foreground] {
        guard sides.indices.contains(side), let lines = sides[side]?.lines, lines.indices.contains(index) else { return [] }
        let utf16 = text.utf16
        let count = utf16.count
        let utf8 = text.utf8
        return lines[index].compactMap { run in
            guard run.start >= 0, run.start < count, run.length > 0 else { return nil }
            let first = utf16.index(utf16.startIndex, offsetBy: run.start)
            let last = utf16.index(first, offsetBy: min(run.length, count - run.start))
            guard let start = first.samePosition(in: utf8), let end = last.samePosition(in: utf8) else { return nil }
            return Foreground(range: .init(start: utf8.distance(from: utf8.startIndex, to: start),
                                            end: utf8.distance(from: utf8.startIndex, to: end)), rgb: run.rgb)
        }
    }
}

private enum FallbackSyntax: String, CaseIterable {
    case swift = "Swift", kotlin = "Kotlin", typeScript = "TypeScript"

    static func select(language: String?, name: String) -> Self? {
        if let language { return Self(rawValue: language) }
        let path = name.components(separatedBy: " @ ")[0]
        switch URL(fileURLWithPath: path).pathExtension.lowercased() {
        case "swift": return .swift
        case "kt", "kts": return .kotlin
        case "ts", "tsx", "mts", "cts": return .typeScript
        default: return nil
        }
    }

    static func defaultColors(theme: String) -> [UInt32] {
        let dark = theme.contains("dark") || theme.hasSuffix("Dark")
        return dark ? [0xa6e3a1, 0xa6adc8, 0xcba6f7, 0xfab387] : [0x32662c, 0x606378, 0x723aaf, 0x9b4e24]
    }

    private var keywords: String {
        switch self {
        case .swift:
            return "actor any as async await break case catch class continue defer deinit do else enum extension fallthrough false final for func guard if import init in internal let nil nonisolated open override private protocol public repeat rethrows return self some static struct super switch throws true try typealias var where while"
        case .kotlin:
            return "actual as break by catch class const constructor continue data do else enum expect false for fun if import in init interface internal is lateinit null object open override package private protected public return sealed super suspend this throw true try typealias val var when while"
        case .typeScript:
            return "abstract any as async await boolean break case catch class const continue declare default delete do else enum export extends false finally for from function if implements import in infer instanceof interface keyof let namespace new null number of private protected public readonly return satisfies static string super switch this throw true try type typeof undefined unknown var void while yield"
        }
    }

    func highlight(_ lines: [String], colors: [UInt32]) throws -> [[TextSyntaxColoring.Run]] {
        let words = keywords.split(separator: " ").joined(separator: "|")
        let quote = #"(?:"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|`(?:\\.|[^`\\])*`)"#
        let pattern = "(\(quote))|(//.*$|/\\*)|(\\b(?:\(words))\\b)|(\\b(?:0x[\\da-fA-F]+|\\d+(?:\\.\\d+)?)\\b)"
        let expression = try NSRegularExpression(pattern: pattern)
        var commentDepth = 0
        return lines.map { line in
            let text = line as NSString
            guard text.length <= 16_384 else { return [] }
            var runs: [TextSyntaxColoring.Run] = []
            var position = 0
            while position < text.length {
                if commentDepth > 0 {
                    let end = commentEnd(in: text, from: position, depth: &commentDepth)
                    runs.append(.init(start: position, length: end - position, rgb: colors[1]))
                    position = end
                    continue
                }
                let range = NSRange(location: position, length: text.length - position)
                guard let match = expression.firstMatch(in: line, options: .withoutAnchoringBounds, range: range),
                      let token = (0..<4).first(where: { match.range(at: $0 + 1).location != NSNotFound }) else { break }
                let start = match.range.location
                position = NSMaxRange(match.range)
                if token == 1, text.substring(with: match.range) == "/*" {
                    commentDepth = 1
                    position = commentEnd(in: text, from: position, depth: &commentDepth)
                }
                runs.append(.init(start: start, length: position - start, rgb: colors[token]))
            }
            return runs
        }
    }

    private func commentEnd(in text: NSString, from offset: Int, depth: inout Int) -> Int {
        var cursor = offset
        while cursor < text.length, depth > 0 {
            let range = NSRange(location: cursor, length: text.length - cursor)
            let close = text.range(of: "*/", range: range)
            let open = self == .typeScript ? NSRange(location: NSNotFound, length: 0) : text.range(of: "/*", range: range)
            if open.location < close.location {
                depth += 1
                cursor = NSMaxRange(open)
            } else if close.location != NSNotFound {
                depth -= 1
                cursor = NSMaxRange(close)
            } else {
                return text.length
            }
        }
        return cursor
    }
}

struct SyntaxMenu: View {
    let choice: SyntaxChoice
    let languages: [String]
    let paused: Bool
    let palette: ComparisonPalette
    let select: @MainActor @Sendable (SyntaxChoice) -> Void
    @State private var search = ""

    var body: some View {
        let matches = search.isEmpty ? languages : languages.filter { $0.localizedCaseInsensitiveContains(search) }
        VStack(alignment: .leading, spacing: 3) {
            option("Automatic", value: .automatic)
            option("None", value: .none)
            if paused {
                Text("Automatic coloring paused for large files").font(.system(size: 11))
                    .foregroundColor(palette.muted).padding(5)
            }
            palette.rule.frame(height: 1)
            TextField("Filter languages", text: $search).frame(width: 237)
            if matches.isEmpty {
                Text(languages.isEmpty ? "Loading languages…" : "No matching languages").padding(6)
            } else {
                ScrollView(.vertical) {
                    VStack(spacing: 1) {
                        ForEach(matches, id: \.self) { name in
                            option(name, value: .language(name))
                        }
                    }
                }
                .frame(width: 237, height: Double(min(7, matches.count)) * 25)
            }
        }
        .padding(7)
        .frame(width: 253)
        .background {
            RoundedRectangle(cornerRadius: 7).fill(palette.canvas).overlay {
                RoundedRectangle(cornerRadius: 7).chromeStroke(palette.rule)
            }
        }
    }

    private func option(_ title: String, value: SyntaxChoice) -> some View {
        Button { select(value) } label: {
            HStack(spacing: 7) {
                ChromeIcon.check.outline(palette.accent).opacity(choice == value ? 1 : 0)
                Text(title).untruncatedLabel().font(.system(size: 12))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 5)
            .frame(width: 224, height: 24, alignment: .leading)
            .background(choice == value ? palette.selectedList : palette.canvas)
        }
        .buttonStyle(.plain)
    }
}
