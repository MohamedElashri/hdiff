import Foundation
import CGtk
import Gtk
import GtkBackend
import SwiftCrossUI

let comparisonCodeFont = Font.system(size: 12.5, design: .monospaced)

extension Shape {
    @MainActor
    func chromeStroke(_ color: SwiftCrossUI.Color, width: Double = 1) -> some View {
        stroke(color, style: StrokeStyle(width: width, cap: .round, join: .round))
    }
}

extension Text {
    @MainActor
    func untruncatedLabel() -> some View {
        inspect(.onCreate) { label in
            // GTK can give an ellipsis a larger minimum width than a single glyph.
            gtk_label_set_ellipsize(label.opaquePointer, PANGO_ELLIPSIZE_NONE)
        }
    }
}

@MainActor
enum CodeFont {
    static let families: [String] = {
        let label = Gtk.Label(string: "")
        guard let context = gtk_widget_get_pango_context(label.widgetPointer) else { return [TextAppearance.systemFamily] }
        var list: UnsafeMutablePointer<UnsafeMutablePointer<PangoFontFamily>?>?
        var count: Int32 = 0
        pango_context_list_families(context, &list, &count)
        defer { g_free(list) }
        guard let list else { return [TextAppearance.systemFamily] }
        let names = (0..<Int(count)).compactMap { index -> String? in
            guard let family = list[index], pango_font_family_is_monospace(family) != 0,
                  let name = pango_font_family_get_name(family) else { return nil }
            return String(cString: name)
        }
        return [TextAppearance.systemFamily] + Set(names).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }()

    static func style(_ widget: Gtk.Widget, appearance: TextAppearance, color: Gtk.Color) {
        let family = appearance.fontFamily
        let escaped = family.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let name = family == TextAppearance.systemFamily || !families.contains(family) ? "monospace" : "\"\(escaped)\", monospace"
        widget.css.set(properties: [.fontFamily(name), .fontSize(Double(appearance.fontSize)),
                                    .fontWeight(500), .foregroundColor(color)], clear: false)
    }

    static func withTabs(_ widget: Gtk.Widget, width: Int, font: OpaquePointer? = nil, apply: (OpaquePointer) -> Void) {
        guard let layout = gtk_widget_create_pango_layout(widget.widgetPointer, " "),
              let tabs = pango_tab_array_new(2, 0) else { return }
        defer {
            g_object_unref(UnsafeMutableRawPointer(layout))
            pango_tab_array_free(tabs)
        }
        if let font { pango_layout_set_font_description(layout, font) }
        var space: Int32 = 0
        pango_layout_get_size(layout, &space, nil)
        let step = max(1, space) * Int32(width)
        pango_tab_array_set_tab(tabs, 0, PANGO_TAB_LEFT, step)
        pango_tab_array_set_tab(tabs, 1, PANGO_TAB_LEFT, 2 * step)
        apply(tabs)
    }

    static func description(family: String, size: Int) -> OpaquePointer? {
        guard let font = pango_font_description_new() else { return nil }
        pango_font_description_set_family(font, families.contains(family) && family != TextAppearance.systemFamily
                                          ? family + ", monospace" : "monospace")
        pango_font_description_set_absolute_size(font, Double(size) * Double(PANGO_SCALE))
        pango_font_description_set_weight(font, PANGO_WEIGHT_MEDIUM)
        return font
    }
}

struct DiffText: View, Equatable {
    let text: String
    var ranges: [DiffDocument.ByteRange] = []
    var tint: UInt32 = 0
    var foregrounds: [TextSyntaxColoring.Foreground] = []
    var searchMatches: [DiffDocument.ByteRange] = []
    var searchTint: UInt32 = 0
    var showWhitespace = false
    var showLineEnding = false
    var wrap = true

    var body: some View {
        if showLineEnding {
            CodeLabel(markingEnding: true).environment(\.codeText, self)
        } else {
            CodeLabel(markingEnding: false).environment(\.codeText, self)
        }
    }

    fileprivate func applyAttributes(_ label: Gtk.Label, font: OpaquePointer, color: Gtk.Color) {
        guard let attributes = pango_attr_list_new() else { return }
        defer { pango_attr_list_unref(attributes) }
        if let baseFont = pango_attr_font_desc_new(font) { pango_attr_list_insert(attributes, baseFont) }
        if let ink = pango_attr_foreground_new(UInt16(color.red * 65535), UInt16(color.green * 65535), UInt16(color.blue * 65535)) {
            pango_attr_list_insert(attributes, ink)
        }
        for run in foregrounds { add(run.range, rgb: run.rgb, to: attributes, foreground: true, replace: true) }
        for range in ranges { add(range, rgb: tint, to: attributes) }
        for range in searchMatches { add(range, rgb: searchTint, to: attributes, replace: true) }
        if showWhitespace, let markers = pango_attr_show_new(PANGO_SHOW_SPACES) {
            pango_attr_list_insert(attributes, markers)
        }
        gtk_label_set_attributes(label.opaquePointer, attributes)
    }

