import Darwin

/// The site's 16 × 16 drawing: a palette and one color index per pixel.
public struct Artwork: Sendable, Hashable {
    public enum Palette: Character, Sendable, Hashable, CaseIterable {
        case c64 = "c", spectrum = "z"

        public var colors: [UInt32] {
            switch self {
            case .c64: [0x000000, 0xffffff, 0x813338, 0x75cec8, 0x8e3c97, 0x56ac4d, 0x2e2c9b, 0xedf171, 0x8e5029, 0x553800, 0xc46c71, 0x4a4a4a, 0x7b7b7b, 0xa9ff9f, 0x706deb, 0xb2b2b2]
            case .spectrum: [0x000000, 0x0000d7, 0xd70000, 0xd700d7, 0x00d700, 0x00d7d7, 0xd7d700, 0xd7d7d7, 0x0000ff, 0xff0000, 0xff00ff, 0x00ff00, 0x00ffff, 0xffff00, 0xffffff]
            }
        }

        public var names: [String] {
            switch self {
            case .c64: ["Black", "White", "Red", "Cyan", "Purple", "Green", "Blue", "Yellow", "Orange", "Brown", "Pink", "Charcoal", "Gray", "Mint", "Lavender", "Silver"]
            case .spectrum: ["Black", "Blue", "Red", "Magenta", "Green", "Cyan", "Yellow", "White", "Bright blue", "Bright red", "Bright magenta", "Bright green", "Bright cyan", "Bright yellow", "Bright white"]
            }
        }

        var labs: [Lab] { self == .c64 ? Self.c64Labs : Self.spectrumLabs }
        private static let c64Labs = Palette.c64.colors.map(Lab.init(hex:))
        private static let spectrumLabs = Palette.spectrum.colors.map(Lab.init(hex:))

        /// The closest color of another palette for each of this one's.
        public func map(to other: Self) -> [UInt8] { labs.map { UInt8($0.nearest(in: other.labs)) } }
    }

    public var palette: Palette
    public var cells: [UInt8]

    public init(palette: Palette, cells: [UInt8]) {
        precondition(cells.count == 256)
        (self.palette, self.cells) = (palette, cells)
    }

    /// The stored form: the palette's letter and a hex digit per pixel.
    public init?(_ code: some StringProtocol) {
        guard let palette = code.first.flatMap(Palette.init), code.utf8.count == 257 else { return nil }
        let limit = palette.colors.count
        var cells: [UInt8] = []
        cells.reserveCapacity(256)
        for c in code.utf8.dropFirst() {
            let index: UInt8
            switch c {
            case 0x30...0x39: index = c - 0x30
            case 0x61...0x66: index = c - 87
            default: return nil
            }
            guard index < limit else { return nil }
            cells.append(index)
        }
        (self.palette, self.cells) = (palette, cells)
    }

    public var code: String { String(palette.rawValue) + cells.map { String($0, radix: 16) }.joined() }

    public var avatar: Avatar {
        let colors = palette.colors
        return Avatar(pixels: cells.map { 0xff00_0000 | colors[Int($0)] })
    }

    public mutating func fill(from start: Int, with ink: UInt8) {
        let old = cells[start]
        guard old != ink else { return }
        var queue = [start]
        while let i = queue.popLast() {
            guard cells[i] == old else { continue }
            cells[i] = ink
            if i % 16 > 0 { queue.append(i - 1) }
            if i % 16 < 15 { queue.append(i + 1) }
            if i >= 16 { queue.append(i - 16) }
            if i < 240 { queue.append(i + 16) }
        }
    }

    /// The cells a fast drag crosses between two touches, after the first.
    public static func line(from start: Int, to end: Int) -> [Int] {
        let x = start % 16, y = start / 16, dx = end % 16 - x, dy = end / 16 - y, n = max(abs(dx), abs(dy))
        func round(_ value: Double) -> Int { Int((value + 0.5).rounded(.down)) }
        return n == 0 ? [] : (1...n).map { i in
            round(Double(y) + Double(dy * i) / Double(n)) * 16 + round(Double(x) + Double(dx * i) / Double(n))
        }
    }

    public mutating func convert(to other: Palette) {
        let map = palette.map(to: other)
        cells = cells.map { map[Int($0)] }
        palette = other
    }
}

/// Oklab, by Björn Ottosson, from linear light.
struct Lab {
    var l, a, b: Double

    static let linear: [Double] = (0..<256).map {
        let v = Double($0) / 255
        return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
    }

    @inline(__always)
    init(_ r: Double, _ g: Double, _ b: Double) {
        let l = cbrt(0.41222147 * r + 0.53633254 * g + 0.05144599 * b)
        let m = cbrt(0.21190350 * r + 0.68069955 * g + 0.10739696 * b)
        let s = cbrt(0.08830246 * r + 0.28171884 * g + 0.62997870 * b)
        self.l = 0.21045426 * l + 0.79361779 * m - 0.00407205 * s
        a = 1.97799850 * l - 2.42859221 * m + 0.45059371 * s
        self.b = 0.02590404 * l + 0.78277177 * m - 0.80867577 * s
    }

    init(hex: UInt32) { self.init(Self.linear[Int(hex >> 16 & 0xff)], Self.linear[Int(hex >> 8 & 0xff)], Self.linear[Int(hex & 0xff)]) }

    @inline(__always)
    func distance(_ other: Lab) -> Double {
        let l = l - other.l, a = a - other.a, b = b - other.b
        return l * l + a * a + b * b
    }

    func nearest(in palette: [Lab]) -> Int {
        var index = 0, best = Double.infinity
        for (i, color) in palette.enumerated() where distance(color) < best { (index, best) = (i, distance(color)) }
        return index
    }
}
