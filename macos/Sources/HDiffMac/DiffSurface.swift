import AppKit
import SwiftUI

enum DiffLayout: String, CaseIterable, Identifiable {
    case blocks = "Blocks", fluid = "Fluid", unified = "Unified"
    var id: Self { self }
    var symbol: String {
        switch self {
        case .blocks: "rectangle.split.2x1"
        case .fluid: "point.bottomleft.forward.to.point.topright.scurvepath"
        case .unified: "list.bullet.rectangle"
        }
    }
}

final class DiffViewportState {
    var origins = [NSPoint.zero, NSPoint.zero]
    var divider: CGFloat = 0.5
    var foldsRevision: UUID?
    var expandedFolds: Set<Int> = []
    var expandedAllFolds = false
}

struct DiffSurface: NSViewRepresentable {
    @Environment(\.comparisonTheme) private var comparisonTheme
    let viewport: DiffViewportState
    let revision: UUID
    let rows: [DiffRow]
    let layout: DiffLayout
    let wrap: Bool
    let numbers: Bool
    let collapse: Bool
    let invisibleCharacters: InvisibleCharacters
    let editLine: (Int, Int) -> Void
    let editableSides: Set<Int>
    let selectedChange: Int
    let jump: Int
    let search: String
    let find: Int
    let searchSide: TextSearchSide
    let findBackward: Bool
    let appearance: TextAppearance
    let languages: [TextLanguage]
    var palette = ChangePalette.classic
    var onNavigate: ((Int) -> Void)? = nil
    var editSelection: ((Int, EditorLocation) -> Void)? = nil
    var stagedEdits: [Int: MergeChoice] = [:]
    var onSelectChange: ((Int) -> Void)? = nil
    var syntax: TextSyntaxPresentation? = nil

    func makeNSView(context: Context) -> NativeDiffView { NativeDiffView(viewport: viewport) }

    func updateNSView(_ view: NativeDiffView, context: Context) {
        view.update(
            revision: revision, rows: rows, mode: layout, wrap: wrap, numbers: numbers,
            collapse: collapse, invisibleCharacters: invisibleCharacters,
            selected: selectedChange, jump: jump, search: search, find: find,
            searchSide: searchSide, findBackward: findBackward, appearance: appearance, languages: languages,
            palette: palette, stagedEdits: stagedEdits, syntax: syntax, theme: comparisonTheme?.colors
        )
        view.configureEditing(editableSides) { side, location in
            if let editSelection { editSelection(side, location) }
            else { editLine(side, location.start.line) }
        }
        view.configureNavigation(onNavigate)
        view.configureChangeSelection(onSelectChange)
    }
}

private enum Tone {
    case removed, added, changed, neutral
    func hue(_ palette: ChangePalette) -> NSColor {
        switch self {
        case .removed: palette.color(.removed)
        case .added: palette.color(.added)
        case .changed: palette.color(.modified)
        case .neutral: .controlAccentColor
        }
    }

    var symbol: String {
        switch self {
        case .removed: "−"
        case .added: "+"
        case .changed: "~"
        case .neutral: ""
        }
    }
}

struct DisplayLine {
    let text: String
    let number: Int?
    fileprivate let tone: Tone?
    let emphasis: [ByteRange]
    let change: Int?
    let side: Int
    let hasLineEnding: Bool
    let row: Int

    fileprivate init(_ line: DiffLine?, tone: Tone?, change: Int?, side: Int, row: Int) {
        if let line {
            var body = line.text
            hasLineEnding = body.last?.isNewline == true
            if hasLineEnding { body.removeLast() }
            text = body
            number = line.index + 1
            emphasis = line.emphasis
        } else {
            hasLineEnding = false
            text = ""
            number = nil
            emphasis = []
        }
        self.tone = tone
        self.change = change
        self.side = side
        self.row = row
    }

    init(folded: Int, row: Int) {
        text = "⋯  \(folded) unchanged lines"
        number = nil
        tone = .neutral
        emphasis = []
        change = nil
        side = 0
        hasLineEnding = false
        self.row = row
    }
}

private struct LineMark {
    let range: NSRange
    let number: Int?
    let tone: Tone?
    let change: Int?
    let side: Int
    let hasLineEnding: Bool
    let row: Int
    let visualIndex: Int
}

