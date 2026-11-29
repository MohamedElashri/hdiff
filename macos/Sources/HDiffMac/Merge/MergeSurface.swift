import AppKit
import SwiftUI

struct MergeDisplayContent {
    let regions: [MergeRegion]
    let choices: [Int: MergeChoice]
    let draft: Draft
    let busy: Bool
    let editable: Bool

    var hasManualEdits: Bool { draft.text != draft.generated }

    func sameProjection(as other: Self) -> Bool {
        regions == other.regions && choices == other.choices
    }
}

struct MergeSurface: NSViewRepresentable {
    @Environment(\.comparisonTheme) private var comparisonTheme
    let content: MergeDisplayContent
    let activePart: Int?
    let jump: Int
    let editing: Bool
    let wrap: Bool
    let numbers: Bool
    let appearance: TextAppearance
    let names: [String]
    let paths: [String?]
    let palette: ChangePalette
    let select: (Int) -> Void
    let keep: (Int, Int) -> Void
    let edit: () -> Void
    let updateDraft: (String) -> Void
    let chooseFile: (Int) -> Void
    var layout: DiffLayout = .blocks
    var navigate: ((Int) -> Void)? = nil
    var theme: ComparisonTheme? = nil

    var showsDraft: Bool { editing || (content.editable && content.hasManualEdits) }
    var editorForeground: NSColor {
        (appearance.tintEditor ? theme?.colors.foreground.map(NSColor.init(srgbHex:)) : nil) ?? .labelColor
    }

    var editorBackground: NSColor? {
        appearance.tintEditor ? theme?.colors.background.map(NSColor.init(srgbHex:)) : nil
    }

    func makeNSView(context: Context) -> NativeMergeView { NativeMergeView() }

    func updateNSView(_ view: NativeMergeView, context: Context) {
        var source = self
        source.theme = comparisonTheme
        view.update(source)
    }
}

struct MergeMark: Equatable {
    var range: NSRange
    var number: Int?
    let part: Int?
    let tone: ChangeKind?
    let warning: Bool
    var sourceSide: Int? = nil
}

enum MergeDraftLines {
    struct Edit {
        let before: Range<Int>
        let after: Range<Int>
    }

    static func all(in text: NSString) -> [MergeMark] {
        var marks: [MergeMark] = []
        var location = 0
        var warning = false
        while location < text.length {
            let line = text.lineRange(for: NSRange(location: location, length: 0))
            if starts("<<<<<<< Draft edits", in: line, of: text) { warning = true }
            marks.append(MergeMark(range: line, number: marks.count + 1, part: nil, tone: nil, warning: warning))
            if starts(">>>>>>> Updated merge", in: line, of: text) { warning = false }
            location = NSMaxRange(line)
        }
        return marks
    }

    static func update(_ marks: inout [MergeMark], in text: NSString, edited: NSRange, delta: Int) -> Edit? {
        let oldLength = text.length - delta
        guard edited.location != NSNotFound, NSMaxRange(edited) <= text.length,
              oldLength == (marks.last.map { NSMaxRange($0.range) } ?? 0) else { return nil }

        func row(at character: Int) -> Int {
            firstIndex(count: marks.count) { NSMaxRange(marks[$0].range) > character }
        }

        // Include neighboring line endings so changing either half of CRLF repairs both rows.
        let first = row(at: max(0, edited.location - 1))
        let stop = min(marks.count, row(at: NSMaxRange(edited) - delta) + 1)
        guard first <= stop else { return nil }
        let end = stop < marks.count ? marks[stop].range.location + delta : text.length
        var location = first < marks.count ? marks[first].range.location : oldLength
        var replacement: [MergeMark] = []
        while location < end {
            let line = text.lineRange(for: NSRange(location: location, length: 0))
            guard NSMaxRange(line) <= end,
                  !starts("<<<<<<< Draft edits", in: line, of: text),
                  !starts(">>>>>>> Updated merge", in: line, of: text) else { return nil }
            replacement.append(MergeMark(range: line, number: first + replacement.count + 1,
                                         part: nil, tone: nil, warning: false))
            location = NSMaxRange(line)
        }
        guard location == end else { return nil }
        let rowDelta = replacement.count - (stop - first)
        marks.replaceSubrange(first..<stop, with: replacement)
        if delta != 0 || rowDelta != 0 {
            for index in (first + replacement.count)..<marks.count {
                marks[index].range.location += delta
                marks[index].number = index + 1
            }
        }
        return Edit(before: first..<stop, after: first..<(first + replacement.count))
    }

    private static func starts(_ prefix: String, in line: NSRange, of text: NSString) -> Bool {
        let length = prefix.utf16.count
        guard line.length >= length, text.character(at: line.location) == prefix.utf16.first else { return false }
        return text.compare(prefix, range: NSRange(location: line.location, length: length)) == .orderedSame
    }
}

@MainActor
private struct MergeDraftViewport {
    private let lineHeight: CGFloat
    private let width: CGFloat
    private let measurer: TextWrapMeasurer?
    private let cell: CGFloat
    private let tabWidth: Int
    private var wraps: [TextRowWrap] = []
    private var longest = 0

