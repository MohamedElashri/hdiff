import CGtk
import Gtk
import GtkBackend
import HDiffGtkSnapshot
import SwiftCrossUI

struct ResizeGrip: View {
    var vertical = false
    let resize: @MainActor @Sendable (Double) -> Void
    static let thickness = 7.0

    var body: some View {
        Separator(vertical: vertical)
            .environment(\.onPaneResize, resize)
            .frame(width: vertical ? nil : Self.thickness, height: vertical ? Self.thickness : nil)
            .frame(maxWidth: vertical ? .infinity : nil, maxHeight: vertical ? nil : .infinity)
    }

    private struct Separator: GtkWidgetRepresentable {
        let vertical: Bool
        final class Handler {
            var resize: (@MainActor @Sendable (Double) -> Void)?
        }

        func makeCoordinator() -> Handler { Handler() }

        func makeGtkWidget(context: Context) -> Gtk.Widget {
            let widget = gtk_separator_new(vertical ? GTK_ORIENTATION_HORIZONTAL : GTK_ORIENTATION_VERTICAL)!
            hdiff_resize_grip(widget, vertical ? 1 : 0, { value, data in
                guard let data else { return }
                MainActor.assumeIsolated {
                    Unmanaged<Handler>.fromOpaque(data).takeUnretainedValue().resize?(value)
                }
            }, Unmanaged.passRetained(context.coordinator).toOpaque(), { data in
                if let data { Unmanaged<Handler>.fromOpaque(data).release() }
            })
            return Gtk.Widget(widget)
        }

        func updateGtkWidget(_ widget: Gtk.Widget, context: Context) {
            context.coordinator.resize = context.environment.onPaneResize
        }

        func sizeThatFits(_ proposal: ProposedViewSize, gtkWidget: Gtk.Widget, context: Context) -> ViewSize {
            ViewSize(proposal.width ?? 0, proposal.height ?? 0)
        }
    }
}

private struct PaneResizeKey: EnvironmentKey {
    static let defaultValue: (@MainActor @Sendable (Double) -> Void)? = nil
}

private extension EnvironmentValues {
    var onPaneResize: (@MainActor @Sendable (Double) -> Void)? {
        get { self[PaneResizeKey.self] }
        set { self[PaneResizeKey.self] = newValue }
    }
}