private final class DiffTextView: ViewportTextView {
    var marks: [LineMark] = []
    var activeChange = 0
    var invisibleCharacters = InvisibleCharacters.hidden
    var editableSides: Set<Int> = []
    var editLocation: ((Int, EditorLocation) -> Void)?
    var navigate: ((Int) -> Void)?
    var selectChange: ((Int) -> Void)?
    var expandFold: ((Int, Bool) -> Void)?
    var stagedEdits: [Int: MergeChoice] = [:]
    var palette = ChangePalette.classic
    private var clickedLocation: (side: Int, location: EditorLocation)?

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let fold = fold(at: point) {
            expandFold?(fold.row, event.modifierFlags.contains(.option))
            return
        }
        if let index = markIndex(characterIndexForInsertion(at: point)), let change = marks[index].change {
            selectChange?(change)
        }
        super.mouseDown(with: event)
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        visibleMarks(in: visibleRect) { mark, bounds in
            if mark.tone == .neutral {
                addCursorRect(bounds.intersection(visibleRect), cursor: .pointingHand)
            }
        }
    }

    private func fold(at point: NSPoint) -> LineMark? {
        var found: LineMark?
        visibleMarks(in: NSRect(origin: point, size: NSSize(width: 1, height: 1))) { mark, bounds in
            if mark.tone == .neutral && point.y >= bounds.minY && point.y < bounds.maxY { found = mark }
        }
        return found
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event) ?? NSMenu()
        let point = convert(event.locationInWindow, from: nil)
        if let fold = fold(at: point) {
            for (title, all) in [("Expand Unchanged Lines", false), ("Expand All Unchanged Lines", true)] {
                let item = NSMenuItem(title: title, action: #selector(expandClickedFold(_:)), keyEquivalent: "")
                item.target = self
                item.tag = fold.row
                item.representedObject = all
                menu.addItem(item)
            }
            return menu
        }
        let index = characterIndexForInsertion(at: point)
        clickedLocation = editorLocation(at: index)
        if clickedLocation != nil {
            menu.addItem(.separator())
            let item = NSMenuItem(title: "Open in Editor", action: #selector(openClickedLine), keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
        return menu
    }

    @objc private func openClickedLine() {
        if let clickedLocation { editLocation?(clickedLocation.side, clickedLocation.location) }
    }

    @objc private func expandClickedFold(_ item: NSMenuItem) {
        expandFold?(item.tag, item.representedObject as? Bool == true)
    }

    func markIndex(_ location: Int) -> Int? {
        guard location != NSNotFound else { return nil }
        let index = firstIndex(count: marks.count) { NSMaxRange(marks[$0].range) > location }
        return marks.indices.contains(index) && NSLocationInRange(location, marks[index].range) ? index : nil
    }

    private func editorLocation(at index: Int) -> (side: Int, location: EditorLocation)? {
        guard let clicked = markIndex(index), let number = marks[clicked].number,
              editableSides.contains(marks[clicked].side) else { return nil }
        let side = marks[clicked].side
        let caret = EditorPoint(line: number, column: index - marks[clicked].range.location + 1)
        let selection = selectedRange()
        guard selection.length > 0, NSLocationInRange(index, selection),
              let first = markIndex(selection.location), let line = marks[first].number,
              let last = markIndex(NSMaxRange(selection) - 1),
              !marks[first...last].contains(where: { $0.number != nil && $0.side != side }) else {
            return (side, EditorLocation(start: caret))
        }
        let start = EditorPoint(line: line, column: selection.location - marks[first].range.location + 1)
        let endIndex = NSMaxRange(selection)
        let end: EditorPoint
        if let endMark = markIndex(endIndex), marks[endMark].side == side, let endLine = marks[endMark].number {
            end = EditorPoint(line: endLine, column: endIndex - marks[endMark].range.location + 1)
        } else if let lastLine = marks[last].number {
            let lastMark = marks[last]
            if lastMark.hasLineEnding && endIndex == NSMaxRange(lastMark.range) {
                end = EditorPoint(line: lastLine + 1, column: 1)
            } else {
                end = EditorPoint(line: lastLine, column: min(lastMark.range.length, endIndex - lastMark.range.location + 1))
            }
        } else {
            return (side, EditorLocation(start: caret))
        }
        return (side, EditorLocation(start: start, end: end))
    }

    override func swipe(with event: NSEvent) {
        if let navigate, abs(event.deltaX) > abs(event.deltaY) {
            navigate(event.deltaX > 0 ? -1 : 1)
        } else {
            super.swipe(with: event)
        }
    }

    func bounds(for mark: LineMark) -> NSRect? {
        if let bounds = viewportBounds(for: mark.visualIndex) { return bounds }
        guard let manager = layoutManager, let container = textContainer else { return nil }
        let range = manager.glyphRange(forCharacterRange: mark.range, actualCharacterRange: nil)
        guard range.length > 0, range.location < manager.numberOfGlyphs else { return nil }
        return manager.boundingRect(forGlyphRange: range, in: container)
            .offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
    }

    func visibleMarks(in rect: NSRect, _ draw: (LineMark, NSRect) -> Void) {
        visitVisibleLines(marks, in: rect, range: \.range, draw)
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        visibleMarks(in: rect) { mark, bounds in
            guard let tone = mark.tone else { return }
            let selected = activeChange == mark.change
            if mark.number == nil {
                NSColor.separatorColor.withAlphaComponent(tone == .neutral ? 0.11 : 0.16).setFill()
            } else {
                tone.hue(palette).withAlphaComponent((selected ? 0.38 : 0.20) * palette.intensity).setFill()
            }
            NSRect(x: rect.minX, y: bounds.minY, width: rect.width, height: bounds.height).fill()
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard invisibleCharacters != .hidden, let manager = layoutManager,
              let container = textContainer else { return }
        let content = string as NSString
        let origin = textContainerOrigin
        let visible: NSRange
        if let characters = viewportCharacters(in: dirtyRect) {
            visible = characters
        } else {
            let glyphs = manager.glyphRange(
                forBoundingRect: dirtyRect.offsetBy(dx: -origin.x, dy: -origin.y), in: container
            )
            visible = manager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        }
        let style: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 10, weight: .regular),
            .foregroundColor: NSColor.tertiaryLabelColor,
        ]
        visibleMarks(in: dirtyRect) { mark, _ in
            guard mark.number != nil, invisibleCharacters == .all || mark.change != nil else { return }
            let range = NSIntersectionRange(mark.range, visible)
            for index in range.location..<NSMaxRange(range) {
                let symbol: String
                switch content.character(at: index) {
                case 32: symbol = "·"
                case 9: symbol = "→"
                case 10 where mark.hasLineEnding: symbol = "¬"
                default: continue
                }
                let glyph = manager.glyphRange(forCharacterRange: NSRange(location: index, length: 1),
                                               actualCharacterRange: nil)
                let point = manager.boundingRect(forGlyphRange: glyph, in: container).origin
                (symbol as NSString).draw(at: NSPoint(x: point.x + origin.x, y: point.y + origin.y + 3),
                                          withAttributes: style)
            }
        }
    }
}

private final class LineRuler: NSRulerView {
    weak var editor: DiffTextView?
    var showsNumbers = true