    private func add(_ range: DiffDocument.ByteRange, rgb: UInt32, to list: OpaquePointer,
                     foreground: Bool = false, replace: Bool = false) {
        guard range.start >= 0, range.end <= text.utf8.count, range.start < range.end else { return }
        let r = UInt16((rgb >> 16) & 255) * 257
        let g = UInt16((rgb >> 8) & 255) * 257
        let b = UInt16(rgb & 255) * 257
        guard let attribute = foreground ? pango_attr_foreground_new(r, g, b)
                                         : pango_attr_background_new(r, g, b) else { return }
        attribute.pointee.start_index = UInt32(clamping: range.start)
        attribute.pointee.end_index = UInt32(clamping: range.end)
        if replace {
            pango_attr_list_change(list, attribute)
        } else {
            pango_attr_list_insert(list, attribute)
        }
    }
}

private struct CodeTextKey: EnvironmentKey {
    static let defaultValue = DiffText(text: "")
}

private extension EnvironmentValues {
    var codeText: DiffText {
        get { self[CodeTextKey.self] }
        set { self[CodeTextKey.self] = newValue }
    }
}

private struct CodeLabel: GtkWidgetRepresentable {
    let markingEnding: Bool

    final class Configuration {
        var label: Gtk.Label?
        var marker: UnsafeMutablePointer<GtkWidget>?
        var content: DiffText?
        var family: String?
        var size: Int?
        var width: Int?
        var color: Gtk.Color?

        func drawEnding(_ cr: OpaquePointer) {
            guard let label, let content, let color, let size,
                  let layout = gtk_label_get_layout(label.opaquePointer) else { return }
            var x: Int32 = 0
            var y: Int32 = 0
            gtk_label_get_layout_offsets(label.opaquePointer, &x, &y)
            var cursor = PangoRectangle()
            pango_layout_get_cursor_pos(layout, Int32(clamping: content.text.utf8.count), &cursor, nil)
            let scale = Double(PANGO_SCALE)
            cairo_set_source_rgba(cr, Double(color.red), Double(color.green), Double(color.blue), 0.58)
            cairo_select_font_face(cr, "monospace", CAIRO_FONT_SLANT_NORMAL, CAIRO_FONT_WEIGHT_NORMAL)
            cairo_set_font_size(cr, Double(min(size, 11)))
            cairo_move_to(cr, Double(x) + Double(cursor.x) / scale + 1,
                          Double(y) + (Double(cursor.y) + Double(cursor.height) * 0.80) / scale)
            cairo_show_text(cr, "¬")
        }
    }

    func makeCoordinator() -> Configuration { Configuration() }

    func makeGtkWidget(context: Context) -> Gtk.Widget {
        let label = Gtk.Label(string: "")
        label.selectable = true
        label.xalign = 0
        label.yalign = 0
        label.ellipsize = .none
        label.lineWrapMode = .wordCharacter
        context.coordinator.label = label
        guard markingEnding else { return label }

        // Draw after the editable label so the glyph never enters a selection or clipboard.
        let overlay = Gtk.Widget(gtk_overlay_new())
        let marker = Gtk.Widget(gtk_drawing_area_new())
        gtk_widget_set_can_target(marker.widgetPointer, 0)
        gtk_widget_set_hexpand(marker.widgetPointer, 1)
        gtk_widget_set_vexpand(marker.widgetPointer, 1)
        gtk_overlay_set_child(overlay.opaquePointer, label.widgetPointer)
        gtk_overlay_add_overlay(overlay.opaquePointer, marker.widgetPointer)
        let area = UnsafeMutableRawPointer(marker.widgetPointer).assumingMemoryBound(to: GtkDrawingArea.self)
        gtk_drawing_area_set_draw_func(area, { _, cr, _, _, data in
            guard let cr, let data else { return }
            Unmanaged<Configuration>.fromOpaque(data).takeUnretainedValue().drawEnding(cr)
        }, Unmanaged.passRetained(context.coordinator).toOpaque(), { data in
            if let data { Unmanaged<Configuration>.fromOpaque(data).release() }
        })
        context.coordinator.marker = marker.widgetPointer
        return overlay
    }

