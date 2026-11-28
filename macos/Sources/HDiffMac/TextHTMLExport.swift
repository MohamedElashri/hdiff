import Foundation

struct TextHTMLExport: Sendable {
    let title: String
    let names: [String]
    let rows: [DiffRow]
    let numbers: Bool
    let wrap: Bool

    @MainActor
    init?(tab: WorkspaceTab) {
        guard let comparison = tab.comparison, let rows = comparison.rows,
              comparison.kind == .text, comparison.names.count == 2 else { return nil }
        title = tab.title
        names = comparison.names
        self.rows = NativeDiffView.previewing(rows, edits: tab.textChoices)
        numbers = tab.numbers
        wrap = tab.wrap
    }

    func document() -> Data {
        let heading = names.enumerated().map { side, name in
            "<th colspan=\"2\" scope=\"colgroup\">\(side == 0 ? "A" : "B") · \(Self.escape(name))</th>"
        }.joined()
        var html = """
        <!DOCTYPE html>
        <html lang="en">
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>\(Self.escape(title))</title>
        <style>
        :root { color-scheme:light dark; --bg:#fff; --ink:#202027; --secondary:#656472; --rule:#dddbe5;
                --change:#ece4f9; --insert:#e3f3ec; --delete:#f9e7e9; --word:#d9c5f2; }
        @media (prefers-color-scheme:dark) {
          :root { --bg:#1f1e25; --ink:#edeaf1; --secondary:#aca7b5; --rule:#484551;
                  --change:#392c50; --insert:#213c31; --delete:#462c33; --word:#60468a; }
        }
        * { box-sizing:border-box; }
        body { margin:0; background:var(--bg); color:var(--ink); font:15px system-ui,sans-serif; }
        h1 { font-size:1.15rem; margin:1rem; overflow-wrap:anywhere; }
        main { overflow:auto; }
        table { border-collapse:collapse; table-layout:fixed; width:100%; min-width:34rem; }
        th { text-align:left; padding:.55rem; border-block:1px solid var(--rule); overflow-wrap:anywhere; }
        th + th, td:nth-child(3) { border-left:1px solid var(--rule); }
        td { vertical-align:top; padding:.12em .5em; font:13px/1.5 ui-monospace,monospace; }
        td.num { color:var(--secondary); text-align:right; user-select:none; }
        td.src { white-space:\(wrap ? "pre-wrap" : "pre"); \(wrap ? "overflow-wrap:anywhere;" : "overflow:auto;") }
        td.add { background:var(--insert); }
        td.remove { background:var(--delete); }
        td.change { background:var(--change); }
        mark { background:var(--word); color:inherit; }
        </style>
        <h1>\(Self.escape(title))</h1>
        <main><table>
        <colgroup><col style="width:\(numbers ? "3.5em" : "0")"><col></colgroup>
        <colgroup><col style="width:\(numbers ? "3.5em" : "0")"><col></colgroup>
        <thead><tr>\(heading)</tr></thead><tbody>
        """
        for row in rows {
            html += "<tr>" + cells(row.left, kind: row.kind) + cells(row.right, kind: row.kind) + "</tr>\n"
        }
        html += "</tbody></table></main></html>\n"
        return Data(html.utf8)
    }

    private func cells(_ line: DiffLine?, kind: ChangeKind) -> String {
        let kindClass: String
        switch (line != nil, kind) {
        case (true, .modified): kindClass = " change"
        case (true, .removed): kindClass = " remove"
        case (true, .added): kindClass = " add"
        default: kindClass = ""
        }
        let number = numbers ? line.map { String($0.index + 1) } ?? "" : ""
        let content = line.map(Self.highlighted) ?? ""
        let numberCell = numbers ? "<td class=\"num\(kindClass)\">\(number)</td>" : "<td style=\"padding:0\"></td>"
        return numberCell + "<td class=\"src\(kindClass)\">\(content)</td>"
    }

    private static func highlighted(_ line: DiffLine) -> String {
        var text = line.text
        if text.last?.isNewline == true { text.removeLast() }
        guard !line.emphasis.isEmpty else { return escape(text) }
        let bytes = text.utf8
        var html = ""
        var position = bytes.startIndex
        for range in line.emphasis {
            guard range.start >= 0, range.end > range.start,
                  let start = bytes.index(bytes.startIndex, offsetBy: range.start, limitedBy: bytes.endIndex),
                  let end = bytes.index(start, offsetBy: range.end - range.start, limitedBy: bytes.endIndex),
                  position <= start, let emphasis = String(bytes: bytes[start..<end], encoding: .utf8) else { continue }
            html += escape(String(decoding: bytes[position..<start], as: UTF8.self))
            html += "<mark>" + escape(emphasis) + "</mark>"
            position = end
        }
        return html + escape(String(decoding: bytes[position...], as: UTF8.self))
    }

    private static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
}
