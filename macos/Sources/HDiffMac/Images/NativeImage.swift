import AppKit
import ImageIO
import SwiftUI

struct NativeImage: Sendable {
    let image: CGImage
    let orientation: CGImagePropertyOrientation
    let profile: String
    let extendedRange: Bool

    init?(data: Data) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let index = CGImageSourceGetPrimaryImageIndex(source)
        let options: [CFString: Any] = [
            kCGImageSourceShouldAllowFloat: true,
            kCGImageSourceDecodeRequest: kCGImageSourceDecodeToHDR,
        ]
        guard let image = CGImageSourceCreateImageAtIndex(source, index, options as CFDictionary)
                ?? CGImageSourceCreateImageAtIndex(source, index, nil) else { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
        let value = (properties?[kCGImagePropertyOrientation] as? NSNumber)?.uint32Value ?? 1
        self.image = image
        orientation = CGImagePropertyOrientation(rawValue: value) ?? .up
        profile = properties?[kCGImagePropertyProfileName] as? String
            ?? image.colorSpace.flatMap { NSColorSpace(cgColorSpace: $0)?.localizedName }
            ?? image.colorSpace?.name.map { $0 as String }
            ?? "Unspecified"
        if #available(macOS 15, *) {
            extendedRange = image.contentHeadroom > 1 ||
                image.bitmapInfo.contains(.floatComponents)
        } else {
            extendedRange = image.bitmapInfo.contains(.floatComponents) ||
                image.colorSpace.map { CGColorSpaceUsesITUR_2100TF($0) } == true
        }
    }

    var width: Int { orientation.swapsAxes ? image.height : image.width }
    var height: Int { orientation.swapsAxes ? image.width : image.height }

    var picture: Image {
        Image(decorative: image, scale: 1, orientation: orientation.swiftUI)
            .allowedDynamicRange(extendedRange ? .high : .standard)
    }

    func sourcePoint(x: Int, y: Int) -> (Int, Int)? {
        guard x >= 0, y >= 0, x < width, y < height else { return nil }
        let lastX = image.width - 1
        let lastY = image.height - 1
        switch orientation {
        case .up: return (x, y)
        case .upMirrored: return (lastX - x, y)
        case .down: return (lastX - x, lastY - y)
        case .downMirrored: return (x, lastY - y)
        case .leftMirrored: return (y, x)
        case .right: return (y, lastY - x)
        case .rightMirrored: return (lastX - y, lastY - x)
        case .left: return (lastX - y, x)
        @unknown default: return (x, y)
        }
    }
}

private extension CGImagePropertyOrientation {
    var swapsAxes: Bool {
        switch self {
        case .left, .right, .leftMirrored, .rightMirrored: true
        default: false
        }
    }

    var swiftUI: Image.Orientation {
        switch self {
        case .up: .up
        case .upMirrored: .upMirrored
        case .down: .down
        case .downMirrored: .downMirrored
        case .leftMirrored: .leftMirrored
        case .right: .right
        case .rightMirrored: .rightMirrored
        case .left: .left
        @unknown default: .up
        }
    }
}
