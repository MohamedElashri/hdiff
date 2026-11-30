import Foundation
import CGtk
import Gtk
import GtkBackend
import HDiffGtkSnapshot
@_spi(Backends) import SwiftCrossUI

func pathName(_ path: String) -> String {
    let name = URL(fileURLWithPath: path).lastPathComponent
    return name.isEmpty ? path : name
}

struct WorkspaceHeading<Controls: View>: View {
    let title: String
    let detail: String
    let palette: ComparisonPalette
    @ViewBuilder let controls: () -> Controls

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 14, weight: .bold)).lineLimit(1)
                    Text(detail).font(.system(size: 11)).foregroundColor(palette.muted).lineLimit(1)
                }
                Spacer(minLength: 8)
                controls()
            }
            .padding(.horizontal, 12)
            .frame(height: 52)
            palette.rule.frame(height: 1)
        }
    }
}

struct WorkspaceNotice: View {
    let message: String
    let palette: ComparisonPalette
    let dismiss: @MainActor @Sendable () -> Void

    var body: some View {
        VStack(spacing: 0) {
            palette.rule.frame(height: 1)
            HStack(spacing: 8) {
                Text(message).font(.system(size: 12)).lineLimit(3)
                Spacer(minLength: 5)
                Button("Dismiss", action: dismiss).buttonStyle(.plain)
            }
            .padding(8)
        }
    }
}

struct WorkspaceSource: View {
    let side: Int
    let name: String
    var width: Double? = nil
    let palette: ComparisonPalette

    var body: some View {
        HStack(spacing: 6) {
            SideBadge(side: side, palette: palette)
            ChromeIcon.file.outline(palette.muted)
            if name.count == 1 {
                Text(name).untruncatedLabel().font(.system(size: 12))
            } else {
                Text(name).lineLimit(1).font(.system(size: 12))
            }
        }
        .padding(.horizontal, 8)
        .frame(width: width, height: 26, alignment: .leading)
    }
}

struct WorkspaceSourceBar: View {
    let names: [String]
    let width: Double
    let palette: ComparisonPalette
    let directories: Bool
    let enabled: Bool
    let replace: @MainActor @Sendable (Int, String) -> Void

    var body: some View {
        let half = ((width - 1) / 2).rounded(.down)
        HStack(spacing: 0) {
            picker(0, width: half)
            palette.rule.frame(width: 1)
            picker(1, width: width - half - 1)
        }
        .frame(width: width, height: 26)
    }

    private func picker(_ side: Int, width: Double) -> some View {
        PathPickerButton(enabled: enabled, title: directories ? "Choose Folder" : "Choose Image",
                         directories: directories, onPick: { replace(side, $0) }) {
            WorkspaceSource(side: side, name: names[side], width: width, palette: palette)
        }
        .onFileDrop { paths in
            guard enabled, paths.count == 1, let path = paths.first else { return false }
            replace(side, path)
            return true
        }
    }
}

/// Keeps the current tree projection across layout passes for the same inputs.
final class WorkspaceOutlineCache<Key: Equatable, Value>: ObservableObject {
    private var entry: (Key, Value)?

    func value(for key: Key, make: () -> Value) -> Value {
        if let (previous, value) = entry, previous == key { return value }
        let value = make()
        entry = (key, value)
        return value
    }
}

struct WorkspaceNameFilter: View {
    @Binding var filter: String
    @State private var editor = Editor()

    private final class Editor: ObservableObject {
        var text = ""
        var pending: Task<Void, Never>?

        deinit { pending?.cancel() }
    }

    var body: some View {
        TextField("Filter file names", text: Binding { editor.text } set: { text in
            guard editor.text != text else { return }
            editor.text = text
            editor.pending?.cancel()
            let destination = $filter
            editor.pending = Task { @MainActor in
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                if destination.wrappedValue != text { destination.wrappedValue = text }
            }
        })
        .onSubmit {
            editor.pending?.cancel()
            if filter != editor.text { filter = editor.text }
        }
    }
}

