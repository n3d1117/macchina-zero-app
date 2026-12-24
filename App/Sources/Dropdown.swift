import MZCore
#if os(macOS)
import AppKit
#else
import UIKit
#endif
import ZeroKitCore

enum Appearance: String, CaseIterable {
    case system, light, dark

    private static let key = "theme"

    static var current: Appearance {
        get { UserDefaults.standard.string(forKey: key).flatMap(Appearance.init) ?? .system }
        set {
            UserDefaults.standard.set(newValue == .system ? nil : newValue.rawValue, forKey: key)
            #if os(iOS)
            for case let scene as UIWindowScene in UIApplication.shared.connectedScenes { scene.windows.forEach(apply) }
            #else
            apply()
            #endif
        }
    }

    #if os(iOS)
    static func apply(_ window: UIWindow) {
        window.overrideUserInterfaceStyle = switch current {
        case .system: .unspecified
        case .light: .light
        case .dark: .dark
        }
    }
    #else
    static func apply() {
        NSApp.appearance = switch current {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
    #endif

    var title: String { rawValue.capitalized }
    var icon: Icon {
        switch self {
        case .system: .system
        case .light: .sun
        case .dark: .moon
        }
    }
}

/// The site's two header disclosures: the Communities menu, for members who follow something, and the theme picker.
enum Dropdown {
    enum Kind { case communities, theme }

    static var open: Kind? {
        didSet {
            guard open != oldValue else { return }
            offset = 0
            list = nil
        }
    }
    /// The middle of the theme button, which its menu hangs from.
    static var theme: CGFloat = 0
    /// How far the subscription list has scrolled.
    static var offset: CGFloat = 0
    /// The subscription list on screen, and the height of all its rows.
    static var list: (frame: CGRect, content: CGFloat)?

    static var followed: [String] {
        guard case .member(let account) = Session.shared.state else { return [] }
        return account.followed
    }

    /// A tap on a menu stays there. Any other tap closes the open one and goes on, like a tap outside on the site.
    static func tap(_ id: String, go: (String) -> Void) -> Bool {
        guard id.hasPrefix("dropdown.") else {
            open = nil
            return false
        }
        let rest = id.dropFirst(9)
        switch rest {
        case "communities": open = open == .communities ? nil : .communities
        case "theme": open = open == .theme ? nil : .theme
        case "panel": break
        default:
            open = nil
            if rest.hasPrefix("go:") { go(String(rest.dropFirst(3))) }
            if rest.hasPrefix("mode:"), let mode = Appearance(rawValue: String(rest.dropFirst(5))) { Appearance.current = mode }
        }
        return true
    }

    static let panel = Color(0x27224e)
    static let edge = Color(0x625994)
    static let shadow = Color(0x100d2b)
    static let text = Color(0xf6f3ff)
    static let small = Color(0xc6c1eb)
    static let hover = Color(0x433b80)
    static let current = Color(0x332e67)
    static let rule = Color(0x514a7d)
    static let chevron = Color(0x92ecc4)
}

#if os(iOS)
/// Scrolls a long subscription list. Like `CodeScroll`, it never takes touches: its pan recognizer lives on the page's scroll view.
final class MenuScroll: UIScrollView, UIScrollViewDelegate {
    weak var canvas: UIView?
    var moved: () -> Void = {}

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        scrollsToTop = false
        showsVerticalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        delegate = self
    }

    required init?(coder: NSCoder) { fatalError() }

    func claims(_ pan: UIPanGestureRecognizer) -> Bool {
        guard let list = Dropdown.list, list.content > list.frame.height + 0.5, let canvas else { return false }
        let point = pan.location(in: canvas), moved = pan.translation(in: canvas), velocity = pan.velocity(in: canvas)
        return abs(velocity.y) > abs(velocity.x) && list.frame.contains(CGPoint(x: point.x - moved.x, y: point.y - moved.y))
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === panGestureRecognizer else { return super.gestureRecognizerShouldBegin(gestureRecognizer) }
        guard claims(panGestureRecognizer), let list = Dropdown.list else { return false }
        frame = CGRect(origin: .zero, size: list.frame.size)
        contentSize = CGSize(width: list.frame.width, height: list.content)
        contentOffset.y = min(max(0, Dropdown.offset), list.content - list.frame.height)
        return super.gestureRecognizerShouldBegin(gestureRecognizer)
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard Dropdown.list != nil else { return }
        Dropdown.offset = contentOffset.y
        moved()
    }
}
#endif
extension Pen {
    struct TabRow {
        let size, gap: CGFloat
        let x: [CGFloat], width: [CGFloat]
        var end: CGFloat { (x.last ?? 0) + (width.last ?? 0) }
    }

