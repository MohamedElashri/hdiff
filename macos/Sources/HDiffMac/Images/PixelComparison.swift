import AppKit
import SwiftUI

struct ImagePixelSample {
    let color: NSColor
    let x: Int
    let y: Int
    let raw: [String]
    let format: String
    let maximum: String
    let profile: String
    let dimensions: String

    var channels: [Double] { [color.redComponent, color.greenComponent, color.blueComponent, color.alphaComponent] }

    var outsideSRGB: Bool { channels.prefix(3).contains { $0 < -0.0001 || $0 > 1.0001 } }

    var hex: String {
        "#" + channels.map { String(format: "%02X", Int((min(max($0, 0), 1) * 255).rounded())) }.joined()
    }

    init?(image: NativeImage, bitmap: NSBitmapImageRep, x: Int, y: Int) {
        guard let (sourceX, sourceY) = image.sourcePoint(x: x, y: y),
              let native = bitmap.colorAt(x: sourceX, y: sourceY),
              let color = native.usingColorSpace(.extendedSRGB) else { return nil }
        self.color = color
        self.x = x
        self.y = y
        let bits = bitmap.bitsPerSample
        let floating = bitmap.bitmapFormat.contains(.floatingPointSamples)
        format = floating ? "\(bits)-bit float" : "\(bits)-bit integer"
        if floating {
            var values = [CGFloat](repeating: 0, count: native.numberOfComponents)
            native.getComponents(&values)
            raw = values.map {
                Double($0).formatted(.number.precision(.fractionLength(0...6)))
            }
            maximum = "Floating point"
        } else if bits > 0, bits <= 32 {
            var values = [UInt](repeating: 0, count: max(5, bitmap.samplesPerPixel))
            values.withUnsafeMutableBufferPointer { buffer in
                if let pointer = buffer.baseAddress { bitmap.getPixel(pointer, atX: sourceX, y: sourceY) }
            }
            raw = values.prefix(bitmap.samplesPerPixel).map(String.init)
            maximum = "0–\((UInt64(1) << bits) - 1)"
        } else {
            raw = []
            maximum = "—"
        }
        profile = image.profile
        dimensions = "\(image.width) × \(image.height)"
    }

}