    init(appearance: TextAppearance, wrap: Bool, width: CGFloat) {
        lineHeight = appearance.lineHeight
        self.width = width
        measurer = wrap ? TextWrapMeasurer(appearance: appearance) : nil
        cell = ("W" as NSString).size(withAttributes: [.font: appearance.nsFont]).width
        tabWidth = max(1, appearance.tabWidth)
    }

    var estimatedWidth: CGFloat { CGFloat(longest) * cell * 1.3 }

    func geometry(count: Int) -> TextViewportGeometry {
        if measurer != nil { return TextViewportGeometry(lineHeight: lineHeight, rows: wraps) }
        return TextViewportGeometry(lineHeight: lineHeight, count: count)
    }

    mutating func update(_ marks: [MergeMark], text: NSString, edit: MergeDraftLines.Edit? = nil) -> Bool {
        let range = edit?.after ?? marks.indices
        if let measurer {
            let replacements = range.map { row in
                let range = marks[row].range
                var end = NSMaxRange(range)
                text.getLineStart(nil, end: nil, contentsEnd: &end,
                                  for: NSRange(location: range.location, length: 0))
                let line = text.substring(with: NSRange(location: range.location, length: end - range.location))
                return measurer.measure(line, width: width)
            }
            let previous = edit?.before ?? wraps.indices
            let movedRows = wraps[previous].reduce(0) { $0 + $1.lineCount } != replacements.reduce(0) { $0 + $1.lineCount }
            wraps.replaceSubrange(previous, with: replacements)
            return movedRows
        }
        for row in range {
            let line = text.substring(with: marks[row].range)
            longest = max(longest, estimatedTextColumns(line, tabWidth: tabWidth))
        }
        return edit == nil || edit?.before.count != edit?.after.count
    }
}

private final class MergeTextView: ViewportTextView {
    var marks: [MergeMark] = []
    private var draftContainsMarkers = false
    var activePart: Int?
    var palette = ChangePalette()
    var onSelect: ((Int) -> Void)?
    var onKeep: ((Int, Int) -> Void)?
    var onEdit: (() -> Void)?
    var onNavigate: ((Int) -> Void)?
    var showsSourceLabels = false
    var allowActions = true
    private var clickedMark: MergeMark?

    func indexDraft(_ text: NSString) {
        marks = MergeDraftLines.all(in: text)
        draftContainsMarkers = marks.contains(where: \.warning)
    }

    func indexDraft(_ text: NSString, after edited: NSRange, delta: Int) -> MergeDraftLines.Edit? {
        if !draftContainsMarkers, let edit = MergeDraftLines.update(&marks, in: text, edited: edited, delta: delta) {
            return edit
        }
        indexDraft(text)
        return nil
    }

    func marks(in rect: NSRect, _ visit: (MergeMark, NSRect) -> Void) {
        visitVisibleLines(marks, in: rect, range: \.range, visit)
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        marks(in: rect) { mark, bounds in
            guard let color = mark.warning ? palette.conflictColor : mark.tone.map(palette.color) else { return }
            let selected = mark.part != nil && mark.part == activePart
            color.withAlphaComponent((selected ? 0.45 : 0.25) * palette.intensity).setFill()
            NSRect(x: rect.minX, y: bounds.minY, width: rect.width, height: bounds.height).fill()
            if selected {
                color.setFill()
                NSRect(x: 0, y: bounds.minY, width: 2, height: bounds.height).fill()
            }
        }
    }

    override func mouseDown(with event: NSEvent) {
        if !isEditable, event.clickCount == 2, let onEdit, allowActions {
            onEdit()
            return
        }
        if let part = mark(at: event)?.part { onSelect?(part) }
        super.mouseDown(with: event)
    }

