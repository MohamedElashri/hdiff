import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct FolderOutlineEntry: Equatable {
    let row: FolderRow
    let expanded: Bool
    let expandable: Bool
    let action: FolderAction?
    let inheritedSide: Int?
    let partialSides: Set<Int>
    let deletedByClone: Bool
    let copyError: String?

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.row.path == rhs.row.path && lhs.row.kind == rhs.row.kind &&
        lhs.row.left == rhs.row.left && lhs.row.right == rhs.row.right &&
        lhs.row.modified == rhs.row.modified && lhs.row.sizes == rhs.row.sizes &&
        lhs.row.error == rhs.row.error && lhs.expanded == rhs.expanded &&
        lhs.expandable == rhs.expandable && lhs.action == rhs.action &&
        lhs.inheritedSide == rhs.inheritedSide && lhs.partialSides == rhs.partialSides &&
        lhs.deletedByClone == rhs.deletedByClone && lhs.copyError == rhs.copyError
    }

    var depth: Int { row.path.lazy.filter { $0 == "/" }.count }
    var path: String { row.path }

    func kind(for side: Int) -> EntryKind? { side == 0 ? row.left : row.right }

    func permitsCopy(from side: Int) -> Bool {
        guard row.kind != .same, inheritedSide == nil, action?.isClone != true,
              let from = kind(for: side), from != .other else { return false }
        return kind(for: 1 - side).map { $0 == from } ?? true
    }

    func permitsClone(from side: Int) -> Bool {
        kind(for: side) == .directory && inheritedSide == nil
    }
}

