import Foundation
import Gtk
import GtkBackend
import HDiffGtkSnapshot
import SwiftCrossUI

struct ContinuousLine: Equatable {
    struct Span: Equatable {
        let range: DiffDocument.ByteRange
        let color: UInt32
        var foreground = false
    }

    let text: String
    let anchor: Int
    let number: Int
    let background: UInt32
    let gutter: UInt32
    var spans: [Span] = []
    var markers = false
    var endsLine = true
    var synthetic = false
    var originalEnding: Character? = nil
    var source = -1
    var change = -1
    var ribbon: UInt32 = 0
    var selectedBackground: UInt32? = nil

    func sameLayout(as other: Self) -> Bool {
        text == other.text && anchor == other.anchor && number == other.number && gutter == other.gutter &&
            spans == other.spans && flags == other.flags && source == other.source &&
            change == other.change && ribbon == other.ribbon && selectedBackground == other.selectedBackground
    }

    var flags: UInt32 {
        (markers ? 1 : 0) | (markers && endsLine ? 2 : 0) | (synthetic ? 4 : 0) | (endsLine ? 8 : 0) |
            (originalEnding == "\r\n" ? 16 : 0) | (originalEnding == "\r" ? 32 : 0)
    }
}

struct ContinuousTextContent: Equatable {
    struct Draft: Equatable {
        let lane: Int
        let text: String
        let editing: Bool
    }
    var draft: Draft? = nil
    var ribbons = false
    var selectedChange: Int? = nil
    var labels: [String] = []
    let lanes: [[ContinuousLine]]
    let appearance: TextAppearance
    let wrap: Bool
    let alignedBlocks: Bool
    let numbers: Bool
    let paper: UInt32
    let ink: UInt32
    let muted: UInt32
    let jump: Int
    let anchor: Int

    init(lanes: [[ContinuousLine]], appearance: TextAppearance, wrap: Bool, numbers: Bool,
         palette: ComparisonPalette, jump: Int, anchor: Int, alignedBlocks: Bool = false) {
        self.lanes = lanes
        self.appearance = appearance
        self.wrap = wrap
        self.alignedBlocks = alignedBlocks
        self.numbers = numbers
        paper = palette.fillRGB(.same, selected: false)
        ink = palette.editorForeground ?? (palette.dark ? 0xededed : 0x202020)
        muted = palette.dark ? 0xb2b4b8 : 0x626369
        self.jump = jump
        self.anchor = anchor
    }

    func styleMatches(_ other: Self) -> Bool {
        appearance.fontFamily == other.appearance.fontFamily && appearance.fontSize == other.appearance.fontSize &&
            appearance.lineSpacing == other.appearance.lineSpacing && appearance.tabWidth == other.appearance.tabWidth &&
            wrap == other.wrap && numbers == other.numbers && paper == other.paper && ink == other.ink && muted == other.muted
    }
}

struct TextPaneGeometry: Equatable, Sendable {
    let starts: [Int]
    let width: Int

    func splits(for width: Double, count: Int) -> [Double]? {
        guard starts.count == count, abs(Double(self.width) - width) <= 3 else { return nil }
        return starts.map(Double.init) + [width]
    }
}

struct ContinuousText: View {
    let content: ContinuousTextContent
    var select: (@MainActor @Sendable (Int) -> Void)? = nil
    var activate: (@MainActor @Sendable (Int, Bool) -> Bool)? = nil
    var edit: (@MainActor @Sendable (Int, EditorLocation) -> Void)? = nil
    var draftChanged: (@MainActor @Sendable (String) -> Void)? = nil
    var contextActions: (@MainActor @Sendable (Int, Int, Int) -> [ContextAction])? = nil
    var layoutChanged: (@MainActor @Sendable (TextPaneGeometry) -> Void)? = nil

