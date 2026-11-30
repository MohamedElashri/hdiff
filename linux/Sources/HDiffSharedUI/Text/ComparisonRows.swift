import Foundation

import SwiftCrossUI

enum TextLayout: String, CaseIterable, Codable, Sendable {
    case blocks = "Blocks"
    case fluid = "Fluid"
    case unified = "Unified"

    var icon: ChromeIcon {
        switch self {
        case .blocks: return .blocks
        case .fluid: return .fluid
        case .unified: return .unified
        }
    }
}

struct DisplayRow: Identifiable {
    let range: Range<Int>
    var omitted = false
    var id: Int { range.lowerBound }
}

enum SearchScope: String, CaseIterable, Sendable {
    case both = "Both", a = "A", b = "B"

    func includes(_ side: Int) -> Bool { self == .both || (side == 0 ? self == .a : self == .b) }
}

enum WhitespaceVisibility: String, CaseIterable, Codable {
    case hidden = "Hide Invisible Characters", changes = "Show in Changes", all = "Show Everywhere"
}

struct DiffPresentation {
    var layout = TextLayout.blocks
    var canvasWidth = 880.0
    var leftWidth = 428.0
    var centerWidth = 24.0
    var palette = ComparisonPalette()
    var lineNumbers = true
    var change: Int?
    var query = ""
    var searchScope = SearchScope.both
    var coloring: TextSyntaxColoring?
    var appearance = TextAppearance()
    var numberWidth = 25.0
    var whitespace = WhitespaceVisibility.hidden
    var rightWidth: Double { canvasWidth - leftWidth - centerWidth }
}

private struct DiffPresentationKey: EnvironmentKey {
    static let defaultValue = DiffPresentation()
}

extension EnvironmentValues {
    var diffPresentation: DiffPresentation {
        get { self[DiffPresentationKey.self] }
        set { self[DiffPresentationKey.self] = newValue }
    }
}

struct ComparisonRow: View {
    let item: DisplayRow
    let rows: [DiffDocument.Row]
    @Environment(\.diffPresentation) private var presentation

    private var palette: ComparisonPalette { presentation.palette }
    private var group: ArraySlice<DiffDocument.Row> { rows[item.range] }
    private var first: DiffDocument.Row { rows[item.range.lowerBound] }
    private var selected: Bool { first.change != nil && first.change == presentation.change }
    private var gutterWidth: Double { presentation.lineNumbers ? presentation.numberWidth + 16 : 11 }
    private var rowHeight: Double { max(15, ceil(Double(presentation.appearance.fontSize) * 1.25) + Double(presentation.appearance.lineSpacing)) }

    var body: some View {
        if item.omitted {
            if presentation.layout == .unified {
                omission.frame(width: presentation.canvasWidth, alignment: .leading)
            } else {
                HStack(spacing: 0) {
                    omission.frame(width: presentation.leftWidth, alignment: .leading)
                    Spacer(minLength: 0).frame(width: presentation.centerWidth)
                    omission.frame(width: presentation.rightWidth, alignment: .leading)
                }
            }
        } else if presentation.layout == .unified {
            if first.kind == .same {
                let side = presentation.searchScope == .b && !presentation.query.isEmpty ? 1 : 0
                line(side == 0 ? first.left : first.right, side: side, kind: .same, width: presentation.canvasWidth)
            } else {
                VStack(spacing: 0) {
                    let left = group.compactMap(\.left)
                    let right = group.compactMap(\.right)
                    ForEach(left, id: \.index) { line($0, side: 0, kind: .removed, width: presentation.canvasWidth) }
                    ForEach(right, id: \.index) { line($0, side: 1, kind: .added, width: presentation.canvasWidth) }
                }
            }
        } else {
            splitRow
        }
    }

    private var omission: some View {
        HStack(spacing: 0) {
            Spacer(minLength: 0).frame(width: gutterWidth)
            Text("…   \(item.range.count) unchanged lines")
                .font(.system(size: Double(presentation.appearance.fontSize), design: .monospaced))
                .foregroundColor(palette.muted)
                .padding(.leading, 7)
                .frame(maxWidth: .infinity, minHeight: rowHeight, alignment: .leading)
                .background(palette.omitted)
        }
    }

    private var splitRow: some View {
        let leftWidth = presentation.leftWidth
        let rightWidth = presentation.rightWidth
        let left = group.compactMap(\.left)
        let right = group.compactMap(\.right)
        let fluid = presentation.layout == .fluid && first.kind != .same
        return HStack(alignment: .top, spacing: 0) {
            if fluid {
                VStack(spacing: 0) {
                    ForEach(left, id: \.index) { line($0, side: 0, kind: first.kind, width: leftWidth) }
                }.frame(width: leftWidth, alignment: .topLeading)
            } else {
                line(first.left, side: 0, kind: first.kind, width: leftWidth)
            }
            Spacer(minLength: 0).frame(width: presentation.centerWidth)
            if fluid {
                VStack(spacing: 0) {
                    ForEach(right, id: \.index) { line($0, side: 1, kind: first.kind, width: rightWidth) }
                }.frame(width: rightWidth, alignment: .topLeading)
            } else {
                line(first.right, side: 1, kind: first.kind, width: rightWidth)
            }
        }
        .background {
            HStack(spacing: 0) {
                paneColor(left.isEmpty, width: leftWidth)
                connector(leftCount: left.count, rightCount: right.count)
                paneColor(right.isEmpty, width: rightWidth)
            }
        }
    }