struct FolderOutline: NSViewRepresentable {
    @Environment(\.comparisonTheme) private var comparisonTheme
    let entries: [FolderOutlineEntry]
    let selection: String?
    let selectionSide: Int
    let copying: Bool
    let palette: ChangePalette
    let largeIcons: Bool
    let largerText: Bool
    let alternatingRows: Bool
    let select: (String?, Int) -> Void
    let disclose: (String) -> Void
    let open: (FolderRow) -> Void
    let quickLook: (Int) -> Void
    let properties: () -> Void
    let stage: (FolderOutlineEntry, Int, Bool) -> Void
    let unstage: (FolderRow) -> Void
    let fileURL: (FolderRow, Int) -> URL?

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = FolderOutlineScroll()
        let outline = FolderOutlineTable()
        scroll.documentView = outline
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        outline.style = .plain
        outline.selectionHighlightStyle = .regular
        outline.autosaveName = nil
        outline.allowsColumnReordering = false
        outline.allowsColumnResizing = false
        outline.allowsMultipleSelection = false
        outline.allowsEmptySelection = true
        outline.columnAutoresizingStyle = .noColumnAutoresizing
        outline.intercellSpacing = .zero
        outline.gridStyleMask = []
        outline.backgroundColor = .textBackgroundColor
        outline.setAccessibilityLabel("Folder comparison")
        for column in Column.allCases {
            let tableColumn = NSTableColumn(identifier: column.identifier)
            let header = FolderOutlineHeaderCell(textCell: column.title)
            header.leading = column.isName ? 40 : 4
            header.font = .systemFont(ofSize: 11, weight: .semibold)
            tableColumn.headerCell = header
            tableColumn.minWidth = 0
            tableColumn.resizingMask = []
            outline.addTableColumn(tableColumn)
        }
        outline.headerView?.frame.size.height = 24
        outline.delegate = context.coordinator
        outline.dataSource = context.coordinator
        outline.target = context.coordinator
        outline.doubleAction = #selector(Coordinator.openSelection)
        outline.interaction = context.coordinator
        context.coordinator.outline = outline
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.update(self, background: comparisonTheme?.canvas ?? .textBackgroundColor,
                                   header: comparisonTheme?.chrome)
    }

    fileprivate enum Column: String, CaseIterable {
        case nameA, dateA, sizeA, gutter, nameB, dateB, sizeB

        var identifier: NSUserInterfaceItemIdentifier { .init(rawValue) }

        var side: Int { self == .nameB || self == .dateB || self == .sizeB ? 1 : 0 }

        var title: String {
            switch self {
            case .nameA, .nameB: "Name"
            case .dateA, .dateB: "Date Modified"
            case .sizeA, .sizeB: "Size"
            case .gutter: ""
            }
        }

        var isName: Bool { self == .nameA || self == .nameB }
        var isSize: Bool { self == .sizeA || self == .sizeB }
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        private var content: FolderOutline
        private var entries: [FolderOutlineEntry] = []
        private var selectedSide: Int
        private var applyingSelection = false
        private var hoveredRow = -1
        private var icons: [String: NSImage] = [:]
        private var menuEntry: FolderOutlineEntry?
        private var menuSide = 0
        fileprivate weak var outline: FolderOutlineTable?

        init(_ content: FolderOutline) {
            self.content = content
            selectedSide = content.selectionSide
        }

        func update(_ updated: FolderOutline, background: NSColor, header: NSColor?) {
            guard let outline else { return }
            let needsReload = entries != updated.entries || content.copying != updated.copying ||
                content.largeIcons != updated.largeIcons || content.largerText != updated.largerText ||
                content.alternatingRows != updated.alternatingRows || content.palette != updated.palette ||
                outline.backgroundColor != background
            content = updated
            outline.backgroundColor = background
            for column in outline.tableColumns {
                (column.headerCell as? FolderOutlineHeaderCell)?.tint = header
            }
            outline.headerView?.needsDisplay = true
            selectedSide = updated.selectionSide
            applyingSelection = true
            defer { applyingSelection = false }
            if needsReload {
                entries = updated.entries
                outline.rowHeight = updated.largeIcons || updated.largerText ? 25 : 21
                outline.reloadData()
            }
            let index = updated.selection.flatMap { path in entries.firstIndex { $0.path == path } }
            if let index, outline.selectedRow != index {
                outline.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            } else if index == nil, outline.selectedRow != -1 {
                outline.deselectAll(nil)
            }
        }

        func numberOfRows(in tableView: NSTableView) -> Int { entries.count }

        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
            let identifier = NSUserInterfaceItemIdentifier("folderOutlineRow")
            let rowView = tableView.makeView(withIdentifier: identifier, owner: nil) as? FolderOutlineRowView
                ?? FolderOutlineRowView()
            rowView.identifier = identifier
            rowView.outline = tableView
            rowView.status = entries[row].row.kind
            rowView.deletedByClone = entries[row].deletedByClone
            rowView.palette = content.palette
            rowView.alternating = content.alternatingRows && row.isMultiple(of: 2)
            return rowView
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard let tableColumn, let column = Column(rawValue: tableColumn.identifier.rawValue) else { return nil }
            let item = entries[row]
            if column == .gutter {
                let gutter = tableView.makeView(withIdentifier: column.identifier, owner: nil) as? FolderOutlineGutter
                    ?? FolderOutlineGutter()
                gutter.identifier = column.identifier
                gutter.configure(item, hinted: row == hoveredRow || row == tableView.selectedRow,
                                 enabled: !content.copying) { [weak self] side in
                    self?.performStage(item, side: side, option: NSApp.currentEvent?.modifierFlags.contains(.option) == true)
                }
                return gutter
            }
            let cell = tableView.makeView(withIdentifier: column.identifier, owner: nil) as? FolderOutlineCell
                ?? FolderOutlineCell()
            cell.identifier = column.identifier
            cell.prepare(size: content.largerText ? 13 : 12)
            if column.isName {
                configureName(cell, entry: item, side: column.side)
            } else {
                configureMetadata(cell, entry: item, side: column.side, size: column.isSize)
            }
            return cell
        }

        private func configureName(_ cell: FolderOutlineCell, entry: FolderOutlineEntry, side: Int) {
            guard let kind = entry.kind(for: side) else { return }
            cell.name = entry.row.name
            cell.toolTip = entry.row.error ?? entry.path
            cell.indent = min(84, CGFloat(entry.depth) * 13)
            cell.icon = icon(for: kind, name: entry.row.name)
            cell.iconSize = content.largeIcons ? 18 : 14
            if kind == .directory, entry.expandable {
                cell.setDisclosure(expanded: entry.expanded) { [weak self] in self?.content.disclose(entry.path) }
            }
            if entry.row.kind != .same {
                cell.status = entry.row.kind
                cell.statusColor = content.palette.color(entry.row.kind)
            }
            if entry.deletedByClone {
                cell.status = .removed
                cell.statusColor = .systemRed
                cell.deleteBadge = true
            }
        }

        private func configureMetadata(_ cell: FolderOutlineCell, entry: FolderOutlineEntry, side: Int, size: Bool) {
            let row = entry.row
            guard entry.kind(for: side) != nil else { return }
            let values: [Int64?] = size ? row.sizes.map { $0.map(Int64.init) }
                : (row.modified ?? [nil, nil]).map { $0.flatMap(Int64.init(exactly:)) }
            guard let value = values[side] else { return }
            let other = values[1 - side]
            let different = other.map { value != $0 } ?? false
            cell.metadata = size ? Self.byteFormat.string(fromByteCount: value) : Self.dateString(value)
            if size { cell.toolTip = value.formatted() + " bytes" }
            else { cell.toolTip = Date(timeIntervalSince1970: Double(value)).formatted() }
            cell.label.alignment = size ? .right : .left
            cell.label.font = .monospacedDigitSystemFont(ofSize: content.largerText ? 13 : 12,
                                                        weight: different ? .semibold : .regular)
            cell.label.textColor = other.map { value > $0 } == true
                ? content.palette.color(.modified) : .secondaryLabelColor
        }

        private static let byteFormat: ByteCountFormatter = {
            let format = ByteCountFormatter()
            format.countStyle = .file
            return format
        }()

        private static func dateString(_ timestamp: Int64) -> String {
            let date = Date(timeIntervalSince1970: Double(timestamp))
            let calendar = Calendar.current
            let time = date.formatted(date: .omitted, time: .shortened)
            if calendar.isDateInToday(date) { return String(localized: "Today, \(time)") }
            if calendar.isDateInYesterday(date) { return String(localized: "Yesterday, \(time)") }
            return date.formatted(date: .abbreviated, time: .shortened)
        }

        private func icon(for kind: EntryKind, name: String) -> NSImage {
            let fileExtension = (name as NSString).pathExtension
            let key = kind.rawValue + ":" + fileExtension.lowercased()
            if let image = icons[key] { return image }
            let type: UTType = switch kind {
            case .directory: .folder
            case .link: .symbolicLink
            case .file, .other: UTType(filenameExtension: fileExtension) ?? .data
            }
            let image = NSWorkspace.shared.icon(for: type)
            icons[key] = image
            return image
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !applyingSelection, let outline else { return }
            let row = entry(at: outline.selectedRow)
            if let row, row.kind(for: selectedSide) == nil { selectedSide = 1 - selectedSide }
            content.select(row?.path, selectedSide)
            updateHints()
        }

        fileprivate func interact(at point: NSPoint) {
            guard let outline else { return }
            let column = outline.column(at: point)
            guard Column.allCases.indices.contains(column), Column.allCases[column] != .gutter,
                  let entry = entry(at: outline.row(at: point)) else { return }
            selectedSide = Column.allCases[column].side
            if entry.kind(for: selectedSide) == nil { selectedSide = 1 - selectedSide }
            content.select(entry.path, selectedSide)
        }

        fileprivate func hover(at point: NSPoint?) {
            let newRow = point.flatMap { outline?.row(at: $0) } ?? -1
            guard hoveredRow != newRow else { return }
            hoveredRow = newRow
            updateHints()
        }

        private func updateHints() {
            guard let outline else { return }
            let visible = outline.rows(in: outline.visibleRect)
            guard visible.location != NSNotFound, visible.length > 0 else { return }
            for index in visible.location..<min(entries.count, NSMaxRange(visible)) {
                if let gutter = outline.view(atColumn: 3, row: index, makeIfNecessary: false) as? FolderOutlineGutter {
                    gutter.hinted = index == hoveredRow || index == outline.selectedRow
                }
            }
        }

        private func entry(at row: Int) -> FolderOutlineEntry? {
            entries.indices.contains(row) ? entries[row] : nil
        }

        @objc func openSelection() {
            guard let outline, let entry = entry(at: outline.selectedRow) else { return }
            content.open(entry.row)
        }

        fileprivate func key(_ event: NSEvent) -> Bool {
            guard let outline, let item = entry(at: outline.selectedRow) else { return false }
            let flags = event.modifierFlags.intersection([.command, .option, .shift, .control])
            switch (event.keyCode, flags) {
            case (49, []), (16, .command): content.quickLook(selectedSide)
            case (34, .command): content.properties()
            case (36, []), (76, []): content.open(item.row)
            case (123, []), (124, []):
                guard item.expandable, item.expanded == (event.keyCode == 123) else { return false }
                content.disclose(item.path)
            default: return false
            }
            return true
        }

        private func performStage(_ entry: FolderOutlineEntry, side: Int, option: Bool) {
            if entry.action?.isClone == true && entry.action?.side == side && !option {
                content.unstage(entry.row)
            } else {
                content.stage(entry, side, option)
            }
        }

        fileprivate func contextMenu(at point: NSPoint) -> NSMenu? {
            guard let outline else { return nil }
            let row = outline.row(at: point)
            guard let item = entry(at: row) else { return nil }
            interact(at: point)
            outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            menuEntry = item
            menuSide = selectedSide
            let menu = NSMenu()
            menu.autoenablesItems = false
            let compares = item.row.canPreview || item.row.left == .directory && item.row.right == .directory
            insert("Open Comparison in Tab", .open, enabled: compares, into: menu)
            insert("Quick Look", .quickLook, into: menu)
            insert("Show Properties", .properties, into: menu)
            if content.fileURL(item.row, menuSide) != nil {
                menu.addItem(.separator())
                insert("Open in Default App", .openFile, into: menu)
                insert("Reveal in Finder", .reveal, into: menu)
                insert("Copy Path", .copyPath, into: menu)
            }
            guard !content.copying, item.inheritedSide == nil else { return menu }
            menu.addItem(.separator())
            if item.permitsCopy(from: 0) { insert("Copy A to B", .copyA, into: menu) }
            if item.permitsCopy(from: 1) { insert("Copy B to A", .copyB, into: menu) }
            if item.permitsClone(from: 0) { insert("Clone A to B…", .cloneA, into: menu) }
            if item.permitsClone(from: 1) { insert("Clone B to A…", .cloneB, into: menu) }
            if item.action != nil || !item.partialSides.isEmpty { insert("Clear Copy Direction", .unstage, into: menu) }
            if menu.items.last?.isSeparatorItem == true { menu.removeItem(at: menu.items.count - 1) }
            return menu
        }

        private enum MenuAction: Int {
            case open, quickLook, properties, openFile, reveal, copyPath, copyA, copyB, cloneA, cloneB, unstage
        }

        private func insert(_ title: String, _ action: MenuAction, enabled: Bool = true, into menu: NSMenu) {
            let item = NSMenuItem(title: title, action: #selector(menuAction), keyEquivalent: "")
            item.tag = action.rawValue
            item.target = self
            item.isEnabled = enabled
            menu.addItem(item)
        }

        @objc private func menuAction(_ sender: NSMenuItem) {
            guard let item = menuEntry, let action = MenuAction(rawValue: sender.tag) else { return }
            switch action {
            case .open: content.open(item.row)
            case .quickLook: content.quickLook(menuSide)
            case .properties: content.properties()
            case .openFile:
                if let url = content.fileURL(item.row, menuSide) { NSWorkspace.shared.open(url) }
            case .reveal:
                if let url = content.fileURL(item.row, menuSide) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            case .copyPath:
                if let url = content.fileURL(item.row, menuSide) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(url.path, forType: .string)
                }
            case .copyA: content.stage(item, 0, false)
            case .copyB: content.stage(item, 1, false)
            case .cloneA: content.stage(item, 0, true)
            case .cloneB: content.stage(item, 1, true)
            case .unstage: content.unstage(item.row)
            }
        }
    }
}

