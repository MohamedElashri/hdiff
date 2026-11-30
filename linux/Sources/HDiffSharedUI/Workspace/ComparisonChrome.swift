import CGtk
import Gtk
import GtkBackend
import HDiffGtkSnapshot
import SwiftCrossUI
import struct SwiftCrossUI.Color

struct ComparisonPalette: Equatable {
    var dark = false
    var windowTint: UInt32?
    var editorBackground: UInt32?
    var editorForeground: UInt32?
    var colors = ComparisonColors()

    private var base: UInt32 { dark ? 0x1e1e1e : 0xffffff }
    var canvas: Color { color(windowTint ?? base) }
    var chrome: Color { windowTint.map { color(blend($0, with: dark ? 0x252529 : 0xf5f5f7, fraction: 0.28)) } ?? canvas }
    var codeCanvas: Color { color(editorBackground ?? base) }
    var codeText: Color { editorForeground.map(color) ?? text }
    var text: Color { color(textRGB) }
    var muted: Color { color(mutedRGB) }
    var textRGB: UInt32 { dark ? 0xededed : 0x202020 }
    var mutedRGB: UInt32 { dark ? 0xb2b4b8 : 0x626369 }
    var rule: Color { color(dark ? 0x404040 : 0xd6d6d7) }
    var center: Color { editorBackground.map { color(blend($0, with: dark ? 0x353535 : 0xe8e8e8, fraction: 0.20)) } ?? color(dark ? 0x292929 : 0xfafafa) }
    var card: Color { color(cardRGB) }
    var cardRGB: UInt32 { dark ? 0x2b2b2b : 0xf0f0f0 }
    var cardBorder: Color { color(dark ? 0x524061 : 0xe1cbee) }
    var pill: Color { color(dark ? 0x303030 : 0xe8e8e8) }
    var activeControl: Color { color(dark ? 0x424043 : 0xdad8dc) }
    var activeBadge: Color { color(dark ? 0x8d55b6 : 0xa274c8) }
    var inactiveBadge: Color { color(dark ? 0x39303f : 0xf0e6f8) }
    var accent: Color { color(controlAccentRGB) }
    var controlAccentRGB: UInt32 { dark ? 0xb179dd : 0x8e4ebc }
    var selectedList: Color { color(selectedListRGB) }
    var selectedListRGB: UInt32 { dark ? 0x212c3e : 0xe0ebfd }

    func fillRGB(_ kind: DiffDocument.Row.Kind, selected: Bool) -> UInt32 {
        if kind != .same && !colors.usesClassic {
            return shade(colors.rgb(kind), strength: selected ? 0.47 : 0.30)
        }
        switch kind {
        case .same: return editorBackground ?? base
        case .modified: return dark ? (selected ? 0x304059 : 0x283445) : (selected ? 0xcdddf6 : 0xe1eefc)
        case .added: return dark ? 0x284134 : 0xc5e7cd
        case .removed: return dark ? 0x513337 : 0xf7cfcc
        }
    }

    func gutterRGB(_ kind: DiffDocument.Row.Kind) -> UInt32 {
        if kind != .same && !colors.usesClassic { return shade(colors.rgb(kind), strength: 0.67) }
        switch kind {
        case .same: return editorBackground ?? base
        case .modified: return dark ? 0x3d5c8a : 0xa0beed
        case .added: return dark ? 0x315f42 : 0x9bd4a8
        case .removed: return dark ? 0x774243 : 0xf2a8a2
        }
    }

    func accent(for kind: DiffDocument.Row.Kind) -> Color {
        color(accentRGB(for: kind))
    }

    func accentRGB(for kind: DiffDocument.Row.Kind) -> UInt32 {
        if kind != .same && !colors.usesClassic { return colors.rgb(kind) }
        switch kind {
        case .same: return mutedRGB
        case .modified: return dark ? 0x5a9be4 : 0x468cdb
        case .added: return dark ? 0x70ba84 : 0x40a353
        case .removed: return dark ? 0xd47d7d : 0xd85f59
        }
    }

    func emphasis(_ kind: DiffDocument.Row.Kind) -> UInt32 {
        if kind != .same && !colors.usesClassic { return shade(colors.rgb(kind), strength: 0.77) }
        switch kind {
        case .same, .modified: return dark ? 0x42638b : 0xa1c4eb
        case .removed: return dark ? 0x845053 : 0xefa8a3
        case .added: return dark ? 0x456e51 : 0x9dd2a8
        }
    }

    var conflictHighlight: UInt32 {
        colors.usesClassic ? (dark ? 0x504024 : 0xf4e2bc)
            : shade(colors.monochrome ? colors.change : colors.conflict, strength: 0.48)
    }

