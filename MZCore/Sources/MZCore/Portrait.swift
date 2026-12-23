/// The site's random drawings, ported from its portraits.js.
public enum Portrait: String, Sendable, CaseIterable {
    case face = "Face", alien = "Alien", cat = "Cat", dog = "Dog", butterfly = "Butterfly"

    /// A hand-picked Spectrum color for each of the C64's.
    private static let spectrum: [UInt8] = [0, 14, 2, 12, 3, 4, 1, 13, 6, 2, 10, 1, 5, 11, 8, 7]

    public func draw(_ palette: Artwork.Palette, random: @escaping () -> Double = { .random(in: 0..<1) }) -> Artwork {
        var canvas = Canvas(random: random)
        switch self {
        case .face: canvas.face()
        case .alien: canvas.alien()
        case .butterfly: canvas.butterfly()
        case .cat: canvas.pet(isCat: true)
        case .dog: canvas.pet(isCat: false)
        }
        return Artwork(palette: palette, cells: palette == .c64 ? canvas.art : canvas.art.map { Self.spectrum[Int($0)] })
    }

    private struct Canvas {
        let random: () -> Double
        var art = [UInt8](repeating: 0, count: 256)

        init(random: @escaping () -> Double) { self.random = random }

        func pick<T>(_ options: T...) -> T { options[Int(random() * Double(options.count))] }

        mutating func fill(_ color: UInt8) { art = [UInt8](repeating: color, count: 256) }
        mutating func dot(_ x: Int, _ y: Int, _ color: UInt8) { art[16 * y + x] = color }

        mutating func pair(_ x: Int, _ y: Int, _ color: UInt8) {
            dot(x, y, color)
            dot(15 - x, y, color)
        }

        /// Each number is the left edge of one row of a symmetrical silhouette.
        mutating func shape(_ y: Int, _ edges: [Int], _ color: UInt8) {
            for (row, edge) in edges.enumerated() {
                for x in edge..<8 { pair(x, y + row, color) }
            }
        }

        mutating func eyes(_ y: Int, _ spacing: Int) {
            for x in spacing..<spacing + 2 {
                pair(x, y, 0)
                pair(x, y + 1, 0)
            }
            pair(spacing, y, 1)
        }

        mutating func face() {
            fill(pick(3, 7, 13, 15, 5))
            let hair: UInt8 = pick(0, 9, 2, 6, 11, 4), skin: UInt8 = pick(7, 10, 15, 8, 1), long = pick(true, false), part = pick(0, 1, 2)
            shape(12, [5, 3, 2, 1], pick(6, 4, 5, 2))
            shape(1, [6, 4, 3, 2, 2, 2, 2, 2, 3, 3, 4], hair)
            if long {
                for y in 8..<14 {
                    pair(2, y, hair)
                    pair(3, y, hair)
                }
            }
            shape(4, [5, 4, 3, 3, 2, 3, 4, 5, 6], skin)
            for x in 4..<12 {
                let bang = part == 0 ? pick(4, 5, 6) : part == 1 ? (x < 7 ? 6 : 4) : Int(7 - Double(abs(x - 8)) * 0.8)
                if bang >= 3 { for y in 3...bang { dot(x, y, hair) } }
            }
            for x in 5..<8 { dot(x, 2, 12) }
            if pick(true, false, false) {
                for x in 3...7 { pair(x, 7, 0) }
                for x in 4...6 { pair(x, 8, 0) }
                pair(4, 8, 1)
            } else {
                eyes(7, 5)
            }
            pair(4, 9, skin == 10 ? 2 : 10)
            if pick(true, false) {
                pair(6, 10, 0)
                pair(7, 11, 0)
            } else {
                pair(7, 11, 0)
            }
            pair(7, 13, skin)
        }

        mutating func alien() {
            fill(pick(6, 2, 11, 9))
            let (base, shade): (UInt8, UInt8) = pick((13, 5), (3, 6), (7, 8), (1, 14), (10, 4)), round = pick(true, false)
            let edges = round ? [6, 4, 3, 2, 1, 1, 1, 2, 3, 4, 5, 6] : [5, 3, 3, 2, 2, 2, 2, 3, 4, 4, 5, 6]
            shape(2, edges, shade)
            shape(2, edges.dropLast(), base)
            if pick(true, false) {
                pair(4, 3, base)
                pair(3, 2, base)
                pair(3, 1, shade)
            }
            let offset = pick(0, 1)
            for (row, columns) in [0..<2, 0..<3, 0..<3, 1..<3].enumerated() {
                for x in columns { pair(3 + offset + x, row + 6, 0) }
            }
            pair(4 + offset, 7, 1)
            if pick(true, false) { pair(6, 5, shade) }
            pair(7, 11, 0)
            if pick(true, false) { pair(6, 10, 0) }
        }

        mutating func butterfly() {
            fill(pick(7, 3, 13, 15))
            let (wing, spot): (UInt8, UInt8) = pick((8, 7), (14, 3), (4, 10), (5, 13), (10, 7), (6, 1))
            let edges = pick([3, 1, 1, 0, 1, 2, 4, 2, 2, 2, 3, 4], [2, 1, 1, 1, 2, 3, 4, 2, 1, 2, 3, 5])
            for (row, inner) in [3, 5, 6, 6, 6, 6, 6, 6, 6, 6, 5, 5].enumerated() where edges[row] <= inner {
                for x in edges[row]...inner { pair(x, row + 2, x == edges[row] || x == inner || row == 11 ? 0 : wing) }
            }
            for y in [5, 11] {
                let x = pick(3, 4)
                pair(x, y, spot)
                pair(x + 1, y, spot)
                pair(x, y + 1, spot)
                pair(x, y - 1, 1)
            }
            for y in 5..<12 { pair(7, y, 0) }
            pair(6, 4, 0)
            pair(5, 3, 0)
            pair(7, 6, spot)
        }

        mutating func pet(isCat: Bool) {
            let (fur, shade): (UInt8, UInt8) = pick((8, 9), (7, 8), (15, 11), (1, 12), (10, 2), (3, 6))
            fill(pick(4, 6, 5, 14))
            let patch = pick(true, false)
            if isCat {
                for y in 2..<7 {
                    for x in 2...y { pair(x, y, x == 2 || x == y ? shade : 10) }
                }
            } else {
                let ear: UInt8 = pick(9, 11, 2, 0)
                for y in 4..<12 {
                    for x in (y == 4 || y == 11 ? 2 : 1)..<5 { pair(x, y, ear) }
                }
            }
            shape(4, [5, 3, 3, 2, 2, 2, 2, 3, 4, 6], shade)
            shape(4, [5, 3, 3, 2, 2, 2, 2, 3, 4], fur)
            if isCat {
                for x in [5, 7] {
                    for y in 4...pick(5, 6) { pair(x, y, shade) }
                }
                for y in [9, 11] {
                    for x in 1...3 { pair(x, y, 0) }
                }
            } else if patch {
                for y in 5..<10 {
                    for x in 3..<7 { dot(x, y, shade) }
                }
            }
            eyes(7, pick(4, 5))
            shape(9, [7, 5, 5, 6], 1)
            pair(7, 9, 0)
            if isCat {
                pair(6, 11, 0)
                pair(7, 10, 0)
            } else {
                pair(7, 10, 0)
                pair(7, 12, 10)
                pair(7, 13, 10)
            }
        }
    }
}