/// A tree row has one Swift view node and can expose several native click targets.
struct NativeTreeRow: View {
    enum Highlight: String { case none, alternate, selected }

    struct Cell {
        let x: Double
        let width: Double
        let title: String
        var symbol: String? = nil
        var symbolColor: UInt32? = nil
        var date: String? = nil
        var size: String? = nil
        var fontSize = 12
        var indent = 8
        var centered = false
        var highlight = Highlight.none
        var visible = true
        var enabled = true
        var tooltip: String?
        var accessibleName: String?
        let select: @MainActor @Sendable () -> Void
        var open: (@MainActor @Sendable () -> Void)?
        var actions: (@MainActor @Sendable () -> [ContextAction])?
    }

    let width: Double
    let height: Double
    let palette: ComparisonPalette
    var alternate = false
    let cells: [Cell]

    var body: some View {
        NativeTreeRowWidget().environment(\.nativeTreeRow, self)
    }
}

private struct NativeTreeRowKey: EnvironmentKey {
    static let defaultValue: NativeTreeRow? = nil
}

private extension EnvironmentValues {
    var nativeTreeRow: NativeTreeRow? {
        get { self[NativeTreeRowKey.self] }
        set { self[NativeTreeRowKey.self] = newValue }
    }
}

private struct NativeTreeRowWidget: GtkWidgetRepresentable {
    struct LabelStyle: Equatable {
        let text: String?
        let size: Int
        let rgb: UInt32
    }

    @MainActor
    final class ButtonCell {
        let button = Gtk.Button()
        let title = Gtk.Label(string: "")
        private lazy var symbol = Gtk.Label(string: "")
        private lazy var date = Gtk.Label(string: "")
        private lazy var size = Gtk.Label(string: "")
        private lazy var box = Gtk.Box(orientation: .horizontal, spacing: 6)
        private lazy var context = NativeContextAnchor()
        private lazy var open = ModifierClickHandler()
        private var labelStyles: [LabelStyle] = []
        private var model: NativeTreeRow.Cell?
        private var dark: Bool?
        private var height: Double?
        let centered: Bool

        init(centered: Bool) {
            self.centered = centered
            button.hasFrame = false
            gtk_widget_add_css_class(button.widgetPointer, "hdiff-tree-cell")
            let raw = UnsafeMutableRawPointer(button.widgetPointer)
            let native = raw.assumingMemoryBound(to: GtkButton.self)
            if centered {
                gtk_button_set_child(native, title.widgetPointer)
            } else {
                title.xalign = 0
                date.xalign = 0
                size.xalign = 1
                gtk_widget_set_hexpand(title.widgetPointer, 1)
                gtk_widget_set_size_request(date.widgetPointer, 108, -1)
                gtk_widget_set_size_request(size.widgetPointer, 62, -1)
                for label in [symbol, title, date, size] { box.add(label) }
                gtk_button_set_child(native, box.widgetPointer)
                context.attach(to: raw)
                open.attach(to: raw, doubleClick: true)
            }
            for label in centered ? [title] : [title, date, size] {
                gtk_label_set_single_line_mode(label.opaquePointer, 1)
                gtk_label_set_ellipsize(label.opaquePointer, PANGO_ELLIPSIZE_END)
            }
            button.clicked = { [weak self] _ in
                MainActor.assumeIsolated { self?.model?.select() }
            }
        }

