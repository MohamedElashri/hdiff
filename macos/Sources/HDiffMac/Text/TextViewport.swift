import AppKit

struct TextRowWrap {
    var breaks: [Int] = []
    var lineCount: Int { breaks.count + 1 }
}

// Count UTF-8 bytes conservatively for fallback glyphs and allow a full tab stop per tab.
func estimatedTextColumns(_ text: String, tabWidth: Int) -> Int {
    let tabSize = max(1, tabWidth)
    return text.utf8.reduce(0) { $0 + ($1 == 9 ? tabSize : 1) }
}

/// Positions hard rows independently of TextKit's estimates for offscreen paragraphs.
struct TextViewportGeometry {
    let lineHeight: CGFloat
    let count: Int
    private let starts: [CGFloat]?
    private let wraps: [Int: [Int]]

    init(lineHeight: CGFloat, count: Int) {
        self.lineHeight = lineHeight
        self.count = count
        starts = nil
        wraps = [:]
    }

    init(lineHeight: CGFloat, rows: [TextRowWrap], alignedHeights: [Int]? = nil) {
        self.lineHeight = lineHeight
        count = rows.count
        var starts: [CGFloat] = [0]
        starts.reserveCapacity(count + 1)
        var wraps: [Int: [Int]] = [:]
        for (index, row) in rows.enumerated() {
            starts.append(starts[index] + CGFloat(alignedHeights?[index] ?? row.lineCount) * lineHeight)
            if !row.breaks.isEmpty { wraps[index] = row.breaks }
        }
        self.starts = starts
        self.wraps = wraps
    }

    var height: CGFloat { position(count) }

    func position(_ row: Int) -> CGFloat { starts?[row] ?? CGFloat(row) * lineHeight }

    func fragmentPosition(row: Int, character: Int) -> CGFloat {
        let breaks = wraps[row] ?? []
        let continuation = firstIndex(count: breaks.count) { breaks[$0] > character }
        return position(row) + CGFloat(continuation) * lineHeight
    }

    func visibleRows(_ lower: CGFloat, _ upper: CGFloat) -> Range<Int> {
        guard upper > 0, upper > lower, lower < height else { return 0..<0 }
        let first = firstIndex(count: count) { position($0 + 1) > lower }
        let end = firstIndex(count: count) { position($0) >= upper }
        return first..<max(first, end)
    }
}

@MainActor
final class TextWrapMeasurer {
    private struct Key: Hashable {
        let text: String
        let width: CGFloat
    }

    private let storage = NSTextStorage()
    private let manager = NSLayoutManager()
    private let container = NSTextContainer(size: .zero)
    private let attributes: [NSAttributedString.Key: Any]
    private let cell: CGFloat
    private var cache: [Key: TextRowWrap] = [:]

    init(appearance: TextAppearance) {
        let font = appearance.nsFont
        attributes = [.font: font, .paragraphStyle: appearance.paragraph]
        cell = ("W" as NSString).size(withAttributes: [.font: font]).width
        manager.usesFontLeading = false
        manager.backgroundLayoutEnabled = false
        container.lineFragmentPadding = 0
        storage.addLayoutManager(manager)
        manager.addTextContainer(container)
    }

    func measure(_ text: String, width: CGFloat) -> TextRowWrap {
        if text.isEmpty || (CGFloat(text.utf8.count) * cell <= width
            && text.utf8.allSatisfy { (32...126).contains($0) }) { return TextRowWrap() }
        let key = Key(text: text, width: width)
        if let known = cache[key] { return known }
        container.containerSize = NSSize(width: width, height: 100_000_000)
        storage.setAttributedString(NSAttributedString(string: text + "\n", attributes: attributes))
        manager.ensureLayout(for: container)
        var result = TextRowWrap()
        // Offsets come from the same AppKit typesetter used by the editor, including tabs and fallback fonts.
        manager.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: manager.numberOfGlyphs)) {
            [manager] _, _, _, glyphs, _ in
            let offset = manager.characterIndexForGlyph(at: glyphs.location)
            if offset > 0 { result.breaks.append(offset) }
        }
        if cache.count < 4_096 { cache[key] = result }
        return result
    }
}

class ViewportTextView: NSTextView, NSLayoutManagerDelegate {
    private(set) var viewportGeometry: TextViewportGeometry?
    private var rowRanges: [NSRange] = []

