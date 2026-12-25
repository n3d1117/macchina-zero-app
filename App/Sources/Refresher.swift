#if os(macOS)
import AppKit
#else
import UIKit
#endif
import ZeroKitCore

/// Pull to refresh. The masthead's computer drops into the gap above the page: asleep at first, its keys light up as the pull grows,
/// it wakes once letting go would reload, types while the page loads, and beams when it's done.
final class Refresher {
    private enum Phase: Equatable {
        case idle
        case loading(since: CFTimeInterval)
        case finished(at: CFTimeInterval, ok: Bool)
        case closing(from: CGFloat, start: CFTimeInterval)
    }

    private static let keys = [4, 7, 10, 13, 16, 19]
    private static let mint = Color(0x8bebbb)
    private static let screen = Color(0x242242)
    private static let led = Color(0xec6757)
    private static let bezel = Color(0xd8c6ae)

    private var phase = Phase.idle
    private var lit = 0
    private var woke: CFTimeInterval = 0
    private var result: Bool?
    private var ended: (at: CFTimeInterval, ok: Bool)?
    #if os(iOS)
    private let tick = UIImpactFeedbackGenerator(style: .light)
    private let thunk = UIImpactFeedbackGenerator(style: .medium)
    private let notice = UINotificationFeedbackGenerator()
    #endif
    var pixel: CGFloat = 2

    private var hasHat: Bool { Sprites.hat != nil }
    private var height: CGFloat { CGFloat(hasHat ? 32 : 23) * pixel }
    var rest: CGFloat { height + 24 }
    private var threshold: CGFloat { rest + 16 }
    private var armed: Bool { lit == Self.keys.count }

    #if os(iOS)
    func prepare() {
        tick.prepare()
        thunk.prepare()
    }
    #endif

    func pulled(_ pull: CGFloat, dragging: Bool) {
        guard phase == .idle else { return }
        let now = min(Self.keys.count, Int(max(0, pull) / threshold * CGFloat(Self.keys.count)))
        #if os(iOS)
        if dragging, now > lit {
            if now == Self.keys.count {
                thunk.impactOccurred()
            } else {
                tick.impactOccurred(intensity: 0.35 + 0.1 * CGFloat(now))
            }
        }
        #endif
        lit = now
    }

    /// Starts loading if the pull went far enough, or right away when `force` is set.
    func release(force: Bool = false) -> Bool {
        guard phase == .idle, armed || force else { return false }
        phase = .loading(since: CACurrentMediaTime())
        #if os(iOS)
        notice.prepare()
        #endif
        return true
    }

    func finish(_ ok: Bool) { result = ok }

    func step(_ scrollView: UIScrollView) -> Bool {
        let now = CACurrentMediaTime()
        switch phase {
        case .idle: return false
        case .loading(let since):
            guard let ok = result, now - since > 0.9 else { break }
            phase = .finished(at: now, ok: ok)
            ended = (now, ok)
            result = nil
            woke = now
            #if os(iOS)
            notice.notificationOccurred(ok ? .success : .error)
            #endif
            if UIAccessibility.isVoiceOverRunning { UIAccessibility.post(notification: .announcement, argument: ok ? "Refreshed" : "Couldn't refresh") }
        case .finished(let at, _):
            guard now - at > 0.7, !scrollView.isTracking, !scrollView.isDecelerating else { break }
            let y = scrollView.contentOffset.y
            if y >= 0 { close(scrollView) } else { phase = .closing(from: y, start: now) }
        case .closing(let from, let start):
            guard !scrollView.isTracking else {
                close(scrollView)
                return false
            }
            let t = min(1, (now - start) / 0.45), eased = t < 0.5 ? 4 * t * t * t : 1 - pow(2 - 2 * t, 3) / 2
            scrollView.contentOffset.y = from * (1 - eased)
            if t == 1 { close(scrollView) }
        }
        return true
    }

    private func close(_ scrollView: UIScrollView) {
        scrollView.contentInset.top = 0
        phase = .idle
        ended = nil
        lit = 0
    }

    // MARK: Drawing

    private static var name: String { "mascot" + (Sprites.hat.map { ".\($0.hashValue)" } ?? "") }
    private static var warming: (name: String, size: CGFloat, scale: CGFloat)?

    /// Draws the computer off the main thread whenever its hat or size changes, so a pull never waits on it.
    func warm(scale: CGFloat) {
        let name = Self.name, size = 32 * pixel, hat = Sprites.hat
        if let mascot = Sprites.mascot, mascot.name == name, mascot.size == size, mascot.scale == scale { return }
        if let warming = Self.warming, warming == (name, size, scale) { return }
        Self.warming = (name, size, scale)
        Task {
            let image = await Self.render(hat, size, scale)
            Sprites.mascot = (name, size, scale, image)
            if let warming = Self.warming, warming == (name, size, scale) { Self.warming = nil }
        }
    }

    @concurrent private static func render(_ hat: String?, _ size: CGFloat, _ scale: CGFloat) async -> CGImage? {
        PixelArt.mascot(hat: hat, size: size, scale: scale)
    }