    static let tabTitles = ["Top", "New", "Comments", "Communities"]

    /// The site's tab row: Communities gains a chevron when it opens a menu, and the theme picker sits at the far end.
    static func tabRow(width: CGFloat, zoom: Zoom, atlas: GlyphAtlas, menu: Bool) -> TabRow {
        let extra: CGFloat = (menu ? 18 : 0) + 44, isWide = zoom.isWide
        let size = isWide ? min(zoom.icon(width > 850 ? 14 : 13), (width - 430) / 18) : min(zoom.icon(13), (width - 48 - extra) / 16), advance = atlas.measureWidth(text: "0", role: .monoMedium, sizePt: size)
        let gap = isWide ? width > 850 ? 26 : 17 : min(26, (width - 26 - extra - 25 * advance) / 3)
        var x: CGFloat = isWide ? 25 : 13, xs: [CGFloat] = [], widths: [CGFloat] = []
        for (i, title) in tabTitles.enumerated() {
            let w = CGFloat(title.utf8.count) * advance + (menu && i == 3 ? 8 + 10 * size / 13 : 0)
            xs.append(x)
            widths.append(w)
            x += w + gap
        }
        return TabRow(size: size, gap: gap, x: xs, width: widths)
    }

    /// Drawn above the page, like the site's absolutely positioned panels.
    func dropdowns(width: CGFloat, tabs: CGFloat, height: CGFloat, zoom: Zoom, path: String) {
        var pen = self
        pen.layer = .overlay
        pen.menus(width: width, tabs: tabs, height: height, zoom: zoom, path: path)
    }