    private func shade(_ rgb: UInt32, strength: Double) -> UInt32 {
        blend(editorBackground ?? base, with: rgb, fraction: min(1, max(0, colors.intensity * strength)))
    }
}

private func blend(_ base: UInt32, with color: UInt32, fraction: Double) -> UInt32 {
    var result: UInt32 = 0
    for shift in [16, 8, 0] {
        let a = Double((base >> shift) & 255)
        let b = Double((color >> shift) & 255)
        result |= UInt32((a + (b - a) * fraction).rounded()) << shift
    }
    return result
}

func color(_ hex: UInt32) -> Color {
    Color(red: Double((hex >> 16) & 255) / 255,
          green: Double((hex >> 8) & 255) / 255,
          blue: Double(hex & 255) / 255)
}

struct ChromeButton: View {
    let title: String
    let icon: ChromeIcon
    let palette: ComparisonPalette
    var active = false
    var enabled = true
    let action: @MainActor @Sendable () -> Void

    var body: some View {
        ChromeButtonWidget().environment(\.chromeButton, self)
    }
}

private struct ChromeButtonKey: EnvironmentKey {
    static let defaultValue: ChromeButton? = nil
}

private extension EnvironmentValues {
    var chromeButton: ChromeButton? {
        get { self[ChromeButtonKey.self] }
        set { self[ChromeButtonKey.self] = newValue }
    }
}

private struct ChromeButtonWidget: GtkWidgetRepresentable {
    private static let style: Gtk.CSSProvider = {
        let provider = Gtk.CSSProvider()
        provider.loadCss(from: """
            button.hdiff-chrome { min-width: 0; min-height: 0; padding: 0; border: none; box-shadow: none; background: transparent; }
            button.hdiff-chrome:active { opacity: 0.8; }
            button.hdiff-chrome:disabled { opacity: 0.5; }
            """)
        return provider
    }()

    struct Drawing: Equatable {
        let icon: ChromeIcon
        let ink: Gtk.Color
        let highlight: Gtk.Color?

        func draw(_ cr: OpaquePointer, width: Int32, height: Int32) {
            let x = Double(width) / 2, y = Double(height) / 2
            if let highlight {
                cairo_set_source_rgba(cr, Double(highlight.red), Double(highlight.green), Double(highlight.blue), Double(highlight.alpha))
                cairo_arc(cr, x, y, 12, 0, 2 * .pi)
                cairo_fill(cr)
            }
            cairo_set_source_rgba(cr, Double(ink.red), Double(ink.green), Double(ink.blue), Double(ink.alpha))
            cairo_set_line_width(cr, 1.15)
            cairo_set_line_cap(cr, CAIRO_LINE_CAP_ROUND)
            cairo_set_line_join(cr, CAIRO_LINE_JOIN_ROUND)
            for line in icon.lines {
                guard let start = line.first else { continue }
                cairo_move_to(cr, x - 7 + start.x * 0.875, y - 7 + start.y * 0.875)
                for point in line.dropFirst() {
                    cairo_line_to(cr, x - 7 + point.x * 0.875, y - 7 + point.y * 0.875)
                }
            }
            cairo_stroke(cr)
        }
    }

    final class Control {
        var drawing: Drawing?
        var title: String?
        var enabled: Bool?
        var action: (@MainActor @Sendable () -> Void)?
    }

    func makeCoordinator() -> Control { Control() }

    func makeGtkWidget(context: Context) -> Gtk.Button {
        _ = Self.style
        let button = Gtk.Button()
        gtk_widget_add_css_class(button.widgetPointer, "hdiff-chrome")
        button.hasFrame = false
        let area = gtk_drawing_area_new()!
        let drawingArea = UnsafeMutableRawPointer(area).assumingMemoryBound(to: GtkDrawingArea.self)
        gtk_drawing_area_set_content_width(drawingArea, 24)
        gtk_drawing_area_set_content_height(drawingArea, 24)
        let control = context.coordinator
        gtk_drawing_area_set_draw_func(drawingArea, { _, cr, width, height, data in
            guard let cr, let data else { return }
            MainActor.assumeIsolated {
                Unmanaged<Control>.fromOpaque(data).takeUnretainedValue().drawing?.draw(cr, width: width, height: height)
            }
        }, Unmanaged.passRetained(control).toOpaque(), { data in
            if let data { Unmanaged<Control>.fromOpaque(data).release() }
        })
        let nativeButton = UnsafeMutableRawPointer(button.widgetPointer).assumingMemoryBound(to: GtkButton.self)
        gtk_button_set_child(nativeButton, area)
        button.clicked = { [weak control] _ in control?.action?() }
        return button
    }

