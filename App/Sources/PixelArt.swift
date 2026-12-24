import CoreGraphics
import MZCore
#if os(macOS)
import AppKit
#else
import UIKit
#endif
import ZeroKitCore

nonisolated enum Icon: String {
    case up = "M7 2h2v2h2v2h2v2h2v2H1V8h2V6h2V4h2zM5 10h6v4H5z"
    case down = "M5 2h6v4h4v2h-2v2h-2v2H9v2H7v-2H5v-2H3V8H1V6h4z"
    case bubble = "M1 2h14v10H8v1H6v1H4v1H3v-3H1zM3 4v6h2v2h1v-1h1v-1h6V4z"
    case save = "M3 1h10v14h-2v-2H9v-1H7v1H5v2H3zM5 3v8h1v-1h4v1h1V3z"
    case saved = "M3 1h10v14h-2v-2H9v-1H7v1H5v2H3z"
    case mail = "M1 2h14v12H1zM3 4v2h2v2h2v2h2V8h2V6h2V4zM3 8v4h10V8h-1v2h-2v1H6v-1H4V8z"
    case pin = "M4 1h8v2h-1v4h2v2h1v2H9v4H7v-4H2V9h1V7h2V3H4z"
    case close = "M2 2h3v1h1v1h1v1h2V4h1V3h1V2h3v3h-1v1h-1v1h-1v2h1v1h1v1h1v3h-3v-1h-1v-1H9v-1H7v1H6v1H5v1H2v-3h1v-1h1V9h1V7H4V6H3V5H2z"
    case search = "M3 1h7v2h2v7h-1v1h2v2h2v2h-3v-2h-2v-2H3V9H1V3h2zM4 3v1H3v4h1v1h5V8h1V4H9V3z"
    case plus = "M7 2h2v5h5v2H9v5H7V9H2V7h5z"
    case share = "M8 1h1v1h1v1h1v1h1v1h1v1h1v1h1v2h-1v1h-1v1h-1v1h-1v1h-1v1H9v1H8v-5H5v1H4v1H3v1H2v2H1v-5h1V8h1V7h1V6h2V5h2z"
    case back = "M2 7V9H4V11H6V13H8V15H10V1H8V3H6V5H4V7zM10 5H14V11H10z"
    case react = "M5 1h6v1h2v1h1v2h1v6h-1v2h-1v1h-2v1H5v-1H3v-1H2v-2H1V5h1V3h1V2h2zM5 2v1H3v2H2v6h1v2h2v1h6v-1h2v-2h1V5h-1V3h-2V2zM5 5h2v2H5zM9 5h2v2H9zM4 9h2v1h4V9h2v1h-1v1h-1v1H6v-1H5v-1H4z"
    case reactMore = "M5 1h5v1H5v1H3v2H2v6h1v2h2v1h6v-1h2v-2h1V6h1v5h-1v2h-1v1h-2v1H5v-1H3v-1H2v-2H1V5h1V3h1V2h2zM13 0h1v2h2v1h-2v2h-1V3h-2V2h2zM5 5h2v2H5zM9 5h2v2H9zM4 9h2v1h4V9h2v1h-1v1h-1v1H6v-1H5v-1H4z"
    case external = "M1 3h6v2H3v8h8V9h2v6H1zM9 1h6v6h-2V5h-1v1h-1v1h-1v1H9v1H8v1H6V8h1V7h1V6h1V5h1V4h1V3H9z"
    case system = "M1 1h14v1h1v9h-1v1H9v1h3v2H4v-2h3v-1H1v-1H0V2h1zM2 3v7h12V3zM8 4h5v5H8z"
    case sun = "M7 0h2v3H7zM7 13h2v3H7zM0 7h3v2H0zM13 7h3v2h-3zM2 2h2v2H2zM12 2h2v2h-2zM2 12h2v2H2zM12 12h2v2h-2zM6 4h4v1h1v1h1v4h-1v1h-1v1H6v-1H5v-1H4V6h1V5h1z"
    case moon = "M6 1h3v1H8v1H7v5h1v1h1v1h5V9h1v2h-1v1h-1v1h-1v1h-2v1H5v-1H3v-2H2v-2H1V6h1V4h1V3h1V2h2zM12 1h1v2h2v1h-2v2h-1V4h-2V3h2z"
    case chevron = "M3 5h10v2h-2v2H9v2H7V9H5V7H3z"
    case chevronUp = "M7 5h2v2h2v2h2v2H3V9h2V7h2z"
    case pencil = "M11 1h2v1h1v1h1v2h-1v1h-1L10 3V2h1zM9 4l3 3-7 7-4 1 1-4zm-6 7v2h2z"
    case fill = "M4 1h2v2l1-1 6 6-6 6H5L0 9V8l4-4zm0 6L2 9h8l1-1-4-4-1 1v3H4zm9 3h1v2h1v3h-3v-3h1z"
    case pick = "M12 1h2v1h1v2l-3 3 1 1-1 1-1-1-6 6H3l-2 1 1-4 6-6-1-1 1-1 1 1zM4 11v1h1l5-5-1-1z"
    case mirror = "M7 1h2v14H7zM5 3v10H1V9h1V7h1V5h1V3zm6 0h1v2h1v2h1v2h1v4h-4z"
    case closed = "M1 1L15 8L1 15z"
    case opened = "M1 1L15 1L8 15z"
    case check = "M2 7h2v2h2V7h2V5h2V3h4v2h-2v2H10v2H8v2H6v2H4V11H2z"
    case send = "M1 7h9V5H8V3H6V1h3v2h2v2h2v2h2v2h-2v2h-2v2H9v2H6v-2h2v-2h2V9H1z"
    case leave = "M15 9H6v2h2v2h2v2H7v-2H5v-2H3V9H1V7h2V5h2V3h2V1h3v2H8v2H6v2h9z"
    case news = "M1 2h14v12H1zM3 4v3h10V4zm0 5v3h4V9zm6 0v1h4V9zm0 2v1h4v-1z"
}

