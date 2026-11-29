import CoreImage
import CoreImage.CIFilterBuiltins
import ImageIO
import Vision
import simd

struct ImageRegistrationSession {
    var revision: UUID?
    var manuallyAdjusted = false
    var automaticOffset = false
    var projection: ImageProjection?
}

struct ImageProjection: Sendable {
    let image: CGImage
    let inverse: [Double]
    let referenceSize: [Int]
    let floatingSize: [Int]

    func sourcePoint(_ point: CGPoint) -> CGPoint? {
        let x = Double(point.x.rounded(.down)) + 0.5
        let y = Double(point.y.rounded(.down)) + 0.5
        let denominator = inverse[6] * x + inverse[7] * y + inverse[8]
        guard abs(denominator) > 1e-12 else { return nil }
        let sourceX = (inverse[0] * x + inverse[1] * y + inverse[2]) / denominator
        let sourceY = (inverse[3] * x + inverse[4] * y + inverse[5]) / denominator
        guard (0..<Double(floatingSize[0])).contains(sourceX),
              (0..<Double(floatingSize[1])).contains(sourceY) else { return nil }
        return CGPoint(x: floor(sourceX), y: floor(sourceY))
    }

    static func move(_ reference: NativeImage, _ floating: NativeImage) -> [Int]? {
        let request = VNTranslationalImageRegistrationRequest(targetedCGImage: floating.image,
                                                               orientation: floating.orientation, options: [:])
        let handler = VNImageRequestHandler(cgImage: reference.image, orientation: reference.orientation, options: [:])
        guard (try? handler.perform([request])) != nil,
              let transform = request.results?.first?.alignmentTransform,
              transform.tx.isFinite, transform.ty.isFinite,
              abs(transform.tx) <= 16_384, abs(transform.ty) <= 16_384 else { return nil }
        return [Int(transform.tx.rounded()), reference.height - floating.height - Int(transform.ty.rounded())]
    }

    static func register(_ reference: NativeImage, _ floating: NativeImage) -> Self? {
        if let estimate = ImageFeatureRegistration.estimate(reference, floating) {
            let warp = flip(height: reference.height) * simd_inverse(estimate) * flip(height: floating.height)
            if let projection = project(reference: reference, floating: floating, transform: warp) { return projection }
        }
        let request = VNHomographicImageRegistrationRequest(targetedCGImage: floating.image,
                                                           orientation: floating.orientation, options: [:])
        let handler = VNImageRequestHandler(cgImage: reference.image, orientation: reference.orientation, options: [:])
        guard (try? handler.perform([request])) != nil, let warp = request.results?.first?.warpTransform else { return nil }
        let matrix = simd_double3x3(columns: (
            SIMD3<Double>(warp.columns.0), SIMD3<Double>(warp.columns.1), SIMD3<Double>(warp.columns.2)
        ))
        return project(reference: reference, floating: floating, transform: matrix)
    }

    static func project(reference: NativeImage, floating: NativeImage, transform: simd_double3x3) -> Self? {
        let determinant = simd_determinant(transform)
        guard determinant.isFinite, abs(determinant) > 1e-12 else { return nil }
        let width = Double(floating.width)
        let height = Double(floating.height)
        let points = [SIMD3(0.0, height, 1), SIMD3(width, height, 1), SIMD3(0.0, 0.0, 1), SIMD3(width, 0.0, 1)]
        let quad = points.compactMap { point -> CGPoint? in
            let mapped = transform * point
            guard mapped.z.isFinite, abs(mapped.z) > 1e-12 else { return nil }
            let x = mapped.x / mapped.z
            let y = mapped.y / mapped.z
            guard x.isFinite, y.isFinite, abs(x) <= 65_536, abs(y) <= 65_536 else { return nil }
            return CGPoint(x: x, y: y)
        }
        guard quad.count == 4 else { return nil }
        let crop = CGRect(x: 0, y: 0, width: reference.width, height: reference.height)
        let bitmap = CIImage(cgImage: floating.image).oriented(floating.orientation)
        let filter = CIFilter.perspectiveTransform()
        filter.inputImage = bitmap
        filter.topLeft = quad[0]
        filter.topRight = quad[1]
        filter.bottomLeft = quad[2]
        filter.bottomRight = quad[3]
        // Core Image uses bottom-left coordinates. The Rust mask and pixel inspector use top-left coordinates.
        let back = flip(height: floating.height) * simd_inverse(transform) * flip(height: reference.height)
        let inverse = (0..<3).flatMap { row in (0..<3).map { col in back[col][row] } }
        guard let tilted = filter.outputImage,
              let colorSpace = CGColorSpace(name: CGColorSpace.extendedLinearSRGB),
              inverse.allSatisfy(\.isFinite) else { return nil }
        let clear = CIImage(color: .clear).cropped(to: crop)
        let output = tilted.composited(over: clear).cropped(to: crop)
        func render(_ context: CIContext) -> CGImage? {
            context.createCGImage(output, from: crop, format: .RGBAh, colorSpace: colorSpace)
        }
        guard let image = render(CIContext()) ?? render(CIContext(options: [.useSoftwareRenderer: true])) else {
            return nil
        }
        return Self(image: image, inverse: inverse, referenceSize: [reference.width, reference.height],
                    floatingSize: [floating.width, floating.height])
    }

    private static func flip(height: Int) -> simd_double3x3 {
        simd_double3x3(columns: (SIMD3(1, 0, 0), SIMD3(0, -1, 0), SIMD3(0, Double(height), 1)))
    }
}
