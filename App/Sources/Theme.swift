import simd

typealias Color = SIMD4<Float>

extension Color {
    init(_ hex: UInt32) {
        self.init(Float(hex >> 16 & 0xff) / 255, Float(hex >> 8 & 0xff) / 255, Float(hex & 0xff) / 255, 1)
    }
}

struct Theme {
    let paper, ink, muted, line, tint, active, border, selected: Color

    static let light = Theme(paper: Color(0xfffefa), ink: Color(0x24243e), muted: Color(0x63647a), line: Color(0xe4e3e8), tint: Color(0xf5f4fa), active: Color(0x5245a8), border: Color(0xc6c5d6), selected: Color(0xefeff3))
    static let dark = Theme(paper: Color(0x20212c), ink: Color(0xf1f0eb), muted: Color(0xb9bace), line: Color(0x414253), tint: Color(0x2c2d3e), active: Color(0xc2b6ff), border: Color(0x59596f), selected: Color(0x3b3859))

    static let sky = Color(0x372f81)
    static let night = Color(0x1f1b48)
    static let nightLine = Color(0x494570)
    static let nightText = Color(0xe5e3fc)
    static let mint = Color(0x8ce4bb)
    static let sun = Color(0xffdc76)
    static let sunShadow = Color(0x0e0c29)
}