    override func drawHashMarksAndLabels(in rect: NSRect) {
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        let stripe = NSRect(x: 0, y: bounds.minY, width: ruleThickness, height: bounds.height)
        stripe.clip()
        (editor?.backgroundColor ?? .textBackgroundColor).setFill()
        stripe.intersection(rect).fill()
        guard let editor else { return }
        let font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        editor.visibleMarks(in: editor.visibleRect) { [weak self] mark, bounds in
            guard let self else { return }
            let line = self.convert(bounds, from: editor)
            if let tone = mark.tone, mark.number != nil {
                let selected = mark.change == editor.activeChange
                let hue = tone.hue(editor.palette)
                hue.withAlphaComponent((selected ? 0.70 : 0.23) * editor.palette.intensity).setFill()
                NSRect(x: 0, y: line.minY, width: ruleThickness, height: line.height).fill()
                let staged = mark.change.flatMap { editor.stagedEdits[$0] } != nil
                let glyph = (staged ? "✓" : tone.symbol) as NSString
                glyph.draw(at: NSPoint(x: 4, y: line.minY + 2),
                           withAttributes: [.font: font, .foregroundColor: selected ? NSColor.white : hue])
            }
            guard showsNumbers, let number = mark.number else { return }
            let label = String(number) as NSString
            let style: [NSAttributedString.Key: Any] = [
                .font: font, .foregroundColor: NSColor.secondaryLabelColor,
            ]
            label.draw(at: NSPoint(x: ruleThickness - label.size(withAttributes: style).width - 5,
                                  y: line.minY + 2), withAttributes: style)
        }
    }
}

