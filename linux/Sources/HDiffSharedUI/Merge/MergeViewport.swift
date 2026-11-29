import CGtk
import Gtk
import SwiftCrossUI

/// Each flowing pane has its own height. Link corresponding regions even when they contain different numbers of lines.
@MainActor
final class MergeViewport: ObservableObject {
    private struct WidgetRef {
        weak var widget: Gtk.Widget?
    }

    private final class ScrollSignal {
        weak var owner: MergeViewport?
        let lane: Int

        init(owner: MergeViewport, lane: Int) {
            self.owner = owner
            self.lane = lane
        }
    }

    private var panes: [Int: WidgetRef] = [:]
    private var anchors: [Int: [Int: WidgetRef]] = [:]
    private var lanes: [Int] = []
    private var bands: [Int] = []
    private var synchronizing = false

    func attach(_ widget: Gtk.Widget, lane: Int) {
        if panes[lane]?.widget === widget { return }
        panes[lane] = WidgetRef(widget: widget)
        guard let adjustment = gtk_scrolled_window_get_vadjustment(widget.opaquePointer) else { return }
        let signal = ScrollSignal(owner: self, lane: lane)
        let callback: @convention(c) (UnsafeMutablePointer<GtkAdjustment>?, UnsafeMutableRawPointer?) -> Void = { changed, data in
            guard let changed, let data else { return }
            MainActor.assumeIsolated {
                let signal = Unmanaged<ScrollSignal>.fromOpaque(data).takeUnretainedValue()
                signal.owner?.didScroll(changed, lane: signal.lane)
            }
        }
        g_signal_connect_data(UnsafeMutableRawPointer(adjustment), "value-changed", unsafeBitCast(callback, to: GCallback.self),
                              Unmanaged.passRetained(signal).toOpaque(), { data, _ in
            if let data { Unmanaged<ScrollSignal>.fromOpaque(data).release() }
        }, GConnectFlags(rawValue: 0))
    }

    func mark(_ widget: Gtk.Widget, band: Int, lane: Int) {
        anchors[lane, default: [:]][band] = WidgetRef(widget: widget)
    }

    func use(lanes: [Int], bands: [Int]) {
        self.lanes = lanes
        self.bands = bands
        let visible = Set(bands)
        for lane in Array(anchors.keys) {
            anchors[lane] = anchors[lane]?.filter { visible.contains($0.key) && $0.value.widget != nil }
        }
    }

    func reveal(_ band: Int?) -> Bool {
        synchronizing = true
        defer { synchronizing = false }
        var success = !lanes.isEmpty
        for lane in lanes {
            guard let adjustment = adjustment(for: lane), gtk_adjustment_get_page_size(adjustment) > 0 else {
                success = false
                continue
            }
            if let band {
                guard let y = offset(band, in: lane, adjustment: adjustment) else {
                    success = false
                    continue
                }
                gtk_adjustment_set_value(adjustment, y - 48)
            } else {
                gtk_adjustment_set_value(adjustment, gtk_adjustment_get_lower(adjustment))
            }
        }
        return success
    }

    private func adjustment(for lane: Int) -> UnsafeMutablePointer<GtkAdjustment>? {
        guard let widget = panes[lane]?.widget else { return nil }
        return gtk_scrolled_window_get_vadjustment(widget.opaquePointer)
    }

    private func offset(_ band: Int, in lane: Int, adjustment: UnsafeMutablePointer<GtkAdjustment>) -> Double? {
        guard let scroll = panes[lane]?.widget, let anchor = anchors[lane]?[band]?.widget else { return nil }
        var bounds = graphene_rect_t()
        guard gtk_widget_compute_bounds(anchor.widgetPointer, scroll.widgetPointer, &bounds) != 0 else { return nil }
        return Double(bounds.origin.y) + gtk_adjustment_get_value(adjustment)
    }

    private func stops(for lane: Int, adjustment: UnsafeMutablePointer<GtkAdjustment>) -> [Double]? {
        let offsets = bands.compactMap { offset($0, in: lane, adjustment: adjustment) }
        guard offsets.count == bands.count else { return nil }
        return [gtk_adjustment_get_lower(adjustment)] + offsets + [gtk_adjustment_get_upper(adjustment)]
    }

    private func didScroll(_ changed: UnsafeMutablePointer<GtkAdjustment>, lane: Int) {
        guard !synchronizing, lanes.count > 1, lanes.contains(lane), changed == adjustment(for: lane),
              let stops = stops(for: lane, adjustment: changed) else { return }
        let position = gtk_adjustment_get_value(changed)
        guard let index = stops.indices.dropLast().last(where: { stops[$0] <= position }) else { return }
        let progress = min(1, max(0, (position - stops[index]) / max(1, stops[index + 1] - stops[index])))
        synchronizing = true
        defer { synchronizing = false }
        for other in lanes where other != lane {
            guard let adjustment = adjustment(for: other), let target = self.stops(for: other, adjustment: adjustment) else { continue }
            gtk_adjustment_set_value(adjustment, target[index] + progress * (target[index + 1] - target[index]))
        }
    }
}