@MainActor
private final class FolderOutlineHeaderCell: NSTableHeaderCell {
    var leading: CGFloat = 0
    var tint: NSColor?

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView) {
        guard let tint else {
            super.draw(withFrame: cellFrame, in: controlView)
            return
        }
        tint.setFill()
        cellFrame.fill()
        drawInterior(withFrame: cellFrame, in: controlView)
        NSColor.separatorColor.setFill()
        NSRect(x: cellFrame.maxX - 0.5, y: cellFrame.minY + 4, width: 0.5,
               height: max(0, cellFrame.height - 8)).fill()
    }

    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        let inset = min(leading, cellFrame.width / 2)
        let textFrame = NSRect(x: cellFrame.minX + inset, y: cellFrame.minY,
                               width: cellFrame.width - inset, height: cellFrame.height)
        super.drawInterior(withFrame: textFrame, in: controlView)
    }
}

@MainActor
private final class FolderOutlineScroll: NSScrollView {
    private var columnWidth: CGFloat?

    override func tile() {
        super.tile()
        guard let table = documentView as? NSTableView, table.tableColumns.count == 7 else { return }
        let width = contentSize.width
        guard width >= 320, columnWidth != width else { return }
        columnWidth = width
        let gutter: CGFloat = 32
        let sideWidth = (width - gutter) / 2
        let date = min(168, max(69, floor(sideWidth * 0.31)))
        let size = min(96, max(48, floor(sideWidth * 0.16)))
        let name = sideWidth - date - size
        for (column, width) in zip(table.tableColumns, [name, date, size, gutter, name, date, size]) {
            column.width = width
        }
        table.setFrameSize(NSSize(width: width, height: table.frame.height))
    }
}