    override func swipe(with event: NSEvent) {
        guard !isEditable, let onNavigate, abs(event.deltaX) > abs(event.deltaY) else {
            super.swipe(with: event)
            return
        }
        onNavigate(event.deltaX > 0 ? -1 : 1)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event) ?? NSMenu()
        guard allowActions else { return menu }
        clickedMark = mark(at: event)
        if let clickedMark, clickedMark.part != nil, let side = clickedMark.sourceSide, onKeep != nil {
            menu.addItem(.separator())
            let item = NSMenuItem(title: side == 0 ? "Keep A" : "Keep B",
                                  action: #selector(keepContextVersion), keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
        if !isEditable, onEdit != nil {
            menu.addItem(.separator())
            let item = NSMenuItem(title: "Edit Output", action: #selector(editOutput), keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
        return menu
    }

    private func mark(at event: NSEvent) -> MergeMark? {
        let character = characterIndexForInsertion(at: convert(event.locationInWindow, from: nil))
        guard character != NSNotFound else { return nil }
        if viewportGeometry != nil { return row(for: character).map { marks[$0] } }
        return marks.first { NSLocationInRange(character, $0.range) }
    }

    @objc private func keepContextVersion() {
        if let mark = clickedMark, let part = mark.part, let side = mark.sourceSide { onKeep?(part, side) }
    }

    @objc private func editOutput() { onEdit?() }
}

private final class MergeRuler: NSRulerView {
    weak var editor: MergeTextView?
    var lineHeight: CGFloat = 18
    var showsNumbers = true
    var tint: NSColor?

    override func drawHashMarksAndLabels(in rect: NSRect) {
        let gutter = NSRect(x: 0, y: rect.minY, width: ruleThickness, height: rect.height)
        (tint ?? .controlBackgroundColor).setFill()
        gutter.fill()
        guard let editor else { return }
        editor.marks(in: editor.visibleRect) { mark, bounds in
            let point = convert(NSPoint(x: 0, y: bounds.minY), from: editor)
            let tone = mark.warning ? editor.palette.conflictColor : mark.tone.map(editor.palette.color)
            if let tone {
                tone.withAlphaComponent(0.28 * editor.palette.intensity).setFill()
                NSRect(x: 0, y: point.y, width: ruleThickness, height: bounds.height).fill()
            }
            let source = editor.showsSourceLabels ? mark.sourceSide.map { $0 == 0 ? "A" : "B" } : nil
            let number = showsNumbers ? mark.number.map(String.init) : nil
            let labels = [source, number].compactMap { $0 }
            guard !labels.isEmpty else { return }
            let label = labels.joined(separator: " ") as NSString
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular),
                .foregroundColor: tone ?? .secondaryLabelColor,
            ]
            let size = label.size(withAttributes: attributes)
            label.draw(at: NSPoint(x: ruleThickness - size.width - 7, y: point.y + max(0, (lineHeight - size.height) / 2)),
                       withAttributes: attributes)
        }
        NSColor.separatorColor.setFill()
        NSRect(x: ruleThickness - 1, y: rect.minY, width: 1, height: rect.height).fill()
    }
}

private final class MergePane: NSView {
    let scroll = NSScrollView()
    let text = MergeTextView()
    private let badge = NSTextField(labelWithString: "")
    private let path = NSButton()
    private let header = NSVisualEffectView()
    private let divider = NSBox()
    private let ruler: MergeRuler
    private var filePath: String?
    var onPath: (() -> Void)?