        func update(_ cell: NativeTreeRow.Cell, in row: NativeTreeRow, enabled: Bool) {
            let previous = model
            model = cell
            if !centered {
                context.actions = cell.actions
                if let action = cell.open { open.action = { action(); return true } }
                else { open.action = nil }
            }
            if previous?.width != cell.width || height != row.height {
                height = row.height
                button.setSizeRequest(width: Int(cell.width.rounded()), height: Int(row.height.rounded()))
            }
            if previous?.indent != cell.indent, !centered {
                gtk_widget_set_margin_start(box.widgetPointer, Int32(cell.indent))
                gtk_widget_set_margin_end(box.widgetPointer, 8)
            }
            if button.sensitive != enabled { button.sensitive = enabled }
            if previous?.visible != cell.visible { gtk_widget_set_visible(button.widgetPointer, cell.visible ? 1 : 0) }
            if previous?.tooltip != cell.tooltip { gtk_widget_set_tooltip_text(button.widgetPointer, cell.tooltip) }
            if let name = cell.accessibleName, previous?.accessibleName != name {
                hdiff_accessible_label(UnsafeMutableRawPointer(button.widgetPointer), name)
            }
            if dark != row.palette.dark {
                dark = row.palette.dark
                if row.palette.dark { gtk_widget_add_css_class(button.widgetPointer, "hdiff-tree-dark") }
                else { gtk_widget_remove_css_class(button.widgetPointer, "hdiff-tree-dark") }
            }
            if previous?.highlight != cell.highlight {
                if let old = previous?.highlight, old != .none {
                    gtk_widget_remove_css_class(button.widgetPointer, "hdiff-tree-\(old.rawValue)")
                }
                if cell.highlight != .none {
                    gtk_widget_add_css_class(button.widgetPointer, "hdiff-tree-\(cell.highlight.rawValue)")
                }
            }
            let ink = row.palette.textRGB
            let muted = row.palette.mutedRGB
            let labels = centered ? [title] : [title, symbol, date, size]
            let styles = [LabelStyle(text: cell.title, size: cell.fontSize, rgb: cell.symbolColor.flatMap { centered ? $0 : nil } ?? ink),
                          .init(text: cell.symbol, size: cell.symbol == "●" ? 8 : 11, rgb: cell.symbolColor ?? muted),
                          .init(text: cell.date, size: 10, rgb: muted), .init(text: cell.size, size: 11, rgb: muted)]
            for (index, label) in labels.enumerated() {
                let style = styles[index]
                let prior = labelStyles.indices.contains(index) ? labelStyles[index] : nil
                if prior?.text != style.text || prior == nil {
                    gtk_widget_set_visible(label.widgetPointer, style.text == nil ? 0 : 1)
                    label.label = style.text ?? ""
                }
                if (prior?.size != style.size || prior?.rgb != style.rgb), let attributes = pango_attr_list_new() {
                    pango_attr_list_insert(attributes, pango_attr_size_new_absolute(Int32(style.size) * PANGO_SCALE))
                    let r = UInt16((style.rgb >> 16) & 255) * 257
                    let g = UInt16((style.rgb >> 8) & 255) * 257
                    let b = UInt16(style.rgb & 255) * 257
                    pango_attr_list_insert(attributes, pango_attr_foreground_new(r, g, b))
                    gtk_label_set_attributes(label.opaquePointer, attributes)
                    pango_attr_list_unref(attributes)
                }
            }
            labelStyles = styles
        }
    }

    final class Layout {
        var cells: [ButtonCell] = []
        var positions: [Double] = []
        var alternate: Bool?
        var dark: Bool?
    }

    func makeCoordinator() -> Layout { Layout() }

    func makeGtkWidget(context: Context) -> Gtk.Fixed {
        _ = Self.styles
        return Gtk.Fixed()
    }