private final class EditorPane {
    let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 280, height: 240))
    let text: DiffTextView
    let ruler: LineRuler
    private var storage: NSTextStorage { text.textStorage! }
    private var manager: NSLayoutManager { text.layoutManager! }
    private var container: NSTextContainer { text.textContainer! }

    init() {
        text = DiffTextView(frame: NSRect(x: 0, y: 0, width: 280, height: 240))
        let layout = text.layoutManager!
        layout.usesFontLeading = false
        text.textContainer?.containerSize = NSSize(width: 100_000, height: 100_000_000)
        text.textContainer?.widthTracksTextView = false
        text.textContainer?.lineFragmentPadding = 0
        text.isEditable = false
        text.isSelectable = true
        text.isRichText = false
        text.usesFindBar = true
        text.isVerticallyResizable = true
        text.textContainerInset = NSSize(width: 7, height: 10)
        text.minSize = .zero
        text.maxSize = NSSize(width: 100_000, height: 100_000_000)
        text.drawsBackground = true
        scroll.drawsBackground = true
        scroll.backgroundColor = .textBackgroundColor
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.contentView.postsBoundsChangedNotifications = true
        scroll.documentView = text
        ruler = LineRuler(scrollView: scroll, orientation: .verticalRuler)
        ruler.clientView = text
        ruler.editor = text
        ruler.ruleThickness = 44
        ruler.clipsToBounds = true
        scroll.verticalRulerView = ruler
        scroll.hasVerticalRuler = true
    }

    func configure(wrap: Bool, numbers: Bool) {
        scroll.rulersVisible = true
        ruler.showsNumbers = numbers
        ruler.ruleThickness = numbers ? 41 : 15
        scroll.hasHorizontalScroller = !wrap
        text.isHorizontallyResizable = !wrap
        text.autoresizingMask = []
        container.widthTracksTextView = wrap
        if wrap { text.setFrameSize(NSSize(width: max(scroll.contentSize.width, 28), height: text.frame.height)) }
        else { container.containerSize.width = 100_000 }
    }

    func render(_ lines: [DisplayLine], appearance: TextAppearance, padding: [CGFloat],
                fallback: [TextHighlighter], coloring: TextSyntaxColoring?, theme: SyntaxThemeColors?,
                interleavesSides: Bool = false, geometry: TextViewportGeometry? = nil) {
        let background = appearance.tintEditor ? (theme?.background ?? coloring?.background).map(NSColor.init(srgbHex:)) : nil
        let foreground = appearance.tintEditor ? (theme?.foreground ?? coloring?.foreground).map(NSColor.init(srgbHex:)) : nil
        let color = foreground ?? .labelColor
        text.backgroundColor = background ?? .textBackgroundColor
        scroll.backgroundColor = text.backgroundColor
        if let geometry {
            renderWindowed(lines, appearance: appearance, foreground: color, coloring: coloring, geometry: geometry)
            return
        }
        text.installGeometry(nil)
        let result = NSMutableAttributedString()
        let font = appearance.nsFont
        let paragraph = appearance.paragraph
        var marks: [LineMark] = []
        marks.reserveCapacity(lines.count)
        var syntaxStates = fallback.map { _ in TextHighlighter.State() }
        var colors: [UInt32: NSColor] = [:]
        var unwrappedWidth: CGFloat = 0
        for (i, line) in lines.enumerated() {
            let start = result.length
            let style = padding.isEmpty || padding[i] == 0 ? paragraph : paragraph.mutableCopy() as! NSMutableParagraphStyle
            if !padding.isEmpty && padding[i] > 0 { style.paragraphSpacing = padding[i] }
            let attributes: [NSAttributedString.Key: Any] = [
                .font: font, .foregroundColor: line.number == nil ? NSColor.secondaryLabelColor : color,
                .paragraphStyle: style,
            ]
            let fragment = NSMutableAttributedString(string: line.text + "\n", attributes: attributes)
            let colored = applySyntax(line, into: fragment, at: 0, coloring: coloring, colors: &colors)
            if !colored, line.number != nil, fallback.indices.contains(line.side) {
                let initialState = syntaxStates[line.side]
                fallback[line.side].decorate(fragment, state: &syntaxStates[line.side])
                if interleavesSides, line.change == nil, line.side == 0, fallback.indices.contains(1) {
                    if fallback[0].language == fallback[1].language, initialState == syntaxStates[1] {
                        syntaxStates[1] = syntaxStates[0]
                    } else {
                        let parallel = NSMutableAttributedString(string: fragment.string)
                        fallback[1].decorate(parallel, state: &syntaxStates[1])
                    }
                }
            }
            if !container.widthTracksTextView {
                unwrappedWidth = max(unwrappedWidth, (line.text as NSString).size(withAttributes: attributes).width)
            }
            applyEmphasis(line, into: fragment, at: 0)
            result.append(fragment)
            marks.append(LineMark(range: NSRange(location: start, length: fragment.length), number: line.number,
                                  tone: line.tone, change: line.change, side: line.side,
                                  hasLineEnding: line.hasLineEnding, row: line.row, visualIndex: i))
        }
        install(result, marks: marks)
        manager.ensureLayout(for: container)
        let bounds = manager.usedRect(for: container)
        let viewport = scroll.contentSize
        let size = NSSize(width: container.widthTracksTextView ? viewport.width
                          : max(viewport.width, ceil(unwrappedWidth) + 24),
                          height: max(viewport.height, ceil(bounds.maxY) + 16))
        text.setFrameSize(size)
        text.needsDisplay = true
        ruler.needsDisplay = true
    }

    private func renderWindowed(_ lines: [DisplayLine], appearance: TextAppearance, foreground: NSColor,
                                coloring: TextSyntaxColoring?, geometry: TextViewportGeometry) {
        var content = ""
        content.reserveCapacity(lines.count * 24)
        var marks: [LineMark] = []
        marks.reserveCapacity(lines.count)
        var offset = 0
        var longest = 0
        let wraps = container.widthTracksTextView
        for (index, line) in lines.enumerated() {
            content.append(line.text)
            content.append("\n")
            let length = line.text.utf16.count
            if !wraps {
                longest = max(longest, estimatedTextColumns(line.text, tabWidth: appearance.tabWidth))
            }
            let range = NSRange(location: offset, length: length + 1)
            marks.append(LineMark(range: range, number: line.number, tone: line.tone, change: line.change,
                                  side: line.side, hasLineEnding: line.hasLineEnding, row: line.row,
                                  visualIndex: index))
            offset += range.length
        }
        let font = appearance.nsFont
        let result = NSMutableAttributedString(string: content, attributes: [
            .font: font, .foregroundColor: foreground, .paragraphStyle: appearance.paragraph,
        ])
        var colors: [UInt32: NSColor] = [:]
        result.beginEditing()
        for (line, mark) in zip(lines, marks) {
            if line.number == nil && !line.text.isEmpty {
                result.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: mark.range)
            }
            applySyntax(line, into: result, at: mark.range.location, coloring: coloring, colors: &colors)
            applyEmphasis(line, into: result, at: mark.range.location)
        }
        result.endEditing()
        text.installGeometry(geometry, ranges: marks.map(\.range))
        install(result, marks: marks)
        let size = scroll.contentSize
        let cell = ("W" as NSString).size(withAttributes: [.font: font]).width
        let width = wraps ? size.width : max(size.width, ceil(CGFloat(longest) * cell) + 24)
        if !wraps { container.containerSize.width = max(100_000, width + 24) }
        text.setFrameSize(NSSize(width: width, height: max(size.height, geometry.height + appearance.lineHeight + 20)))
        text.needsDisplay = true
        ruler.needsDisplay = true
    }

    @discardableResult
    private func applySyntax(_ line: DisplayLine, into content: NSMutableAttributedString, at origin: Int,
                             coloring: TextSyntaxColoring?, colors: inout [UInt32: NSColor]) -> Bool {
        guard let number = line.number, let runs = coloring?.runs(side: line.side, line: number) else { return false }
        let length = line.text.utf16.count
        for run in runs where run.start >= 0 && run.start < length && run.length > 0 {
            let color = colors[run.rgb] ?? run.color
            colors[run.rgb] = color
            content.addAttribute(.foregroundColor, value: color,
                                 range: NSRange(location: origin + run.start, length: min(run.length, length - run.start)))
        }
        return true
    }

    private func applyEmphasis(_ line: DisplayLine, into content: NSMutableAttributedString, at origin: Int) {
        guard !line.emphasis.isEmpty else { return }
        let bytes = line.text.utf8
        let color = (line.tone ?? .neutral).hue(text.palette).withAlphaComponent(0.38 * text.palette.intensity)
        for span in line.emphasis {
            guard span.start >= 0, span.end <= bytes.count, span.end > span.start else { continue }
            let first = String(decoding: bytes.prefix(span.start), as: UTF8.self).utf16.count
            let last = String(decoding: bytes.prefix(span.end), as: UTF8.self).utf16.count
            content.addAttribute(.backgroundColor, value: color,
                                 range: NSRange(location: origin + first, length: last - first))
        }
    }

    private func install(_ result: NSAttributedString, marks: [LineMark]) {
        let selection = text.selectedRange()
        text.marks = marks
        storage.setAttributedString(result)
        if selection.location != NSNotFound && NSMaxRange(selection) <= result.length {
            text.setSelectedRange(selection)
        }
    }

    func reveal(change: Int) {
        guard let hit = text.marks.first(where: { $0.change == change }),
              let rect = text.bounds(for: hit) else { return }
        let y = rect.minY - 38
        scrollTo(NSPoint(x: scroll.contentView.bounds.minX, y: y))
    }

    func reveal(_ range: NSRange) {
        if text.viewportGeometry != nil, let index = text.markIndex(range.location),
           let rect = text.bounds(for: text.marks[index]) {
            let point = scroll.contentView.bounds.origin
            if rect.minY < point.y || rect.maxY > point.y + scroll.contentSize.height {
                scrollTo(NSPoint(x: point.x, y: rect.minY - 38))
            }
            // Let TextKit reveal an off-screen horizontal match on the now-visible line.
            text.layoutManager?.ensureLayout(forCharacterRange: text.marks[index].range)
        }
        text.scrollRangeToVisible(range)
    }

    func position(of row: Int) -> CGFloat {
        let marks = text.marks
        let index = firstIndex(count: marks.count) { marks[$0].row >= row }
        if index < marks.count, let rect = text.bounds(for: marks[index]) { return rect.minY }
        return marks.last.flatMap { text.bounds(for: $0)?.maxY } ?? text.textContainerOrigin.y
    }

    func scrollAnchor() -> (row: Int, offset: CGFloat)? {
        let viewport = text.visibleRect
        guard viewport.minY > text.textContainerOrigin.y else { return nil }
        var anchor: (row: Int, offset: CGFloat)?
        let top = NSRect(x: viewport.minX, y: viewport.minY, width: viewport.width,
                         height: min(viewport.height, 32))
        text.visibleMarks(in: top) { mark, rect in
            guard anchor == nil, rect.maxY > viewport.minY else { return }
            anchor = (mark.row, viewport.minY - rect.minY)
        }
        return anchor
    }

    func scrollTo(_ origin: NSPoint) {
        let clip = scroll.contentView
        clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: origin, size: clip.bounds.size)).origin)
        scroll.reflectScrolledClipView(clip)
    }
}