struct PixelComparison: View {
    let samples: [ImagePixelSample?]
    @Binding var locked: Bool
    @AppStorage("hdiff.image.pixelFormat") private var format = Format.rgb

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Pixel Comparison").font(.headline)
                Spacer()
                Button(locked ? "Unlock Point" : "Lock Point", systemImage: locked ? "lock.fill" : "lock.open") {
                    locked.toggle()
                }.labelStyle(.iconOnly).buttonStyle(.borderless)
                    .keyboardShortcut("l", modifiers: [.command, .option]).disabled(samples.allSatisfy { $0 == nil })
            }.padding(10).comparisonBar()
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 11) {
                    if samples.allSatisfy({ $0 == nil }) {
                        Text("Move the pointer over either image to sample both pixels.").foregroundStyle(.secondary)
                    } else {
                        HStack(alignment: .top, spacing: 8) {
                            sample(0)
                            sample(1)
                        }
                        if let left = samples[0], let right = samples[1] {
                            Divider()
                            difference(left, right)
                        }
                    }
                }.padding(10)
            }
        }
        .frame(minWidth: 230, idealWidth: 265, maxWidth: 350)
    }

    private func sample(_ side: Int) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(side == 0 ? "A" : "B").font(.caption.weight(.semibold))
            if let sample = samples[side] {
                RoundedRectangle(cornerRadius: 5).fill(Color(nsColor: sample.color))
                    .frame(height: 35)
                    .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(.secondary.opacity(0.45)) }
                Text(sample.hex).font(.caption.monospaced())
                    .foregroundStyle(samples[0]?.hex == samples[1]?.hex ? Color.primary : .accentColor)
                Text("(\(sample.x), \(sample.y))").font(.caption.monospacedDigit())
                Text(sample.raw.joined(separator: ", ")).font(.caption.monospacedDigit())
                Text(sample.format + " · " + sample.maximum).font(.caption)
                Text(sample.dimensions).font(.caption.monospacedDigit())
                Text(sample.profile).font(.caption).foregroundStyle(.secondary)
                if sample.outsideSRGB {
                    Label("Outside sRGB", systemImage: "exclamationmark.circle")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Text("Outside Image").font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .textSelection(.enabled)
    }

    private func difference(_ left: ImagePixelSample, _ right: ImagePixelSample) -> some View {
        let delta = min(1, zip(left.channels, right.channels).map { abs($0 - $1) }.max() ?? 0)
        let a = format.values(left)
        let b = format.values(right)
        return VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("Δ \(delta, format: .number.precision(.fractionLength(3)))").font(.caption.monospacedDigit())
                ProgressView(value: min(max(delta, 0), 1)).accessibilityLabel("Pixel difference")
            }
            Picker("Color Format", selection: $format) {
                ForEach(Format.allCases) { Text($0.rawValue).tag($0) }
            }.labelsHidden()
            ForEach(a.indices, id: \.self) { index in
                let label = format.labels[index]
                let range = format.ranges[index]
                HStack {
                    Text(label).font(.caption.weight(.semibold)).frame(width: 18, alignment: .leading)
                    Text(a[index], format: .number.precision(.fractionLength(0...2)))
                        .frame(maxWidth: .infinity, alignment: .trailing)
                    ChannelBar(a: a[index], b: b[index], range: range)
                    Text(b[index], format: .number.precision(.fractionLength(0...2)))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(a[index] == b[index] ? Color.primary : .accentColor)
            }
        }
        .textSelection(.enabled)
    }

    enum Format: String, CaseIterable, Identifiable {
        case rgb = "RGBA", hsb = "HSB", hsl = "HSL", lab = "Lab"
        var id: Self { self }

        var labels: [String] {
            switch self {
            case .rgb: ["R", "G", "B", "α"]
            case .hsb: ["H", "S", "B"]
            case .hsl: ["H", "S", "L"]
            case .lab: ["L*", "a*", "b*"]
            }
        }

        var ranges: [ClosedRange<Double>] {
            switch self {
            case .rgb: Array(repeating: 0...255, count: 4)
            case .hsb, .hsl: [0...360, 0...100, 0...100]
            case .lab: [0...100, -128...127, -128...127]
            }
        }

        func values(_ sample: ImagePixelSample) -> [Double] {
            let color = sample.color.usingColorSpace(.sRGB) ?? sample.color
            switch self {
            case .rgb:
                return sample.channels.map { $0 * 255 }
            case .hsb:
                return [color.hueComponent * 360, color.saturationComponent * 100, color.brightnessComponent * 100]
            case .hsl:
                let components = Array(sample.channels.prefix(3))
                let high = components.max() ?? 0
                let low = components.min() ?? 0
                let lightness = (high + low) / 2
                let factor = 1 - abs(2 * lightness - 1)
                let saturation = factor > 0 ? (high - low) / factor : 0
                return [color.hueComponent * 360, saturation * 100, lightness * 100]
            case .lab:
                // Convert sRGB to the D65 reference white used by the source color space.
                let linear = sample.channels.prefix(3).map {
                    $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4)
                }
                let r = linear[0], g = linear[1], b = linear[2]
                let coordinates = [
                    (0.4124564*r + 0.3575761*g + 0.1804375*b) / 0.95047,
                    0.2126729*r + 0.7151522*g + 0.0721750*b,
                    (0.0193339*r + 0.1191920*g + 0.9503041*b) / 1.08883,
                ].map { $0 > 0.008856 ? cbrt($0) : 7.787 * $0 + 16.0 / 116.0 }
                return [116 * coordinates[1] - 16,
                        500 * (coordinates[0] - coordinates[1]), 200 * (coordinates[1] - coordinates[2])]
            }
        }
    }
}

private struct ChannelBar: View {
    let a: Double
    let b: Double
    let range: ClosedRange<Double>

    var body: some View {
        GeometryReader { proxy in
            let a = offset(a, width: proxy.size.width)
            let b = offset(b, width: proxy.size.width)
            Capsule().fill(Color.secondary.opacity(0.2)).frame(height: 3)
                .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
            Circle().fill(.blue).frame(width: 5, height: 5).position(x: a, y: 3)
            Circle().fill(.orange).frame(width: 5, height: 5).position(x: b, y: proxy.size.height - 3)
        }.frame(width: 52, height: 12)
    }

    private func offset(_ value: Double, width: CGFloat) -> CGFloat {
        let fraction = (value - range.lowerBound) / (range.upperBound - range.lowerBound)
        return min(max(fraction, 0), 1) * width
    }
}