    func updateGtkWidget(_ widget: Gtk.Fixed, context: Context) {
        guard let row = context.environment.nativeTreeRow else { return }
        let layout = context.coordinator
        if layout.alternate != row.alternate {
            layout.alternate = row.alternate
            if row.alternate { gtk_widget_add_css_class(widget.widgetPointer, "hdiff-tree-alternate") }
            else { gtk_widget_remove_css_class(widget.widgetPointer, "hdiff-tree-alternate") }
        }
        if layout.dark != row.palette.dark {
            layout.dark = row.palette.dark
            if row.palette.dark { gtk_widget_add_css_class(widget.widgetPointer, "hdiff-tree-dark") }
            else { gtk_widget_remove_css_class(widget.widgetPointer, "hdiff-tree-dark") }
        }
        if layout.cells.count != row.cells.count || zip(layout.cells, row.cells).contains(where: { $0.centered != $1.centered }) {
            widget.removeAllChildren()
            layout.positions = row.cells.map(\.x)
            layout.cells = row.cells.map { ButtonCell(centered: $0.centered) }
            for (cell, x) in zip(layout.cells, layout.positions) { widget.put(cell.button, x: x, y: 0) }
        }
        for (index, cell) in row.cells.enumerated() {
            let control = layout.cells[index]
            if layout.positions[index] != cell.x {
                layout.positions[index] = cell.x
                widget.move(control.button, x: cell.x, y: 0)
            }
            control.update(cell, in: row, enabled: cell.enabled && context.environment.isEnabled)
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, gtkWidget: Gtk.Fixed, context: Context) -> ViewSize {
        guard let row = context.environment.nativeTreeRow else { return .zero }
        return ViewSize(row.width, row.height)
    }

    private static let styles: Gtk.CSSProvider = {
        let light = ComparisonPalette()
        let dark = ComparisonPalette(dark: true)
        let provider = Gtk.CSSProvider()
        provider.loadCss(from: """
            button.hdiff-tree-cell {
                min-width: 0;
                min-height: 0;
                padding: 0;
                border: none;
                border-radius: 0;
                box-shadow: none;
                background: transparent;
            }
            .hdiff-tree-alternate { background: \(String(format: "#%06x", light.cardRGB)); }
            button.hdiff-tree-cell.hdiff-tree-selected { background: \(String(format: "#%06x", light.selectedListRGB)); }
            .hdiff-tree-dark.hdiff-tree-alternate { background: \(String(format: "#%06x", dark.cardRGB)); }
            button.hdiff-tree-cell.hdiff-tree-dark.hdiff-tree-selected { background: \(String(format: "#%06x", dark.selectedListRGB)); }
            """)
        return provider
    }()
}

struct WorkspaceRows<Row: Identifiable, Item: View>: View {
    let rows: [Row]
    let width: Double
    let palette: ComparisonPalette
    let rowHeight: Double
    var reveal: Row.ID? = nil
    @ViewBuilder let item: (Row, Double) -> Item
    @State private var viewport = RowViewport()

    var body: some View {
        VStack(spacing: 0) {
            if !rows.isEmpty {
                ScrollView(.vertical) {
                    let start = min(rows.count, viewport.window.lowerBound)
                    let end = min(rows.count, viewport.window.upperBound)
                    FixedRowColumn(rows: rows[start..<end], count: rows.count, width: width,
                                   rowHeight: rowHeight, item: item)
                }
                .inspect(.afterUpdate) { scroll in
                    let index = reveal.flatMap { id in rows.firstIndex { $0.id == id } }
                    viewport.configure(scroll, height: rowHeight, count: rows.count, reveal: index)
                }
            } else {
                Text("No matching items").foregroundColor(palette.muted).padding(14)
                Spacer(minLength: 0)
            }
        }
        .frame(maxHeight: .infinity)
    }
}

/// Gives GTK the full scroll extent and lays out only the mounted rows at their final positions.
private struct FixedRowColumn<Row: Identifiable, Item: View>: View {
    let rows: ArraySlice<Row>
    let count: Int
    let width: Double
    let rowHeight: Double
    let item: (Row, Double) -> Item

    var body: some View { EmptyView() }

    func children<Backend: BaseAppBackend>(backend: Backend, snapshots: [ViewGraphSnapshotter.NodeSnapshot]?,
                                            environment: EnvironmentValues) -> any ViewGraphNodeChildren {
        Rows(snapshots: snapshots ?? [])
    }