    init(side: Int) {
        ruler = MergeRuler(scrollView: scroll, orientation: .verticalRuler)
        super.init(frame: .zero)
        scroll.documentView = text
        scroll.backgroundColor = .textBackgroundColor
        scroll.hasVerticalScroller = side == 2
        scroll.autohidesScrollers = true
        scroll.contentView.postsBoundsChangedNotifications = true
        scroll.verticalRulerView = ruler
        scroll.hasVerticalRuler = true
        ruler.clientView = text
        ruler.editor = text
        ruler.ruleThickness = 39
        ruler.clipsToBounds = true

        text.isEditable = false
        text.isSelectable = true
        text.isRichText = false
        text.allowsUndo = true
        text.usesFindBar = true
        text.isVerticallyResizable = true
        text.autoresizingMask = []
        text.textContainerInset = NSSize(width: 8, height: 2)
        text.minSize = .zero
        text.maxSize = NSSize(width: 100_000, height: 100_000_000)
        text.textContainer?.lineFragmentPadding = 0
        text.layoutManager?.usesFontLeading = false
        text.setAccessibilityLabel(["Version A", "Merge output", "Version B"][side])
        text.isAutomaticQuoteSubstitutionEnabled = false
        text.isAutomaticDashSubstitutionEnabled = false
        text.isAutomaticTextReplacementEnabled = false
        text.isAutomaticSpellingCorrectionEnabled = false
        text.isContinuousSpellCheckingEnabled = false

        badge.stringValue = ["A", "↪", "B"][side]
        badge.alignment = .center
        badge.font = .systemFont(ofSize: 10, weight: .bold)
        badge.textColor = side == 1 ? .systemGreen : .controlAccentColor
        badge.wantsLayer = true
        badge.layer?.cornerRadius = 3
        badge.layer?.backgroundColor = badge.textColor?.withAlphaComponent(0.16).cgColor
        badge.translatesAutoresizingMaskIntoConstraints = false
        path.isBordered = false
        path.alignment = .left
        path.image = NSImage(systemSymbolName: side == 1 ? "doc.text" : "doc", accessibilityDescription: nil)
        path.imagePosition = .imageLeading
        path.font = .systemFont(ofSize: 11)
        path.lineBreakMode = .byTruncatingMiddle
        path.target = self
        path.action = #selector(pathPressed)
        path.translatesAutoresizingMaskIntoConstraints = false
        path.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        header.material = .headerView
        header.blendingMode = .withinWindow
        header.state = .followsWindowActiveState
        header.addSubview(badge)
        header.addSubview(path)
        NSLayoutConstraint.activate([
            badge.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 7),
            badge.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            badge.widthAnchor.constraint(equalToConstant: 18),
            badge.heightAnchor.constraint(equalToConstant: 16),
            path.leadingAnchor.constraint(equalTo: badge.trailingAnchor, constant: 5),
            path.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -5),
            path.centerYAnchor.constraint(equalTo: header.centerYAnchor),
        ])
        divider.boxType = .separator
        addSubview(header)
        addSubview(divider)
        addSubview(scroll)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        header.frame = NSRect(x: 0, y: 0, width: bounds.width, height: 25)
        divider.frame = NSRect(x: 0, y: 25, width: bounds.width, height: 1)
        scroll.frame = NSRect(x: 0, y: 26, width: bounds.width, height: max(0, bounds.height - 26))
    }

    func title(_ title: String, filePath: String?) {
        if let filePath, !filePath.contains("/org.hdiff.request.") {
            let directories = URL(fileURLWithPath: filePath).deletingLastPathComponent().pathComponents
                .filter { $0 != "/" }.suffix(2)
            path.title = (Array(directories) + [title]).joined(separator: " › ")
        } else {
            path.title = title
        }
        path.toolTip = filePath ?? title
        self.filePath = filePath
    }

    func prepare(wrap: Bool, numbers: Bool, appearance: TextAppearance, background: NSColor?, chrome: NSColor?) {
        scroll.rulersVisible = numbers || text.showsSourceLabels
        ruler.lineHeight = appearance.lineHeight
        ruler.showsNumbers = numbers
        ruler.tint = background ?? chrome
        text.backgroundColor = background ?? .textBackgroundColor
        scroll.backgroundColor = text.backgroundColor
        scroll.hasHorizontalScroller = !wrap
        text.isHorizontallyResizable = !wrap
        if wrap {
            text.setFrameSize(NSSize(width: max(25, scroll.contentSize.width), height: text.frame.height))
        }
        text.textContainer?.widthTracksTextView = wrap
        text.textContainer?.containerSize = NSSize(width: wrap ? textWidth : 100_000, height: 100_000_000)
    }

    var textWidth: CGFloat { max(12, scroll.contentSize.width - 2 * text.textContainerInset.width) }

    func fitDocument(wrap: Bool, estimatedWidth: CGFloat = 0) {
        guard let manager = text.layoutManager, let container = text.textContainer else { return }
        let used: NSSize
        if let geometry = text.viewportGeometry {
            if !wrap { container.containerSize.width = max(100_000, estimatedWidth + 16) }
            used = NSSize(width: estimatedWidth, height: geometry.height + geometry.lineHeight)
        } else {
            manager.ensureLayout(for: container)
            let rect = manager.usedRect(for: container)
            used = NSSize(width: rect.maxX, height: rect.maxY)
        }
        let viewport = scroll.contentSize
        text.setFrameSize(NSSize(width: wrap ? viewport.width : max(viewport.width, used.width + 16),
                                height: max(viewport.height, ceil(used.height) + 12)))
        ruler.needsDisplay = true
        text.needsDisplay = true
    }

    func setOriginY(_ y: CGFloat) {
        let clip = scroll.contentView
        let frame = NSRect(x: clip.bounds.minX, y: y, width: clip.bounds.width, height: clip.bounds.height)
        let point = clip.constrainBoundsRect(frame).origin
        if abs(clip.bounds.minY - point.y) > 0.5 {
            clip.scroll(to: point)
            scroll.reflectScrolledClipView(clip)
        }
        ruler.needsDisplay = true
    }

    func refreshLineNumbers() {
        ruler.needsDisplay = true
        text.needsDisplay = true
    }

    func reveal(_ part: Int) {
        guard let row = text.marks.firstIndex(where: { $0.part == part }) else { return }
        let location: NSRect
        if let bounds = text.viewportBounds(for: row) {
            location = bounds
        } else {
            guard let manager = text.layoutManager, let container = text.textContainer else { return }
            let glyphs = manager.glyphRange(forCharacterRange: text.marks[row].range, actualCharacterRange: nil)
            guard glyphs.length > 0 else { return }
            location = manager.boundingRect(forGlyphRange: glyphs, in: container)
        }
        let viewport = scroll.contentView.bounds
        if location.minY < viewport.minY || location.maxY > viewport.maxY - 20 {
            setOriginY(max(0, location.minY - 32))
        }
    }

    func anchors(_ characters: [Int]) -> [CGFloat] {
        if let geometry = text.viewportGeometry {
            return characters.map { index in
                text.row(for: index).map(geometry.position) ?? geometry.height
            } + [geometry.height]
        }
        guard let manager = text.layoutManager, let container = text.textContainer else { return [] }
        let height = manager.usedRect(for: container).maxY
        let length = text.textStorage?.length ?? 0
        let start = characters.map { index -> CGFloat in
            guard index < length else { return height }
            let glyph = manager.glyphRange(forCharacterRange: NSRange(location: index, length: 1),
                                           actualCharacterRange: nil)
            let rect = manager.boundingRect(forGlyphRange: glyph, in: container)
            return rect.minY
        }
        return start + [height]
    }

    @objc private func pathPressed() {
        guard filePath != nil else { onPath?(); return }
        let menu = NSMenu()
        let reveal = NSMenuItem(title: "Reveal in Finder", action: #selector(revealInFinder), keyEquivalent: "")
        reveal.target = self
        menu.addItem(reveal)
        if onPath != nil {
            let replace = NSMenuItem(title: "Choose Another File…", action: #selector(chooseAnother), keyEquivalent: "")
            replace.target = self
            menu.addItem(replace)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: path.bounds.height), in: path)
    }

    @objc private func revealInFinder() {
        if let filePath {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: filePath)])
        }
    }

    @objc private func chooseAnother() { onPath?() }
}