    func updateGtkWidget(_ button: Gtk.Button, context: Context) {
        guard let model = context.environment.chromeButton else { return }
        let control = context.coordinator
        control.action = model.action
        let enabled = model.enabled && context.environment.isEnabled
        if control.enabled != enabled {
            control.enabled = enabled
            button.sensitive = enabled
        }
        if control.title != model.title {
            control.title = model.title
            gtk_widget_set_tooltip_text(button.widgetPointer, model.title)
            hdiff_accessible_label(UnsafeMutableRawPointer(button.widgetPointer), model.title)
        }
        let ink = model.active ? model.palette.accent : (model.enabled ? model.palette.muted : model.palette.muted.opacity(0.45))
        let drawing = Drawing(icon: model.icon, ink: ink.resolve(in: context.environment).gtkColor,
                              highlight: model.active ? model.palette.activeControl.resolve(in: context.environment).gtkColor : nil)
        if control.drawing != drawing {
            control.drawing = drawing
            let nativeButton = UnsafeMutableRawPointer(button.widgetPointer).assumingMemoryBound(to: GtkButton.self)
            if let area = gtk_button_get_child(nativeButton) { gtk_widget_queue_draw(area) }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, gtkWidget: Gtk.Button, context: Context) -> ViewSize {
        ViewSize(24, 24)
    }
}

struct ControlPill<Content: View>: View {
    let palette: ComparisonPalette
    @ViewBuilder let content: () -> Content

    var body: some View {
        HStack(spacing: 3) { content() }
            .padding(.horizontal, 2)
            .padding(.vertical, 1)
            .background { Capsule().fill(palette.pill) }
    }
}

struct SideBadge: View {
    let side: Int
    let palette: ComparisonPalette
    var active = false

    var body: some View {
        Text(side == 0 ? "A" : "B")
            .untruncatedLabel()
            .font(.system(size: 9, weight: .semibold))
            .foregroundColor(active ? .white : palette.accent)
            .frame(width: 15, height: 14)
            .background {
                RoundedRectangle(cornerRadius: 3).fill(active ? palette.activeBadge : palette.inactiveBadge)
            }
    }
}

enum ChromeIcon: Equatable, Sendable {
    case blocks, fluid, unified, sidebar, shelf, file, open, swap, edit, home
    case numbers, collapse, find, processing, check, export, appearance, syntax, settings, mergeBase, up, down, left, right, info
    case stacked, oneUp, split, difference, eyedropper

    @MainActor
    func outline(_ foreground: Color) -> some View {
        IconLines(icon: self)
            .chromeStroke(foreground, width: 1.15)
            .frame(width: 14, height: 14)
    }