@MainActor
private final class FolderOutlineTable: NSTableView {
    weak var interaction: FolderOutline.Coordinator?
    private var hoverTracker: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTracker { removeTrackingArea(hoverTracker) }
        let tracking = NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .mouseEnteredAndExited, .mouseMoved, .inVisibleRect],
                                      owner: self)
        addTrackingArea(tracking)
        hoverTracker = tracking
    }

    override func mouseMoved(with event: NSEvent) { interaction?.hover(at: convert(event.locationInWindow, from: nil)) }
    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseExited(with event: NSEvent) { interaction?.hover(at: nil) }

    override func mouseDown(with event: NSEvent) {
        interaction?.interact(at: convert(event.locationInWindow, from: nil))
        super.mouseDown(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if interaction?.key(event) != true { super.keyDown(with: event) }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        interaction?.contextMenu(at: convert(event.locationInWindow, from: nil)) ?? super.menu(for: event)
    }
}

@MainActor
private final class FolderOutlineRowView: NSTableRowView {
    weak var outline: NSTableView?
    var status = ChangeKind.same
    var deletedByClone = false
    var palette: ChangePalette?
    var alternating = false

    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }

    private var center: NSRect {
        outline?.rect(ofColumn: 3) ?? .zero
    }

    override func drawBackground(in dirtyRect: NSRect) {
        let background = outline?.backgroundColor ?? .textBackgroundColor
        let base = alternating ? (background.blended(withFraction: 0.035, of: .labelColor) ?? background) : background
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let difference = palette?.color(status) ?? .controlAccentColor
        let intensity = palette?.intensity ?? 1
        let fraction = min(0.55, max(0, (dark ? 0.30 : 0.17) * intensity))
        let fill = status == .same ? base : (base.blended(withFraction: fraction, of: difference) ?? base)
        fill.setFill()
        bounds.fill()
        if deletedByClone {
            (base.blended(withFraction: fraction, of: .systemRed) ?? base).setFill()
            bounds.fill()
        }

        centerBackground(base: background)
        NSColor.separatorColor.withAlphaComponent(dark ? 0.22 : 0.45).setFill()
        NSRect(x: bounds.minX, y: bounds.maxY - 1, width: bounds.width, height: 1).fill()
    }

    override func drawSelection(in dirtyRect: NSRect) {
        let background = outline?.backgroundColor ?? .textBackgroundColor
        NSColor.controlAccentColor.withAlphaComponent(isEmphasized ? 0.28 : 0.15).setFill()
        bounds.fill()
        centerBackground(base: background)
        NSColor.controlAccentColor.withAlphaComponent(isEmphasized ? 0.62 : 0.31).setStroke()
        NSBezierPath(rect: bounds.insetBy(dx: 0.5, dy: 0.5)).stroke()
    }

    private func centerBackground(base: NSColor) {
        let rect = center
        let color = base.blended(withFraction: 0.08, of: .labelColor) ?? base
        color.setFill()
        NSRect(x: rect.minX, y: bounds.minY, width: rect.width, height: bounds.height).fill()
        NSColor.separatorColor.setFill()
        NSRect(x: rect.minX, y: bounds.minY, width: 1, height: bounds.height).fill()
        NSRect(x: rect.maxX - 1, y: bounds.minY, width: 1, height: bounds.height).fill()
    }
}