final class NativeMergeView: NSView, NSTextViewDelegate, NSTextStorageDelegate, NSSplitViewDelegate {
    private let split = NSSplitView()
    private let panes = (0..<3).map(MergePane.init(side:))
    private var source: MergeSurface?
    private var boundsObservers: [NSObjectProtocol] = []
    private var lastWidths: [Int] = []
    private var reflow: DispatchWorkItem?
    private var draftReflow: DispatchWorkItem?
    private var draftViewport: MergeDraftViewport?
    private var draftMovedFrom: Int?
    private var synced = false
    private var didSize = false
    private var regionAnchors = (0..<3).map { _ in [CGFloat]() }

    init() {
        super.init(frame: .zero)
        split.isVertical = true
        split.dividerStyle = .thin
        split.delegate = self
        addSubview(split)
        for pane in panes {
            split.addArrangedSubview(pane)
            boundsObservers.append(NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification, object: pane.scroll.contentView, queue: .main
            ) { [weak self, weak pane] _ in
                guard let pane else { return }
                self?.synchronize(from: pane)
            })
        }
        panes[1].text.delegate = self
        panes[1].text.textStorage?.delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    deinit {
        draftReflow?.cancel()
        for observer in boundsObservers { NotificationCenter.default.removeObserver(observer) }
    }

    override func layout() {
        super.layout()
        split.frame = bounds
        if !didSize, bounds.width > 240 {
            didSize = true
            split.adjustSubviews()
            if source?.layout == .unified {
                split.setPosition(bounds.width / 2, ofDividerAt: 0)
            } else {
                split.setPosition(bounds.width / 3, ofDividerAt: 0)
                split.setPosition(bounds.width * 2 / 3, ofDividerAt: 1)
            }
        }
        for side in visibleSides { panes[side].layoutSubtreeIfNeeded() }
        scheduleReflow()
    }

