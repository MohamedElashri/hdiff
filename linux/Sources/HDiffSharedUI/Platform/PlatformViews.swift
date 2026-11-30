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

struct CodePreview: View {
    let text: String

    var body: some View {
        CodeLabel().environment(\.codePreview, text)
    }
}

private struct CodePreviewKey: EnvironmentKey {
    static let defaultValue = ""
}

private extension EnvironmentValues {
    var codePreview: String {
        get { self[CodePreviewKey.self] }
        set { self[CodePreviewKey.self] = newValue }
    }
}

private struct CodeLabel: GtkWidgetRepresentable {
    final class Configuration {
        var text: String?
        var family: String?
        var size: Int?
        var width: Int?
        var color: Gtk.Color?
    }

    func makeCoordinator() -> Configuration { Configuration() }

    func makeGtkWidget(context: Context) -> Gtk.Label {
        let label = Gtk.Label(string: "")
        label.selectable = true
        label.xalign = 0
        label.yalign = 0
        label.ellipsize = .none
        label.wrap = true
        label.lineWrapMode = .wordCharacter
        return label
    }

    func updateGtkWidget(_ label: Gtk.Label, context: Context) {
        let text = context.environment.codePreview
        let appearance = context.environment.textAppearance
        let color = context.environment.suggestedForegroundColor.resolve(in: context.environment).gtkColor
        let previous = context.coordinator
        let family = appearance.fontFamily
        let size = appearance.fontSize
        let width = appearance.tabWidth
        let metricsChanged = previous.family != family || previous.size != size || previous.width != width
        if previous.text != text {
            label.label = text
            previous.text = text
        }
        guard metricsChanged || previous.color != color,
              let font = CodeFont.description(family: family, size: size) else { return }
        defer { pango_font_description_free(font) }
        if metricsChanged {
            CodeFont.withTabs(label, width: width, font: font) { gtk_label_set_tabs(label.opaquePointer, $0) }
        }
        if let attributes = pango_attr_list_new() {
            defer { pango_attr_list_unref(attributes) }
            if let baseFont = pango_attr_font_desc_new(font) { pango_attr_list_insert(attributes, baseFont) }
            if let ink = pango_attr_foreground_new(UInt16(color.red * 65535), UInt16(color.green * 65535), UInt16(color.blue * 65535)) {
                pango_attr_list_insert(attributes, ink)
            }
            gtk_label_set_attributes(label.opaquePointer, attributes)
        }
        previous.family = family
        previous.size = size
        previous.width = width
        previous.color = color
    }

    func sizeThatFits(_ proposal: ProposedViewSize, gtkWidget: Gtk.Label, context: Context) -> ViewSize {
        let natural = gtkWidget.measure(orientation: .horizontal, forPerpendicularSize: -1).natural
        let offered = proposal.width.flatMap { $0.isFinite ? Int($0) : nil } ?? natural
        let width = min(natural, max(1, offered))
        let height = gtkWidget.measure(orientation: .vertical, forPerpendicularSize: width).natural
        return ViewSize(Double(width), Double(height))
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