@MainActor
private final class FolderOutlineCell: NSTableCellView {
    let label = NSTextField(labelWithString: "")
    var name: String? { didSet { label.stringValue = name ?? metadata } }
    var metadata = "" { didSet { label.stringValue = metadata } }
    var status = ChangeKind.same
    var statusColor = NSColor.clear
    var deleteBadge = false
    var icon: NSImage? { didSet { iconView.image = icon } }
    var iconSize: CGFloat = 14
    var indent: CGFloat = 0
    private let iconView = NSImageView()
    private let disclosure = NSButton()
    private var onDisclose: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        label.lineBreakMode = .byTruncatingMiddle
        label.maximumNumberOfLines = 1
        label.allowsDefaultTighteningForTruncation = true
        label.cell?.truncatesLastVisibleLine = true
        textField = label
        iconView.imageScaling = .scaleProportionallyUpOrDown
        disclosure.isBordered = false
        disclosure.focusRingType = .none
        disclosure.target = self
        disclosure.action = #selector(toggleDisclosure)
        addSubview(label)
        addSubview(iconView)
        addSubview(disclosure)
    }

    required init?(coder: NSCoder) { nil }

    func prepare(size: CGFloat) {
        name = nil
        metadata = ""
        status = .same
        statusColor = .clear
        icon = nil
        indent = 0
        deleteBadge = false
        onDisclose = nil
        disclosure.isHidden = true
        label.font = .systemFont(ofSize: size)
        label.alignment = .left
        label.textColor = .labelColor
        toolTip = nil
        needsLayout = true
        needsDisplay = true
    }

    func setDisclosure(expanded: Bool, action: @escaping () -> Void) {
        disclosure.image = NSImage(systemSymbolName: expanded ? "chevron.down" : "chevron.right", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 8, weight: .semibold))
        disclosure.setAccessibilityLabel(expanded ? "Collapse Folder" : "Expand Folder")
        disclosure.isHidden = false
        onDisclose = action
    }

    @objc private func toggleDisclosure() { onDisclose?() }

    override func layout() {
        super.layout()
        let inset: CGFloat
        if name != nil {
            let x = 24 + indent
            disclosure.frame = NSRect(x: x, y: 0, width: 13, height: bounds.height)
            iconView.frame = NSRect(x: x + 15, y: (bounds.height - iconSize) / 2, width: iconSize, height: iconSize)
            inset = x + 18 + iconSize
        } else {
            inset = 5
        }
        let height = label.intrinsicContentSize.height
        label.frame = NSRect(x: inset, y: (bounds.height - height) / 2,
                             width: max(0, bounds.width - inset - 6), height: height)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard status != .same else { return }
        let badge = NSRect(x: 7, y: (bounds.height - 13) / 2, width: 13, height: 13)
        statusColor.withAlphaComponent(0.35).setFill()
        NSBezierPath(roundedRect: badge, xRadius: 3, yRadius: 3).fill()
        let changeSymbol = switch status {
        case .same: ""
        case .modified: "pencil"
        case .removed: "minus"
        case .added: "plus"
        }
        let symbol = deleteBadge ? "trash" : changeSymbol
        NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 8, weight: .semibold))?
            .withSymbolConfiguration(.init(paletteColors: [statusColor]))?
            .draw(in: badge.insetBy(dx: 2, dy: 2))
    }
}