    func splitViewDidResizeSubviews(_ notification: Notification) { scheduleReflow() }

    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposedMinimumPosition: CGFloat,
                   ofSubviewAt dividerIndex: Int) -> CGFloat {
        let leading = dividerIndex == 0 ? 0 : panes[0].frame.maxX
        return max(proposedMinimumPosition, leading + 145)
    }

    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposedMaximumPosition: CGFloat,
                   ofSubviewAt dividerIndex: Int) -> CGFloat {
        let trailing = dividerIndex == 1 || source?.layout == .unified ? split.bounds.width : panes[2].frame.minX
        return min(proposedMaximumPosition, trailing - 145)
    }

    func update(_ source: MergeSurface) {
        let previous = self.source
        self.source = source
        if source.layout != previous?.layout {
            let unified = source.layout == .unified
            if unified, panes[2].superview != nil {
                split.removeArrangedSubview(panes[2])
                panes[2].removeFromSuperview()
            } else if !unified, panes[2].superview == nil {
                split.addArrangedSubview(panes[2])
            }
            panes[1].scroll.hasVerticalScroller = unified
            didSize = false
            lastWidths = []
            self.needsLayout = true
            if bounds.width > 240 { layoutSubtreeIfNeeded() }
        }
        let needsLayout = previous.map {
            !source.content.sameProjection(as: $0.content) || source.wrap != $0.wrap
                || source.numbers != $0.numbers
                || source.appearance != $0.appearance || source.names != $0.names || source.layout != $0.layout
                || source.theme != $0.theme
        } ?? true
        for (side, pane) in panes.enumerated() {
            let alternatives = side == 0 && source.layout == .unified
            pane.title(alternatives ? "Versions A and B" : source.names[side],
                       filePath: alternatives ? nil : source.paths[side])
            pane.text.showsSourceLabels = alternatives
            pane.text.palette = source.palette
            pane.text.activePart = source.activePart
            pane.text.allowActions = !source.content.busy
            pane.text.onSelect = { [weak self] index in self?.source?.select(index) }
            pane.text.onNavigate = source.navigate
            if side == 1 {
                pane.text.onEdit = source.content.editable ? source.edit : nil
            } else {
                pane.onPath = alternatives ? nil : { [weak self] in self?.source?.chooseFile(side) }
                pane.text.onKeep = { [weak self] index, pickedSide in self?.source?.keep(index, pickedSide) }
            }
        }
        if needsLayout || (!source.showsDraft && previous?.showsDraft != source.showsDraft) {
            render()
        } else if source.showsDraft && (previous?.showsDraft != true || panes[1].text.string != source.content.draft.text) {
            let pane = panes[1]
            let y = pane.scroll.contentView.bounds.minY
            synced = true
            renderDraft(source, pane: pane)
            pane.fitDocument(wrap: source.wrap, estimatedWidth: draftViewport?.estimatedWidth ?? 0)
            pane.setOriginY(y)
            synced = false
        } else {
            for pane in panes { pane.text.needsDisplay = true }
        }
        panes[1].text.isEditable = source.editing && source.content.editable && !source.content.busy
        if previous?.editing != true, source.editing {
            window?.makeFirstResponder(panes[1].text)
        }
        if previous?.activePart != source.activePart || previous?.jump != source.jump,
           let active = source.activePart, !source.editing {
            synced = true
            for side in visibleSides { panes[side].reveal(active) }
            synced = false
        }
    }

    func textDidChange(_ notification: Notification) {
        guard let editor = notification.object as? NSTextView, let source, source.editing else { return }
        let pane = panes[1]
        pane.refreshLineNumbers()
        draftReflow?.cancel()
        if let draftViewport {
            let length = editor.textStorage?.length ?? 0
            if let start = draftMovedFrom, start < length {
                editor.layoutManager?.invalidateLayout(forCharacterRange: NSRange(location: start, length: length - start),
                                                       actualCharacterRange: nil)
            }
            draftMovedFrom = nil
            pane.fitDocument(wrap: source.wrap, estimatedWidth: draftViewport.estimatedWidth)
        } else {
            let task = DispatchWorkItem { [weak self] in
                guard let self, let source = self.source, source.editing else { return }
                self.panes[1].fitDocument(wrap: source.wrap)
            }
            draftReflow = task
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(150), execute: task)
        }
        source.updateDraft(editor.string)
    }

    func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions,
                     range editedRange: NSRange, changeInLength delta: Int) {
        guard !synced, source?.editing == true, editedMask.contains(.editedCharacters) else { return }
        let editor = panes[1].text
        let text = textStorage.string as NSString
        let edit = editor.indexDraft(text, after: editedRange, delta: delta)
        if var draftViewport {
            let moved = draftViewport.update(editor.marks, text: text, edit: edit)
            self.draftViewport = draftViewport
            editor.installGeometry(draftViewport.geometry(count: editor.marks.count), ranges: editor.marks.map(\.range))
            if moved || edit == nil {
                let row = edit?.after.lowerBound ?? 0
                let start = editor.marks.indices.contains(row) ? editor.marks[row].range.location : text.length
                draftMovedFrom = min(draftMovedFrom ?? start, start)
            }
        }
    }

    private var visibleSides: [Int] { source?.layout == .unified ? [0, 1] : [0, 1, 2] }
    private var widths: [Int] { visibleSides.map { Int(panes[$0].scroll.contentSize.width) } }

    private func scheduleReflow() {
        guard source != nil, widths.allSatisfy({ $0 > 30 }), lastWidths != widths else { return }
        reflow?.cancel()
        let task = DispatchWorkItem { [weak self] in
            guard let self, self.lastWidths != self.widths else { return }
            self.render()
        }
        reflow = task
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(28), execute: task)
    }

    private func synchronize(from pane: MergePane) {
        guard !synced, let source, !source.editing,
              let index = panes.firstIndex(where: { $0 === pane }), visibleSides.contains(index) else { return }
        synced = true
        let y = pane.scroll.contentView.bounds.minY
        for side in visibleSides where side != index {
            guard !source.showsDraft || (index != 1 && side != 1) else { continue }
            let position = source.layout == .blocks ? y : correspondingY(y, from: index, to: side)
            panes[side].setOriginY(position)
        }
        synced = false
    }

    private func correspondingY(_ y: CGFloat, from: Int, to: Int) -> CGFloat {
        let current = regionAnchors[from]
        let target = regionAnchors[to]
        guard current.count > 1, current.count == target.count else { return y }
        var low = 0
        var high = current.count - 1
        while low + 1 < high {
            let mid = (low + high) / 2
            if current[mid] <= y { low = mid } else { high = mid }
        }
        let span = max(1, current[high] - current[low])
        let fraction = min(1, max(0, (y - current[low]) / span))
        return target[low] + fraction * (target[high] - target[low])
    }

    private func render() {
        guard let source, widths.allSatisfy({ $0 > 30 }) else { return }
        draftReflow?.cancel()
        if !source.showsDraft { draftViewport = nil }
        synced = true
        let positions = panes.map { $0.scroll.contentView.bounds.minY }
        for side in visibleSides {
            panes[side].prepare(wrap: source.wrap, numbers: source.numbers, appearance: source.appearance,
                                background: source.editorBackground, chrome: source.theme?.chrome)
        }
        lastWidths = widths
        let projection = MergeProjection(source: source, textWidths: panes.map(\.textWidth))
        let documents = projection.render()
        for side in visibleSides {
            let pane = panes[side]
            let document = documents[side]
            let estimatedWidth: CGFloat
            if side == 1, source.showsDraft {
                renderDraft(source, pane: pane)
                estimatedWidth = draftViewport?.estimatedWidth ?? 0
            } else {
                let position = pane.text.selectedRange().location
                let geometry = projection.geometry(for: document)
                pane.text.marks = document.marks
                pane.text.installGeometry(geometry, ranges: geometry == nil ? [] : document.marks.map(\.range))
                pane.text.textStorage?.setAttributedString(document.text)
                let length = document.text.length
                pane.text.setSelectedRange(NSRange(location: min(position, length), length: 0))
                estimatedWidth = projection.width(of: document)
            }
            pane.fitDocument(wrap: source.wrap, estimatedWidth: estimatedWidth)
            regionAnchors[side] = source.layout == .blocks || (side == 1 && source.showsDraft)
                ? [] : pane.anchors(document.starts)
            pane.setOriginY(positions[side])
        }
        if let active = source.activePart, !source.editing, positions.allSatisfy({ $0 == 0 }) {
            for side in visibleSides { panes[side].reveal(active) }
        }
        synced = false
    }

    private func renderDraft(_ source: MergeSurface, pane: MergePane) {
        draftReflow?.cancel()
        draftMovedFrom = nil
        let text = source.content.draft.text as NSString
        pane.text.indexDraft(text)
        if pane.text.marks.count >= 12_000 {
            var viewport = MergeDraftViewport(appearance: source.appearance, wrap: source.wrap, width: pane.textWidth)
            _ = viewport.update(pane.text.marks, text: text)
            draftViewport = viewport
            pane.text.installGeometry(viewport.geometry(count: pane.text.marks.count), ranges: pane.text.marks.map(\.range))
        } else {
            draftViewport = nil
            pane.text.installGeometry(nil)
        }
        let style: [NSAttributedString.Key: Any] = [
            .font: source.appearance.nsFont, .paragraphStyle: source.appearance.paragraph,
            .foregroundColor: source.editorForeground,
        ]
        if pane.text.string != source.content.draft.text || !pane.text.isEditable {
            let selection = pane.text.selectedRange()
            let exact = NSAttributedString(string: source.content.draft.text, attributes: style)
            pane.text.textStorage?.setAttributedString(exact)
            let position = min(selection.location, exact.length)
            pane.text.setSelectedRange(NSRange(location: position, length: min(selection.length, exact.length - position)))
        } else if let storage = pane.text.textStorage, storage.length > 0,
                  NSDictionary(dictionary: storage.attributes(at: 0, effectiveRange: nil)) != NSDictionary(dictionary: style) {
            storage.setAttributes(style, range: NSRange(location: 0, length: storage.length))
        }
        pane.text.typingAttributes = style
    }
}

