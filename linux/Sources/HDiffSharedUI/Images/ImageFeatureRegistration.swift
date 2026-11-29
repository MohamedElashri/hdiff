import Foundation

// The macOS feature matcher, using the Linux preview raster and a row-major homography.
enum ImageFeatureRegistration {
    private struct Feature {
        let point: SIMD2<Double>
        let descriptor: SIMD4<UInt64>
    }

    private struct Match {
        let a: SIMD2<Double>
        let b: SIMD2<Double>
    }

    private struct Generator {
        var state: UInt64 = 0x4261_9f38_25a7_df39

        mutating func next(_ upTo: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1
            return Int((state >> 32) % UInt64(upTo))
        }
    }

    private static let offsets: [(SIMD2<Double>, SIMD2<Double>)] = {
        var random = Generator()
        return (0..<256).map { _ in
            func point() -> SIMD2<Double> {
                while true {
                    let x = random.next(23) - 11
                    let y = random.next(23) - 11
                    if x * x + y * y <= 121 { return SIMD2(Double(x), Double(y)) }
                }
            }
            return (point(), point())
        }
    }()

    /// Maps pixel edges in A onto pixel edges in B.
    static func perspective(_ reference: RegistrationRaster, _ floating: RegistrationRaster) -> [Double]? {
        let matches = correspondences(features(reference), features(floating))
        let sampleSize = SIMD2(Double(floating.width), Double(floating.height))
        guard let m = robustModel(matches, dimensions: sampleSize) else { return nil }
        let a = SIMD2(Double(reference.sourceWidth), Double(reference.sourceHeight))
        let b = SIMD2(Double(floating.sourceWidth), Double(floating.sourceHeight))
        let corners = [SIMD2(0.0, 0.0), SIMD2(0, 1), SIMD2(1, 0), SIMD2(1, 1)]
        guard corners.allSatisfy({ point in
            let w = m[6] * point.x + m[7] * point.y + 1
            return w > 0.05 && abs((m[0] * point.x + m[1] * point.y + m[2]) / w) < 16 &&
                abs((m[3] * point.x + m[4] * point.y + m[5]) / w) < 16
        }) else { return nil }
        return [b.x * m[0] / a.x, b.x * m[1] / a.y, b.x * m[2],
                b.y * m[3] / a.x, b.y * m[4] / a.y, b.y * m[5],
                m[6] / a.x, m[7] / a.y, 1]
    }

    private static func features(_ image: RegistrationRaster) -> [Feature] {
        let margin = 16
        guard image.width > margin * 2, image.height > margin * 2 else { return [] }
        let columns = (image.width + 6) / 7
        let rows = (image.height + 6) / 7
        var corners = Array(repeating: (score: 0, x: 0, y: 0), count: columns * rows)
        for y in margin..<(image.height - margin) {
            for x in margin..<(image.width - margin) {
                var xx = 0, xy = 0, yy = 0
                for yyOffset in -1...1 {
                    for xxOffset in -1...1 {
                        let px = x + xxOffset
                        let py = y + yyOffset
                        let dx = image.value(px + 1, py) - image.value(px - 1, py)
                        let dy = image.value(px, py + 1) - image.value(px, py - 1)
                        xx += dx * dx
                        xy += dx * dy
                        yy += dy * dy
                    }
                }
                let trace = xx + yy
                guard trace > 180 else { continue }
                let score = xx * yy - xy * xy - trace * trace / 20
                let cell = y / 7 * columns + x / 7
                if score > corners[cell].score { corners[cell] = (score, x, y) }
            }
        }
        return corners.filter { $0.score > 10_000 }.sorted { $0.score > $1.score }.prefix(900).map { point in
            var mx = 0, my = 0
            for y in -9...9 {
                for x in -9...9 where x * x + y * y < 90 {
                    let value = image.value(point.x + x, point.y + y)
                    mx += value * x
                    my += value * y
                }
            }
            let angle = atan2(Double(my), Double(mx))
            let sine = sin(angle), cosine = cos(angle)
            func sample(_ offset: SIMD2<Double>) -> Int {
                let x = Int((offset.x * cosine - offset.y * sine).rounded())
                let y = Int((offset.x * sine + offset.y * cosine).rounded())
                return image.value(point.x + x, point.y + y)
            }
            var descriptor = SIMD4<UInt64>(repeating: 0)
            for (index, pair) in offsets.enumerated() where sample(pair.0) < sample(pair.1) {
                descriptor[index / 64] |= UInt64(1) << (index % 64)
            }
            let coordinate = SIMD2((Double(point.x) + 0.5) / Double(image.width), (Double(point.y) + 0.5) / Double(image.height))
            return Feature(point: coordinate, descriptor: descriptor)
        }
    }

