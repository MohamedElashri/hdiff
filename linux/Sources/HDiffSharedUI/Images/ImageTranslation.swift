import Foundation

struct RegistrationRaster: Sendable {
    let width: Int
    let height: Int
    let sourceWidth: Int
    let sourceHeight: Int
    let pixels: [UInt8]

    func value(_ x: Int, _ y: Int) -> Int { Int(pixels[y * width + x]) }

    func scaled(by scale: Double) -> RegistrationRaster {
        let targetWidth = max(1, Int((Double(sourceWidth) * scale).rounded()))
        let targetHeight = max(1, Int((Double(sourceHeight) * scale).rounded()))
        if targetWidth == width, targetHeight == height { return self }
        var result: [UInt8] = []
        result.reserveCapacity(targetWidth * targetHeight)
        for y in 0..<targetHeight {
            let y0 = y * height / targetHeight
            let y1 = min(height - 1, max(y0, (y + 1) * height / targetHeight - 1))
            for x in 0..<targetWidth {
                let x0 = x * width / targetWidth
                let x1 = min(width - 1, max(x0, (x + 1) * width / targetWidth - 1))
                let average = (value(x0, y0) + value(x1, y0) + value(x0, y1) + value(x1, y1)) / 4
                result.append(UInt8(average))
            }
        }
        return RegistrationRaster(width: targetWidth, height: targetHeight, sourceWidth: sourceWidth,
                                  sourceHeight: sourceHeight, pixels: result)
    }
}

enum ImageTranslation {
    /// B's origin in A's coordinate space. Search at low resolution and refine around that position.
    static func estimate(_ a: RegistrationRaster, _ b: RegistrationRaster) -> [Int]? {
        let extent = Double(max(a.sourceWidth, a.sourceHeight, b.sourceWidth, b.sourceHeight))
        let scales = [48.0, 96, 192, 384, 640].map { min(1, $0 / extent) }
        var previous: (x: Int, y: Int, scale: Double)?
        for scale in scales where scale != previous?.scale {
            let left = a.scaled(by: scale)
            let right = b.scaled(by: scale)
            let xr: ClosedRange<Int>
            let yr: ClosedRange<Int>
            if let previous {
                let x = Int((Double(previous.x) * scale / previous.scale).rounded())
                let y = Int((Double(previous.y) * scale / previous.scale).rounded())
                xr = (x - 3)...(x + 3)
                yr = (y - 3)...(y + 3)
            } else {
                xr = (1 - right.width)...(left.width - 1)
                yr = (1 - right.height)...(left.height - 1)
            }
            var best = (x: 0, y: 0, score: -Double.infinity)
            for y in yr {
                for x in xr {
                    guard let score = correlation(left, right, dx: x, dy: y), score > best.score else { continue }
                    best = (x, y, score)
                }
            }
            guard best.score >= 0.62 else { return nil }
            previous = (best.x, best.y, scale)
        }
        return previous.map { [Int((Double($0.x) / $0.scale).rounded()), Int((Double($0.y) / $0.scale).rounded())] }
    }

    private static func correlation(_ a: RegistrationRaster, _ b: RegistrationRaster, dx: Int, dy: Int) -> Double? {
        let x0 = max(0, dx), y0 = max(0, dy)
        let x1 = min(a.width, dx + b.width), y1 = min(a.height, dy + b.height)
        guard x1 > x0, y1 > y0 else { return nil }
        let overlap = (x1 - x0) * (y1 - y0)
        let smaller = min(a.width * a.height, b.width * b.height)
        guard overlap >= max(9, smaller * 2 / 5) else { return nil }
        let strideSize = overlap >= 45_000 ? 2 : 1
        var count = 0, sx = 0, sy = 0, xx = 0, yy = 0, xy = 0
        for y in stride(from: y0, to: y1, by: strideSize) {
            for x in stride(from: x0, to: x1, by: strideSize) {
                let p = a.value(x, y), q = b.value(x - dx, y - dy)
                count += 1
                sx += p
                sy += q
                xx += p * p
                yy += q * q
                xy += p * q
            }
        }
        let n = Double(count)
        let vx = Double(xx) - Double(sx) * Double(sx) / n
        let vy = Double(yy) - Double(sy) * Double(sy) / n
        guard vx > n * 4, vy > n * 4 else { return nil }
        let covariance = Double(xy) - Double(sx) * Double(sy) / n
        return covariance / (vx * vy).squareRoot() - 0.06 * (1 - Double(overlap) / Double(smaller))
    }
}
