import CGtk
import Foundation
import Glibc
import HDiffGtkSnapshot
import SwiftCrossUI

enum ReportPaper: String, CaseIterable, CustomStringConvertible {
    case letter = "US Letter", a4 = "A4", legal = "US Legal"
    var description: String { rawValue }
    var gtkName: String {
        switch self {
        case .letter: "na_letter"
        case .a4: "iso_a4"
        case .legal: "na_legal"
        }
    }
}

enum ReportFontSize: Int, CaseIterable, CustomStringConvertible {
    case seven = 7, eight, nine, ten, eleven, twelve, thirteen, fourteen
    var description: String { "\(rawValue) pt" }
}

struct TextReport {
    let names: [String]
    let rows: [DiffDocument.Row]
    var numbers: Bool
    var wrap: Bool
    var paper: ReportPaper
    var landscape: Bool
    var fontSize: ReportFontSize

    func html() -> Data {
        let title = Self.escape(names.joined(separator: " | "))
        var result = """
        <!doctype html>
        <html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width">
        <title>\(title)</title>
        <style>
        body{margin:1rem;font-family:system-ui,sans-serif;color:#222;background:#fff}
        h1{font-size:1.15rem;overflow-wrap:anywhere}
        table{width:100%;border-collapse:collapse;table-layout:fixed}
        th,td{padding:.2rem .45rem;border:1px solid #ddd;vertical-align:top}
        th{text-align:left;overflow-wrap:anywhere}
        td{font:0.85rem monospace;white-space:\(wrap ? "pre-wrap;overflow-wrap:anywhere" : "pre;overflow:auto")}
        .number{width:4rem;text-align:right;color:#626369}
        .modified{background:#e1eefc}.removed{background:#f7cfcc}.added{background:#c5e7cd}
        mark{color:inherit;background:#ffe58d}
        @media print{thead{display:table-header-group}tr{break-inside:avoid}body{margin:0}}
        </style><main><h1>\(title)</h1><table><thead><tr>
        """
        for name in names { result += "<th colspan=\"\(numbers ? 2 : 1)\" scope=\"colgroup\">\(Self.escape(name))</th>" }
        result += "</tr></thead><tbody>\n"
        for row in rows {
            result += "<tr class=\"\(row.kind.rawValue.lowercased())\">\(cells(row.left))\(cells(row.right))</tr>\n"
        }
        result += "</tbody></table></main></html>"
        return Data(result.utf8)
    }

    @MainActor
    func printOrExport(_ url: URL?, parent: UnsafeMutableRawPointer?) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let path = folder.appendingPathComponent("comparison.pdf")
        if url != nil {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
        }
        defer { if url != nil { try? FileManager.default.removeItem(at: folder) } }
        var strings: [UnsafeMutablePointer<CChar>] = []
        defer { for string in strings { free(string) } }
        func cString(_ text: String) throws -> UnsafePointer<CChar> {
            guard let pointer = strdup(text) else { throw POSIXError(.ENOMEM) }
            strings.append(pointer)
            return UnsafePointer(pointer)
        }
        let left = try cString(names[0])
        let right = try cString(names[1])
        let destination = try url.map { _ in try cString(path.path) }
        let paperName = try cString(paper.gtkName)
        var spans: [HDiffReportSpan] = []
        func appendHighlights(_ line: DiffDocument.Row.Line?) -> (Int32, Int32) {
            let start = spans.count
            if let line {
                let length = line.displayText.utf8.count
                for span in line.emphasis where span.start >= 0 && span.end > span.start && span.end <= length {
                    spans.append(HDiffReportSpan(start: Int32(clamping: span.start), end: Int32(clamping: span.end)))
                }
            }
            return (Int32(clamping: start), Int32(clamping: spans.count - start))
        }
        let nativeRows = try rows.map { row in
            let kind: Int32 = switch row.kind {
            case .same: 0
            case .modified: 1
            case .removed: 2
            case .added: 3
            }
            let leftHighlight = appendHighlights(row.left)
            let rightHighlight = appendHighlights(row.right)
            return HDiffReportRow(left: try cString(row.left?.displayText ?? ""), right: try cString(row.right?.displayText ?? ""),
                left_number: Int32(clamping: (row.left?.index ?? -1) + 1),
                right_number: Int32(clamping: (row.right?.index ?? -1) + 1), kind: kind,
                left_offset: leftHighlight.0, left_count: leftHighlight.1,
                right_offset: rightHighlight.0, right_count: rightHighlight.1)
        }
        let error = nativeRows.withUnsafeBufferPointer { rows in
            spans.withUnsafeBufferPointer { highlights in
                hdiff_text_report(destination, parent, left, right, rows.baseAddress, rows.count, highlights.baseAddress,
                                  numbers ? 1 : 0, wrap ? 1 : 0, paperName, landscape ? 1 : 0, Int32(fontSize.rawValue))
            }
        }
        if let error {
            defer { g_free(error) }
            throw Core.Failure(message: String(cString: error))
        }
        if let url { try Data(contentsOf: path, options: .mappedIfSafe).write(to: url, options: .atomic) }
    }

    private func cells(_ line: DiffDocument.Row.Line?) -> String {
        var output = numbers ? "<td class=\"number\">\(line.map { String($0.index + 1) } ?? "")</td>" : ""
        output += "<td>"
        if let line {
            let bytes = Array(line.displayText.utf8)
            var start = 0
            for span in line.emphasis where span.start >= start && span.end <= bytes.count && span.end > span.start {
                output += Self.escape(String(decoding: bytes[start..<span.start], as: UTF8.self))
                output += "<mark>\(Self.escape(String(decoding: bytes[span.start..<span.end], as: UTF8.self)))</mark>"
                start = span.end
            }
            output += Self.escape(String(decoding: bytes[start...], as: UTF8.self))
        }
        return output + "</td>"
    }

    private static func escape(_ value: String) -> String {
        value.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}

@MainActor
final class ReportWindow: ObservableObject {
    var pointer: UnsafeMutableRawPointer?
}
