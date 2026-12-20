import CoreGraphics
import MZCore
import UIKit
import ZeroKitCore

nonisolated enum Icon: String {
    case up = "M7 2h2v2h2v2h2v2h2v2H1V8h2V6h2V4h2zM5 10h6v4H5z"
    case down = "M5 2h6v4h4v2h-2v2h-2v2H9v2H7v-2H5v-2H3V8H1V6h4z"
    case bubble = "M1 2h14v10H8v1H6v1H4v1H3v-3H1zM3 4v6h2v2h1v-1h1v-1h6V4z"
    case save = "M3 1h10v14h-2v-2H9v-1H7v1H5v2H3zM5 3v8h1v-1h4v1h1V3z"
    case pin = "M4 1h8v2h-1v4h2v2h1v2H9v4H7v-4H2V9h1V7h2V3H4z"
    case search = "M3 1h7v2h2v7h-1v1h2v2h2v2h-3v-2h-2v-2H3V9H1V3h2zM4 3v1H3v4h1v1h5V8h1V4H9V3z"
    case plus = "M7 2h2v5h5v2H9v5H7V9H2V7h5z"
    case sun = "M7 0h2v3H7zM7 13h2v3H7zM0 7h3v2H0zM13 7h3v2h-3zM2 2h2v2H2zM12 2h2v2h-2zM2 12h2v2H2zM12 12h2v2h-2zM6 4h4v1h1v1h1v4h-1v1h-1v1H6v-1H5v-1H4V6h1V5h1z"
    case share = "M8 1h1v1h1v1h1v1h1v1h1v1h1v1h1v2h-1v1h-1v1h-1v1h-1v1h-1v1H9v1H8v-5H5v1H4v1H3v1H2v2H1v-5h1V8h1V7h1V6h2V5h2z"
    case back = "M2 7V9H4V11H6V13H8V15H10V1H8V3H6V5H4V7zM10 5H14V11H10z"
    case moon = "M6 1h3v1H8v1H7v5h1v1h1v1h5V9h1v2h-1v1h-1v1h-1v1h-2v1H5v-1H3v-2H2v-2H1V6h1V4h1V3h1V2h2zM12 1h1v2h2v1h-2v2h-1V4h-2V3h2z"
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
            art("deleted", in: CGRect(x: 0, y: 0, width: size, height: size), units: CGSize(width: 14, height: 14), c)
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

    static func masthead(width: CGFloat, scale: CGFloat) -> CGImage? {
        draw(width: width, height: 74, scale: scale) { c in
            art("sky", in: CGRect(x: 0.65 * (width - 740), y: 0, width: 740, height: 74), units: CGSize(width: 520, height: 52), c)
            let stops = [color(0x372f81), color(0x372f81, 0.87), color(0x372f81, 0)] as CFArray
            c.drawLinearGradient(CGGradient(colorsSpace: srgb, colors: stops, locations: [0.15, 0.42, 0.73])!,
                                 start: .zero, end: CGPoint(x: width, y: 0), options: .drawsBeforeStartLocation)
            art("computer", in: CGRect(x: 13, y: 19.75, width: 39, height: 34.5), units: CGSize(width: 26, height: 23), c)
            c.setShadow(offset: CGSize(width: scale, height: -scale), blur: 0, color: color(0x231f52))
            c.beginTransparencyLayer(auxiliaryInfo: nil)
            art("logo", in: CGRect(x: 62, y: 22, width: 172, height: 18), units: CGSize(width: 86, height: 9), c)
            UIGraphicsPushContext(c)
            let font = UIFont.monospacedSystemFont(ofSize: 10, weight: .regular)
            let tagline = NSAttributedString(string: "News & discussion from Italy", attributes: [.font: font, .foregroundColor: UIColor(cgColor: color(0xe3ddfa))])
            tagline.draw(at: CGPoint(x: 62, y: 47 - font.lineHeight / 2))
            UIGraphicsPopContext()
            c.setFillColor(color(0x92ecc4))
            c.fill(CGRect(x: 66 + tagline.size().width, y: 44, width: 5, height: 8))
            c.endTransparencyLayer()
        }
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

    private static func art(_ name: String, in rect: CGRect, units: CGSize, _ c: CGContext) {
        guard let url = Bundle.main.url(forResource: name, withExtension: "svg"), let svg = try? String(contentsOf: url, encoding: .utf8) else { return }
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
        var i = 0, at = CGPoint.zero, start = CGPoint.zero
        func number() -> CGFloat {
            while i < bytes.count, bytes[i] == 0x20 || bytes[i] == 0x2c { i += 1 }
            let from = i
            while i < bytes.count, bytes[i] == 0x2d || bytes[i] == 0x2e || (0x30...0x39).contains(bytes[i]) { i += 1 }
            return CGFloat(Double(String(decoding: bytes[from..<i], as: UTF8.self)) ?? 0)
        }
        while i < bytes.count {
            let command = bytes[i]
            i += 1
            switch command {
            case UInt8(ascii: "M"): at = CGPoint(x: number(), y: number()); start = at; path.move(to: at); continue
            case UInt8(ascii: "h"): at.x += number()
            case UInt8(ascii: "H"): at.x = number()
            case UInt8(ascii: "v"): at.y += number()
            case UInt8(ascii: "V"): at.y = number()
            case UInt8(ascii: "z"): path.closeSubpath(); at = start; continue
            default: continue
            }
            path.addLine(to: at)
        }
        return path
    }
}