@MainActor
private final class FolderOutlineGutter: NSView {
    var hinted = false { didSet { if hinted != oldValue { refresh() } } }
    private let buttons = [NSButton(), NSButton()]
    private var entry: FolderOutlineEntry?
    private var enabled = true
    private var onStage: ((Int) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        for (side, button) in buttons.enumerated() {
            button.isBordered = false
            button.focusRingType = .none
            button.tag = side
            button.target = self
            button.action = #selector(press)
            addSubview(button)
        }
    }

    required init?(coder: NSCoder) { nil }

    func configure(_ entry: FolderOutlineEntry, hinted: Bool, enabled: Bool, onStage: @escaping (Int) -> Void) {
        self.entry = entry
        self.enabled = enabled
        self.onStage = onStage
        self.hinted = hinted
        refresh()
    }

    private func refresh() {
        guard let entry else { return }
        for (side, button) in buttons.enumerated() {
            let actual = entry.action?.side == side
            let inherited = entry.inheritedSide == side
            let partial = entry.partialSides.contains(side)
            let canCopy = entry.permitsCopy(from: side)
            let canClone = entry.permitsClone(from: side)
            button.isHidden = !actual && !inherited && !partial && !(hinted && (canCopy || canClone))
            button.isEnabled = enabled && !inherited && (canCopy || canClone || actual)
            let direction = side == 0 ? "right" : "left"
            let suffix = actual && !partial || inherited ? ".fill" : ""
            let symbol = actual && entry.action?.isClone == true ? "chevron.\(direction).square.fill" :
                "arrowtriangle.\(direction)\(suffix)"
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 9, weight: .medium))
            let directionLabel = side == 0 ? "A to B" : "B to A"
            let verb = actual ? "Clear" : "Copy"
            button.contentTintColor = entry.copyError != nil && actual ? .systemOrange :
                (actual && !partial ? .controlAccentColor : .tertiaryLabelColor)
            button.toolTip = entry.copyError ?? (canClone && !actual ? "\(verb) \(directionLabel) · Hold Option to clone" :
                "\(verb) \(directionLabel)")
            button.setAccessibilityLabel("\(verb) \(directionLabel)")
        }
    }

    override func layout() {
        super.layout()
        let middle = bounds.midX
        buttons[0].frame = NSRect(x: middle, y: 0, width: middle, height: bounds.height)
        buttons[1].frame = NSRect(x: 0, y: 0, width: middle, height: bounds.height)
    }

    @objc private func press(_ button: NSButton) { onStage?(button.tag) }
}