    fileprivate var lines: [[SIMD2<Double>]] {
        switch self {
        case .blocks:
            return [box(1, 3, 15, 13), [.init(8, 3), .init(8, 13)]]
        case .stacked:
            return [box(2, 2, 14, 14), horizontal(8, 2, 14)]
        case .oneUp:
            return [box(2, 2, 14, 14), [.init(4, 11), .init(7, 7), .init(9, 10), .init(11, 8), .init(13, 11)]]
        case .split:
            return [box(1, 3, 15, 13), [.init(10, 3), .init(6, 13)]]
        case .difference:
            return [box(2, 2, 11, 11), box(5, 5, 14, 14)]
        case .eyedropper:
            return [[.init(2, 14), .init(4, 10), .init(10, 4), .init(12, 6), .init(6, 12), .init(2, 14)],
                    [.init(8, 4), .init(12, 8)], [.init(10, 4), .init(12, 2), .init(14, 4), .init(12, 6)]]
        case .fluid:
            return [[.init(2, 5), .init(6, 5), .init(9, 3), .init(13, 3), .init(15, 5),
                     .init(13, 7), .init(9, 7), .init(6, 9), .init(2, 9), .init(1, 11),
                     .init(3, 13), .init(7, 13), .init(10, 11), .init(14, 11)]]
        case .unified:
            return [box(1, 3, 15, 13), [.init(5, 3), .init(5, 13)], horizontal(6, 7, 13), horizontal(9, 7, 13)]
        case .sidebar:
            return [box(1, 3, 15, 13), [.init(10, 3), .init(10, 13)], horizontal(6, 12, 13), horizontal(9, 12, 13)]
        case .shelf:
            return [box(1, 3, 15, 13), horizontal(7, 1, 15)]
        case .file:
            return [[.init(3, 1), .init(9, 1), .init(13, 5), .init(13, 15), .init(3, 15), .init(3, 1)],
                    [.init(9, 1), .init(9, 5), .init(13, 5)], horizontal(8, 5, 11), horizontal(11, 5, 11)]
        case .edit:
            return [[.init(2, 14), .init(3, 10), .init(11, 2), .init(14, 5), .init(6, 13), .init(2, 14)],
                    [.init(9, 4), .init(12, 7)]]
        case .open:
            return [[.init(1, 13), .init(1, 4), .init(5, 4), .init(7, 6), .init(14, 6), .init(14, 8)],
                    [.init(1, 13), .init(4, 8), .init(15, 8), .init(13, 13), .init(1, 13)]]
        case .home:
            return [[.init(1, 7), .init(8, 1), .init(15, 7)],
                    [.init(3, 6), .init(3, 15), .init(13, 15), .init(13, 6)],
                    [.init(6, 15), .init(6, 10), .init(10, 10), .init(10, 15)]]
        case .swap:
            return [horizontal(5, 2, 14), [.init(11, 2), .init(14, 5), .init(11, 8)],
                    horizontal(11, 2, 14), [.init(5, 8), .init(2, 11), .init(5, 14)]]
        case .numbers:
            return [horizontal(4, 6, 14), horizontal(8, 6, 14), horizontal(12, 6, 14),
                    horizontal(4, 2, 3), horizontal(8, 2, 3), horizontal(12, 2, 3)]
        case .collapse:
            return [horizontal(8, 2, 14), [.init(5, 3), .init(8, 6), .init(11, 3)],
                    [.init(5, 13), .init(8, 10), .init(11, 13)]]
        case .find:
            return [[.init(6, 2), .init(9, 3), .init(11, 6), .init(10, 9), .init(7, 11),
                     .init(4, 10), .init(2, 7), .init(3, 4), .init(6, 2)],
                    [.init(10, 10), .init(14, 14)]]
        case .info:
            return [[.init(8, 1), .init(13, 3), .init(15, 8), .init(13, 13),
                     .init(8, 15), .init(3, 13), .init(1, 8), .init(3, 3), .init(8, 1)],
                    [.init(8, 5), .init(8, 5.5)], [.init(8, 8), .init(8, 12)]]
        case .processing:
            return [[.init(8, 1), .init(13, 3), .init(15, 8), .init(13, 13),
                     .init(8, 15), .init(3, 13), .init(1, 8), .init(3, 3), .init(8, 1)],
                    horizontal(5, 4, 12), horizontal(8, 6, 10), horizontal(11, 7.5, 8.5)]
        case .export:
            return [[.init(3, 7), .init(3, 14), .init(13, 14), .init(13, 7)],
                    [.init(8, 10), .init(8, 2)], [.init(5, 5), .init(8, 2), .init(11, 5)]]
        case .check: return [[.init(3, 8), .init(6, 11), .init(13, 4)]]
        case .mergeBase:
            return [[.init(8, 3), .init(4, 11), .init(12, 11), .init(8, 3)],
                    [.init(7, 13), .init(9, 13)]]
        case .syntax:
            return [[.init(7, 8), .init(13, 2), .init(15, 4), .init(9, 10), .init(7, 8)],
                    [.init(7, 8), .init(5, 9), .init(4, 12), .init(2, 14), .init(7, 13), .init(9, 10)]]
        case .settings:
            return [horizontal(4, 2, 14), horizontal(8, 2, 14), horizontal(12, 2, 14),
                    [.init(6, 2), .init(6, 6)], [.init(10, 6), .init(10, 10)], [.init(5, 10), .init(5, 14)]]
        case .appearance:
            return [box(2, 2, 14, 14), [.init(8, 3), .init(8, 13)],
                    horizontal(6, 4, 7), horizontal(9, 4, 7), horizontal(12, 4, 7)]
        case .up: return [[.init(3, 10), .init(8, 5), .init(13, 10)]]
        case .down: return [[.init(3, 6), .init(8, 11), .init(13, 6)]]
        case .left: return [[.init(10, 3), .init(5, 8), .init(10, 13)]]
        case .right: return [[.init(6, 3), .init(11, 8), .init(6, 13)]]
        }
    }

    private func box(_ x: Double, _ y: Double, _ right: Double, _ bottom: Double) -> [SIMD2<Double>] {
        [.init(x, y), .init(right, y), .init(right, bottom), .init(x, bottom), .init(x, y)]
    }

    private func horizontal(_ y: Double, _ start: Double, _ end: Double) -> [SIMD2<Double>] {
        [.init(start, y), .init(end, y)]
    }
}

private struct IconLines: Shape {
    let icon: ChromeIcon

    func path(in rect: Path.Rect) -> Path {
        var path = Path()
        for line in icon.lines {
            let points = line.map { rect.origin + rect.size * $0 / 16 }
            guard let start = points.first else { continue }
            path = path.move(to: start)
            for end in points.dropFirst() {
                path = path.addLine(to: end)
            }
        }
        return path
    }
}
