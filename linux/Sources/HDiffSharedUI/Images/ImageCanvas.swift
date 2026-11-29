import CGtk
import Foundation
import Gtk
import GtkBackend
import HDiffGtkSnapshot
import SwiftCrossUI

struct ImagePixel: Equatable {
    let x: Int
    let y: Int
}

enum ImageZoom: String, CaseIterable, Sendable, CustomStringConvertible {
    case adaptive = "Adaptive", fit = "Fit", actual = "Actual Pixels", custom = "Custom"

    var description: String { rawValue }
}

struct ImageCanvasInput {
    let event: Int
    let point: SIMD2<Double>
    let width: Double
    let height: Double
    let displayScale: Double

    static func attach(to widget: Gtk.Widget, pointer: ImageCanvasPointer) {
        hdiff_canvas_on_pointer(widget.widgetPointer, { event, x, y, width, height, scale, data in
            guard let data else { return }
            let pointer = Unmanaged<ImageCanvasPointer>.fromOpaque(data).takeUnretainedValue()
            MainActor.assumeIsolated {
                pointer.handle?(Self(event: Int(event), point: SIMD2(x, y), width: Double(width), height: Double(height), displayScale: scale))
            }
        }, Unmanaged.passRetained(pointer).toOpaque(), { data in
            if let data { Unmanaged<ImageCanvasPointer>.fromOpaque(data).release() }
        })
    }
}

final class ImageCanvasPointer: ObservableObject {
    var handle: ((ImageCanvasInput) -> Void)?
    var drag: Drag?

    enum Drag {
        case image(ImageDrawingConfiguration.Viewport)
        case divider(Int, Double)
        case navigator(ImageDrawingConfiguration.Viewport, ImageDrawingConfiguration.Rect, SIMD2<Double>)
    }
}

struct ImageDrawingConfiguration {
    let images: [Raster]
    let details: ImageDocument.Details
    let mask: Raster?
    let layout: ImageLayout
    let side: Int
    let dividers: SIMD2<Double>
    let slanted: Bool
    let zoomMode: ImageZoom
    let zoom: Double
    let center: SIMD2<Double>
    let sample: ImagePixel?
    let dark: Bool
    let preferences: ImageCanvasPreferences
    let maskOpacity: Double
    let showsNavigator: Bool
    let navigatorVisible: Bool
    let showsOutlines: Bool

    struct Rect {
        let x, y, width, height: Double
        var origin: SIMD2<Double> { SIMD2(x, y) }
        var size: SIMD2<Double> { SIMD2(width, height) }

        func contains(_ point: SIMD2<Double>) -> Bool {
            point.x >= x && point.x < x + width && point.y >= y && point.y < y + height
        }

        var native: graphene_rect_t {
            var rect = graphene_rect_t()
            graphene_rect_init(&rect, Float(x), Float(y), Float(width), Float(height))
            return rect
        }
    }

    struct Viewport {
        let frame: Rect
        let image: Rect
        let scale: Double

        func panned(_ delta: SIMD2<Double>) -> SIMD2<Double> {
            let current = (frame.origin + frame.size / 2 - image.origin - delta) / image.size
            return centered(at: current)
        }

        func centered(at point: SIMD2<Double>) -> SIMD2<Double> {
            let half = frame.size / (2 * image.size)
            return SIMD2(clampCenter(point.x, half.x), clampCenter(point.y, half.y))
        }

        func pixel(at point: SIMD2<Double>) -> ImagePixel? {
            guard image.contains(point), frame.contains(point) else { return nil }
            let position = (point - image.origin) / scale
            return ImagePixel(x: Int(position.x.rounded(.down)), y: Int(position.y.rounded(.down)))
        }

        private func clampCenter(_ value: Double, _ half: Double) -> Double {
            let edge = min(0.5, half)
            return min(max(edge, value), 1 - edge)
        }
    }

    private func panes(_ width: Double, _ height: Double) -> [(side: Int, frame: Rect)] {
        let full = Rect(x: 0, y: 0, width: width, height: height)
        switch layout {
        case .twoUp:
            return [(0, Rect(x: 0, y: 0, width: width / 2, height: height)),
                    (1, Rect(x: width / 2, y: 0, width: width / 2, height: height))]
        case .stacked:
            return [(0, Rect(x: 0, y: 0, width: width, height: height / 2)),
                    (1, Rect(x: 0, y: height / 2, width: width, height: height / 2))]
        case .oneUp, .difference: return [(side, full)]
        case .split: return [(side, full), (1 - side, full)]
        }
    }