nonisolated enum PixelArt {
    static func avatar(_ avatar: Avatar, size: CGFloat, scale: CGFloat) -> CGImage? {
        draw(width: size, height: size, scale: scale) { c in
            c.scaleBy(x: size / 16, y: size / 16)
            c.addEllipse(in: CGRect(x: 0, y: 0, width: 16, height: 16))
            c.clip()
            c.setShouldAntialias(false)
            for (i, pixel) in avatar.pixels.enumerated() {
                c.setFillColor(color(pixel))
                c.fill(CGRect(x: i % 16, y: i / 16, width: 1, height: 1))
            }
        }
    }

    static func deleted(size: CGFloat, scale: CGFloat) -> CGImage? {
        draw(width: size, height: size, scale: scale) { c in
            c.addEllipse(in: CGRect(x: 0, y: 0, width: size, height: size))
            c.clip()
            art(resource("deleted"), in: CGRect(x: 0, y: 0, width: size, height: size), units: CGSize(width: 14, height: 14), c)
        }
    }

    static func coin(size: CGFloat, scale: CGFloat) -> CGImage? {
        draw(width: size, height: size, scale: scale) { c in
            art(resource("coin"), in: CGRect(x: 0, y: 0, width: size, height: size), units: CGSize(width: 16, height: 16), c)
        }
    }

    static func folder(size: CGFloat, scale: CGFloat) -> CGImage? {
        draw(width: size, height: size, scale: scale) { c in
            art(##"fill="#282442" d="M1 1h8v1h1v1h12v1h1v1h1v14H1v-1H0V2h1z" fill="#8ca9df" d="M1 2h7v1h1v1h13v2H1zM1 7h21v10H1z""##
                + ##"fill="#d7e6ff" d="M1 2h7v1H2v3H1zM1 7h21v1H2v8H1z" fill="#526ea7" d="M21 8h1v9H1v-1h20z""##,
                in: CGRect(x: 0, y: size / 12, width: size, height: size * 5 / 6), units: CGSize(width: 24, height: 20), c)
        }
    }

    static func computer(size: CGFloat, scale: CGFloat) -> CGImage? {
        draw(width: size, height: size, scale: scale) { c in
            art(resource("computer"), in: CGRect(x: 0, y: size * 3 / 52, width: size, height: size * 23 / 26), units: CGSize(width: 26, height: 23), c)
        }
    }

    static func rss(size: CGFloat, scale: CGFloat) -> CGImage? {
        draw(width: size, height: size, scale: scale) { c in
            art(##"fill="#ed6b19" d="M0 0h16v16H0z" fill="#ffffff" d="M2 11h3v3H2zM2 6h3v1h2v1h1v1h1v2h1v3H8v-3H7v-1H6V9H5V8H2zM2 2h4v1h2v1h2v1h1v1h1v2h1v2h1v4h-2v-4h-1V8h-1V7H9V6H8V5H6V4H2z""##,
                in: CGRect(x: 0, y: 0, width: size, height: size), units: CGSize(width: 16, height: 16), c)
        }
    }

    static func following(size: CGFloat, scale: CGFloat) -> CGImage? {
        draw(width: size, height: size, scale: scale) { c in
            art(##"fill="#508f9f" d="M1 1h16v3h3v3h1v12H5v-3H2v-3H1z" fill="#92ecc4" d="M1 1h16v2H3v10H1zM4 4h15v2H6v10H4zM7 7h14v12H7z""##
                + ##"fill="#24243e" d="M9 10h10v2H9zM9 14h7v2H9z""##, in: CGRect(x: 0, y: size / 22, width: size, height: size * 10 / 11), units: CGSize(width: 22, height: 20), c)
        }
    }

    static func chat(size: CGFloat, scale: CGFloat) -> CGImage? {
        draw(width: size, height: size, scale: scale) { c in
            art(##"fill="#100e29" d="M1 3h20v15H11v2H8v2H4v-4H1z" fill="#a69adb" d="M2 3h18v13H10v2H7v2H5v-4H2z" fill="#fffbec" d="M2 2h18v12H9v2H7v2H5v-4H2z""##
                + ##"fill="#32295e" d="M4 4h14v8H4z" fill="#9ceddb" d="M6 7h2v2H6zM10 7h2v2h-2zM14 7h2v2h-2z""##, in: CGRect(x: 0, y: size / 24, width: size, height: size * 11 / 12), units: CGSize(width: 24, height: 22), c)
        }
    }

    /// The room's name, across the middle of the square.
    static func room(size: CGFloat, scale: CGFloat) -> CGImage? {
        draw(width: size, height: size, scale: scale) { c in
            art(##"fill="#ffda69" d="M2 0h1v3h-1zM5 0h1v3h-1zM0 2h2v1h-2zM3 2h2v1h-2zM6 2h1v1h-1zM1 3h1v2h-1zM4 3h1v2h-1zM0 4h1v3h-1zM2 4h2v1h-2zM5 4h2v1h-2zM3 5h1v2h-1z""##
                + ##"fill="#fff8e6" d="M9 0h2v7h-2zM11 2h3v1h-3zM13 3h2v4h-2zM17 2h4v1h-4zM16 3h2v3h-2zM20 3h2v3h-2zM17 6h4v1h-4zM23 2h3v1h-3zM27 2h3v1h-3zM23 3h2v4h-2zM26 3h2v3h-2zM29 3h2v4h-2zM33 2h4v1h-4zM32 3h2v3h-2zM36 3h2v2h-2zM34 4h2v1h-2zM33 6h5v1h-5z""##,
                in: CGRect(x: 0, y: size * 31 / 76, width: size, height: size * 14 / 76), units: CGSize(width: 38, height: 7), c)
        }
    }

    /// The arrow before a mention that answers a message.
    static func answer(size: CGFloat, scale: CGFloat) -> CGImage? {
        draw(width: size, height: size, scale: scale) { c in
            let path = CGMutablePath()
            c.scaleBy(x: size / 64, y: size / 64)
            path.move(to: CGPoint(x: 38, y: 11))
            path.addLine(to: CGPoint(x: 44, y: 11))
            path.addArc(center: CGPoint(x: 44, y: 26), radius: 15, startAngle: -.pi / 2, endAngle: .pi / 2, clockwise: false)
            path.addLines(between: [CGPoint(x: 44, y: 41), CGPoint(x: 20, y: 41), CGPoint(x: 20, y: 54), CGPoint(x: 4, y: 38), CGPoint(x: 20, y: 22), CGPoint(x: 20, y: 35), CGPoint(x: 44, y: 35)])
            path.addArc(center: CGPoint(x: 44, y: 26), radius: 9, startAngle: .pi / 2, endAngle: -.pi / 2, clockwise: true)
            path.addLine(to: CGPoint(x: 38, y: 17))
            path.closeSubpath()
            c.addPath(path)
            c.setFillColor(gray: 1, alpha: 1)
            c.fillPath()
        }
    }

    /// The room's own icons, each on the grid the site draws it on.
    private static let chatIcons: [String: (units: CGFloat, path: String)] = [
        "save": (20, "M1 1h15v1h1v1h1v1h1v15H1zM5 1v7h10V1zm6 1h2v5h-2zM4 11v7h12v-7zm2 2h8v1H6zm0 2h8v1H6z"),
        "speaker": (20, "M1 7h4V6h1V5h1V4h1V3h2v14H8v-1H7v-1H6v-1H5v-1H1zM12 6h2v2h1v4h-1v2h-2v-2h1V8h-1zM15 3h2v2h1v2h1v6h-1v2h-1v2h-2v-2h1v-2h1V7h-1V5h-1z"),
        "silenced": (20, "M3 5h3v1h1v1h1v4H7v1H6v1H3v-1H2v-1H1V7h1V6h1zM2 14h5v1h2v1h1v3H0v-4h2z"
            + "M10 1h9v1h1v9h-1v1h-5l-3 3v-3H9V2h1zM11 3h2v1h1v1h1V4h1V3h2v2h-1v1h-1v1h1v1h1v2h-2V9h-1V8h-1v1h-1v1h-2V8h1V7h1V6h-1V5h-1z"),
        "strike": (29, "M2 13.5h25v2H2z"),
        "halo": (29, "M0 11.5h29v6H0z"),
    ]

    static func chatIcon(_ name: String, size: CGFloat, scale: CGFloat) -> CGImage? {
        guard let (units, d) = chatIcons[name] else { return nil }
        return draw(width: size, height: size, scale: scale) { c in
            c.scaleBy(x: size / units, y: size / units)
            if ["strike", "halo"].contains(name) {
                c.translateBy(x: units / 2, y: units / 2)
                c.rotate(by: .pi / 4)
                c.translateBy(x: -units / 2, y: -units / 2)
            }
            c.addPath(path(d))
            c.setFillColor(gray: 1, alpha: 1)
            c.fillPath(using: .evenOdd)
        }
    }

    static func reaction(_ kind: ReactionKind, size: CGFloat, scale: CGFloat) -> CGImage? {
        let symbol = resource("reactions").components(separatedBy: "<symbol ").first { $0.hasPrefix("id=\"\(kind.rawValue)\"") } ?? ""
        return draw(width: size, height: size, scale: scale) { c in
            art(symbol, in: CGRect(x: 0, y: 0, width: size, height: size), units: CGSize(width: 16, height: 16), c)
        }
    }

    static func icon(_ name: String, size: CGFloat, scale: CGFloat) -> CGImage? {
        draw(width: size, height: size, scale: scale) { c in
            c.scaleBy(x: size / 16, y: size / 16)
            c.addPath(path(name))
            c.setFillColor(gray: 1, alpha: 1)
            c.fillPath(using: .evenOdd)
        }
    }

    // MARK: Masthead, in points from the banner's top left

    static func sunset(width: CGFloat, scale: CGFloat) -> (rect: CGRect, image: CGImage?) {
        banner(CGRect(x: 0, y: 0, width: width, height: 74), scale) { c in
            art(resource("sky"), in: CGRect(x: 0.65 * (width - 740), y: 0, width: 740, height: 74), units: CGSize(width: 520, height: 52), c)
            let stops = [color(0x372f81), color(0x372f81, 0.87), color(0x372f81, 0)] as CFArray
            c.drawLinearGradient(CGGradient(colorsSpace: srgb, colors: stops, locations: [0.15, 0.42, 0.73])!,
                                 start: .zero, end: CGPoint(x: width, y: 0), options: .drawsBeforeStartLocation)
        }
    }

    static func computer(hat: String?, scale: CGFloat) -> (rect: CGRect, image: CGImage?) {
        banner(CGRect(x: 10, y: 4, width: 44, height: 52), scale) { c in
            art(resource("computer"), in: CGRect(x: 13, y: 19.75, width: 39, height: 34.5), units: CGSize(width: 26, height: 23), c)
            if let hat { art(hat, in: CGRect(x: 12, y: 5.84, width: 36, height: 20.16), units: CGSize(width: 25, height: 14), c) }
        }
    }

    /// The masthead computer on a 32 × 32 grid, body at (3, 9), with room above for its hat.
    static func mascot(hat: String?, size: CGFloat, scale: CGFloat) -> CGImage? {
        draw(width: size, height: size, scale: scale) { c in
            let unit = size / 32
            art(resource("computer"), in: CGRect(x: 3 * unit, y: 9 * unit, width: 26 * unit, height: 23 * unit), units: CGSize(width: 26, height: 23), c)
            if let hat { art(hat, in: CGRect(x: 2 * unit, y: 0, width: 25 * unit, height: 14 * unit), units: CGSize(width: 25, height: 14), c) }
        }
    }

    static func logo(scale: CGFloat) -> (rect: CGRect, image: CGImage?) {
        banner(CGRect(x: 62, y: 22, width: 174, height: 20), scale) { c in
            shadowed(c, scale) { art(resource("logo"), in: CGRect(x: 62, y: 22, width: 172, height: 18), units: CGSize(width: 86, height: 9), c) }
        }
    }

    static func tagline(scale: CGFloat) -> (rect: CGRect, image: CGImage?) {
        banner(CGRect(x: 62, y: 38, width: cursor.maxX - 60, height: 18), scale) { c in
            shadowed(c, scale) {
                UIGraphicsPushContext(c)
                slogan.draw(at: CGPoint(x: 62, y: 47 - sloganFont.lineHeight / 2))
                UIGraphicsPopContext()
                c.setFillColor(color(0x92ecc4))
                c.fill(cursor)
            }
        }
    }

    static var cursor: CGRect { CGRect(x: 66 + slogan.size().width, y: 44, width: 5, height: 8) }

    private static var sloganFont: UIFont { .monospacedSystemFont(ofSize: 10, weight: .regular) }
    private static var slogan: NSAttributedString {
        NSAttributedString(string: "News & discussion from Italy", attributes: [.font: sloganFont, .foregroundColor: UIColor(cgColor: color(0xe3ddfa))])
    }

    private static func banner(_ rect: CGRect, _ scale: CGFloat, _ body: (CGContext) -> Void) -> (rect: CGRect, image: CGImage?) {
        let rect = CGRect(x: rect.minX, y: rect.minY, width: rect.width.rounded(.up), height: rect.height)
        return (rect, draw(width: rect.width, height: rect.height, scale: scale) { c in
            c.translateBy(x: -rect.minX, y: -rect.minY)
            body(c)
        })
    }

    private static func shadowed(_ c: CGContext, _ scale: CGFloat, _ body: () -> Void) {
        c.setShadow(offset: CGSize(width: scale, height: -scale), blur: 0, color: color(0x231f52))
        c.beginTransparencyLayer(auxiliaryInfo: nil)
        body()
        c.endTransparencyLayer()
    }

    private static func resource(_ name: String) -> String {
        Bundle.main.url(forResource: name, withExtension: "svg").flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
    }

    private static let srgb = CGColorSpace(name: CGColorSpace.sRGB)!

    private static func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: CGFloat(hex >> 16 & 0xff) / 255, green: CGFloat(hex >> 8 & 0xff) / 255, blue: CGFloat(hex & 0xff) / 255, alpha: alpha)
    }

    private static func draw(width: CGFloat, height: CGFloat, scale: CGFloat, _ body: (CGContext) -> Void) -> CGImage? {
        let w = Int((width * scale).rounded()), h = Int((height * scale).rounded())
        guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: srgb,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        c.translateBy(x: 0, y: CGFloat(h))
        c.scaleBy(x: scale, y: -scale)
        body(c)
        return c.makeImage()
    }

    private static func art(_ svg: String, in rect: CGRect, units: CGSize, _ c: CGContext) {
        c.saveGState()
        c.translateBy(x: rect.minX, y: rect.minY)
        c.scaleBy(x: rect.width / units.width, y: rect.height / units.height)
        c.setShouldAntialias(false)
        for match in svg.matches(of: #/fill="#([0-9a-f]{6})" d="([^"]*)"/#) {
            c.addPath(path(match.2))
            c.setFillColor(color(UInt32(match.1, radix: 16)!))
            c.fillPath()
        }
        c.restoreGState()
    }

    private static func path(_ d: some StringProtocol) -> CGPath {
        let path = CGMutablePath(), bytes = Array(d.utf8)
        var i = 0, at = CGPoint.zero, start = CGPoint.zero, command = UInt8(ascii: "M")
        func number() -> CGFloat {
            while i < bytes.count, bytes[i] == 0x20 || bytes[i] == 0x2c { i += 1 }
            let from = i
            while i < bytes.count, bytes[i] == 0x2d && i == from || bytes[i] == 0x2e || (0x30...0x39).contains(bytes[i]) { i += 1 }
            return CGFloat(Double(String(decoding: bytes[from..<i], as: UTF8.self)) ?? 0)
        }
        while i < bytes.count {
            if bytes[i] == 0x20 {
                i += 1
                continue
            }
            // A number right after a segment repeats its command.
            if bytes[i] != 0x2d, !(0x30...0x39).contains(bytes[i]) {
                command = bytes[i]
                i += 1
            }
            switch command {
            case UInt8(ascii: "M"): at = CGPoint(x: number(), y: number()); start = at; path.move(to: at); continue
            case UInt8(ascii: "m"): at = CGPoint(x: at.x + number(), y: at.y + number()); start = at; path.move(to: at); continue
            case UInt8(ascii: "l"): at = CGPoint(x: at.x + number(), y: at.y + number())
            case UInt8(ascii: "L"): at = CGPoint(x: number(), y: number())
            case UInt8(ascii: "h"): at.x += number()
            case UInt8(ascii: "H"): at.x = number()
            case UInt8(ascii: "v"): at.y += number()
            case UInt8(ascii: "V"): at.y = number()
            case UInt8(ascii: "z"): path.closeSubpath(); at = start; command = 0; continue
            default: return path
            }
            path.addLine(to: at)
        }
        return path
    }
}