private final class TextSplitView: NSSplitView {
    override var dividerThickness: CGFloat { 25 }
    var drawConnections: ((NSRect) -> Void)?
    var dividerBackground = NSColor.textBackgroundColor

    override func drawDivider(in rect: NSRect) {
        dividerBackground.setFill()
        rect.fill()
        NSColor.separatorColor.setFill()
        NSRect(x: rect.minX, y: rect.minY, width: 0.75, height: rect.height).fill()
        NSRect(x: rect.maxX - 0.75, y: rect.minY, width: 0.75, height: rect.height).fill()
        NSGraphicsContext.saveGraphicsState()
        rect.clip()
        drawConnections?(rect)
        NSGraphicsContext.restoreGraphicsState()
    }
}

final class NativeDiffView: NSView, NSSplitViewDelegate {
    private struct ConnectedChange {
        let first: Int
        var end: Int
        let tone: Tone
    }

    private let split = TextSplitView()
    private let a = EditorPane()
    private let b = EditorPane()
    private var textAppearance = TextAppearance()
    private var languages: [TextLanguage] = []
    private var palette = ChangePalette.classic
    private var connections: [Int: ConnectedChange] = [:]
    private let viewport: DiffViewportState
    private var restoreOrigins: [NSPoint]?
    private var observes: [NSObjectProtocol] = []
    private var syncing = false
    private var revision: UUID?
    private var mode = DiffLayout.blocks
    private var wrap = false
    private var numbers = true
    private var collapse = false
    private var lastJump = -1
    private var lastFind = 0
    private var lastWidth: [Int] = []
    private var wrapPadding: (widths: [CGFloat], values: [[CGFloat]])?
    private var wrapViewports: (widths: [CGFloat], values: [TextViewportGeometry])?
    private var theme: SyntaxThemeColors?
    private var lines: [[DisplayLine]] = [[], []]
    private var projectedRows: [DiffRow] = []
    private var stagedEdits: [Int: MergeChoice] = [:]
    private var syntax: TextSyntaxPresentation?
    private var selected = 0
    private var reflow: DispatchWorkItem?
    private var sizedPanes = false