    func viewport(width: Double, height: Double, scale: Double, at point: SIMD2<Double>? = nil) -> Viewport {
        let frames = panes(width, height)
        let frame = point.flatMap { point in frames.first { $0.frame.contains(point) }?.frame } ?? frames[0].frame
        return viewport(frame, displayScale: scale)
    }

    private func viewport(_ frame: Rect, displayScale: Double) -> Viewport {
        let canvasWidth = Double(details.size[0])
        let canvasHeight = Double(details.size[1])
        let fit = max(0.001, min((frame.width - 24) / canvasWidth, (frame.height - 24) / canvasHeight))
        let actual = 1 / max(displayScale, 0.01)
        let scale = switch zoomMode {
        case .adaptive: min(fit, actual)
        case .fit: fit
        case .actual: actual
        case .custom: actual * zoom
        }
        let size = SIMD2(canvasWidth, canvasHeight) * scale
        func origin(_ start: Double, _ available: Double, _ extent: Double, _ center: Double) -> Double {
            start + (extent <= available ? (available - extent) / 2 : min(0, max(available - extent, available / 2 - center * extent)))
        }
        let image = Rect(x: origin(frame.x, frame.width, size.x, center.x),
                         y: origin(frame.y, frame.height, size.y, center.y), width: size.x, height: size.y)
        return Viewport(frame: frame, image: image, scale: scale)
    }

    func splitter(at point: SIMD2<Double>, width: Double, height: Double) -> Int? {
        guard layout == .split else { return nil }
        if !slanted { return abs(point.x - dividers.x * width) <= 10 ? 0 : nil }
        let side = point.y < height / 2 ? 0 : 1
        let handleY = side == 0 ? 12.0 : height - 12
        let handleX = min(max(13, dividers[side] * width), max(13, width - 13))
        return abs(point.x - handleX) <= 16 && abs(point.y - handleY) <= 12 ? side : nil
    }

    private func splitPolygon(_ side: Int, _ width: Double, _ height: Double) -> [SIMD2<Double>] {
        let top = dividers.x * width
        let bottom = (slanted ? dividers.y : dividers.x) * width
        let edge = side == self.side ? 0.0 : width
        return [SIMD2(edge, 0), SIMD2(top, 0), SIMD2(bottom, height), SIMD2(edge, height)]
    }

    private var background: Double {
        preferences.followsAppearance ? (dark ? 0.15 : 0.94) : min(1, max(0, preferences.background))
    }
    private var rule: Double { dark ? 0.46 : 0.58 }

    private func navigator(_ viewport: Viewport) -> Rect? {
        guard showsNavigator, viewport.image.width > viewport.frame.width || viewport.image.height > viewport.frame.height else { return nil }
        let scale = min(114 / Double(details.size[0]), 80 / Double(details.size[1]))
        let width = Double(details.size[0]) * scale
        let height = Double(details.size[1]) * scale
        return Rect(x: viewport.frame.x + viewport.frame.width - width - 10,
                    y: viewport.frame.y + viewport.frame.height - height - 10, width: width, height: height)
    }

    func navigatorTarget(at point: SIMD2<Double>, width: Double, height: Double, scale: Double) -> (Viewport, Rect)? {
        let viewport = viewport(width: width, height: height, scale: scale, at: point)
        guard let rect = navigator(viewport), rect.contains(point) else { return nil }
        return (viewport, rect)
    }