@MainActor
private struct MergeProjection {
    struct Document {
        let text = NSMutableAttributedString()
        var plainText = ""
        var length = 0
        var marks: [MergeMark] = []
        var starts: [Int] = []
        var line = 1
        var wraps: [TextRowWrap] = []
        var heights: [Int] = []
        var longestLine = 0
    }

    let source: MergeSurface
    let textWidths: [CGFloat]

    private var usesViewport: Bool {
        var count = 0
        let otherLineBreaks = CharacterSet.newlines.subtracting(CharacterSet(charactersIn: "\r\n"))
        for region in source.content.regions {
            let sides = [region.a, region.output, region.b]
            if sides.contains(where: { $0.rangeOfCharacter(from: otherLineBreaks) != nil }) { return false }
            if count < 12_000 {
                count += sides.map { text in
                    text.utf8.reduce(into: 0) { if $1 == 10 || $1 == 13 { $0 += 1 } }
                }.max() ?? 0
            }
        }
        return count >= 12_000
    }

    func geometry(for document: Document) -> TextViewportGeometry? {
        guard document.marks.count > 0 else { return nil }
        let height = source.appearance.lineHeight
        if !document.wraps.isEmpty {
            return TextViewportGeometry(lineHeight: height, rows: document.wraps,
                                        alignedHeights: document.heights.isEmpty ? nil : document.heights)
        }
        guard document.longestLine > 0 else { return nil }
        return TextViewportGeometry(lineHeight: height, count: document.marks.count)
    }

    func width(of document: Document) -> CGFloat {
        let cell = ("W" as NSString).size(withAttributes: [.font: source.appearance.nsFont]).width
        return CGFloat(document.longestLine) * cell * 1.3
    }