    var body: some View {
        // The GTK node's lane count is fixed. Mount a fresh node when the layout changes count.
        Group {
            switch content.lanes.count {
            case 1: ContinuousTextWidget(lanes: 1)
            case 2: ContinuousTextWidget(lanes: 2)
            default: ContinuousTextWidget(lanes: 3)
            }
        }
        .environment(\.continuousTextContent, content)
        .environment(\.continuousTextSelection, select)
        .environment(\.continuousTextActivation, activate)
        .environment(\.continuousTextEditor, edit)
        .environment(\.continuousDraftChanged, draftChanged)
        .environment(\.continuousContextActions, contextActions)
        .environment(\.continuousLayout, layoutChanged)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct ContinuousTextKey: EnvironmentKey {
    static let defaultValue: ContinuousTextContent? = nil
}

private struct ContinuousSelectionKey: EnvironmentKey {
    static let defaultValue: (@MainActor @Sendable (Int) -> Void)? = nil
}

private struct ContinuousActivationKey: EnvironmentKey {
    static let defaultValue: (@MainActor @Sendable (Int, Bool) -> Bool)? = nil
}

private struct ContinuousEditorKey: EnvironmentKey {
    static let defaultValue: (@MainActor @Sendable (Int, EditorLocation) -> Void)? = nil
}

private struct ContinuousDraftKey: EnvironmentKey {
    static let defaultValue: (@MainActor @Sendable (String) -> Void)? = nil
}

private struct ContinuousContextKey: EnvironmentKey {
    static let defaultValue: (@MainActor @Sendable (Int, Int, Int) -> [ContextAction])? = nil
}

private struct ContinuousLayoutKey: EnvironmentKey {
    static let defaultValue: (@MainActor @Sendable (TextPaneGeometry) -> Void)? = nil
}

private extension EnvironmentValues {
    var continuousLayout: (@MainActor @Sendable (TextPaneGeometry) -> Void)? {
        get { self[ContinuousLayoutKey.self] }
        set { self[ContinuousLayoutKey.self] = newValue }
    }

    var continuousDraftChanged: (@MainActor @Sendable (String) -> Void)? {
        get { self[ContinuousDraftKey.self] }
        set { self[ContinuousDraftKey.self] = newValue }
    }

    var continuousContextActions: (@MainActor @Sendable (Int, Int, Int) -> [ContextAction])? {
        get { self[ContinuousContextKey.self] }
        set { self[ContinuousContextKey.self] = newValue }
    }

    var continuousTextContent: ContinuousTextContent? {
        get { self[ContinuousTextKey.self] }
        set { self[ContinuousTextKey.self] = newValue }
    }

    var continuousTextSelection: (@MainActor @Sendable (Int) -> Void)? {
        get { self[ContinuousSelectionKey.self] }
        set { self[ContinuousSelectionKey.self] = newValue }
    }
    var continuousTextActivation: (@MainActor @Sendable (Int, Bool) -> Bool)? {
        get { self[ContinuousActivationKey.self] }
        set { self[ContinuousActivationKey.self] = newValue }
    }
    var continuousTextEditor: (@MainActor @Sendable (Int, EditorLocation) -> Void)? {
        get { self[ContinuousEditorKey.self] }
        set { self[ContinuousEditorKey.self] = newValue }
    }
}

private struct ContinuousTextWidget: GtkWidgetRepresentable {
    let lanes: Int

    final class Configuration {
        var content: ContinuousTextContent?
        var layout: (@MainActor @Sendable (TextPaneGeometry) -> Void)?
        var select: (@MainActor @Sendable (Int) -> Void)?
        var activate: (@MainActor @Sendable (Int, Bool) -> Bool)?
        var edit: (@MainActor @Sendable (Int, EditorLocation) -> Void)?
        var draftChanged: (@MainActor @Sendable (String) -> Void)?
        var contextActions: (@MainActor @Sendable (Int, Int, Int) -> [ContextAction])?
    }

    func makeCoordinator() -> Configuration { Configuration() }
    func makeGtkWidget(context: Context) -> Gtk.Widget {
        let widget = hdiff_text_new(Int32(lanes))!
        if context.environment.continuousLayout != nil {
            hdiff_text_on_layout(widget, { starts, count, width, data in
                guard let starts, let data else { return }
                let geometry = TextPaneGeometry(starts: (0..<Int(count)).map { Int(starts[$0]) }, width: Int(width))
                MainActor.assumeIsolated {
                    Unmanaged<Configuration>.fromOpaque(data).takeUnretainedValue().layout?(geometry)
                }
            }, Unmanaged.passRetained(context.coordinator).toOpaque(), { data in
                if let data { Unmanaged<Configuration>.fromOpaque(data).release() }
            })
        }
        hdiff_text_on_anchor(widget, { anchor, inText, alternate, data in
            guard let data else { return 0 }
            let configuration = Unmanaged<Configuration>.fromOpaque(data).takeUnretainedValue()
            return MainActor.assumeIsolated {
                if let activate = configuration.activate { return activate(Int(anchor), alternate != 0) ? 1 : 0 }
                if inText == 0 { configuration.select?(Int(anchor)) }
                return 0
            }
        }, Unmanaged.passRetained(context.coordinator).toOpaque(), { data in
            if let data { Unmanaged<Configuration>.fromOpaque(data).release() }
        })
        hdiff_text_on_edit(widget, { side, line, column, endLine, endColumn, data in
            guard let data else { return }
            MainActor.assumeIsolated {
                let configuration = Unmanaged<Configuration>.fromOpaque(data).takeUnretainedValue()
                configuration.edit?(Int(side), EditorLocation(line: Int(line), column: Int(column),
                    endLine: endLine > 0 ? Int(endLine) : nil, endColumn: endColumn > 0 ? Int(endColumn) : nil))
            }
        }, Unmanaged.passRetained(context.coordinator).toOpaque(), { data in
            if let data { Unmanaged<Configuration>.fromOpaque(data).release() }
        })
        hdiff_text_on_draft(widget, { text, data in
            guard let text, let data else { return }
            MainActor.assumeIsolated {
                Unmanaged<Configuration>.fromOpaque(data).takeUnretainedValue().draftChanged?(String(cString: text))
            }
        }, Unmanaged.passRetained(context.coordinator).toOpaque(), { data in
            if let data { Unmanaged<Configuration>.fromOpaque(data).release() }
        })
        hdiff_text_on_context(widget, { target, lane, anchor, source, x, y, data in
            guard let target, let data else { return 0 }
            return MainActor.assumeIsolated {
                let configuration = Unmanaged<Configuration>.fromOpaque(data).takeUnretainedValue()
                guard let actions = configuration.contextActions?(Int(lane), Int(anchor), Int(source)) else { return 0 }
                return presentContextActions(actions, on: target, x: x, y: y) ? 1 : 0
            }
        }, Unmanaged.passRetained(context.coordinator).toOpaque(), { data in
            if let data { Unmanaged<Configuration>.fromOpaque(data).release() }
        })
        return Gtk.Widget(OpaquePointer(widget))
    }

    func updateGtkWidget(_ widget: Gtk.Widget, context: Context) {
        guard let content = context.environment.continuousTextContent, content.lanes.count == lanes,
              let pointer = widget.opaquePointer else { return }
        context.coordinator.layout = context.environment.continuousLayout
        context.coordinator.select = context.environment.continuousTextSelection
        context.coordinator.activate = context.environment.continuousTextActivation
        context.coordinator.edit = context.environment.continuousTextEditor
        context.coordinator.draftChanged = context.environment.continuousDraftChanged
        context.coordinator.contextActions = context.environment.continuousContextActions
        let handle = UnsafeMutableRawPointer(pointer)
        hdiff_text_editor_enabled(handle, context.coordinator.edit == nil ? 0 : 1)
        let old = context.coordinator.content
        if old == content { return }
        if old?.labels != content.labels {
            for (lane, label) in content.labels.prefix(lanes).enumerated() {
                hdiff_text_accessible_label(handle, Int32(lane), label)
            }
        }
        hdiff_text_show_ribbons(handle, content.ribbons ? 1 : 0)
        hdiff_text_align_blocks(handle, content.wrap && content.alignedBlocks ? 1 : 0)
        let anchor = old?.jump == content.jump ? hdiff_text_top_anchor(handle) : Int32(clamping: content.anchor)
        if old?.styleMatches(content) != true {
            let requested = content.appearance.fontFamily
            let family = CodeFont.families.contains(requested) && requested != TextAppearance.systemFamily
                ? requested : "monospace"
            let escaped = family.replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
            hdiff_text_style(handle, escaped, Int32(content.appearance.fontSize), content.wrap ? 1 : 0,
                             Int32(content.appearance.lineSpacing), Int32(content.appearance.tabWidth),
                             content.numbers ? 1 : 0, content.paper, content.ink, content.muted)
        }
        var rebuilt = false
        let draftLane = content.draft?.lane
        for (index, rows) in content.lanes.enumerated() {
            let draft = draftLane == index ? content.draft : nil
            let oldDraft = old?.draft?.lane == index ? old?.draft : nil
            if draft?.editing != oldDraft?.editing || (draft == nil) != (oldDraft == nil) {
                if let draft { hdiff_text_set_draft(handle, Int32(index), draft.editing ? 1 : 0, draft.text) }
                else { hdiff_text_set_draft(handle, Int32(index), 0, nil) }
            }
            if old?.lanes[index] != rows || draft?.text != oldDraft?.text {
                if let previous = old?.lanes[index], draft?.text == oldDraft?.text,
                   previous.count == rows.count,
                   zip(previous, rows).allSatisfy({ $0 == $1 || $0.sameLayout(as: $1) }) {
                    for row in rows.indices where previous[row] != rows[row] {
                        let line = rows[row]
                        hdiff_text_restyle_row(handle, Int32(index), Int32(row), line.background, line.flags)
                    }
                } else {
                    updateLane(rows, lane: index, draft: draft?.text, widget: handle)
                    if draft == nil || oldDraft == nil { rebuilt = true }
                }
            }
        }
        if old?.selectedChange != content.selectedChange {
            hdiff_text_select_change(handle, Int32(clamping: content.selectedChange ?? -1))
        }
        if rebuilt || old?.jump != content.jump {
            hdiff_text_reveal(handle, anchor)
        }
        context.coordinator.content = content
    }

    private func updateLane(_ rows: [ContinuousLine], lane: Int, draft: String?, widget: UnsafeMutableRawPointer) {
        var text = ""
        var lines: [HDiffTextLine] = []
        lines.reserveCapacity(rows.count)
        var spans: [HDiffTextSpan] = []
        var offset = 0
        for row in rows {
            lines.append(HDiffTextLine(anchor: Int32(clamping: row.anchor), number: Int32(clamping: row.number),
                                       background: row.background, gutter: row.gutter, flags: row.flags,
                                       source: Int32(row.source), change: Int32(clamping: row.change), ribbon: row.ribbon,
                                       selected_background: row.selectedBackground ?? row.background))
            if !row.spans.isEmpty {
                let bytes = Array(row.text.utf8)
                for span in row.spans where span.range.start >= 0 && span.range.end <= bytes.count
                    && span.range.start < span.range.end {
                    func characters(_ end: Int) -> Int { bytes.prefix(end).count(where: { $0 & 0xc0 != 0x80 }) }
                    spans.append(HDiffTextSpan(from: Int32(clamping: offset + characters(span.range.start)),
                                               to: Int32(clamping: offset + characters(span.range.end)),
                                               color: span.color, foreground: span.foreground ? 1 : 0))
                }
            }
            let ending = draft == nil ? "\n" : row.originalEnding.map(String.init) ?? ""
            if draft == nil {
                text.append(row.text)
                text.append("\n")
            }
            offset += row.text.unicodeScalars.count + ending.unicodeScalars.count
        }
        hdiff_text_set_pane(widget, Int32(lane), draft ?? text, lines, Int32(clamping: lines.count),
                            spans, Int32(clamping: spans.count))
    }

    func sizeThatFits(_ proposal: ProposedViewSize, gtkWidget: Gtk.Widget, context: Context) -> ViewSize {
        ViewSize(proposal.width ?? 0, proposal.height ?? 0)
    }
}