    func asWidget<Backend: BaseAppBackend>(_ children: any ViewGraphNodeChildren, backend: Backend) -> Backend.Widget {
        backend.createContainer()
    }

    func computeLayout<Backend: BaseAppBackend>(_ widget: Backend.Widget, children: any ViewGraphNodeChildren,
                                                 proposedSize: ProposedViewSize, environment: EnvironmentValues,
                                                 backend: Backend) -> ViewLayoutResult {
        .leafView(size: ViewSize(max(0, proposedSize.width.flatMap { $0.isFinite ? $0 : nil } ?? width),
                                 Double(count) * rowHeight))
    }

    func commit<Backend: BaseAppBackend>(_ widget: Backend.Widget, children: any ViewGraphNodeChildren,
                                          layout: ViewLayoutResult, environment: EnvironmentValues, backend: Backend) {
        let state = children as! Rows
        var occurrences: [Row.ID: Int] = [:]
        let keys = rows.map { row in
            let occurrence = occurrences[row.id, default: 0]
            occurrences[row.id] = occurrence + 1
            return Key(id: row.id, occurrence: occurrence)
        }
        let wanted = Set(keys)
        for index in state.mounted.indices.reversed() where !wanted.contains(state.mounted[index].key) {
            backend.remove(childAt: index, from: widget)
            state.mounted.remove(at: index)
        }
        backend.setSize(of: widget, to: layout.size.vector)
        let columnWidth = layout.size.width
        let firstRow = rows.startIndex
        func place(_ index: Int, size: ViewSize) {
            let x = max(0, (columnWidth - size.width) / 2)
            let y = Double(firstRow + index) * rowHeight + (rowHeight - size.height) / 2
            backend.setPosition(ofChildAt: index, in: widget, to: ViewSize(x, y).vector)
        }

        for (index, pair) in zip(keys, rows).enumerated() {
            let (key, row) = pair
            let view = item(row, width)
            let mounted: Mounted
            var rowEnvironment = environment
            rowEnvironment.onResize = { [weak state] _ in
                // A row's intrinsic size can change, but the scroll extent stays fixed.
                if let state, let index = state.mounted.firstIndex(where: { $0.key == key }) {
                    place(index, size: state.mounted[index].node.commit().size)
                }
            }
            if let previous = state.mounted.firstIndex(where: { $0.key == key }) {
                mounted = state.mounted[previous]
                if previous != index {
                    state.mounted.swapAt(previous, index)
                    backend.swap(childAt: previous, withChildAt: index, in: widget)
                }
            } else {
                let snapshot = state.snapshots.indices.contains(index) ? state.snapshots[index] : nil
                let node = AnyViewGraphNode(for: view, backend: backend, snapshot: snapshot, environment: rowEnvironment)
                mounted = Mounted(key: key, node: node)
                state.mounted.insert(mounted, at: index)
                backend.insert(node.widget.into(), into: widget, at: index)
            }
            let proposal = ProposedViewSize(ViewSize(columnWidth, rowHeight))
            _ = mounted.node.computeLayout(with: view, proposedSize: proposal, environment: rowEnvironment)
            place(index, size: mounted.node.commit().size)
        }
        state.snapshots = []
    }

    private struct Key: Hashable {
        let id: Row.ID
        let occurrence: Int
    }

    private struct Mounted {
        let key: Key
        let node: AnyViewGraphNode<Item>
    }

    private final class Rows: ViewGraphNodeChildren {
        var snapshots: [ViewGraphSnapshotter.NodeSnapshot]
        var mounted: [Mounted] = []

        init(snapshots: [ViewGraphSnapshotter.NodeSnapshot]) { self.snapshots = snapshots }
        var widgets: [AnyWidget] { mounted.map(\.node.widget) }
        var erasedNodes: [ErasedViewGraphNode] { mounted.map { ErasedViewGraphNode(wrapping: $0.node) } }
    }
}

@MainActor
private final class RowViewport: ObservableObject {
    @Published private(set) var window = 0..<24
    private var height = 28.0
    private var count = 0
    private var requestedRow: Int?
    private var pendingReveal: Int?
    private weak var scroll: Gtk.ScrolledWindow?