    private func drawNavigator(_ cr: OpaquePointer, side: Int, viewport: Viewport) {
        guard navigatorVisible, let box = navigator(viewport) else { return }
        let offsets = details.offsets[side]
        let thumbnailScale = box.width / Double(details.size[0])
        cairo_save(cr)
        cairo_rectangle(cr, box.x, box.y, box.width, box.height)
        cairo_clip(cr)
        cairo_set_source_rgb(cr, background, background, background)
        cairo_paint(cr)
        cairo_translate(cr, box.x, box.y)
        cairo_scale(cr, thumbnailScale, thumbnailScale)
        cairo_set_source_surface(cr, images[side].surface, Double(offsets[0]), Double(offsets[1]))
        cairo_paint(cr)
        cairo_restore(cr)

        let minimum = (viewport.frame.origin - viewport.image.origin) / viewport.image.size
        let maximum = minimum + viewport.frame.size / viewport.image.size
        let start = SIMD2(max(0, minimum.x), max(0, minimum.y)) * box.size + box.origin
        let end = SIMD2(min(1, maximum.x), min(1, maximum.y)) * box.size + box.origin
        cairo_rectangle(cr, start.x + 0.75, start.y + 0.75, max(0, end.x - start.x - 1.5), max(0, end.y - start.y - 1.5))
        cairo_set_source_rgba(cr, 1, 0.81, 0, 0.17)
        cairo_fill_preserve(cr)
        cairo_set_source_rgb(cr, 1, 0.81, 0)
        cairo_set_line_width(cr, 1.5)
        cairo_stroke(cr)
        cairo_rectangle(cr, box.x + 0.5, box.y + 0.5, max(0, box.width - 1), max(0, box.height - 1))
        cairo_set_source_rgba(cr, rule, rule, rule, 0.85)
        cairo_set_line_width(cr, 1)
        cairo_stroke(cr)
    }

    private func drawOutline(_ cr: OpaquePointer, _ rect: Rect) {
        guard showsOutlines else { return }
        cairo_rectangle(cr, rect.x + 0.5, rect.y + 0.5, max(0, rect.width - 1), max(0, rect.height - 1))
        cairo_set_source_rgb(cr, rule, rule, rule)
        cairo_set_line_width(cr, 1)
        cairo_stroke(cr)
    }

    private func drawBackdrop(_ cr: OpaquePointer, rect: Rect) {
        guard preferences.transparency != .appearance else { return }
        cairo_save(cr)
        cairo_rectangle(cr, rect.x, rect.y, rect.width, rect.height)
        cairo_clip(cr)
        switch preferences.transparency {
        case .solid:
            let brightness = min(1, max(0, preferences.solidBrightness))
            cairo_set_source_rgb(cr, brightness, brightness, brightness)
            cairo_paint(cr)
        case .checkerboard:
            let size = min(40, max(4, Int(preferences.checkerSize.rounded())))
            if let tile = cairo_image_surface_create(CAIRO_FORMAT_RGB24, Int32(size * 2), Int32(size * 2)),
               let brush = cairo_create(tile) {
                let shade = dark ? 0.28 : 0.82
                cairo_set_source_rgb(brush, shade, shade, shade)
                cairo_paint(brush)
                cairo_set_source_rgb(brush, shade + 0.10, shade + 0.10, shade + 0.10)
                let step = Double(size)
                cairo_rectangle(brush, 0, 0, step, step)
                cairo_rectangle(brush, step, step, step, step)
                cairo_fill(brush)
                cairo_destroy(brush)
                cairo_set_source_surface(cr, tile, rect.x, rect.y)
                if let pattern = cairo_get_source(cr) { cairo_pattern_set_extend(pattern, CAIRO_EXTEND_REPEAT) }
                cairo_paint(cr)
                cairo_surface_destroy(tile)
            }
        case .appearance: break
        }
        cairo_restore(cr)
    }

