import MZCore
#if os(macOS)
import AppKit
import ZeroKitMac
#else
import UIKit
import ZeroKitIOS
#endif
import ZeroKitCore

/// The room's panels that stay up while the site answers: who the member has silenced, and who someone is.
final class ChatPanel: NSObject, ZeroKitIOSPageController, UIScrollViewDelegate {
    enum Content {
        case silenced([String])
        case profile(name: String, since: String, bio: String)
    }

    private final class Scrim: ModalView {
        var owner: ChatPanel?
        override func accessibilityPerformEscape() -> Bool {
            owner?.close()
            return true
        }
        override func layoutSubviews() {
            super.layoutSubviews()
            owner?.layout()
        }
        #if os(macOS)
        override func confirm() { owner?.close() }
        #endif
    }

    private static let backdrop = Color(0x0d0923)
    private let scrim = Scrim()
    private let canvas = try! ZeroKitIOSCanvasView { name, size, _, scale in
        MainActor.assumeIsolated { Sprites.rasterize(name, size, scale) }
    }
    /// Never takes touches: its pan recognizer lives on the canvas.
    #if os(iOS)
    private let list = UIScrollView()
    #else
    private let list = InnerScroll(isHorizontal: false)
    #endif
    private(set) var content: Content
    /// Takes someone off the list, or opens a full profile.
    var choose: (String) -> Void = { _ in }

    /// Larger text would leave no room for names beside their buttons.
    private var zoom: Zoom { Zoom(text: min(1.35, Zoom(scrim.traitCollection).text)) }
    private var ink = Ink(), inner = Ink()
    private var pad: CGFloat { isProfile ? 20 : 16 }
    private var box = CGRect.zero, button = CGRect.zero, row: CGFloat = 0
    private var isProfile: Bool { if case .profile = content { true } else { false } }
    /// Whose profile it is.
    var name: String? { if case .profile(let name, _, _) = content { name } else { nil } }
    var isOpen: Bool { scrim.owner != nil }

    init(_ content: Content, in view: UIView) {
        self.content = content
        super.init()
        canvas.controller = self
        canvas.rendersOnChangeOnly = true
        canvas.onAccessibilityFocus = { [weak self] in self?.reveal($0) }
        list.showsVerticalScrollIndicator = false
        #if os(iOS)
        list.isUserInteractionEnabled = false
        list.contentInsetAdjustmentBehavior = .never
        list.scrollsToTop = false
        #endif
        list.delegate = self
        canvas.addSubview(list)
        #if os(iOS)
        canvas.addGestureRecognizer(list.panGestureRecognizer)
        #endif
        view.endEditing(true)
        scrim.owner = self
        scrim.frame = view.bounds
        scrim.autoresizingMask = .fills
        scrim.backgroundColor = UIColor(red: CGFloat(Self.backdrop.x), green: CGFloat(Self.backdrop.y), blue: CGFloat(Self.backdrop.z), alpha: 0.4)
        #if os(iOS)
        scrim.accessibilityViewIsModal = true
        #endif
        scrim.addSubview(canvas)
        scrim.alpha = 0
        view.addSubview(scrim)
        layout()
        UIView.animate(withDuration: 0.15) { self.scrim.alpha = 1 }
        Haptics.pick(view)
        UIAccessibility.post(notification: .screenChanged, argument: canvas)
        #if os(macOS)
        scrim.focus()
        #else
        scrim.registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { [weak self] (_: Scrim, _) in self?.layout() }
        #endif
    }

    func show(_ content: Content) {
        self.content = content
        layout()
    }

    func close() {
        guard scrim.owner != nil else { return }
        scrim.owner = nil
        UIView.animate(withDuration: 0.15, animations: { self.scrim.alpha = 0 }, completion: { _ in self.scrim.removeFromSuperview() })
        UIAccessibility.post(notification: .screenChanged, argument: nil)
    }

    // MARK: Layout