    init(viewport: DiffViewportState = DiffViewportState()) {
        self.viewport = viewport
        restoreOrigins = viewport.origins
        super.init(frame: .zero)
        split.isVertical = true
        split.dividerStyle = .thin
        split.delegate = self
        split.autoresizingMask = [.width, .height]
        addSubview(split)
        split.addArrangedSubview(a.scroll)
        split.addArrangedSubview(b.scroll)
        split.drawConnections = { [weak self] rect in self?.drawConnections(in: rect) }
        for pane in [a, b] {
            pane.text.expandFold = { [weak self] row, all in self?.expandFold(row, all: all) }
            observes.append(NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification, object: pane.scroll.contentView, queue: .main
            ) { [weak self, weak pane] _ in
                guard let pane else { return }
                self?.synchronize(from: pane)
            })
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    deinit {
        for observer in observes { NotificationCenter.default.removeObserver(observer) }
    }

    override func layout() {
        super.layout()
        split.frame = bounds
        if !sizedPanes && mode != .unified && bounds.width > 200 {
            let divider = viewport.divider
            sizedPanes = true
            split.adjustSubviews()
            split.setPosition((bounds.width - split.dividerThickness) * divider, ofDividerAt: 0)
        }
        restoreScroll()
        scheduleReflow()
    }

    func splitViewDidResizeSubviews(_ notification: Notification) {
        if sizedPanes && restoreOrigins == nil && mode != .unified && split.bounds.width > 200 {
            let ratio = a.scroll.frame.width / (split.bounds.width - split.dividerThickness)
            viewport.divider = min(0.85, max(0.15, ratio))
        }
        scheduleReflow()
    }

    private func restoreScroll() {
        guard let origins = restoreOrigins, revision != nil, split.bounds.width > 200 else { return }
        syncing = true
        a.scrollTo(origins[0])
        if mode != .unified { b.scrollTo(origins[1]) }
        syncing = false
        restoreOrigins = nil
    }

    private func synchronize(from pane: EditorPane) {
        pane.ruler.needsDisplay = true
        split.needsDisplay = true
        defer {
            if restoreOrigins == nil {
                viewport.origins = [a.scroll.contentView.bounds.origin, b.scroll.contentView.bounds.origin]
            }
        }
        guard !syncing && mode != .unified else { return }
        syncing = true
        defer { syncing = false }
        let other = pane === a ? b : a
        let clip = other.scroll.contentView
        let y: CGFloat
        if mode == .fluid, let anchor = pane.scrollAnchor() {
            y = other.position(of: anchor.row) + anchor.offset
        } else {
            y = pane.scroll.contentView.bounds.minY
        }
        let origin = NSPoint(x: clip.bounds.minX, y: y)
        let confined = clip.constrainBoundsRect(NSRect(origin: origin, size: clip.bounds.size)).origin
        if abs(confined.y - clip.bounds.minY) > 0.5 {
            clip.scroll(to: confined)
            other.scroll.reflectScrolledClipView(clip)
        }
        other.ruler.needsDisplay = true
    }

    func configureEditing(_ sides: Set<Int>, open: @escaping (Int, EditorLocation) -> Void) {
        for pane in [a, b] {
            pane.text.editableSides = sides
            pane.text.editLocation = open
        }
    }

    func configureNavigation(_ navigate: ((Int) -> Void)?) {
        a.text.navigate = navigate
        b.text.navigate = navigate
    }

    func configureChangeSelection(_ select: ((Int) -> Void)?) {
        a.text.selectChange = select
        b.text.selectChange = select
    }

    func update(revision: UUID, rows: [DiffRow], mode: DiffLayout, wrap: Bool, numbers: Bool,
                collapse: Bool, invisibleCharacters: InvisibleCharacters = .hidden, selected: Int, jump: Int,
                search: String, find: Int, searchSide: TextSearchSide = .a, findBackward: Bool = false,
                appearance: TextAppearance = TextAppearance(), languages: [TextLanguage] = [],
                palette: ChangePalette = .classic, stagedEdits: [Int: MergeChoice] = [:],
                syntax: TextSyntaxPresentation? = nil, theme: SyntaxThemeColors? = nil) {
        for pane in [a, b] where pane.text.invisibleCharacters != invisibleCharacters {
            pane.text.invisibleCharacters = invisibleCharacters
            pane.text.needsDisplay = true
        }
        let changed = self.revision != revision || self.mode != mode || self.wrap != wrap
            || self.numbers != numbers || self.collapse != collapse
            || textAppearance != appearance || self.languages != languages || self.palette != palette
            || self.stagedEdits != stagedEdits || self.syntax?.id != syntax?.id || self.theme != theme
        if changed {
            if viewport.foldsRevision != revision || (self.revision != nil && self.collapse != collapse)
                || self.stagedEdits != stagedEdits {
                viewport.foldsRevision = revision
                viewport.expandedFolds.removeAll()
                viewport.expandedAllFolds = false
            }
            let remapRows = self.revision != revision || self.mode != mode || self.collapse != collapse
                || self.stagedEdits != stagedEdits
            if remapRows || self.wrap != wrap || textAppearance.font != appearance.font
                || textAppearance.fontSize != appearance.fontSize || textAppearance.lineSpacing != appearance.lineSpacing
                || textAppearance.tabWidth != appearance.tabWidth {
                wrapPadding = nil
                wrapViewports = nil
            }
            let wasUnified = self.mode == .unified
            if wasUnified && mode != .unified {
                split.addArrangedSubview(b.scroll)
                sizedPanes = false
                needsLayout = true
            }
            else if !wasUnified && mode == .unified {
                split.removeArrangedSubview(b.scroll)
                b.scroll.removeFromSuperview()
            }
            self.revision = revision
            self.mode = mode
            self.wrap = wrap
            self.numbers = numbers
            self.collapse = collapse
            textAppearance = appearance
            self.theme = theme
            self.languages = languages
            self.palette = palette
            self.stagedEdits = stagedEdits
            self.syntax = syntax
            a.text.palette = palette
            b.text.palette = palette
            a.text.stagedEdits = stagedEdits
            b.text.stagedEdits = stagedEdits
            a.configure(wrap: wrap, numbers: numbers)
            b.configure(wrap: wrap, numbers: numbers)
            if remapRows {
                let rows = Self.previewing(rows, edits: stagedEdits)
                projectedRows = rows
                rebuildLines()
                connections.removeAll(keepingCapacity: true)
                for (rowIndex, row) in rows.enumerated() {
                    guard let change = row.change else { continue }
                    if connections[change] == nil {
                        let tone: Tone = row.kind == .removed ? .removed : row.kind == .added ? .added : .changed
                        connections[change] = ConnectedChange(first: rowIndex, end: rowIndex + 1, tone: tone)
                    } else {
                        connections[change]?.end = rowIndex + 1
                    }
                }
            }
            lastWidth = []
            render()
        }
        if changed || self.selected != selected {
            self.selected = selected
            for pane in [a, b] {
                pane.text.activeChange = selected
                pane.text.needsDisplay = true
                pane.ruler.needsDisplay = true
            }
            split.needsDisplay = true
        }
        if jump != lastJump {
            lastJump = jump
            if jump > 0 { revealChange() }
        }
        if find != lastFind {
            lastFind = find
            if !search.isEmpty { findMatch(search, side: searchSide, backward: findBackward) }
        }
    }

    static func previewing(_ rows: [DiffRow], edits: [Int: MergeChoice]) -> [DiffRow] {
        guard !edits.isEmpty else { return rows }
        var result: [DiffRow] = []
        var numbers = [0, 0]
        func reindex(_ line: DiffLine?, side: Int, staged: Bool) -> DiffLine? {
            guard let line else { return nil }
            defer { numbers[side] += 1 }
            return DiffLine(index: numbers[side], text: line.text, emphasis: staged ? [] : line.emphasis)
        }
        var offset = 0
        while offset < rows.count {
            let row = rows[offset]
            guard let index = row.change, let edit = edits[index] else {
                result.append(DiffRow(left: reindex(row.left, side: 0, staged: false),
                                      right: reindex(row.right, side: 1, staged: false),
                                      kind: row.kind, change: row.change))
                offset += 1
                continue
            }
            let start = offset
            repeat { offset += 1 } while offset < rows.count && rows[offset].change == index
            let group = rows[start..<offset]
            let a = group.compactMap(\.left)
            let b = group.compactMap(\.right)
            let sides: ([DiffLine], [DiffLine])
            switch edit {
            case .a: sides = (a, a)
            case .b: sides = (b, b)
            case .aThenB: sides = (a + b, a + b)
            case .bThenA: sides = (b + a, b + a)
            case .base, .neither: sides = (a, b)
            }
            // An accepted deletion still needs a visible anchor for Reset and navigation.
            for line in 0..<max(sides.0.count, sides.1.count, 1) {
                let left = sides.0.indices.contains(line) ? sides.0[line] : nil
                let right = sides.1.indices.contains(line) ? sides.1[line] : nil
                result.append(DiffRow(left: reindex(left, side: 0, staged: true),
                                      right: reindex(right, side: 1, staged: true),
                                      kind: row.kind, change: index))
            }
        }
        return result
    }

    private func revealChange() {
        syncing = true
        if mode == .unified {
            a.reveal(change: selected)
        } else if let change = connections[selected] {
            for pane in [a, b] {
                let y = pane.position(of: change.first) - min(75, pane.scroll.contentSize.height / 6)
                pane.scrollTo(NSPoint(x: pane.scroll.contentView.bounds.minX, y: y))
            }
        }
        syncing = false
    }

    private func drawConnections(in rect: NSRect) {
        guard mode != .unified, !connections.isEmpty else { return }
        var visible = Set<Int>()
        for pane in [a, b] {
            pane.text.visibleMarks(in: pane.text.visibleRect) { mark, _ in
                if let change = mark.change { visible.insert(change) }
            }
        }
        for index in visible.sorted(by: { ($0 == selected ? Int.max : $0) < ($1 == selected ? Int.max : $1) }) {
            guard let change = connections[index] else { continue }
            let left = bounds(of: change, pane: a, in: rect)
            let right = bounds(of: change, pane: b, in: rect)
            let selected = index == self.selected
            let color = change.tone.hue(palette)
            let width = rect.width * 0.50
            let leftTop = NSPoint(x: rect.minX, y: left.upperBound)
            let leftBottom = NSPoint(x: rect.minX, y: left.lowerBound)
            let rightTop = NSPoint(x: rect.maxX, y: right.upperBound)
            let rightBottom = NSPoint(x: rect.maxX, y: right.lowerBound)
            func connect(_ path: NSBezierPath, from: NSPoint, to: NSPoint) {
                let step = from.x < to.x ? width : -width
                path.curve(to: to, controlPoint1: NSPoint(x: from.x + step, y: from.y),
                           controlPoint2: NSPoint(x: to.x - step, y: to.y))
            }
            let ribbon = NSBezierPath()
            ribbon.move(to: leftTop)
            connect(ribbon, from: leftTop, to: rightTop)
            ribbon.line(to: rightBottom)
            connect(ribbon, from: rightBottom, to: leftBottom)
            ribbon.close()
            color.withAlphaComponent((selected ? 0.30 : 0.13) * palette.intensity).setFill()
            ribbon.fill()
            let center = NSBezierPath()
            let from = NSPoint(x: rect.minX, y: (left.upperBound + left.lowerBound) / 2)
            let to = NSPoint(x: rect.maxX, y: (right.upperBound + right.lowerBound) / 2)
            center.move(to: from)
            connect(center, from: from, to: to)
            center.lineWidth = selected ? 1.65 : 1
            color.withAlphaComponent(selected ? 0.9 : 0.56).setStroke()
            center.stroke()
        }
    }

    private func bounds(of change: ConnectedChange, pane: EditorPane, in rect: NSRect) -> ClosedRange<CGFloat> {
        let first = pane.text.convert(NSPoint(x: 0, y: pane.position(of: change.first)), to: split).y
        let end = pane.text.convert(NSPoint(x: 0, y: pane.position(of: change.end)), to: split).y
        let clip = (rect.minY - rect.height)...(rect.maxY + rect.height)
        let bottom = max(clip.lowerBound, min(clip.upperBound, min(first, end)))
        let top = max(clip.lowerBound, min(clip.upperBound, max(first, end)))
        return bottom...top
    }

    private func scheduleReflow() {
        guard wrap, lastWidth != widths else { return }
        reflow?.cancel()
        let task = DispatchWorkItem { [weak self] in self?.render() }
        reflow = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.045, execute: task)
    }