    func updateGtkWidget(_ widget: Gtk.Widget, context: Context) {
        let content = context.environment.codeText
        let appearance = context.environment.textAppearance
        let color = context.environment.suggestedForegroundColor.resolve(in: context.environment).gtkColor
        let previous = context.coordinator
        guard let label = previous.label else { return }
        let family = appearance.fontFamily
        let size = appearance.fontSize
        let width = appearance.tabWidth
        let metricsChanged = previous.family != family || previous.size != size || previous.width != width
        guard metricsChanged || previous.content != content || previous.color != color,
              let font = CodeFont.description(family: family, size: size) else { return }
        defer { pango_font_description_free(font) }
        if previous.content?.text != content.text { label.label = content.text }
        label.wrap = content.wrap
        if metricsChanged {
            CodeFont.withTabs(label, width: width, font: font) { gtk_label_set_tabs(label.opaquePointer, $0) }
            if markingEnding { gtk_widget_set_margin_end(label.widgetPointer, Int32(min(size, 11) + 2)) }
        }
        content.applyAttributes(label, font: font, color: color)
        previous.content = content
        previous.family = family
        previous.size = size
        previous.width = width
        previous.color = color
        if markingEnding, let marker = previous.marker { gtk_widget_queue_draw(marker) }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, gtkWidget: Gtk.Widget, context: Context) -> ViewSize {
        let natural = gtkWidget.measure(orientation: .horizontal, forPerpendicularSize: -1).natural
        let offered = proposal.width.flatMap { $0.isFinite ? Int($0) : nil } ?? natural
        let width = context.environment.codeText.wrap ? min(natural, max(1, offered)) : natural
        let height = gtkWidget.measure(orientation: .vertical, forPerpendicularSize: width).natural
        return ViewSize(Double(width), Double(height))
    }
}

struct MergeTextEditor: View {
    @Environment(\.self) private var environment
    @Binding var text: String
    let appearance: TextAppearance
    let palette: ComparisonPalette
    let wrap: Bool

    var body: some View {
        TextEditor(text: $text)
            .inspect(.afterUpdate) { editor in
                let view = UnsafeMutableRawPointer(editor.widgetPointer).assumingMemoryBound(to: GtkTextView.self)
                CodeFont.style(editor, appearance: appearance,
                               color: palette.codeText.resolve(in: environment).gtkColor)
                CodeFont.withTabs(editor, width: appearance.tabWidth) { gtk_text_view_set_tabs(view, $0) }
                gtk_text_view_set_wrap_mode(view, wrap ? GTK_WRAP_WORD_CHAR : GTK_WRAP_NONE)
                gtk_text_view_set_left_margin(view, 7)
                gtk_text_view_set_right_margin(view, 7)
                gtk_text_view_set_pixels_below_lines(view, Int32(appearance.lineSpacing))
            }
    }
}

struct PathPickerButton<Label: View>: View {
    var enabled = true
    let title: String
    var directories = false
    let onPick: @MainActor @Sendable (String) -> Void
    @ViewBuilder let label: @MainActor @Sendable () -> Label

    @Environment(\.chooseFile) private var chooseFile

    var body: some View {
        if enabled {
            Button(action: { open() }, label: label)
                .buttonStyle(.plain)
                .help(title)
        } else {
            label()
        }
    }

    private func open() {
        Task { @MainActor in
            if let url = await chooseFile(title: title, allowSelectingFiles: !directories, allowSelectingDirectories: directories) {
                onPick(url.path)
            }
        }
    }
}

@MainActor
func copyText(_ text: String) {
    guard let display = gdk_display_get_default(), let clipboard = gdk_display_get_clipboard(display) else { return }
    gdk_clipboard_set_text(clipboard, text)
}

@MainActor
func desktopUsesDarkAppearance() -> Bool {
    guard let settings = gtk_settings_get_default() else { return false }
    let object = UnsafeMutableRawPointer(settings).assumingMemoryBound(to: CGtk.GObject.self)
    var preference = GValue()
    g_object_get_property(object, "gtk-application-prefer-dark-theme", &preference)
    let preferDark = g_value_get_boolean(&preference) != 0
    g_value_unset(&preference)
    if preferDark { return true }
    g_object_get_property(object, "gtk-theme-name", &preference)
    defer { g_value_unset(&preference) }
    return g_value_get_string(&preference).map { String(cString: $0).lowercased().contains("dark") } ?? false
}
