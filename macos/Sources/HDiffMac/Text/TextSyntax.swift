import AppKit
import SwiftUI

struct TextSyntaxRun: Decodable, Sendable {
    let start: Int
    let length: Int
    let rgb: UInt32

    var color: NSColor { NSColor(srgbHex: rgb) }
}

struct TextSyntaxColoring: Decodable, Sendable {
    struct Side: Decodable, Sendable {
        let language: String
        let lines: [[TextSyntaxRun]]
    }

    let sides: [Side?]
    let background: UInt32?
    let foreground: UInt32?

    func runs(side: Int, line: Int) -> [TextSyntaxRun]? {
        guard sides.indices.contains(side), let rows = sides[side]?.lines, rows.indices.contains(line - 1)
        else { return nil }
        return rows[line - 1]
    }

    struct Input: Encodable {
        let name: String
        let text: String
    }

    static func request(rows: [DiffRow], names: [String], language: String?, theme: String) async throws -> Self {
        let inputs = await Task.detached(priority: .utility) {
            var left = ""
            var right = ""
            for row in rows {
                if let line = row.left {
                    left.append(line.text)
                    if !line.text.hasSuffix("\n") { left.append("\n") }
                }
                if let line = row.right {
                    right.append(line.text)
                    if !line.text.hasSuffix("\n") { right.append("\n") }
                }
            }
            return [Input(name: names[0], text: left), Input(name: names[1], text: right)]
        }.value
        try Task.checkCancellation()
        var fields: [String: Any] = ["inputs": try Core.encoded(inputs), "theme": theme]
        if let language { fields["language"] = language }
        return try await Core.request("highlight_syntax", fields)
    }
}

struct TextSyntaxJob: Hashable {
    let revision: UUID
    let theme: String
    let language: String?
    let choices: [Int: MergeChoice]
}

struct TextSyntaxPresentation {
    let id = UUID()
    let coloring: TextSyntaxColoring
}

struct TextSyntaxCatalog: Decodable, Sendable {
    let languages: [String]
}

struct SyntaxColoringChoices: View {
    @Bindable var tab: WorkspaceTab
    let languages: [String]

    var body: some View {
        Picker("Syntax Coloring", selection: $tab.syntaxLanguage) {
            Text("Automatic").tag(String?.none)
            Text("None").tag(String?.some(""))
            if !languages.isEmpty {
                Divider()
                ForEach(languages, id: \.self) { name in Text(name).tag(Optional(name)) }
            }
        }
    }
}