    func draw(_ ctx: RenderContext, width: CGFloat, top: CGFloat, pull: CGFloat, scale: Float) {
        guard pull > 0 else { return }
        let grow = min(1, pull / rest), eased = grow * (2 - grow), size = 0.8 + 0.2 * eased, fade = Float(0.1 + 0.9 * eased)
        let now = CACurrentMediaTime(), px = pixel * size, scale = CGFloat(scale)
        func snap(_ v: CGFloat) -> CGFloat { (v * scale).rounded() / scale }
        ctx.addRect(CGRect(x: 0, y: 0, width: width, height: top + pull), fill: Theme.night)
        let bottom = top + pull - (rest - height) / 2, clip = CGRect(x: 0, y: top, width: width, height: pull)
        let hop = max(0, now - woke) < 0.24 ? sin(.pi * (now - woke) / 0.24) * 3 * px : 0
        let x = snap((width - 26 * px) / 2), y = snap(bottom - 23 * px - hop)
        func dot(_ i: CGFloat, _ j: CGFloat, _ w: CGFloat, _ h: CGFloat, _ color: Color, opacity: Float = 1) {
            ctx.addRect(CGRect(x: x + i * px, y: y + j * px, width: w * px, height: h * px), fill: color, opacity: opacity * fade, clipPt: clip, layer: .cardOverlays)
        }
        let name = Self.name
        guard let mascot = Sprites.mascot, mascot.name == name, mascot.size == 32 * pixel, mascot.scale == scale else { return }
        ctx.drawSymbol(name, centerXPt: Float(x + 13 * px), centerYPt: Float(y + 7 * px), pointSize: 32 * pixel, drawScale: Float(size), color: Color(0xffffff), opacity: fade, clipPt: clip, layer: .cards, keepsColor: true)
        dot(5, 4, 16, 8, Self.screen)

        let face = mint(dot)
        var keys = Array(Self.keys.prefix(lit))
        switch phase {
        case .idle where armed:
            face.eyes(0)
            face.smile()
        case .idle:
            face.line(10, 7, 2); face.line(14, 7, 2); face.line(12, 10, 2)
            for n in 0..<2 {
                let p = (now * 0.7 + Double(n) * 0.5).truncatingRemainder(dividingBy: 1), fade = Float(sin(.pi * p)) * 0.9
                let zx = 26 + CGFloat(n) * 2 + (p * 3).rounded(), zy = 2 - (p * 9).rounded()
                dot(zx, zy, 4, 1, Theme.nightText, opacity: fade)
                dot(zx + 2, zy + 1, 1, 1, Theme.nightText, opacity: fade)
                dot(zx + 1, zy + 2, 1, 1, Theme.nightText, opacity: fade)
                dot(zx, zy + 3, 4, 1, Theme.nightText, opacity: fade)
            }
        case .loading(let since):
            let t = now - since, beat = Int(t * 10)
            face.eyes([0, -1, 0, 1][Int(t * 2.5) % 4])
            face.line(11, 10, 4)
            keys = [Self.keys[(beat * 7 + beat / 3) % Self.keys.count]]
            if beat % 3 != 0 { dot(19, 14, 2, 1, Self.bezel) }
        case .finished, .closing:
            if ended?.ok ?? true {
                face.line(9, 7, 1); face.line(10, 6, 2); face.line(12, 7, 1)
                face.line(13, 7, 1); face.line(14, 6, 2); face.line(16, 7, 1)
                face.smile()
                keys = Self.keys
                for (n, (i, j)) in [(-5.0, 3.0), (29.0, 1.0), (-3.0, 13.0), (28.0, 12.0)].enumerated() {
                    let stage = Int(((now - (ended?.at ?? now)) - Double(n) * 0.07) / 0.07)
                    let size = [1, 3, 5, 3, 1].indices.contains(stage) ? [1, 3, 5, 3, 1][stage] : 0
                    guard size > 0 else { continue }
                    let r = CGFloat(size / 2)
                    dot(i - r, j, CGFloat(size), 1, Theme.sun)
                    dot(i, j - r, 1, CGFloat(size), Theme.sun)
                }
            } else {
                face.line(10, 7, 2); face.line(14, 7, 2)
                face.line(10, 9, 6); face.line(8, 10, 2); face.line(16, 10, 2)
                keys = []
            }
        }
        for key in keys { dot(CGFloat(key), 18, 2, 1, Self.mint) }
    }

    private struct Face {
        let line: (CGFloat, CGFloat, CGFloat) -> Void

        func eyes(_ look: CGFloat) {
            for x in [10, 14] as [CGFloat] {
                line(x + look, 6, 2)
                line(x + look, 7, 2)
            }
        }

        func smile() {
            line(8, 9, 2); line(16, 9, 2); line(10, 10, 6)
        }
    }

    private func mint(_ dot: @escaping (CGFloat, CGFloat, CGFloat, CGFloat, Color, Float) -> Void) -> Face {
        Face { dot($0, $1, $2, 1, Self.mint, 1) }
    }
}
