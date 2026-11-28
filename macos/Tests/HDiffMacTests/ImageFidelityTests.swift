import AppKit
import ImageIO
import Testing
import UniformTypeIdentifiers
import simd
@testable import HDiffMac

@Test func nativeImageInspectionKeepsSixteenBitProfileAndValues() throws {
    let image = try nativePNG(
        colors: [[32_769, 18_000, 48_000, UInt16.max], [32_768, 18_000, 48_000, UInt16.max]],
        width: 2, height: 1
    )
    let bitmap = NSBitmapImageRep(cgImage: image.image)
    let first = try #require(ImagePixelSample(image: image, bitmap: bitmap, x: 0, y: 0))
    let second = try #require(ImagePixelSample(image: image, bitmap: bitmap, x: 1, y: 0))
    #expect(first.raw.first == "32769")
    #expect(second.raw.first == "32768")
    #expect(first.format == "16-bit integer")
    #expect(image.profile.lowercased().contains("p3"))
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["HDIFF_TEST_IMAGE_SERVICES"] == "1",
               "Requires access to macOS graphics services"))
func perspectivePreviewAndInspectorUseTheSameInverseCoordinates() throws {
    let red: [UInt16] = [.max, 0, 0, .max]
    let blue: [UInt16] = [0, 0, .max, .max]
    let image = try nativePNG(colors: [red, blue, red, blue, red, blue, red, blue], width: 4, height: 2)
    let translation = simd_double3x3(columns: (SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(-1, 0, 1)))
    let projection = try #require(ImageProjection.project(reference: image, floating: image, transform: translation))
    #expect(projection.referenceSize == [4, 2])
    #expect(projection.sourcePoint(CGPoint(x: 0, y: 1)) == CGPoint(x: 1, y: 1))
    #expect(projection.sourcePoint(CGPoint(x: 3, y: 1)) == nil)
    let bitmap = NSBitmapImageRep(cgImage: projection.image)
    let result = try #require(bitmap.colorAt(x: 0, y: 1)?.usingColorSpace(.extendedSRGB))
    #expect(result.blueComponent > result.redComponent)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["HDIFF_TEST_CAMERA_FIXTURE"] != nil,
               "Uses the Oxford viewpoint benchmark"))
func homographyAlignsTwoPhotographsAgainstOxfordReference() throws {
    let path = try #require(ProcessInfo.processInfo.environment["HDIFF_TEST_CAMERA_FIXTURE"])
    let directory = URL(fileURLWithPath: path, isDirectory: true)
    let reference = try #require(NativeImage(data: Data(contentsOf: directory.appending(path: "img1.ppm"))))
    let floating = try #require(NativeImage(data: Data(contentsOf: directory.appending(path: "img2.ppm"))))
    let expected = try String(contentsOf: directory.appending(path: "H1to2p"), encoding: .utf8)
        .split(whereSeparator: \.isWhitespace).compactMap { Double($0) }
    try #require(expected.count == 9)
    let projection = try #require(ImageProjection.register(reference, floating))
    var errors: [Double] = []
    for x in [0.30, 0.50, 0.70] {
        for y in [0.30, 0.50, 0.70] {
            let point = CGPoint(x: x * Double(reference.width), y: y * Double(reference.height))
            let w = expected[6] * point.x + expected[7] * point.y + expected[8]
            let expectedX = (expected[0] * point.x + expected[1] * point.y + expected[2]) / w
            let expectedY = (expected[3] * point.x + expected[4] * point.y + expected[5]) / w
            if (0..<Double(floating.width)).contains(expectedX), (0..<Double(floating.height)).contains(expectedY) {
                let actual = try #require(projection.sourcePoint(point))
                errors.append(hypot(actual.x - expectedX, actual.y - expectedY))
            }
        }
    }
    try #require(errors.count >= 5)
    let mean = errors.reduce(0, +) / Double(errors.count)
    #expect(mean <= 8, "Mean camera alignment error was \(mean) pixels.")
}

private func nativePNG(colors: [[UInt16]], width: Int, height: Int) throws -> NativeImage {
    let samples = colors.flatMap { $0 }
    let bytes = samples.withUnsafeBytes { Data($0) }
    let provider = try #require(CGDataProvider(data: bytes as CFData))
    let space = try #require(CGColorSpace(name: CGColorSpace.displayP3))
    let bitmap = CGBitmapInfo.byteOrder16Little.union(CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue))
    let cg = try #require(CGImage(width: width, height: height, bitsPerComponent: 16, bitsPerPixel: 64,
                                  bytesPerRow: width * 8, space: space, bitmapInfo: bitmap,
                                  provider: provider, decode: nil, shouldInterpolate: false,
                                  intent: .defaultIntent))
    let data = NSMutableData()
    let output = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(output, cg, nil)
    #expect(CGImageDestinationFinalize(output))
    return try #require(NativeImage(data: data as Data))
}
