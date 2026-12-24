import MZCore
#if os(macOS)
import AppKit
#else
import UIKit
#endif
import ZeroKitCore

/// A community's banner as the site lays it out on phones: the name and Subscribe, then the description and `[info]`, then the details it opens.
nonisolated struct Banner: Sendable {
    static let closed: CGFloat = 74
    static let line: CGFloat = 18

    struct Placed: Sendable {
        let founder: CommunityInfo.Founder
        let x, y, width: CGFloat
    }

    let info: CommunityInfo
    let width: CGFloat
    /// The details scale with Dynamic Type. The closed rows stay fixed, like the toolbar around them.
    let zoom: Zoom
    var line: CGFloat { zoom.icon(18) }
    var side: CGFloat { zoom.icon(24) }
    /// The description on one line, cut short.
    let summary: String
    /// The description wrapped, as it shows once the details open.
    let lines: [String]
    let span, openSpan: CGFloat
    let founders: [Placed]
    let summaryExtra: CGFloat
    let extra: CGFloat

    init(_ info: CommunityInfo, width: CGFloat, zoom: Zoom) {
        self.info = info
        self.width = width
        self.zoom = zoom
        let side = zoom.icon(24)
        let edge = zoom.edge, room = width - 2 * edge - 6 - Fonts.width("[info]", .monoMedium, 12)
        let text = info.description ?? ""
        summary = Fonts.fit(text, .regular, 13, in: room)
        span = text.isEmpty ? 0 : Fonts.width(summary, .regular, 13)
        var lines: [String] = [], current = ""
        for word in text.split(separator: " ") {
            let next = current.isEmpty ? String(word) : current + " " + word
            if !current.isEmpty, Fonts.width(next, .regular, 13) > room {
                lines.append(current)
                current = String(word)
            } else {
                current = next
            }
        }
        if !current.isEmpty { lines.append(current) }
        self.lines = lines.map { Fonts.fit($0, .regular, 13, in: room) }
        openSpan = self.lines.map { Fonts.width($0, .regular, 13) }.max() ?? 0
        summaryExtra = CGFloat(max(0, self.lines.count - 1)) * Self.line

        var placed: [Placed] = [], x: CGFloat = 0, y: CGFloat = 0
        for founder in info.founders {
            let w = (founder.avatar == nil ? 0 : side + 6) + Fonts.width(founder.name, .semibold, zoom.icon(13))
                + (founder.isCreator ? 6 + Fonts.width("[creator]", .monoMedium, zoom.icon(12)) : 0)
            if x > 0, x + w > width - 2 * edge {
                x = 0
                y += side + 8
            }
            placed.append(Placed(founder: founder, x: edge + x, y: y, width: w))
            x += w + 14
        }
        founders = placed
        let list = info.founders.isEmpty ? zoom.icon(18) : y + side
        extra = summaryExtra + 6 + 1 + 14 + zoom.icon(18) + 10 + list + 16 + 8
    }
}

/// A gently damped spring, stepped with the frame.
struct Spring {
    var value: CGFloat = 0
    var velocity: CGFloat = 0
    var target: CGFloat = 0

    mutating func step(_ dt: Float) -> Bool {
        let dt = CGFloat(min(dt, 1 / 30)), stiffness: CGFloat = 320, damping = 2 * sqrt(stiffness) * 0.86
        guard abs(value - target) > 0.0005 || abs(velocity) > 0.0005 else {
            (value, velocity) = (target, 0)
            return false
        }
        velocity += (-stiffness * (value - target) - damping * velocity) * dt
        value += velocity * dt
        return true
    }
}

extension Pen {
    enum Subscription {
        case guest, on, off

        static func of(_ name: String) -> Self {
            guard case .member(let account) = Session.shared.state else { return .guest }
            return account.followed.contains(name) ? .on : .off
        }
    }

    static let subscribe = Color(0x6555c5)
    static let subscribePressed = Color(0x7361d6)