    func draw(_ cr: OpaquePointer, width: Double, height: Double, displayScale: Double) {
        cairo_set_source_rgb(cr, background, background, background)
        cairo_paint(cr)
        for (side, frame) in panes(width, height) {
            let geometry = viewport(frame, displayScale: displayScale)
            cairo_save(cr)
            if layout == .split {
                let vertices = splitPolygon(side, width, height)
                cairo_move_to(cr, vertices[0].x, vertices[0].y)
                for vertex in vertices.dropFirst() { cairo_line_to(cr, vertex.x, vertex.y) }
                cairo_close_path(cr)
            } else {
                cairo_rectangle(cr, frame.x, frame.y, frame.width, frame.height)
            }
            cairo_clip(cr)
            let offsets = details.offsets[side]
            let image = images[side].surface
            let bounds = Rect(x: geometry.image.x + Double(offsets[0]) * geometry.scale,
                y: geometry.image.y + Double(offsets[1]) * geometry.scale,
                width: Double(cairo_image_surface_get_width(image)) * geometry.scale,
                height: Double(cairo_image_surface_get_height(image)) * geometry.scale)
            drawBackdrop(cr, rect: bounds)
            cairo_save(cr)
            cairo_translate(cr, geometry.image.x, geometry.image.y)
            cairo_scale(cr, geometry.scale, geometry.scale)
            cairo_set_source_surface(cr, image, Double(offsets[0]), Double(offsets[1]))
            if geometry.scale * displayScale >= 2, let source = cairo_get_source(cr) { cairo_pattern_set_filter(source, CAIRO_FILTER_NEAREST) }
            cairo_paint(cr)
            if let mask {
                cairo_set_source_surface(cr, mask.surface, 0, 0)
                cairo_paint_with_alpha(cr, maskOpacity)
            }
            cairo_restore(cr)
            drawOutline(cr, bounds)
            cairo_restore(cr)
        }
        drawControls(cr, width: width, height: height, displayScale: displayScale)
    }

    private func drawControls(_ cr: OpaquePointer, width: Double, height: Double, displayScale: Double) {
        cairo_set_source_rgb(cr, rule, rule, rule)
        cairo_set_line_width(cr, 1)
        switch layout {
        case .twoUp:
            cairo_move_to(cr, width / 2, 0)
            cairo_line_to(cr, width / 2, height)
        case .stacked:
            cairo_move_to(cr, 0, height / 2)
            cairo_line_to(cr, width, height / 2)
        case .split:
            cairo_move_to(cr, dividers.x * width, 0)
            cairo_line_to(cr, (slanted ? dividers.y : dividers.x) * width, height)
        default: break
        }
        cairo_stroke(cr)
        if layout == .split, slanted {
            for index in 0..<2 {
                let x = min(max(13, dividers[index] * width), max(13, width - 13))
                let y = index == 0 ? 12.0 : height - 12
                cairo_rectangle(cr, x - 12, y - 7, 24, 14)
                cairo_set_source_rgb(cr, background, background, background)
                cairo_fill_preserve(cr)
                cairo_set_source_rgb(cr, rule, rule, rule)
                cairo_stroke(cr)
                cairo_move_to(cr, x - 8, y)
                cairo_line_to(cr, x + 8, y)
                cairo_stroke(cr)
            }
        }
        for (side, frame) in panes(width, height).prefix(layout == .split ? 1 : 2) {
            drawNavigator(cr, side: side, viewport: viewport(frame, displayScale: displayScale))
        }
        guard let sample else { return }
        for (_, frame) in panes(width, height).prefix(layout == .split ? 1 : 2) {
            let geometry = viewport(frame, displayScale: displayScale)
            let point = geometry.image.origin + (SIMD2(Double(sample.x), Double(sample.y)) + 0.5) * geometry.scale
            guard frame.contains(point) else { continue }
            cairo_save(cr)
            cairo_rectangle(cr, frame.x, frame.y, frame.width, frame.height)
            cairo_clip(cr)
            cairo_move_to(cr, point.x - 7, point.y)
            cairo_line_to(cr, point.x + 7, point.y)
            cairo_move_to(cr, point.x, point.y - 7)
            cairo_line_to(cr, point.x, point.y + 7)
            cairo_set_source_rgb(cr, 0.12, 0.12, 0.12)
            cairo_set_line_width(cr, 3)
            cairo_stroke_preserve(cr)
            cairo_set_source_rgb(cr, 0.98, 0.98, 0.98)
            cairo_set_line_width(cr, 1)
            cairo_stroke(cr)
            cairo_restore(cr)
        }
    }

