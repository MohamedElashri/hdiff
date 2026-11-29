import CGtk
import Foundation
import Gtk

// A decoded surface is immutable after construction. Drawing and texture use stay on the UI thread.
final class Raster: @unchecked Sendable {
    private final class PNGStream {
        let data: Data
        var offset = 0

        init(_ data: Data) { self.data = data }

        func read(into target: UnsafeMutablePointer<UInt8>, count: Int) -> cairo_status_t {
            guard count <= data.count - offset else { return CAIRO_STATUS_READ_ERROR }
            data.copyBytes(to: target, from: offset..<(offset + count))
            offset += count
            return CAIRO_STATUS_SUCCESS
        }
    }

    let surface: OpaquePointer
    lazy var texture = CanvasTexture(self)

    init(_ png: Data) throws {
        let stream = PNGStream(png)
        let decoded = withExtendedLifetime(stream) {
            cairo_image_surface_create_from_png_stream({ closure, buffer, length in
                guard let closure, let buffer else { return CAIRO_STATUS_READ_ERROR }
                return Unmanaged<PNGStream>.fromOpaque(closure).takeUnretainedValue()
                    .read(into: buffer, count: Int(length))
            }, Unmanaged.passUnretained(stream).toOpaque())
        }
        guard let decoded else {
            throw Core.Failure(message: "Could not allocate an image preview.")
        }
        guard cairo_surface_status(decoded) == CAIRO_STATUS_SUCCESS else {
            cairo_surface_destroy(decoded)
            throw Core.Failure(message: "Could not decode the PNG image preview.")
        }
        surface = decoded
    }

    deinit { cairo_surface_destroy(surface) }

    func registrationRaster() -> RegistrationRaster? {
        let originalWidth = Int(cairo_image_surface_get_width(surface))
        let originalHeight = Int(cairo_image_surface_get_height(surface))
        guard originalWidth > 0, originalHeight > 0 else { return nil }
        let scale = min(1, 640.0 / Double(max(originalWidth, originalHeight)))
        let width = max(1, Int((Double(originalWidth) * scale).rounded()))
        let height = max(1, Int((Double(originalHeight) * scale).rounded()))
        guard let thumbnail = cairo_image_surface_create(CAIRO_FORMAT_ARGB32, Int32(width), Int32(height)) else { return nil }
        defer { cairo_surface_destroy(thumbnail) }
        guard cairo_surface_status(thumbnail) == CAIRO_STATUS_SUCCESS, let context = cairo_create(thumbnail) else { return nil }
        defer { cairo_destroy(context) }
        cairo_scale(context, Double(width) / Double(originalWidth), Double(height) / Double(originalHeight))
        cairo_set_source_surface(context, surface, 0, 0)
        cairo_pattern_set_filter(cairo_get_source(context), CAIRO_FILTER_GOOD)
        cairo_paint(context)
        cairo_surface_flush(thumbnail)
        guard let data = cairo_image_surface_get_data(thumbnail) else { return nil }
        let stride = Int(cairo_image_surface_get_stride(thumbnail))
        var values: [UInt8] = []
        values.reserveCapacity(width * height)
        for y in 0..<height {
            let row = UnsafeRawPointer(data.advanced(by: y * stride)).assumingMemoryBound(to: UInt32.self)
            for x in 0..<width {
                let pixel = row[x]
                let luma = 54 * ((pixel >> 16) & 255) + 183 * ((pixel >> 8) & 255) + 19 * (pixel & 255)
                values.append(UInt8(luma >> 8))
            }
        }
        return RegistrationRaster(width: width, height: height, sourceWidth: originalWidth,
                                  sourceHeight: originalHeight, pixels: values)
    }
}
