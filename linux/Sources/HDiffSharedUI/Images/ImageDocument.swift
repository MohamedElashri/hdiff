import Foundation

struct ImageAdjustment: Sendable, Equatable {
    var alignment = "Center"
    var offset = SIMD2<Int>(0, 0)
    var warp: [Double]?
    var exposure: Double?
}

struct ImageDocument: Sendable {
    static let autoRegisterKey = "linuxImageAutoRegister"

    struct Details: Decodable, Sendable {
        let size: [Int]
        let offsets: [[Int]]
        let pixels: [[UInt8]?]?
        let mask: Data?
        let changed: Int?
        let compared: Int?
        var rendered: [Data?]?
        var linearPixels: [[Double]?]?
        var decodedPixels: [DecodedPixel?]?
        var iccApplied: [Bool?]?
        var linearRendered: [LinearPreview]?
    }

    struct DecodedPixel: Decodable, Sendable {
        let channels: [String]
        let values: [Double]
        let bits: Int
        let position: [Int]?
    }

    let revision = UUID()
    let pair: ComparisonPair
    let files: FileSnapshot?
    let names: [String]
    let dimensions: [[Int]]
    let hdr: Bool
    let extended: [Bool]
    let placement: Details
    let images: [Raster]
    let hdrPreviews: [Raster?]
    let automaticOffset: SIMD2<Int>?

    init(_ response: ComparisonResponse, pair: ComparisonPair, files: FileSnapshot? = nil,
         autoRegister: Bool? = nil) throws {
        guard let encoded = response.images, encoded.count == 2,
              let dimensions = response.dimensions, dimensions.count == 2,
              let size = response.size, let offsets = response.offsets else {
            throw Core.Failure(message: "The comparison has no image previews.")
        }
        self.pair = pair
        self.files = files
        names = response.names
        self.dimensions = dimensions
        extended = response.extendedRange ?? [false, false]
        hdr = extended.contains(true)
        let originals = try encoded.map(Raster.init)
        images = originals
        let toneMapped: [Raster?]
        if let previews = response.hdrPreviews, previews.count == 2 {
            toneMapped = try previews.map { try Raster($0) }
        } else {
            toneMapped = [nil, nil]
        }
        hdrPreviews = toneMapped
        let initial = Details(size: size, offsets: offsets, pixels: nil, mask: nil, changed: nil, compared: nil)
        // The initial comparison opens before SwiftCrossUI installs the view's @AppStorage.
        if autoRegister ?? (UserDefaults.standard.string(forKey: Self.autoRegisterKey) == "true"),
           let a = (toneMapped[0] ?? originals[0]).registrationRaster(),
           let b = (toneMapped[1] ?? originals[1]).registrationRaster(),
           let shift = ImageTranslation.estimate(a, b) {
            let offset = SIMD2(shift[0] - offsets[1][0] + offsets[0][0], shift[1] - offsets[1][1] + offsets[0][1])
            if offset != .zero, abs(offset.x) <= dimensions[0][0] / 4, abs(offset.y) <= dimensions[0][1] / 4,
               let aligned = try? Self.details(pair, adjustment: ImageAdjustment(offset: offset)) {
                placement = aligned
                automaticOffset = offset
                return
            }
        }
        placement = initial
        automaticOffset = nil
    }

    static func details(_ pair: ComparisonPair, adjustment: ImageAdjustment,
                        absolute: Bool? = nil, color: [UInt8]? = nil, point: [Int]? = nil, render: Bool = false,
                        renderLinear: Bool = false) throws -> Details {
        var fields: [String: any Encodable] = ["pair": pair, "alignment": adjustment.alignment]
        if let absolute { fields["mask"] = absolute }
        if let color { fields["color"] = color }
        if let warp = adjustment.warp { fields["warp"] = warp }
        if adjustment.offset != .zero { fields["shift"] = [adjustment.offset.x, adjustment.offset.y] }
        if render || renderLinear {
            fields["render_preview"] = render
            fields["render_linear"] = renderLinear
        }
        if let exposure = adjustment.exposure { fields["exposure"] = exposure }
        if let point {
            fields["point"] = point
            fields["linear_samples"] = true
        }
        return try Core.call("image", fields)
    }
}

enum ImageLayout: String, CaseIterable, Codable, Sendable {
    case twoUp = "Two Up", stacked = "Stacked", oneUp = "One Up", split = "Split", difference = "Difference"

    var icon: ChromeIcon {
        switch self {
        case .twoUp: .blocks
        case .stacked: .stacked
        case .oneUp: .oneUp
        case .split: .split
        case .difference: .difference
        }
    }
}