    func render() -> [Document] {
        var output = (0..<3).map { _ in Document() }
        let appearance = source.appearance
        let languages = source.names.enumerated().map { side, name in
            let detected = TextLanguage.detect(side == 1 && source.paths[1] == nil ? source.names[0] : name)
            return TextHighlighter(language: detected, theme: appearance.syntaxTheme, palette: source.theme?.colors)
        }
        let paragraph = appearance.paragraph
        let font = appearance.nsFont
        let lineHeight = appearance.lineHeight
        let viewport = usesViewport
        let syntax = appearance.syntax && languages.contains { $0.language != .plain }
        let bulk = viewport && !syntax
        let measurer = source.wrap ? TextWrapMeasurer(appearance: appearance) : nil
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font, .paragraphStyle: paragraph, .foregroundColor: source.editorForeground,
        ]
        var syntaxStates = languages.map { _ in TextHighlighter.State() }
        var unifiedLineB = 1
        func styled(_ text: String, from side: Int, hasLine: Bool = true) -> NSMutableAttributedString {
            let fragment = NSMutableAttributedString(string: text + "\n", attributes: attributes)
            if syntax, hasLine { languages[side].decorate(fragment, state: &syntaxStates[side]) }
            return fragment
        }
        func append(_ text: String, to side: Int, number: Int?, conflict: Int?, tone: ChangeKind?,
                    warning: Bool, branch: Int?, wrap: TextRowWrap? = nil, aligned: Int? = nil,
                    hasLine: Bool = true) {
            let range = NSRange(location: output[side].length, length: text.utf16.count + 1)
            let measured = wrap ?? (viewport ? measurer?.measure(text, width: textWidths[side]) : nil)
            if bulk {
                output[side].plainText.append(text)
                output[side].plainText.append("\n")
            } else {
                let from = source.layout == .unified && branch == 2 ? 2 : side
                let fragment = styled(text, from: from, hasLine: hasLine)
                if !viewport, let measured, let aligned, measured.lineCount < aligned,
                   let spaced = paragraph.mutableCopy() as? NSMutableParagraphStyle {
                    spaced.paragraphSpacing = lineHeight * CGFloat(aligned - measured.lineCount)
                    fragment.addAttribute(.paragraphStyle, value: spaced,
                                          range: NSRange(location: 0, length: fragment.length))
                }
                output[side].text.append(fragment)
            }
            if viewport, let measured {
                output[side].wraps.append(measured)
                if let aligned { output[side].heights.append(aligned) }
            } else if viewport {
                let columns = estimatedTextColumns(text, tabWidth: appearance.tabWidth)
                output[side].longestLine = max(output[side].longestLine, max(1, columns))
            }
            output[side].length += range.length
            output[side].marks.append(MergeMark(range: range, number: number, part: conflict, tone: tone,
                                                warning: warning, sourceSide: branch))
        }
        for region in source.content.regions {
            for side in 0..<3 { output[side].starts.append(output[side].length) }
            let columns = [region.a, region.output, region.b].map(lines)
            let choice = region.index.flatMap { source.content.choices[$0] }
            let warning = region.index != nil && choice == nil
            let tones = tones(for: region, choice: choice)
            if source.layout == .unified {
                let sameAlternatives = region.a == region.b
                let beforeA = syntaxStates[0]
                let beforeB = syntaxStates[2]
                for text in columns[0] {
                    append(text, to: 0, number: output[0].line, conflict: region.index,
                           tone: tones[0], warning: warning, branch: sameAlternatives ? nil : 0)
                    output[0].line += 1
                }
                for text in columns[2] {
                    if !sameAlternatives {
                        append(text, to: 0, number: unifiedLineB, conflict: region.index,
                               tone: tones[2], warning: warning, branch: 2)
                    } else if syntax, (beforeA != beforeB || languages[0].language != languages[2].language) {
                        _ = styled(text, from: 2)
                    }
                    unifiedLineB += 1
                }
                if sameAlternatives, beforeA == beforeB, languages[0].language == languages[2].language {
                    syntaxStates[2] = syntaxStates[0]
                }
                for text in columns[1] {
                    append(text, to: 1, number: output[1].line, conflict: region.index,
                           tone: tones[1], warning: warning, branch: nil)
                    output[1].line += 1
                }
                continue
            }
            if source.layout == .fluid {
                for side in 0..<3 {
                    for text in columns[side] {
                        append(text, to: side, number: output[side].line, conflict: region.index,
                               tone: tones[side], warning: warning, branch: side == 1 ? nil : side)
                        output[side].line += 1
                    }
                }
                continue
            }
            let count = columns.map(\.count).max() ?? 0
            for offset in 0..<count {
                let existing = columns.map { $0.indices.contains(offset) }
                let texts = (0..<3).map { existing[$0] ? columns[$0][offset] : "" }
                let wraps = measurer.map { measurer in
                    texts.enumerated().map { side, text in measurer.measure(text, width: textWidths[side]) }
                }
                let height = wraps?.map(\.lineCount).max()
                for side in 0..<3 {
                    let number = existing[side] ? output[side].line : nil
                    append(texts[side], to: side, number: number, conflict: region.index, tone: tones[side],
                           warning: warning, branch: side == 1 ? nil : side, wrap: wraps?[side], aligned: height,
                           hasLine: existing[side])
                    if existing[side] { output[side].line += 1 }
                }
            }
        }
        if bulk {
            for side in 0..<3 {
                output[side].text.setAttributedString(NSAttributedString(string: output[side].plainText,
                                                                        attributes: attributes))
                output[side].plainText = ""
            }
        }
        return output
    }

    private func lines(_ string: String) -> [String] {
        if string.isEmpty { return [] }
        let text = string as NSString
        var lines: [String] = []
        var location = 0
        while location < text.length {
            var end = 0
            var contentEnd = 0
            text.getLineStart(nil, end: &end, contentsEnd: &contentEnd, for: NSRange(location: location, length: 0))
            lines.append(text.substring(with: NSRange(location: location, length: contentEnd - location)))
            location = end
        }
        return lines
    }

    private func tones(for region: MergeRegion, choice: MergeChoice?) -> [ChangeKind?] {
        let values = [region.a, region.output, region.b]
        if region.a == region.b && region.b == region.output { return [nil, nil, nil] }
        if region.index != nil, let choice {
            return values.enumerated().map { side, text in
                if side == 1 { return text.isEmpty ? nil : .added }
                if text.isEmpty { return nil }
                let kept = choice == .aThenB || choice == .bThenA || (side == 0 ? choice == .a : choice == .b)
                return kept ? .added : .removed
            }
        }
        return values.enumerated().map { side, text in
            let other = side == 0 ? region.b : region.a
            if side == 1 { return text.isEmpty ? nil : (region.a.isEmpty || region.b.isEmpty ? .added : .modified) }
            if text == other || text.isEmpty { return nil }
            if region.output == text { return other.isEmpty ? .added : .modified }
            return region.output.isEmpty ? .removed : .modified
        }
    }
}
