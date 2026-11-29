import Foundation

enum PixelColorModel: String, CaseIterable, CustomStringConvertible {
    case rgba = "RGBA", linear = "Linear RGBA", hsb = "HSB", hsl = "HSL", lab = "Lab"
    var description: String { rawValue }

    static func encoded(_ rgba: [UInt8], linear: [Double]?) -> [Double] {
        guard let linear, linear.count == 4 else { return rgba.map { Double($0) / 255 } }
        let rgb = linear.prefix(3).map { value in
            let magnitude = abs(value)
            let encoded = magnitude <= 0.0031308 ? 12.92 * magnitude : 1.055 * pow(magnitude, 1 / 2.4) - 0.055
            return value < 0 ? -encoded : encoded
        }
        return rgb + [linear[3]]
    }

    func values(_ rgba: [UInt8], linear: [Double]?) -> [(String, Double)]? {
        let encoded = Self.encoded(rgba, linear: linear)
        switch self {
        case .rgba:
            return Array(zip(["R", "G", "B", "A"], encoded))
        case .linear:
            return linear.map { Array(zip(["R", "G", "B", "A"], $0)) }
        case .hsb, .hsl:
            let rgb = encoded.prefix(3).map { min(1, max(0, $0)) }
            let (r, g, b) = (rgb[0], rgb[1], rgb[2])
            let high = max(r, g, b), low = min(r, g, b)
            let span = high - low
            let light = (high + low) / 2
            let hue: Double
            if span == 0 { hue = 0 }
            else if high == r { hue = (g - b) / span }
            else if high == g { hue = (b - r) / span + 2 }
            else { hue = (r - g) / span + 4 }
            let degrees = (hue * 60 + 360).truncatingRemainder(dividingBy: 360)
            let saturation = span == 0 ? 0 : span / (self == .hsb ? high : (1 - abs(2 * light - 1)))
            return [("H°", degrees), ("S %", saturation * 100), (self == .hsb ? "B %" : "L %", (self == .hsb ? high : light) * 100)]
        case .lab:
            guard let linear, linear.count >= 3 else { return nil }
            let (r, g, b) = (linear[0], linear[1], linear[2])
            func response(_ value: Double) -> Double {
                value > 216.0 / 24389 ? cbrt(value) : (24389.0 / 27 * value + 16) / 116
            }
            let x = response((0.4124564 * r + 0.3575761 * g + 0.1804375 * b) / 0.95047)
            let y = response(0.2126729 * r + 0.7151522 * g + 0.0721750 * b)
            let z = response((0.0193339 * r + 0.1191920 * g + 0.9503041 * b) / 1.08883)
            return [("L*", 116 * y - 16), ("a*", 500 * (x - y)), ("b*", 200 * (y - z))]
        }
    }
}