    func installGeometry(_ geometry: TextViewportGeometry?, ranges: [NSRange] = []) {
        let wasWindowed = viewportGeometry != nil
        viewportGeometry = geometry
        rowRanges = ranges
        guard wasWindowed != (geometry != nil) else { return }
        layoutManager?.delegate = geometry == nil ? nil : self
        layoutManager?.allowsNonContiguousLayout = geometry != nil
        layoutManager?.backgroundLayoutEnabled = geometry == nil
        isVerticallyResizable = geometry == nil
    }

    func row(for character: Int) -> Int? {
        guard character != NSNotFound else { return nil }
        let row = firstIndex(count: rowRanges.count) { NSMaxRange(rowRanges[$0]) > character }
        return rowRanges.indices.contains(row) && NSLocationInRange(character, rowRanges[row]) ? row : nil
    }

    func viewportBounds(for row: Int) -> NSRect? {
        guard let geometry = viewportGeometry, row < geometry.count else { return nil }
        let origin = textContainerOrigin
        let top = geometry.position(row)
        return NSRect(x: origin.x, y: origin.y + top, width: bounds.width,
                      height: geometry.position(row + 1) - top)
    }

    func viewportRows(in rect: NSRect) -> Range<Int>? {
        let origin = textContainerOrigin.y
        return viewportGeometry?.visibleRows(rect.minY - origin, rect.maxY - origin)
    }

    func viewportCharacters(in rect: NSRect) -> NSRange? {
        guard let rows = viewportRows(in: rect), let first = rows.first, let last = rows.last else { return nil }
        return NSUnionRange(rowRanges[first], rowRanges[last])
    }

    func visitVisibleLines<Line>(_ lines: [Line], in rect: NSRect, range: KeyPath<Line, NSRange>,
                                 _ visit: (Line, NSRect) -> Void) {
        if let rows = viewportRows(in: rect) {
            for row in rows {
                if let bounds = viewportBounds(for: row) { visit(lines[row], bounds) }
            }
            return
        }
        guard !lines.isEmpty, let manager = layoutManager, let container = textContainer,
              let storage = textStorage, storage.length > 0 else { return }
        let origin = textContainerOrigin
        let glyphs = manager.glyphRange(forBoundingRect: rect.offsetBy(dx: -origin.x, dy: -origin.y), in: container)
        let characters = manager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        let first = firstIndex(count: lines.count) { NSMaxRange(lines[$0][keyPath: range]) > characters.location }
        for line in lines[first...] {
            let lineRange = line[keyPath: range]
            if lineRange.location > NSMaxRange(characters) { break }
            let glyphRange = manager.glyphRange(forCharacterRange: lineRange, actualCharacterRange: nil)
            guard glyphRange.length > 0, glyphRange.location < manager.numberOfGlyphs else { break }
            let bounds = manager.boundingRect(forGlyphRange: glyphRange, in: container)
                .offsetBy(dx: origin.x, dy: origin.y)
            visit(line, bounds)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        if let range = viewportCharacters(in: dirtyRect) { layoutManager?.ensureLayout(forCharacterRange: range) }
        super.draw(dirtyRect)
    }

    func layoutManager(_ layoutManager: NSLayoutManager, shouldSetLineFragmentRect fragment: UnsafeMutablePointer<NSRect>,
                       lineFragmentUsedRect used: UnsafeMutablePointer<NSRect>, baselineOffset: UnsafeMutablePointer<CGFloat>,
                       in container: NSTextContainer, forGlyphRange glyphs: NSRange) -> Bool {
        guard let geometry = viewportGeometry, glyphs.length > 0 else { return false }
        let character = layoutManager.characterIndexForGlyph(at: glyphs.location)
        guard let row = row(for: character) else { return false }
        let y = geometry.fragmentPosition(row: row, character: character - rowRanges[row].location)
        let displacement = y - fragment.pointee.origin.y
        fragment.pointee.origin.y = y
        used.pointee.origin.y += displacement
        return true
    }
}

// The predicate becomes true at the first matching index and stays true thereafter.
func firstIndex(count: Int, where condition: (Int) -> Bool) -> Int {
    var low = 0
    var high = count
    while low < high {
        let mid = (low + high) / 2
        if condition(mid) { high = mid } else { low = mid + 1 }
    }
    return low
}