    private func layout() {
        let zoom = zoom, area = scrim.bounds.inset(by: scrim.topmost.safeAreaInsets).intersection(scrim.unfolded), width = (min(zoom(isProfile ? 380 : 460), area.width * 0.94)).rounded()
        let x = pad + 1, room = width - x * 2
        guard room > 0 else { return }
        var top = Flow(zoom), body = Flow(zoom), end: CGFloat = 0, high: CGFloat = 0
        switch content {
        case .silenced(let names):
            top.y = x + max(zoom.icon(24), zoom(19) * 1.35)
            if names.isEmpty {
                top.y += 36
                top.line([Markdown.Span(text: "You haven’t silenced anyone.")], x: x + 18, width: room - 36, role: .bold, size: 15, leading: 22.5)
                top.y += 6
                let help: [Markdown.Span] = [Markdown.Span(text: "Touch and hold a message and choose "), Markdown.Span(text: "Silence for Yourself", style: .bold), Markdown.Span(text: ".")]
                top.line(help, x: x + 18, width: room - 36, tone: .muted, size: 14, leading: 21)
                Self.center(&top.ink, in: width)
                top.y += 18
            } else {
                top.y += zoom(15)
                top.line([Markdown.Span(text: "Only you see this list. Silencing hides messages and mention alerts on all your devices.")], x: x, width: room, tone: .muted, size: 14, leading: 21)
                top.y += zoom(15)
            }
            row = max(42, zoom(13) * 1.5 + 18) + 16
            high = names.isEmpty ? 0 : max(64, CGFloat(names.count) * (row + 1) + 1)
            end = 18 + max(42, zoom(14) * 1.5 + 20) + x
        case .profile(let name, let since, let bio):
            let text = x + zoom.icon(48) + 12, wide = width - text - x - 36
            top.y = x + 1
            top.line([Markdown.Span(text: "@" + name)], x: text, width: wide, role: .monoBold, size: 17, leading: 17 * 1.35)
            top.line([Markdown.Span(text: since)], x: text, width: wide, tone: .muted, size: 13, leading: 22.5)
            top.y = max(top.y, x + zoom.icon(48))
            if bio.isEmpty {
                top.y += 12
            } else {
                top.y += zoom(15)
                for line in bio.replacing("\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false) { body.line(line.isEmpty ? [] : [Markdown.Span(text: String(line))], x: x, width: room, size: 15, leading: 22.5) }
                high = body.y
                end = zoom(15)
            }
            end += zoom(14) * 1.5 + x + 1
        }
        let limit = min(area.height * 0.9 - top.y - end, scrim.bounds.height * (isProfile ? 0.32 : 0.48)), shown = min(high, max(60, limit))
        (ink, inner) = (top.ink, body.ink)
        box = CGRect(x: x, y: top.y, width: room, height: shown)
        list.frame = box
        list.contentSize = CGSize(width: room, height: high)
        list.contentOffset.y = min(list.contentOffset.y, max(0, high - shown))
        list.isScrollEnabled = high > shown + 0.5
        let y = top.y + shown + end
        switch content {
        case .silenced:
            let size = CGSize(width: Fonts.width("Done", .monoMedium, zoom(14)) + 30, height: max(42, zoom(14) * 1.5 + 20))
            button = CGRect(x: width - x - size.width, y: y - x - size.height, width: size.width, height: size.height)
        case .profile:
            button = CGRect(x: x, y: y - x - 1 - zoom(14) * 1.5, width: Fonts.width("View full profile ↗\u{FE0E}", .semibold, zoom(14)), height: zoom(14) * 1.5)
        }
        canvas.resize(CGSize(width: width + 4, height: y.rounded(.up) + 4))
        canvas.center = CGPoint(x: area.midX + 2, y: area.midY + 2)
        canvas.requestRender()
    }

    private static func center(_ ink: inout Ink, in width: CGFloat) {
        for (_, line) in Dictionary(grouping: ink.texts.indices, by: { ink.texts[$0].baseline }) {
            let edges = line.map { (ink.texts[$0].x, ink.texts[$0].x + Fonts.width(ink.texts[$0].string, ink.texts[$0].role, ink.texts[$0].size)) }
            let shift = (width - (edges.map(\.0).min() ?? 0) - (edges.map(\.1).max() ?? 0)) / 2
            for n in line { ink.texts[n].x += shift }
        }
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) { canvas.requestRender() }

    /// Brings what VoiceOver moved to into the list's window.
    private func reveal(_ rect: CGRect) {
        guard list.isScrollEnabled, rect.midX > box.minX, rect.minY < box.minY || rect.maxY > box.maxY, rect != button, rect.height < box.height else { return }
        let y = list.contentOffset.y + (rect.minY < box.minY ? rect.minY - box.minY : rect.maxY - box.maxY)
        guard y >= -1, y <= list.contentSize.height - box.height + 1 else { return }
        list.contentOffset.y = y
        canvas.renderNow()
        UIAccessibility.post(notification: .layoutChanged, argument: nil)
    }

    // MARK: Drawing

    func step(dt: Float, viewportPt: CGSize, safeArea: UIEdgeInsets, now: CFTimeInterval) -> Bool { false }

    func buildScene(ctx: RenderContext, viewportPt: CGSize, safeArea: UIEdgeInsets, scale: Float, isLightMode: Bool, activeTouchPt: CGPoint?, pressedID: String?) {
        let chat: ChatTheme = isLightMode ? .light : .dark, theme = chat.dialog
        var pen = Pen(ctx: ctx, theme: theme, pressed: pressedID)
        ctx.clearColor = theme.paper + (Self.backdrop - theme.paper) * 0.4
        let panel = CGRect(x: 0, y: 0, width: viewportPt.width - 4, height: viewportPt.height - 4), x = pad + 1
        if isProfile {
            pen.fill(panel.offsetBy(dx: 4, dy: 4), theme.active)
        } else {
            pen.alpha = 1 / 3
            pen.fill(panel.offsetBy(dx: 4, dy: 4), Color(0x111020))
            pen.alpha = 1
        }
        pen.fill(panel, theme.border)
        pen.fill(panel.insetBy(dx: 1, dy: 1), theme.paper)
        switch content {
        case .silenced(let names): draw(names, pen, chat, x: x)
        case .profile(let name, let since, let bio):
            if let avatar = ChatScreen.avatars[name] { pen.image(avatar, zoom.icon(48), at: CGPoint(x: x + zoom.icon(24), y: x + zoom.icon(24))) }
            pen.ink(ink, dy: 0)
            pen.hit("name", CGRect(x: x, y: x, width: panel.width - x * 2 - 36, height: zoom.icon(48)), role: .staticText, label: "@\(name). \(since)", isInteractive: false)
            pen.text("×", x: panel.width - x + 8 - 18 - Fonts.width("×", .regular, 24) / 2, middle: x + 10, .regular, 24, chat.hint)
            pen.hit("close", CGRect(x: panel.width - x - 32, y: x - 12, width: 44, height: 44), label: "Close profile", z: 1, radius: 0)
            if !bio.isEmpty {
                pen.clip = box
                pen.ink(inner, dy: box.minY - list.contentOffset.y)
                pen.hit("bio", box, role: .staticText, label: bio, isInteractive: false)
                pen.clip = nil
            }
            pen.text("View full profile ↗\u{FE0E}", x: button.minX, middle: button.midY, .semibold, zoom(14), theme.active)
            pen.hit("open", button.insetBy(dx: -6, dy: -8), role: .link, label: "View full profile", z: 1, radius: 4)
        }
    }

    private func draw(_ names: [String], _ base: Pen, _ chat: ChatTheme, x: CGFloat) {
        var pen = base
        let theme = pen.theme, side = zoom.icon(24), line = max(side, zoom(19) * 1.35), middle = x + line / 2, size = zoom(19)
        pen.ctx.drawSymbol("chat.silenced", centerXPt: Float(x + side / 2), centerYPt: Float(middle), pointSize: side, color: theme.active)
        pen.text("Silenced Users", x: x + side + 10, middle: middle, .bold, size, chat.text)
        let after = x + side + 10 + Fonts.width("Silenced Users", .bold, size) + 10
        if !names.isEmpty {
            let count = String(names.count), wide = Fonts.width(count, .monoBold, zoom(13)) + 14, badge = CGRect(x: after, y: middle - zoom(9.75) - 3, width: wide, height: zoom(19.5) + 6)
            pen.fill(badge, chat.react)
            pen.text(count, x: badge.minX + 7, middle: middle, .monoBold, zoom(13), theme.active)
        }
        pen.hit("title", CGRect(x: x, y: x, width: box.width, height: line), role: .heading, label: "Silenced Users" + (names.isEmpty ? "" : ", \(names.count)"), isInteractive: false)
        if names.isEmpty { pen.fill(CGRect(x: x, y: x + line + 18, width: box.width, height: box.minY - x - line - 18), chat.slate) }
        pen.ink(ink, dy: 0)
        pen.hit("about", CGRect(x: x, y: x + line, width: box.width, height: box.minY - x - line), role: .staticText, label: ink.plain, isInteractive: false)
        if !names.isEmpty {
            pen.clip = box
            let action = zoom(13), wide = Fonts.width("Unsilence", .monoMedium, action) + 18, offset = list.contentOffset.y
            for (n, name) in names.enumerated() {
                let top = box.minY + 1 + CGFloat(n) * (row + 1) - offset
                guard top + row > box.minY - pen.margin, top < box.maxY + pen.margin else { continue }
                if n > 0 { pen.fill(CGRect(x: x, y: top - 1, width: box.width, height: 1), chat.rule) }
                let middle = top + row / 2, side = zoom.icon(32), button = CGRect(x: box.maxX - 3 - wide, y: top + 8, width: wide, height: row - 16)
                if let avatar = ChatScreen.avatars[name] { pen.image(avatar, side, at: CGPoint(x: x + 3 + side / 2, y: middle)) }
                let start = x + 3 + side + 8, size = zoom(14) * min(1, (button.minX - 8 - start) / Fonts.width("@" + name, .monoBold, zoom(14)))
                pen.text("@" + name, x: start, middle: middle, .monoBold, size, chat.text)
                pen.fill(button, theme.border)
                pen.fill(button.insetBy(dx: 1, dy: 1), theme.paper)
                pen.text("Unsilence", x: button.minX + 9, middle: middle, .monoMedium, action, theme.active)
                pen.hit("name." + name, button, label: "Unsilence @\(name)", z: 1, radius: 0)
            }
            for y in [box.minY, box.maxY - 1] { pen.fill(CGRect(x: x, y: y, width: box.width, height: 1), chat.rule) }
            pen.clip = nil
        }
        Control(id: "close", title: "Done").draw(pen, button, zoom)
    }

    func handleTap(id: String, pointPt: CGPoint) {
        switch id {
        case "close": close()
        case "open":
            guard let name else { return }
            close()
            choose(name)
        case _ where id.hasPrefix("name."): choose(String(id.dropFirst(5)))
        default: break
        }
    }
}