    private func paneColor(_ missing: Bool, width: Double) -> some View {
        HStack(spacing: 0) {
            (missing ? palette.codeCanvas : palette.gutter(first.kind)).frame(width: gutterWidth)
            (missing && first.kind != .same ? palette.omitted : palette.fill(first.kind, selected: selected))
                .frame(width: max(0, width - gutterWidth))
        }
    }

    private func connector(leftCount: Int, rightCount: Int) -> some View {
        let width = presentation.centerWidth
        let visible = first.change != nil && (item.range.lowerBound == 0 ||
            rows[item.range.lowerBound - 1].change != first.change)
        return HStack(spacing: 0) {
            palette.rule.frame(width: 1)
            palette.center.overlay {
                if visible {
                    ChangeConnector(leftCount: leftCount, rightCount: rightCount)
                        .chromeStroke(palette.accent(for: first.kind), width: selected ? 1.6 : 1)
                }
            }
            .frame(width: width - 2)
            palette.rule.frame(width: 1)
        }
    }

    private func line(_ line: DiffDocument.Row.Line?, side: Int, kind: DiffDocument.Row.Kind, width: Double) -> some View {
        let text = line?.displayText ?? ""
        let matches = presentation.searchScope.includes(side) ? searchRanges(in: text) : []
        let foregrounds = line.flatMap { presentation.coloring?.foregrounds(side: side, line: $0, text: text) } ?? []
        let invisible = presentation.whitespace == .all || (presentation.whitespace == .changes && kind != .same)
        return HStack(alignment: .top, spacing: 0) {
            HStack(spacing: 1) {
                Text(line == nil ? "" : marker(kind))
                    .untruncatedLabel()
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundColor(kind == .same ? palette.muted : .white)
                    .frame(width: 10, height: rowHeight)
                if presentation.lineNumbers {
                    Text(line.map { String($0.index + 1) } ?? "")
                        .untruncatedLabel()
                        .font(.system(size: Double(presentation.appearance.fontSize - 1), design: .monospaced))
                        .foregroundColor(palette.muted)
                        .frame(width: presentation.numberWidth, height: rowHeight, alignment: .trailing)
                }
            }
            .frame(width: gutterWidth, alignment: .leading)
            DiffText(text: text, ranges: line?.emphasis ?? [], tint: palette.emphasis(kind),
                     foregrounds: foregrounds, searchMatches: matches, searchTint: palette.dark ? 0x77602d : 0xffe28a,
                     showWhitespace: invisible, showLineEnding: invisible && line?.hasLineEnding == true)
                .foregroundColor(palette.codeText)
                .padding(.leading, 7)
                .padding(.trailing, 5)
                .padding(.top, presentation.appearance.lineSpacing / 2)
                .padding(.bottom, (presentation.appearance.lineSpacing + 1) / 2)
                .frame(minWidth: 0, maxWidth: .infinity, minHeight: rowHeight, alignment: .topLeading)
        }
        .frame(width: width, alignment: .topLeading)
        .background {
            if presentation.layout == .unified || presentation.layout == .fluid {
                HStack(spacing: 0) {
                    palette.gutter(kind).frame(width: gutterWidth)
                    palette.fill(kind, selected: selected)
                }
            }
        }
    }

    private func marker(_ kind: DiffDocument.Row.Kind) -> String {
        switch kind {
        case .same: return ""
        case .modified: return "~"
        case .added: return "+"
        case .removed: return "−"
        }
    }

    private func searchRanges(in text: String) -> [DiffDocument.ByteRange] {
        guard !presentation.query.isEmpty else { return [] }
        var matches: [DiffDocument.ByteRange] = []
        var start = text.startIndex
        while start < text.endIndex,
              let found = text.range(of: presentation.query, options: .caseInsensitive, range: start..<text.endIndex),
              !found.isEmpty {
            matches.append(.init(start: text[..<found.lowerBound].utf8.count, end: text[..<found.upperBound].utf8.count))
            start = found.upperBound
        }
        return matches
    }
}

private struct ChangeConnector: Shape {
    let leftCount: Int
    let rightCount: Int

    private func heights(_ height: Double) -> (Double, Double) {
        let maxCount = Double(max(1, leftCount, rightCount))
        let factor = height / maxCount / 2
        return (max(1, Double(leftCount)) * factor, max(1, Double(rightCount)) * factor)
    }

    func path(in rect: Path.Rect) -> Path {
        let (left, right) = heights(rect.height)
        return Path().move(to: .init(rect.x, rect.y + left))
            .addCubicCurve(control1: .init(rect.center.x, rect.y + left),
                           control2: .init(rect.center.x, rect.y + right),
                           to: .init(rect.maxX, rect.y + right))
    }
}
