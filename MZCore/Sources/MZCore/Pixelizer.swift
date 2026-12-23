import Darwin

/// Turns a photo into a drawing, ported from the site's pixel.js.
public enum Pixelizer {
    public static let side = 128

    public struct Tone: Sendable, Hashable {
        public var light = -4.0
        public var contrast = 115.0
        public var dithers = false
        public init() {}
    }

    /// Width and height from the header, so a huge image is turned down before decoding it. Nil when it is neither PNG nor JPEG.
    public static func dimensions(_ data: some RandomAccessCollection<UInt8>) -> (width: Int, height: Int)? {
        let bytes = Array(data.prefix(1024 * 1024))
        func u16(_ i: Int) -> Int { Int(bytes[i]) << 8 | Int(bytes[i + 1]) }
        func u32(_ i: Int) -> Int { u16(i) << 16 | u16(i + 2) }
        guard bytes.count >= 24 else { return nil }
        var size: (Int, Int)?
        if u32(0) == 0x89504e47, u32(4) == 0x0d0a1a0a, u32(8) == 13, u32(12) == 0x49484452 {
            size = (u32(16), u32(20))
        } else if u16(0) == 0xffd8 {
            var i = 2
            while i + 9 < bytes.count, bytes[i] == 0xff {
                if bytes[i + 1] == 0xff { i += 1; continue }
                let marker = u16(i), length = u16(i + 2)
                if length < 2 || marker == 0xffda || marker == 0xffd9 { break }
                if (0xffc0...0xffc2).contains(marker) {
                    size = (u16(i + 7), u16(i + 5))
                    break
                }
                i += length + 2
            }
        }
        guard let size, size.0 > 0, size.1 > 0 else { return nil }
        return size
    }

    /// Takes 128 × 128 RGBA samples.
    public static func draw(_ rgba: [UInt8], _ palette: Artwork.Palette, _ tone: Tone) -> Artwork {
        precondition(rgba.count == side * side * 4)
        var pixels = downscale(rgba)
        let levels = pixels.indices.filter { i in
            let x = Double(i % 16) - 7.5, y = Double(i / 16) - 7.5
            return x * x + y * y < 64
        }.map { pixels[$0].l }.sorted()
        let low = levels[5], high = levels[levels.count - 6]
        let gain = max(1, min(1.6, 0.76 / (high - low == 0 ? 1 : high - low))), mid = (low + high) / 2, contrast = tone.contrast / 100, light = tone.light / 100
        let flat = pixels.map(\.l)
        for i in pixels.indices {
            let x = i % 16, y = i / 16
            var sum = 0.0, n = 0.0
            for dy in max(0, y - 1)...min(15, y + 1) {
                for dx in max(0, x - 1)...min(15, x + 1) {
                    sum += flat[dy * 16 + dx]
                    n += 1
                }
            }
            let detail = max(-0.18, min(0.10, 0.9 * (flat[i] - sum / n)))
            pixels[i].l = ((flat[i] + detail - mid) * gain + mid - 0.58) * contrast + 0.58 + light
            pixels[i].a *= 1.15
            pixels[i].b *= 1.15
        }
        let colors = palette.labs
        var cells = [UInt8](repeating: 0, count: 256)
        for y in 0..<16 {
            let step = y % 2 == 0 ? 1 : -1
            for n in 0..<16 {
                let x = step == 1 ? n : 15 - n, i = y * 16 + x, index = pixels[i].nearest(in: colors)
                cells[i] = UInt8(index)
                guard tone.dithers else { continue }
                let error = pixels[i].l - colors[index].l
                for (dx, dy, weight) in [(step, 0, 7.0), (-step, 1, 3), (0, 1, 5), (step, 1, 1)] where (0..<16).contains(x + dx) && y + dy < 16 {
                    pixels[i + 16 * dy + dx].l += error * weight * 0.76 / 16
                }
            }
        }
        return Artwork(palette: palette, cells: cells)
    }

    /// Detail-preserving downscaling, adapted from Weber et al. (2016).
    private static func downscale(_ rgba: [UInt8]) -> [Lab] {
        let linear = Lab.linear
        var samples = [SIMD3<Double>](repeating: .zero, count: side * side)
        for i in samples.indices { samples[i] = SIMD3(linear[Int(rgba[4 * i])], linear[Int(rgba[4 * i + 1])], linear[Int(rgba[4 * i + 2])]) }
        func cell(_ i: Int, _ body: (SIMD3<Double>) -> Void) {
            let start = (i / 16) * 8 * side + (i % 16) * 8
            for y in 0..<8 { for x in 0..<8 { body(samples[start + y * side + x]) } }
        }
        let means = (0..<256).map { i in
            var sum = SIMD3<Double>.zero
            cell(i) { sum += $0 }
            return sum / 64
        }
        return (0..<256).map { i in
            var guide = SIMD3<Double>.zero, sum = SIMD3<Double>.zero, total = 0.0
            for y in -1...1 {
                for x in -1...1 {
                    let row = min(15, max(0, i / 16 + y)), column = min(15, max(0, i % 16 + x))
                    guide += means[row * 16 + column] * ((x == 0 ? 2 : 1) * (y == 0 ? 2 : 1) / 16)
                }
            }
            let center = Lab(guide.x, guide.y, guide.z)
            cell(i) { p in
                let weight = pow(Lab(p.x, p.y, p.z).distance(center) + 0.0001, 0.35)
                total += weight
                sum += p * weight
            }
            sum /= total
            return Lab(sum.x, sum.y, sum.z)
        }
    }
}