    private static func correspondences(_ a: [Feature], _ b: [Feature]) -> [Match] {
        guard !a.isEmpty, b.count >= 2 else { return [] }
        var reverse = Array(repeating: (distance: Int.max, index: -1), count: b.count)
        let forward = a.enumerated().map { index, feature -> Int? in
            var best = (distance: Int.max, index: -1)
            var second = Int.max
            for (right, candidate) in b.enumerated() {
                let bits = feature.descriptor ^ candidate.descriptor
                let distance = bits.x.nonzeroBitCount + bits.y.nonzeroBitCount
                    + bits.z.nonzeroBitCount + bits.w.nonzeroBitCount
                if distance < reverse[right].distance { reverse[right] = (distance, index) }
                if distance < best.distance {
                    second = best.distance
                    best = (distance, right)
                } else {
                    second = min(second, distance)
                }
            }
            return best.distance <= 84 && Double(best.distance) < Double(second) * 0.90 ? best.index : nil
        }
        return forward.enumerated().compactMap { left, right in
            guard let right, reverse[right].index == left else { return nil }
            return Match(a: a[left].point, b: b[right].point)
        }
    }

    private static func robustModel(_ matches: [Match], dimensions: SIMD2<Double>) -> [Double]? {
        guard matches.count >= 10 else { return nil }
        var random = Generator()
        var best: [Match] = []
        var bestError = Double.infinity
        for _ in 0..<1_500 {
            var indices: Set<Int> = []
            while indices.count < 4 { indices.insert(random.next(matches.count)) }
            guard let model = fit(indices.sorted().map { matches[$0] }) else { continue }
            var passing: [Match] = []
            var error = 0.0
            for match in matches {
                let (x, y) = (match.a.x, match.a.y)
                let w = model[6] * x + model[7] * y + 1
                let p = SIMD2(model[0] * x + model[1] * y + model[2],
                              model[3] * x + model[4] * y + model[5])
                let delta = (p / w - match.b) * dimensions
                let distance = delta.x * delta.x + delta.y * delta.y
                if distance <= 12.25 {
                    passing.append(match)
                    error += distance
                }
            }
            if passing.count > best.count || (passing.count == best.count && error < bestError) {
                best = passing
                bestError = error
            }
        }
        guard best.count >= max(9, matches.count / 4),
              let minX = best.map(\.a.x).min(), let maxX = best.map(\.a.x).max(),
              let minY = best.map(\.a.y).min(), let maxY = best.map(\.a.y).max(),
              (maxX - minX) * (maxY - minY) >= 0.04 else { return nil }
        return fit(best)
    }

    private static func fit(_ matches: [Match]) -> [Double]? {
        var system = Array(repeating: Array(repeating: 0.0, count: 9), count: 8)
        for match in matches {
            let (x, y) = (match.a.x, match.a.y)
            let (u, v) = (match.b.x, match.b.y)
            let rows = [[x, y, 1, 0, 0, 0, -u * x, -u * y, u],
                        [0, 0, 0, x, y, 1, -v * x, -v * y, v]]
            for row in rows {
                for i in 0..<8 {
                    for j in 0..<9 { system[i][j] += row[i] * row[j] }
                }
            }
        }
        for i in 0..<8 {
            guard let pivot = (i..<8).max(by: { abs(system[$0][i]) < abs(system[$1][i]) }),
                  abs(system[pivot][i]) > 1e-9 else { return nil }
            system.swapAt(i, pivot)
            let scale = system[i][i]
            for j in i..<9 { system[i][j] /= scale }
            for row in 0..<8 where row != i {
                let factor = system[row][i]
                for j in i..<9 { system[row][j] -= factor * system[i][j] }
            }
        }
        return system.map { $0[8] } + [1]
    }
}