    private var widths: [Int] { [a, b].map { Int($0.scroll.contentSize.width) } }

    private func render() {
        let points = widths
        lastWidth = points
        let appearance = textAppearance
        let font = appearance.nsFont
        let paragraph = appearance.paragraph
        let lineHeight = appearance.lineHeight
        let fallback = appearance.syntax ? languages.map {
            TextHighlighter(language: $0, theme: appearance.syntaxTheme, palette: theme)
        } : []
        let useViewport = fallback.isEmpty && lines.contains { $0.count >= 12_000 }
            && lines.allSatisfy { $0.allSatisfy { $0.text.rangeOfCharacter(from: .newlines) == nil } }
        var padding: [[CGFloat]] = [[], []]
        var geometry: [TextViewportGeometry?] = [nil, nil]
        let usableWidths = [a, b].map { max(20, $0.scroll.contentSize.width - 2 * $0.text.textContainerInset.width) }
        if useViewport {
            if !wrap {
                geometry = lines.map { TextViewportGeometry(lineHeight: lineHeight, count: $0.count) }
            } else if let previous = wrapViewports, previous.widths == usableWidths {
                geometry = previous.values.map(Optional.some)
            } else {
                let measurer = TextWrapMeasurer(appearance: appearance)
                let rows = lines.enumerated().map { side, lines in
                    lines.map { measurer.measure($0.text, width: usableWidths[side]) }
                }
                let aligned = mode == .blocks && rows[0].count == rows[1].count
                    ? zip(rows[0], rows[1]).map { max($0.lineCount, $1.lineCount) } : nil
                let viewports = rows.map { TextViewportGeometry(lineHeight: lineHeight, rows: $0, alignedHeights: aligned) }
                wrapViewports = (usableWidths, viewports)
                geometry = viewports.map(Optional.some)
            }
        } else if wrap && mode == .blocks && lines[0].count == lines[1].count {
            if let previous = wrapPadding, previous.widths == usableWidths {
                padding = previous.values
            } else {
                let attributes: [NSAttributedString.Key: Any] = [.font: font, .paragraphStyle: paragraph]
                let cell = ("W" as NSString).size(withAttributes: [.font: font]).width
                func height(_ text: String, at width: CGFloat) -> CGFloat {
                    if text.isEmpty || (CGFloat(text.utf8.count) * cell <= width
                        && text.utf8.allSatisfy { (32...126).contains($0) }) { return lineHeight }
                    let rect = (text as NSString).boundingRect(
                        with: NSSize(width: width, height: 100_000),
                        options: [.usesLineFragmentOrigin], attributes: attributes
                    )
                    return lineHeight * max(1, round(rect.height / lineHeight))
                }
                padding[0].reserveCapacity(lines[0].count)
                padding[1].reserveCapacity(lines[1].count)
                for (left, right) in zip(lines[0], lines[1]) {
                    if usableWidths[0] == usableWidths[1], left.text == right.text {
                        padding[0].append(0)
                        padding[1].append(0)
                        continue
                    }
                    let a = height(left.text, at: usableWidths[0])
                    let b = height(right.text, at: usableWidths[1])
                    padding[0].append(max(0, b - a))
                    padding[1].append(max(0, a - b))
                }
                wrapPadding = (usableWidths, padding)
            }
        }
        if restoreOrigins == nil { restoreOrigins = [a.scroll.contentView.bounds.origin, b.scroll.contentView.bounds.origin] }
        a.render(lines[0], appearance: appearance, padding: padding[0], fallback: fallback, coloring: syntax?.coloring,
                 theme: theme, interleavesSides: mode == .unified, geometry: geometry[0])
        if mode != .unified {
            b.render(lines[1], appearance: appearance, padding: padding[1], fallback: fallback,
                     coloring: syntax?.coloring, theme: theme, geometry: geometry[1])
        }
        split.dividerBackground = a.scroll.backgroundColor
        restoreScroll()
        split.needsDisplay = true
    }