    private func observe(_ adjustment: UnsafeMutablePointer<GtkAdjustment>) {
        let update: @convention(c) (UnsafeMutablePointer<GtkAdjustment>?, UnsafeMutableRawPointer?) -> Void = { adjustment, data in
            guard let adjustment, let data else { return }
            MainActor.assumeIsolated {
                Unmanaged<RowViewport>.fromOpaque(data).takeUnretainedValue().update(adjustment)
            }
        }
        for signal in ["changed", "value-changed"] {
            g_signal_connect_data(UnsafeMutableRawPointer(adjustment), signal, unsafeBitCast(update, to: GCallback.self),
                                  Unmanaged.passRetained(self).toOpaque(), { data, _ in
                if let data { Unmanaged<RowViewport>.fromOpaque(data).release() }
            }, GConnectFlags(rawValue: 0))
        }
    }

    func configure(_ scroll: Gtk.ScrolledWindow, height: Double, count: Int, reveal: Int?) {
        guard let adjustment = gtk_scrolled_window_get_vadjustment(scroll.opaquePointer) else { return }
        if self.scroll !== scroll {
            self.scroll = scroll
            observe(adjustment)
        }
        self.height = height
        self.count = count
        if requestedRow != reveal {
            requestedRow = reveal
            pendingReveal = reveal
        }
        update(adjustment)
    }

    private func update(_ adjustment: UnsafeMutablePointer<GtkAdjustment>) {
        let pageSize = gtk_adjustment_get_page_size(adjustment)
        guard pageSize > 0 else { return }
        if let row = pendingReveal {
            let position = Double(row) * height
            if gtk_adjustment_get_upper(adjustment) >= position + height {
                pendingReveal = nil
                gtk_adjustment_clamp_page(adjustment, position, position + height)
            }
        }
        let block = 8
        let first = Int(gtk_adjustment_get_value(adjustment) / height)
        let visible = max(1, Int(ceil(pageSize / height)))
        // Keep a spare block on either side so wheel scrolling can reuse mounted widgets.
        let start = min(count, max(0, first / block * block - block))
        let end = min(count, (first + visible + block - 1) / block * block + block)
        let next = start..<max(start, end)
        if window != next { window = next }
    }
}

struct InlineReviewActions {
    let active: Bool
    let saving: @MainActor @Sendable (Bool) -> Void
    let saved: @MainActor @Sendable (ComparisonPair) -> Bool
    let history: @MainActor @Sendable (String) -> Void
    let merge: @MainActor @Sendable (MergeSources) -> Void
    let openComparison: @MainActor @Sendable (ComparisonPair) -> Void
}

struct InlineReview {
    let key: String
    let actions: InlineReviewActions
}

struct SummaryPreview: View {
    let title: String
    let content: WorkspaceContent?
    let width: Double
    let palette: ComparisonPalette
    let open: @MainActor @Sendable (WorkspaceContent) -> Void
    var inline: InlineReview? = nil
    @Environment(\.textAppearance) private var appearance
    @Environment(\.workspaceTabOptions) private var tabOptions
    @State private var showingBinaryInfo = false

    private struct TextPreview: Identifiable {
        let document: DiffDocument
        var id: UUID { document.revision }
    }

