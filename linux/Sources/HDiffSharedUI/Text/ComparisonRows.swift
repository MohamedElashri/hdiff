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

struct DisplayRow {
    let range: Range<Int>
    var omitted = false
}

enum SearchScope: String, CaseIterable, Sendable {
    case both = "Both", a = "A", b = "B"

    func includes(_ side: Int) -> Bool { self == .both || (side == 0 ? self == .a : self == .b) }
}

enum WhitespaceVisibility: String, CaseIterable, Codable {
    case hidden = "Hide Invisible Characters", changes = "Show in Changes", all = "Show Everywhere"
}

struct DiffPresentation {
    let canvasWidth: Double
    let leftWidth: Double
    let centerWidth: Double
    let palette: ComparisonPalette
    let lineNumbers: Bool
    let query: String
    let searchScope: SearchScope
    let coloring: TextSyntaxColoring?
    let whitespace: WhitespaceVisibility
    var rightWidth: Double { canvasWidth - leftWidth - centerWidth }
}