    /// Returns the banner's height, which grows by `open` of the details.
    func banner(_ community: (name: String, mark: (rects: [CGRect], width: Int)), _ banner: Banner?, open: CGFloat, subscription: Subscription, busy: Bool,
                width: CGFloat, y: CGFloat) -> CGFloat {
        let edge = banner?.zoom.edge ?? (width > 690 ? 25 : 14), reveal = max(0, open), height = Banner.closed + (banner?.extra ?? 0) * reveal
        fill(CGRect(x: 0, y: y, width: width, height: height - 1), Theme.banner)
        fill(CGRect(x: 0, y: y + height - 1, width: width, height: 1), Theme.bannerLine)

        let title = subscription == .on ? "Unsubscribe" : "Subscribe", label = ctx.atlas.measureWidth(text: title, role: .monoMedium, sizePt: 12)
        let button = CGRect(x: width - edge - label - 24, y: y + 8, width: label + 24, height: 31)
        fill(button.offsetBy(dx: 2, dy: 2), Dropdown.shadow)
        fill(button, pressed == "subscribe" ? Pen.subscribePressed : Pen.subscribe)
        var dim = self
        dim.alpha = busy ? 0.6 : 1
        dim.text(title, x: button.minX + 12, middle: button.midY, .monoMedium, 12, Color(0xffffff))
        hit("subscribe", button.insetBy(dx: -6, dy: -4), label: subscription == .on ? "Unsubscribe from /\(community.name)" : "Subscribe to /\(community.name)",
            value: subscription == .guest ? "Log in to subscribe" : nil, highlights: false)

        let unit = min(3, (button.minX - edge - 14) / CGFloat(community.mark.width)), top = button.midY + 1 - unit * 4.5
        func run(_ r: CGRect, _ color: Color, dy: CGFloat = 0) {
            fill(CGRect(x: edge + r.minX * unit, y: top + dy + r.minY * unit, width: r.width * unit, height: unit), color)
        }
        for r in Wordmark.slash + community.mark.rects { run(r, Theme.bannerShadow, dy: 3) }
        for r in Wordmark.slash { run(r, Theme.bannerActive) }
        for r in community.mark.rects { run(r, Theme.bannerText) }
        hit("community", CGRect(x: edge - 6, y: y, width: CGFloat(community.mark.width) * unit + 12, height: 47), role: .link,
            label: "/" + community.name, radius: 0, tint: Theme.nightText)

        guard let banner else { return height }
        var pen = self
        let frame = CGRect(x: 0, y: y, width: width, height: height - 1)
        pen.clip = clip.map(frame.intersection) ?? frame
        let middle = y + 41 + 12, isOpen = open > 0.02, tag = ctx.atlas.measureWidth(text: "[info]", role: .monoMedium, sizePt: 12)
        let span = isOpen ? banner.openSpan : banner.span, x = edge + (span > 0 ? span + 6 : 0)
        for (n, line) in (isOpen ? banner.lines : [banner.summary]).enumerated() where !line.isEmpty {
            pen.text(line, x: edge, middle: middle + CGFloat(n) * Banner.line, .regular, 13, Color(0xe6e3ff))
        }
        pen.text("[info]", x: x, middle: middle, .monoMedium, 12, Theme.bannerActive)
        if isOpen || pressed == "info" { pen.fill(CGRect(x: x, y: middle + 8, width: tag, height: 1), Theme.bannerActive) }
        let summary = [banner.info.description, "info"].compactMap(\.self).joined(separator: ", ")
        pen.hit("info", CGRect(x: edge - 6, y: y + 41, width: x - edge + tag + 20, height: 24 + banner.summaryExtra * reveal), label: summary,
                value: isOpen ? "expanded" : "collapsed", highlights: false)

        guard isOpen else { return height }
        let details = y + 41 + 24 + banner.summaryExtra * min(1, reveal)
        pen.fill(CGRect(x: edge, y: details + 6, width: width - 2 * edge, height: 1), Theme.bannerLine)
        let zoom = banner.zoom, line = banner.line, side = banner.side, small = zoom.icon(12), body = zoom.icon(13)
        let head = details + 6 + 1 + 14 + line / 2, opened = "Opened " + banner.info.opened
        pen.text("Founders", x: edge, middle: head, .semibold, zoom.icon(14), Color(0xffffff))
        pen.text(opened, x: width - edge - ctx.atlas.measureWidth(text: opened, role: .regular, sizePt: small), middle: head, .regular, small, Color(0xdedaf8))
        pen.hit("opened", CGRect(x: edge, y: head - line / 2, width: width - 2 * edge, height: line), role: .staticText, label: "Founders. " + opened, isInteractive: false)
        let list = head + line / 2 + 10
        if banner.founders.isEmpty { pen.text("No current founders", x: edge, middle: list + line / 2, .regular, body, Color(0xdedaf8)) }
        for (n, placed) in banner.founders.enumerated() {
            let founder = placed.founder, center = list + placed.y + side / 2
            var x = placed.x
            if let avatar = founder.avatar {
                let key = "avatar\(avatar.hashValue)"
                if Sprites.avatars[key] == nil { Sprites.avatars[key] = avatar }
                pen.image(key, side, at: CGPoint(x: x + side / 2, y: center))
                x += side + 6
            }
            let deleted = founder.name == "[deleted]"
            pen.text(founder.name, x: x, middle: center, .semibold, body, deleted ? Color(0xdedaf8) : Theme.bannerText)
            if founder.isCreator {
                x += ctx.atlas.measureWidth(text: founder.name, role: .semibold, sizePt: body) + 6
                pen.text("[creator]", x: x, middle: center, .monoMedium, small, Theme.sun)
            }
            let rect = CGRect(x: placed.x - 4, y: center - side / 2 - 3, width: placed.width + 8, height: side + 6)
            pen.hit("founder.\(n)", rect, role: deleted ? .staticText : .link, label: founder.name + (founder.isCreator ? ", creator" : ""),
                    isInteractive: !deleted, radius: 4, tint: Theme.bannerText)
        }
        return height
    }
}
