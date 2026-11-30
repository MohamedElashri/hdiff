import CGtk
import Foundation
import Gtk
@_spi(Backends) import SwiftCrossUI

/// Keeps SwiftCrossUI's text rendering and reuses its measurements for unchanged GTK labels.
struct Text: View {
    let string: String

    init(_ string: String) { self.string = string }

    var body: some View { EmptyView() }
    var _asMenuItems: [SwiftCrossUI.MenuItem] { SwiftCrossUI.Text(string)._asMenuItems }

    func children<Backend: BaseAppBackend>(backend: Backend, snapshots: [ViewGraphSnapshotter.NodeSnapshot]?,
                                            environment: EnvironmentValues) -> any ViewGraphNodeChildren {
        Measurements()
    }

    func asWidget<Backend: BaseAppBackend>(_ children: any ViewGraphNodeChildren, backend: Backend) -> Backend.Widget {
        backend.createTextView()
    }

    func computeLayout<Backend: BaseAppBackend>(_ widget: Backend.Widget, children: any ViewGraphNodeChildren,
                                                 proposedSize: ProposedViewSize, environment: EnvironmentValues,
                                                 backend: Backend) -> ViewLayoutResult {
        let text = SwiftCrossUI.Text(string)
        guard let label = widget as? Gtk.Label else {
            return text.computeLayout(widget, proposedSize: proposedSize, environment: environment, backend: backend)
        }
        let settings = LabelSettings(
            string: string, font: environment.resolvedFont, lines: environment.lineLimitSettings,
            foreground: environment.suggestedForegroundColor.resolve(in: environment),
            alignment: environment.multilineTextAlignment, selectable: environment.isTextSelectionEnabled,
            textCase: environment.textCase, locale: environment.locale, scale: gtk_widget_get_scale_factor(label.widgetPointer),
            direction: gtk_widget_get_direction(label.widgetPointer).rawValue,
            ellipsize: pangoEllipsize(of: label), themeRevision: GTKTextSettings.shared.revision
        )
        let cache = children as! Measurements
        if cache.settings != settings {
            cache.settings = settings
            cache.sizes.removeAll(keepingCapacity: true)
        }
        if let layout = cache.sizes[proposedSize] { return layout }
        let layout = text.computeLayout(widget, proposedSize: proposedSize, environment: environment, backend: backend)
        if cache.sizes.count >= 12 { cache.sizes.removeAll(keepingCapacity: true) }
        cache.sizes[proposedSize] = layout
        return layout
    }

    func commit<Backend: BaseAppBackend>(_ widget: Backend.Widget, children: any ViewGraphNodeChildren,
                                          layout: ViewLayoutResult, environment: EnvironmentValues, backend: Backend) {
        SwiftCrossUI.Text(string).commit(widget, layout: layout, environment: environment, backend: backend)
    }

    private func pangoEllipsize(of label: Gtk.Label) -> UInt32 {
        gtk_label_get_ellipsize(label.opaquePointer).rawValue
    }

    private struct LabelSettings: Equatable {
        let string: String
        let font: Font.Resolved
        let lines: LineLimit?
        let foreground: SwiftCrossUI.Color.Resolved
        let alignment: HorizontalAlignment
        let selectable: Bool
        let textCase: SwiftCrossUI.Text.Case?
        let locale: Locale
        let scale: Int32
        let direction: UInt32
        let ellipsize: UInt32
        let themeRevision: Int
    }

    private final class Measurements: ViewGraphNodeChildren {
        var settings: LabelSettings?
        var sizes: [ProposedViewSize: ViewLayoutResult] = [:]
        var widgets: [AnyWidget] { [] }
        var erasedNodes: [ErasedViewGraphNode] { [] }
    }
}

@MainActor
private final class GTKTextSettings {
    static let shared = GTKTextSettings()
    private(set) var revision = 0

    private init() {
        guard let settings = gtk_settings_get_default() else { return }
        let changed: @convention(c) (OpaquePointer?, UnsafeMutablePointer<GParamSpec>?, UnsafeMutableRawPointer?) -> Void = {
            _, _, _ in MainActor.assumeIsolated { GTKTextSettings.shared.revision &+= 1 }
        }
        g_signal_connect_data(UnsafeMutableRawPointer(settings), "notify", unsafeBitCast(changed, to: GCallback.self),
                              nil, nil, GConnectFlags(rawValue: 0))
    }
}