    private func findMatch(_ query: String, side: TextSearchSide, backward: Bool) {
        let pane = side == .b && mode != .unified ? b : a
        let text = pane.text.string as NSString
        let selection = pane.text.selectedRange()
        let start = min(selection.location, text.length)
        let end = min(NSMaxRange(selection), text.length)
        let range = backward ? NSRange(location: 0, length: start)
            : NSRange(location: end, length: text.length - end)
        let options: NSString.CompareOptions = backward ? [.caseInsensitive, .backwards] : .caseInsensitive
        let next = text.range(of: query, options: options, range: range)
        let match = next.location != NSNotFound ? next : text.range(of: query, options: options)
        if match.location == NSNotFound {
            NSSound.beep()
        } else {
            window?.makeFirstResponder(pane.text)
            pane.text.setSelectedRange(match)
            pane.reveal(match)
        }
    }

    private func rebuildLines() {
        lines = Self.makeLines(projectedRows, mode: mode, collapse: collapse && !viewport.expandedAllFolds,
                               expandedFolds: viewport.expandedFolds)
    }

    func expandFold(_ row: Int, all: Bool = false) {
        guard collapse, !viewport.expandedAllFolds else { return }
        let panes = mode == .unified ? [a] : [a, b]
        let anchors = panes.map { $0.scrollAnchor() }
        if all {
            viewport.expandedAllFolds = true
        } else {
            viewport.expandedFolds.insert(row)
        }
        wrapPadding = nil
        wrapViewports = nil
        rebuildLines()
        render()
        syncing = true
        for (pane, anchor) in zip(panes, anchors) {
            if let anchor {
                pane.scrollTo(NSPoint(x: pane.scroll.contentView.bounds.minX,
                                      y: pane.position(of: anchor.row) + anchor.offset))
            }
            pane.text.window?.invalidateCursorRects(for: pane.text)
        }
        syncing = false
    }

    static func makeLines(_ rows: [DiffRow], mode: DiffLayout, collapse: Bool,
                          expandedFolds: Set<Int> = []) -> [[DisplayLine]] {
        var output: [[DisplayLine]] = [[], []]
        var index = 0
        func emit(_ row: DiffRow, at index: Int) {
            if mode == .unified {
                if let left = row.left {
                    output[0].append(DisplayLine(left, tone: row.kind == .same ? nil : .removed,
                                                 change: row.change, side: 0, row: index))
                }
                if row.kind != .same, let right = row.right {
                    output[0].append(DisplayLine(right, tone: .added, change: row.change, side: 1, row: index))
                }
            } else {
                for (side, line) in [row.left, row.right].enumerated() {
                    guard mode == .blocks || line != nil else { continue }
                    let tone: Tone? = switch row.kind {
                    case .same: nil
                    case .modified: .changed
                    case .removed: .removed
                    case .added: .added
                    }
                    output[side].append(DisplayLine(line, tone: tone, change: row.change, side: side, row: index))
                }
            }
        }
        while index < rows.count {
            guard collapse && rows[index].kind == .same else { emit(rows[index], at: index); index += 1; continue }
            let start = index
            while index < rows.count && rows[index].kind == .same { index += 1 }
            let count = index - start
            guard count > 8, !expandedFolds.contains(start + 3) else {
                for i in start..<index { emit(rows[i], at: i) }
                continue
            }
            for i in start..<(start + 3) { emit(rows[i], at: i) }
            output[0].append(DisplayLine(folded: count - 6, row: start + 3))
            if mode != .unified { output[1].append(DisplayLine(folded: count - 6, row: start + 3)) }
            for i in (index - 3)..<index { emit(rows[i], at: i) }
        }
        return output
    }
}
