import CGtk
import Foundation
import Gtk
import GtkBackend
import HDiffGtkSnapshot
import SwiftCrossUI

struct LinearPreview: Decodable, Sendable {
    let size: [Int32]
    let rgba: Data
}

final class CanvasTexture {
    let pointer: OpaquePointer
    var width: Int32 { gdk_texture_get_width(pointer) }
    var height: Int32 { gdk_texture_get_height(pointer) }

    static var supportsNativeHDR: Bool {
        guard hdiff_hdr_texture_available() != 0, let display = gdk_display_get_default() else { return false }
        return g_type_check_instance_is_a(UnsafeMutableRawPointer(display).assumingMemoryBound(to: GTypeInstance.self),
                                          g_type_from_name("GdkWaylandDisplay")) != 0
    }

    init(_ preview: LinearPreview) throws {
        guard preview.size.count == 2,
              let texture = preview.rgba.withUnsafeBytes({
                  hdiff_hdr_texture($0.baseAddress, $0.count, preview.size[0], preview.size[1])
              }) else {
            throw Core.Failure(message: "GTK could not create the linear HDR texture.")
        }
        pointer = OpaquePointer(texture)
    }

    init?(_ raster: Raster) {
        cairo_surface_flush(raster.surface)
        let width = cairo_image_surface_get_width(raster.surface)
        let height = cairo_image_surface_get_height(raster.surface)
        let stride = UInt(cairo_image_surface_get_stride(raster.surface))
        guard let pixels = cairo_image_surface_get_data(raster.surface),
              let bytes = g_bytes_new(pixels, stride * UInt(height)) else { return nil }
        defer { g_bytes_unref(bytes) }
        guard let texture = gdk_memory_texture_new(width, height, GDK_MEMORY_B8G8R8A8_PREMULTIPLIED, bytes, stride)
        else { return nil }
        pointer = texture
    }

    deinit { g_object_unref(UnsafeMutableRawPointer(pointer)) }
}

final class HDRCanvasState: ObservableObject {
    var snapshot: ((OpaquePointer, Double, Double, Double) -> Void)?
}

struct HDRCanvas: GtkWidgetRepresentable {
    let canvasState: HDRCanvasState
    let pointer: ImageCanvasPointer

    func makeGtkWidget(context: Context) -> Gtk.Widget {
        let data = Unmanaged.passRetained(canvasState).toOpaque()
        let widget = hdiff_snapshot_widget({ snapshot, width, height, scale, data in
            guard let snapshot, let data else { return }
            let state = Unmanaged<HDRCanvasState>.fromOpaque(data).takeUnretainedValue()
            MainActor.assumeIsolated { state.snapshot?(OpaquePointer(snapshot), Double(width), Double(height), scale) }
        }, data, { data in
            if let data { Unmanaged<HDRCanvasState>.fromOpaque(data).release() }
        })
        let canvas = Gtk.Widget(OpaquePointer(widget!))
        ImageCanvasInput.attach(to: canvas, pointer: pointer)
        return canvas
    }

    func updateGtkWidget(_ widget: Gtk.Widget, context: Context) {
        gtk_widget_queue_draw(widget.widgetPointer)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, gtkWidget: Gtk.Widget, context: Context) -> ViewSize {
        ViewSize(proposal.width ?? 0, proposal.height ?? 0)
    }
}