    private func menus(width: CGFloat, tabs: CGFloat, height: CGFloat, zoom: Zoom, path: String) {
        guard let open = Dropdown.open else { return }
        let followed = Dropdown.followed
        if open == .communities, followed.isEmpty { return }
        let below = tabs + (zoom.isWide ? 43 : 39), row = zoom.icon(44)
        hit("dropdown.outside", CGRect(x: 0, y: 0, width: width, height: height), z: -1, highlights: false)

        func frame(_ rect: CGRect) {
            fill(rect.offsetBy(dx: 3, dy: 3), Dropdown.shadow)
            fill(rect, Dropdown.edge)
            fill(rect.insetBy(dx: 1, dy: 1), Dropdown.panel)
            hit("dropdown.panel", rect, z: 9, highlights: false)
        }

        if open == .theme {
            let w: CGFloat = 155, rect = CGRect(x: min(width - 10, Dropdown.theme + 20) - w, y: below, width: w, height: 3 * row + 2)
            frame(rect)
            for (n, mode) in Appearance.allCases.enumerated() {
                let line = CGRect(x: rect.minX + 1, y: rect.minY + 1 + CGFloat(n) * row, width: w - 2, height: row), isCurrent = mode == Appearance.current
                let color = item(zoom, "dropdown.mode:\(mode.rawValue)", line, label: mode.title, isCurrent: isCurrent, fill: isCurrent ? Dropdown.current : nil)
                icon(mode.icon, zoom.icon(16), at: CGPoint(x: line.minX + 14 + zoom.icon(8), y: line.midY), color)
                text(mode.title, x: line.minX + 14 + zoom.icon(28), middle: line.midY, .monoMedium, zoom.icon(14), color)
            }
            return
        }

        let layout = Pen.tabRow(width: width, zoom: zoom, atlas: ctx.atlas, menu: true)
        let x = width > 510 ? layout.x[3] - 14 : 10, w = width > 510 ? 280 : width - 20
        let fixed = 3 * row + 4, content = CGFloat(followed.count) * row
        let list = min(content, max(0, min(520, max(280, height - 244)) - fixed))
        let rect = CGRect(x: x, y: below, width: w, height: fixed + list)
        frame(rect)
        let base = path.split(separator: "?").first.map(String.init) ?? path
        let sub = base.hasPrefix("/s/") ? String(base.dropFirst(3)) : nil

        var y = rect.minY + 1
        let inner = rect.width - 2
        destination(zoom, "dropdown.go:/", CGRect(x: rect.minX + 1, y: y, width: inner, height: row), image: "computer", title: "Macchina Zero", note: "Main feed",
                    role: .monoMedium, isCurrent: sub == nil && ["/", "/new", "/comments"].contains(path))
        y += row
        destination(zoom, "dropdown.go:/following", CGRect(x: rect.minX + 1, y: y, width: inner, height: row), image: "following", title: "Following", note: "All subscriptions",
                    role: .monoMedium, isCurrent: path == "/following")
        y += row
        fill(CGRect(x: rect.minX + 1, y: y, width: inner, height: list + 2), Dropdown.rule)
        let window = CGRect(x: rect.minX + 1, y: y + 1, width: inner, height: list)
        fill(window, Theme.night)
        if Dropdown.list == nil, let i = followed.firstIndex(where: { $0 == sub }) {
            Dropdown.offset = min(max(0, CGFloat(i) * row - (list - row) / 2), content - list)
        }
        Dropdown.list = (window, content)
        var pen = self
        pen.clip = clip.map { $0.intersection(window) } ?? window
        for (n, name) in followed.enumerated() {
            let line = CGRect(x: window.minX, y: window.minY + CGFloat(n) * row - Dropdown.offset, width: inner, height: row)
            guard line.maxY > window.minY, line.minY < window.maxY else { continue }
            pen.destination(zoom, "dropdown.go:/s/\(name)", line, image: "folder", title: Site.scope(name), note: nil, role: .mono, isCurrent: name == sub,
                            shade: name == sub ? Dropdown.current : nil)
        }
        if list < content {
            let bar = max(row, list * list / content), travel = list - bar, progress = min(max(0, Dropdown.offset / (content - list)), 1)
            fill(CGRect(x: window.maxX - 4, y: window.minY + travel * progress, width: 3, height: bar), Color(0x8078c4))
        }
        y += list + 2
        let line = CGRect(x: rect.minX + 1, y: y, width: inner, height: row)
        let color = item(zoom, "dropdown.go:/communities", line, label: "Browse all communities", isCurrent: path == "/communities")
        text("Browse all communities →", x: line.minX + 14, middle: line.midY, .monoMedium, zoom.icon(13), color == Theme.sun ? color : Dropdown.chevron)
    }

    private func item(_ zoom: Zoom, _ id: String, _ rect: CGRect, label: String, isCurrent: Bool, fill shade: Color? = nil) -> Color {
        if let shade { fill(rect, shade) }
        if pressed == id { fill(rect, Dropdown.hover) }
        hit(id, rect, role: .link, label: label, z: 10, highlights: false, isSelected: isCurrent)
        guard isCurrent else { return Dropdown.text }
        icon(.check, zoom.icon(16), at: CGPoint(x: rect.maxX - 14 - zoom.icon(6), y: rect.midY), Theme.sun)
        return Theme.sun
    }

    private func destination(_ zoom: Zoom, _ id: String, _ line: CGRect, image: String?, title: String, note: String?, role: FontRole, isCurrent: Bool, shade: Color? = nil) {
        let color = item(zoom, id, line, label: [title, note].compactMap(\.self).joined(separator: ", "), isCurrent: isCurrent, fill: shade)
        let size = zoom.icon(14), gap = zoom.icon(10), side = zoom.icon(22)
        var x = line.minX + 14
        if let image {
            self.image(image, side, at: CGPoint(x: x + side / 2, y: line.midY))
            x += side + gap
        }
        text(title, x: x, middle: line.midY, role, size, color)
        if let note { text(note, x: x + ctx.atlas.measureWidth(text: title, role: role, sizePt: size) + gap, middle: line.midY, .regular, zoom.icon(12), Dropdown.small) }
    }
}
