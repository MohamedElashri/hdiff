import Foundation
import SwiftCrossUI

struct ImagePixelInspector: View {
    let document: ImageDocument
    let sample: ImageDocument.Details?
    let palette: ComparisonPalette
    let hasPoint: Bool
    let inspectingDisabled: Bool
    @Binding var locked: Bool
    @Binding var x: String
    @Binding var y: String
    let inspect: @MainActor @Sendable () -> Void
    @State private var pixelProfiles: [String?] = []
    @AppStorage("linuxPixelColorModel") private var colorModel = PixelColorModel.rgba.rawValue

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 5) {
                Text("Canvas Pixel").font(.system(size: 12, weight: .semibold))
                Spacer(minLength: 0)
                Button(locked ? "Unlock Point" : "Lock Point") { locked.toggle() }.disabled(!hasPoint)
            }
            HStack(spacing: 4) {
                Text("X").untruncatedLabel()
                TextField("X", text: $x).frame(width: 47)
                Text("Y").untruncatedLabel()
                TextField("Y", text: $y).frame(width: 47)
                Button("Inspect", action: inspect).disabled(inspectingDisabled)
                Spacer(minLength: 0)
            }
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 7) {
                    if let sample {
                        HStack(alignment: .top, spacing: 7) {
                            ForEach(Array(0...1), id: \.self) { side in
                                pixelCard(sample, side: side)
                            }
                        }
                        palette.rule.frame(height: 1)
                        if let a = encodedSample(sample, side: 0), let b = encodedSample(sample, side: 1) {
                            let delta = min(1, zip(a, b).map { abs($0 - $1) }.max() ?? 0)
                            HStack(spacing: 5) {
                                Text("Δ RGBA \(String(format: "%.4f", delta))").font(.system(size: 10, weight: .semibold))
                                ProgressView(value: delta).frame(maxWidth: .infinity)
                            }
                        }
                    }
                    Picker(of: PixelColorModel.allCases, selection: Binding {
                        PixelColorModel(rawValue: colorModel)
                    } set: { colorModel = ($0 ?? .rgba).rawValue }).frame(width: 145)
                    if let sample { pixelComparison(sample) }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(8)
        .background(palette.card)
        .task(id: document.revision) {
            let paths = document.pair.localPaths
            let dimensions = document.dimensions
            let profiles = await Task.detached(priority: .utility) {
                paths.enumerated().map { side, path in FileFacts(path: path, dimensions: dimensions[side]).fields[.profile] }
            }.value
            if !Task.isCancelled { pixelProfiles = profiles }
        }
    }

    private func pixelCard(_ sample: ImageDocument.Details, side: Int) -> some View {
        let rgba = sample.pixels.flatMap { $0.indices.contains(side) ? $0[side] : nil }
        let raw = sample.decodedPixels.flatMap { $0.indices.contains(side) ? $0[side] : nil }
        let linear = sample.linearPixels.flatMap { $0.indices.contains(side) ? $0[side] : nil }
        let dimensions = document.dimensions[side]
        return VStack(alignment: .leading, spacing: 3) {
            SideBadge(side: side, palette: palette)
            if let rgba, rgba.count == 4 {
                RoundedRectangle(cornerRadius: 4)
                    .fill(Color(red: Double(rgba[0]) / 255, green: Double(rgba[1]) / 255, blue: Double(rgba[2]) / 255,
                                opacity: Double(rgba[3]) / 255))
                    .frame(maxWidth: .infinity).frame(height: 29).background(palette.rule)
                let hex = "#" + rgba.map { String(format: "%02X", Int($0)) }.joined()
                Button(hex) { copyText(hex) }.buttonStyle(.plain).font(comparisonCodeFont).help("Copy Hex for \(side == 0 ? "A" : "B")")
                if let raw {
                    let values = raw.values.map { String(format: raw.bits == 32 ? "%.5g" : "%.0f", $0) }
                    let range = raw.bits == 32 ? "Floating point" : "0–\((1 << raw.bits) - 1)"
                    Text("Decoded · \(raw.bits)-bit · \(range)").font(.system(size: 10, weight: .semibold))
                    if let position = raw.position, position.count == 2 {
                        Text("Source (\(position[0]), \(position[1]))").font(.system(size: 10)).foregroundColor(palette.muted)
                    }
                    Text(zip(raw.channels, values).map { "\($0) \($1)" }.joined(separator: "  "))
                        .font(.system(size: 10, design: .monospaced)).textSelectionEnabled()
                } else {
                    Text("Decoded channels unavailable").font(.system(size: 10)).foregroundColor(palette.muted)
                }
                Text(dimensions.map(String.init).joined(separator: " × ")).font(.system(size: 10)).foregroundColor(palette.muted)
                if pixelProfiles.indices.contains(side), let profile = pixelProfiles[side] {
                    Text(profile).font(.system(size: 10)).foregroundColor(palette.muted).lineLimit(2)
                }
                if let applied = sample.iccApplied.flatMap({ $0.indices.contains(side) ? $0[side] : nil }) {
                    Text(applied ? "ICC converted to sRGB" : "ICC conversion unavailable")
                        .font(.system(size: 10)).foregroundColor(palette.muted).lineLimit(2)
                }
                // Floating-point ICC transforms can leave tiny residues at the sRGB boundary.
                if let linear, linear.prefix(3).contains(where: { $0 < -0.00001 || $0 > 1.00001 }) {
                    Text("Outside the SDR sRGB range").font(.system(size: 10)).foregroundColor(palette.accent)
                }
            } else {
                Text("Outside image").font(.system(size: 11)).foregroundColor(palette.muted)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func pixelComparison(_ sample: ImageDocument.Details) -> some View {
        let a = pixelValues(sample, side: 0)
        let b = pixelValues(sample, side: 1)
        let rows = a ?? b ?? []
        let mode = PixelColorModel(rawValue: colorModel) ?? .rgba
        func text(_ value: Double?) -> String {
            guard let value else { return "—" }
            return String(format: mode == .rgba || mode == .linear ? "%.6g" : "%.2f", value)
        }
        func delta(_ left: Double?, _ right: Double?, channel: String) -> Double? {
            guard let left, let right else { return nil }
            let value = right - left
            if channel == "H°" { return (value + 540).truncatingRemainder(dividingBy: 360) - 180 }
            return value
        }
        return VStack(alignment: .leading, spacing: 4) {
            if !rows.isEmpty {
                HStack(spacing: 5) {
                    Color.clear.frame(width: 32, height: 1)
                    ForEach(["A", "B", "B − A"], id: \.self) { heading in
                        Text(heading).untruncatedLabel().frame(maxWidth: .infinity, alignment: .trailing)
                    }
                }.font(.system(size: 10, weight: .semibold)).foregroundColor(palette.muted)
                ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                    let left = a?[index].1
                    let right = b?[index].1
                    HStack(spacing: 5) {
                        Text(row.0).untruncatedLabel().frame(width: 32, alignment: .leading).foregroundColor(palette.muted)
                        ForEach(Array([text(left), text(right), text(delta(left, right, channel: row.0))].enumerated()), id: \.offset) { _, value in
                            Text(value).untruncatedLabel().frame(maxWidth: .infinity, alignment: .trailing)
                        }
                    }.font(.system(size: 11, design: .monospaced))
                }
            }
        }
    }

    private func pixelValues(_ sample: ImageDocument.Details, side: Int) -> [(String, Double)]? {
        guard let bytes = sample.pixels, bytes.indices.contains(side), let rgba = bytes[side], rgba.count == 4 else { return nil }
        let linear = sample.linearPixels.flatMap { $0.indices.contains(side) ? $0[side] : nil }
        return (PixelColorModel(rawValue: colorModel) ?? .rgba).values(rgba, linear: linear)
    }

    private func encodedSample(_ sample: ImageDocument.Details, side: Int) -> [Double]? {
        guard let bytes = sample.pixels, bytes.indices.contains(side), let rgba = bytes[side], rgba.count == 4 else { return nil }
        let linear = sample.linearPixels.flatMap { $0.indices.contains(side) ? $0[side] : nil }
        return PixelColorModel.encoded(rgba, linear: linear)
    }
}
