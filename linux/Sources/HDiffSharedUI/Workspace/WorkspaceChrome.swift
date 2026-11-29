import Foundation
import CGtk
import Gtk
import SwiftCrossUI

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

struct WorkspaceRows<Row: Identifiable, Item: View>: View {
    let rows: [Row]
    let width: Double
    let palette: ComparisonPalette
    let rowHeight: Double
    var reveal: Row.ID? = nil
    @ViewBuilder let item: (Row, Double) -> Item
    @State private var viewport = RowViewport()

    var body: some View {
        let start = min(rows.count, viewport.window.lowerBound)
        let end = min(rows.count, viewport.window.upperBound)
        VStack(spacing: 0) {
            if !rows.isEmpty {
                ScrollView(.vertical) {
                    VStack(spacing: 0) {
                        Color.clear.frame(height: Double(start) * rowHeight)
                        ForEach(Array(rows[start..<end]), id: \.id) { row in
                            item(row, width).frame(height: rowHeight)
                        }
                        Color.clear.frame(height: Double(rows.count - end) * rowHeight)
                    }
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
        if let row = pendingReveal, pageSize > 0 {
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