    func snapshot(_ snapshot: OpaquePointer, textures: [CanvasTexture], overlay: CanvasTexture?,
                  width: Double, height: Double, displayScale: Double) {
        let shade = Float(background)
        var color = GdkRGBA(red: shade, green: shade, blue: shade, alpha: 1)
        var bounds = Rect(x: 0, y: 0, width: width, height: height).native
        gtk_snapshot_append_color(snapshot, &color, &bounds)
        func draw(_ texture: CanvasTexture, x: Double, y: Double, scale: Double) {
            var bounds = Rect(x: x, y: y, width: Double(texture.width) * scale,
                              height: Double(texture.height) * scale).native
            gtk_snapshot_append_texture(snapshot, texture.pointer, &bounds)
        }
        for (side, frame) in panes(width, height) {
            let geometry = viewport(frame, displayScale: displayScale)
            if layout == .split {
                guard let builder = gsk_path_builder_new() else { continue }
                let vertices = splitPolygon(side, width, height)
                gsk_path_builder_move_to(builder, Float(vertices[0].x), Float(vertices[0].y))
                for vertex in vertices.dropFirst() { gsk_path_builder_line_to(builder, Float(vertex.x), Float(vertex.y)) }
                gsk_path_builder_close(builder)
                guard let path = gsk_path_builder_free_to_path(builder) else { continue }
                gtk_snapshot_push_fill(snapshot, path, GSK_FILL_RULE_WINDING)
                gsk_path_unref(path)
            } else {
                var clip = frame.native
                gtk_snapshot_push_clip(snapshot, &clip)
            }
            let offsets = details.offsets[side]
            let texture = textures[side]
            let x = geometry.image.x + Double(offsets[0]) * geometry.scale
            let y = geometry.image.y + Double(offsets[1]) * geometry.scale
            if preferences.transparency != .appearance, let cr = gtk_snapshot_append_cairo(snapshot, &bounds) {
                drawBackdrop(cr, rect: Rect(x: x, y: y, width: Double(texture.width) * geometry.scale,
                                            height: Double(texture.height) * geometry.scale))
                cairo_destroy(cr)
            }
            draw(texture, x: x, y: y, scale: geometry.scale)
            if let overlay {
                gtk_snapshot_push_opacity(snapshot, maskOpacity)
                draw(overlay, x: geometry.image.x, y: geometry.image.y, scale: geometry.scale)
                gtk_snapshot_pop(snapshot)
            }
            if showsOutlines, let cr = gtk_snapshot_append_cairo(snapshot, &bounds) {
                drawOutline(cr, Rect(x: x, y: y, width: Double(texture.width) * geometry.scale,
                                     height: Double(texture.height) * geometry.scale))
                cairo_destroy(cr)
            }
            gtk_snapshot_pop(snapshot)
        }
        if let cr = gtk_snapshot_append_cairo(snapshot, &bounds) {
            drawControls(cr, width: width, height: height, displayScale: displayScale)
            cairo_destroy(cr)
        }
    }
}

final class ImageCanvasState: ObservableObject {
    var configuration: ImageDrawingConfiguration?
}

struct ImageDrawing: GtkWidgetRepresentable {
    let canvas: ImageCanvasState
    let pointer: ImageCanvasPointer

    func makeGtkWidget(context: Context) -> Gtk.Widget {
        let widget = Gtk.Widget(gtk_drawing_area_new())
        ImageCanvasInput.attach(to: widget, pointer: pointer)
        let area = UnsafeMutableRawPointer(widget.widgetPointer).assumingMemoryBound(to: GtkDrawingArea.self)
        gtk_drawing_area_set_draw_func(area, { area, cr, width, height, data in
            guard let area, let cr, let data else { return }
            let state = Unmanaged<ImageCanvasState>.fromOpaque(data).takeUnretainedValue()
            let scale = hdiff_widget_display_scale(area)
            state.configuration?.draw(cr, width: Double(width), height: Double(height), displayScale: scale)
        }, Unmanaged.passRetained(canvas).toOpaque(), { data in
            if let data { Unmanaged<ImageCanvasState>.fromOpaque(data).release() }
        })
        return widget
    }

    func updateGtkWidget(_ widget: Gtk.Widget, context: Context) { gtk_widget_queue_draw(widget.widgetPointer) }

    func sizeThatFits(_ proposal: ProposedViewSize, gtkWidget: Gtk.Widget, context: Context) -> ViewSize {
        let width = proposal.width ?? 320
        let height = proposal.height ?? 240
        return ViewSize(width.isFinite ? width : 320, height.isFinite ? height : 240)
    }
}