    private struct ImagePreview: Identifiable {
        let document: ImageDocument
        var id: UUID { document.revision }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                Spacer(minLength: 2)
                if let content {
                    Button("Open in Tab") {
                        if let inline, case let .text(document) = content { inline.actions.openComparison(document.pair) }
                        else { open(content) }
                    }.buttonStyle(.plain)
                }
            }
            .padding(8)
            palette.rule.frame(height: 1)
            if let inline, case let .text(document)? = content {
                ForEach([TextPreview(document: document)]) { item in
                    let previous = tabOptions?.wrappedValue.inlineText
                    let options = previous?.key == inline.key ? previous?.options : nil
                    ComparisonScreen(document: item.document, active: inline.actions.active, options: options,
                                     inline: true, shelfItems: Binding { [] } set: { _ in }, compareFromShelf: { _, _ in },
                                     fileHistory: inline.actions.history, saving: inline.actions.saving,
                                     didSave: inline.actions.saved, openMerge: inline.actions.merge) { _, options in
                        tabOptions?.wrappedValue.inlineText = InlineTextOptions(key: inline.key, options: options)
                    }
                }
            } else if case let .text(document)? = content {
                let lanes = (0..<2).map { side in
                    document.rows.enumerated().map { index, row in
                        let line = side == 0 ? row.left : row.right
                        return ContinuousLine(text: line?.displayText ?? "", anchor: index,
                            number: line.map { $0.index + 1 } ?? 0,
                            background: palette.fillRGB(row.kind, selected: false),
                            gutter: palette.gutterRGB(row.kind),
                            spans: (line?.emphasis ?? []).map { .init(range: $0, color: palette.emphasis(row.kind)) },
                            endsLine: line?.hasLineEnding == true, synthetic: line == nil,
                            originalEnding: line?.text.last?.isNewline == true ? line?.text.last : nil)
                    }
                }
                fileHeadings(document.names)
                ContinuousText(content: .init(lanes: lanes, appearance: appearance, wrap: true, numbers: true,
                    palette: palette, jump: document.revision.hashValue, anchor: 0, alignedBlocks: true))
            } else if case let .image(document)? = content {
                if inline == nil { fileHeadings(document.names) }
                ForEach([ImagePreview(document: document)]) { item in
                    let previous = tabOptions?.wrappedValue.inlineImage
                    let layout = previous?.key == inline?.key ? previous?.layout : nil
                    ImageScreen(document: item.document, width: width, palette: palette,
                                active: inline?.actions.active ?? true, compact: inline == nil, inline: inline != nil,
                                initialLayout: layout, onComparison: { _, layout in
                        if let inline { tabOptions?.wrappedValue.inlineImage = InlineImageOptions(key: inline.key, layout: layout) }
                    })
                }
            } else if case let .binary(document, pair, _)? = content {
                fileHeadings(document.names)
                if inline != nil {
                    Button(showingBinaryInfo ? "Hide Files Info" : "Files Info") { showingBinaryInfo.toggle() }
                    if showingBinaryInfo {
                        FileComparisonPanel(request: .init(names: document.names, pair: pair, sizes: document.sizes),
                                            palette: palette) { showingBinaryInfo = false }
                    }
                }
                BinarySamples(document: document, width: width, palette: palette)
            } else if let content {
                Text(content.title).foregroundColor(palette.muted).padding(14)
                Spacer(minLength: 0)
            } else {
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .frame(width: width)
    }

    private func fileHeadings(_ names: [String]) -> some View {
        HStack(spacing: 1) {
            WorkspaceSource(side: 0, name: names[0], width: width / 2, palette: palette)
            WorkspaceSource(side: 1, name: names[1], width: width / 2 - 1, palette: palette)
        }.background(palette.chrome)
    }
}

struct BinarySamples: View {
    let document: ComparisonResponse
    let width: Double
    let palette: ComparisonPalette
    var names: [String]? = nil

    var body: some View {
        HStack(spacing: 0) {
            bytes(0)
            palette.rule.frame(width: 1)
            bytes(1)
        }
    }

    private func bytes(_ side: Int) -> some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 8) {
                if let names { WorkspaceSource(side: side, name: names[side], palette: palette) }
                Text("\(document.sizes?[side] ?? 0) bytes").foregroundColor(palette.muted)
                Text(document.samples?[side] ?? "").font(comparisonCodeFont).textSelectionEnabled()
            }.padding(8).frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: (width - 1) / 2)
    }
}
