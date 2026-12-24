#if os(macOS)
import AppKit
import ZeroKitMac
#else
import UIKit
import ZeroKitIOS
#endif
import ZeroKitCore

/// The site's `dialog.panel`: a bordered paper panel with an offset shadow, over a dimmed page.
final class Dialog: NSObject, ZeroKitIOSPageController {
    struct Action {
        var title: String
        var price: Int?
        var isDanger = false
        var isEnabled = true
        var run: () -> Void = {}
    }

    /// A question to answer before the last action, which then says what it does.
    struct Choice {
        let label, placeholder: String
        let options: [String]
        let title: (Int) -> String
        let run: (Int) -> Void
    }

    final class Scrim: ModalView {
        fileprivate var owner: Dialog?
        override func accessibilityPerformEscape() -> Bool {
            owner?.close(nil)
            return true
        }
        override func layoutSubviews() {
            super.layoutSubviews()
            owner?.fit()
        }
        #if os(macOS)
        override func confirm() { owner?.confirm() }
        #endif
    }

    private static let backdrop = Color(0x17142b)
    /// How the room's own dialogs look: its paper, a faint shadow and a Cancel like any other button.
    private let isChat: Bool
    /// What is about to go, below the question.
    private let quote: [String]
    private var quoted = CGRect.zero
    #if os(iOS)
    private static let sizes: [UIContentSizeCategory] = [.extraSmall, .small, .medium, .large, .extraLarge, .extraExtraLarge, .extraExtraExtraLarge,
                                                         .accessibilityMedium, .accessibilityLarge, .accessibilityExtraLarge, .accessibilityExtraExtraLarge,
                                                         .accessibilityExtraExtraExtraLarge]
    private let picker = UIButton()
    #else
    private let picker = PlainView()
    #endif
    private let scrim = Scrim()
    private let canvas = try! ZeroKitIOSCanvasView { name, size, _, scale in
        MainActor.assumeIsolated { Sprites.rasterize(name, size, scale) }
    }
    private var actions: [Action]
    private let choice: Choice?
    private var chosen: Int?
    private let paragraphs: [[Markdown.Span]]
    private let heading: String
    private var width: CGFloat = 0
    private let label: String
    /// Tells whether the dialog stays up behind what the link opened.
    private var open: (URL) -> Bool = { _ in false }
    private var ink = Ink()
    private var buttons: [CGRect] = []
    private var zoom = Zoom(text: 1)
    /// With the choice that needs the most room.
    private var tallest: CGFloat = 0
    private var fitted: (room: CGRect, height: CGFloat)?

    /// The first action cancels, like the site's autofocused Cancel.
    @discardableResult static func show(in view: UIView, title: String, quote: String = "", paragraphs: [[Markdown.Span]], actions: [Action], choice: Choice? = nil, isChat: Bool = false, open: @escaping (URL) -> Bool = { _ in false }) -> Dialog {
        let dialog = Dialog(title: title, quote: quote, isChat: isChat, paragraphs: paragraphs, actions: actions, choice: choice)
        dialog.open = open
        dialog.present(in: view)
        return dialog
    }

    private init(title: String, quote: String, isChat: Bool, paragraphs: [[Markdown.Span]], actions: [Action], choice: Choice?) {
        self.actions = actions
        self.choice = choice
        self.paragraphs = paragraphs
        self.isChat = isChat
        self.quote = quote.isEmpty ? [] : Self.excerpt(quote).split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        heading = title
        label = ([title] + (quote.isEmpty ? [] : [quote]) + paragraphs.map { $0.map(\.text).joined() }).joined(separator: ". ")
        super.init()
        if let choice {
            self.actions[actions.count - 1].isEnabled = false
            #if os(iOS)
            picker.showsMenuAsPrimaryAction = true
            picker.preferredMenuElementOrder = .fixed
            // Only the menu is the system's. The canvas takes the taps and speaks for it.
            picker.isAccessibilityElement = false
            #endif
            picker.isUserInteractionEnabled = false
            canvas.addSubview(picker)
            offer(choice)
        }
        canvas.controller = self
        canvas.rendersOnChangeOnly = true
    }

    /// Sizes the panel for the part of the window it can use, with smaller text if it would not fit.
    private func fit() {
        let room = scrim.unfolded, height = room.intersection(scrim.bounds.inset(by: scrim.topmost.safeAreaInsets)).height - 32
        guard room.width > 0, fitted?.room != room || fitted?.height != height else { return }
        fitted = (room, height)
        measure(Zoom(scrim.traitCollection), in: room.width)
        #if os(iOS)
        for size in Self.sizes.filter({ $0 < scrim.traitCollection.preferredContentSizeCategory }).reversed() where tallest > height {
            measure(Zoom(UITraitCollection(preferredContentSizeCategory: size)), in: room.width)
        }
        #else
        while tallest > height, zoom.text > 0.8 { measure(Zoom(text: zoom.text - 0.1), in: room.width) }
        #endif
        canvas.center = CGPoint(x: room.midX, y: room.midY)
        canvas.requestRender()
    }

    private func measure(_ zoom: Zoom, in room: CGFloat) {
        self.zoom = zoom
        width = isChat ? min(zoom(460), room * 0.94) : min(zoom(410), room - 32)
        tallest = 0
        if let choice {
            let last = actions.count - 1, title = actions[last].title
            actions[last].title = choice.options.indices.map(choice.title).max { Fonts.width($0, .monoMedium, 14) < Fonts.width($1, .monoMedium, 14) } ?? title
            layout()
            tallest = canvas.bounds.height
            actions[last].title = title
        }
        layout()
        tallest = max(tallest, canvas.bounds.height)
    }

    /// As much of a message as leaves room for the buttons.
    private static func excerpt(_ text: String) -> String {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false), start = lines.prefix(5).joined(separator: "\n").prefix(240)
        return start.count < text.count ? start + "…" : text
    }

    private func offer(_ choice: Choice) {
        #if os(iOS)
        picker.menu = UIMenu(children: choice.options.enumerated().map { n, title in
            UIAction(title: title, state: n == chosen ? .on : .off) { [weak self] _ in self?.choose(n, choice) }
        })
        #endif
    }

    #if os(macOS)
    private func pick(_ choice: Choice) {
        let menu = NSMenu()
        for (n, title) in choice.options.enumerated() { menu.addItem(ActionItem(title, isOn: n == chosen) { [weak self] in self?.choose(n, choice) }) }
        menu.minimumWidth = picker.frame.width
        menu.popUp(positioning: chosen.map { menu.items[$0] }, at: CGPoint(x: picker.frame.minX, y: picker.frame.minY), in: canvas)
    }

    /// Return presses the last button, which says what the dialog does. One that can't be undone wants a click.
    private func confirm() { if let last = actions.last, last.isEnabled, !last.isDanger { close(last) } }
    #endif

    private func choose(_ n: Int, _ choice: Choice) {
        chosen = n
        (actions[actions.count - 1].title, actions[actions.count - 1].isEnabled) = (choice.title(n), true)
        offer(choice)
        let center = canvas.center
        layout()
        canvas.center = center
        canvas.renderNow()
    }

    private func layout() {
        let x: CGFloat = 23, room = width - 46
        var flow = Flow(zoom)
        flow.y = 23
        flow.line([Markdown.Span(text: heading)], x: x, width: room, role: .bold, size: 19, leading: 19 * 1.35)
        if !quote.isEmpty {
            flow.y += zoom(15)
            quoted = CGRect(x: x, y: flow.y, width: room, height: 0)
            flow.y += 8
            for text in quote { flow.line(text.isEmpty ? [] : [Markdown.Span(text: text)], x: x + 15, width: room - 27, size: 15, leading: 15 * 1.5) }
            flow.y += 8
            quoted.size.height = flow.y - quoted.minY
        }
        for spans in paragraphs {
            flow.y += zoom(15)
            flow.line(spans, x: x, width: room, size: 15, leading: 15 * 1.5)
        }
        if let choice {
            flow.y += zoom(15)
            flow.line([Markdown.Span(text: choice.label)], x: x, width: room, size: 15, leading: 15 * 1.5)
            flow.y += 5
            picker.frame = CGRect(x: x, y: flow.y, width: room, height: zoom(16) * 1.45 + 20)
            flow.y = picker.frame.maxY
        }
        flow.y += zoom(15)
        let height = isChat ? max(42, zoom(13) * 1.5 + 16) : zoom(14) * 1.35 + 20, gap: CGFloat = isChat ? 12 : 16, widths = actions.indices.map { min(room, control(actions, $0).width(buttonZoom)) }
        var lines: [[Int]] = [[]], used: CGFloat = 0
        for (n, w) in widths.enumerated() {
            if !lines[lines.count - 1].isEmpty, used + gap + w > room {
                lines.append([])
                used = 0
            }
            used += (lines[lines.count - 1].isEmpty ? 0 : gap) + w
            lines[lines.count - 1].append(n)
        }
        var y = flow.y
        buttons = []
        for line in lines {
            var x = width - 23 - line.map { widths[$0] }.reduce(0, +) - gap * CGFloat(line.count - 1)
            for n in line {
                buttons.append(CGRect(x: x, y: y, width: widths[n], height: height))
                x += widths[n] + gap
            }
            y += height + gap
        }
        ink = flow.ink
        canvas.resize(CGSize(width: width + 4, height: y - gap + 23 + 4))
    }

    private func present(in view: UIView) {
        view.endEditing(true)
        scrim.owner = self
        scrim.frame = view.bounds
        scrim.autoresizingMask = .fills
        scrim.backgroundColor = UIColor(red: CGFloat(Self.backdrop.x), green: CGFloat(Self.backdrop.y), blue: CGFloat(Self.backdrop.z), alpha: isChat ? 0.4 : 0.5)
        #if os(iOS)
        scrim.accessibilityViewIsModal = true
        #endif
        scrim.addSubview(canvas)
        scrim.alpha = 0
        view.addSubview(scrim)
        #if os(macOS)
        scrim.focus()
        #endif
        fit()
        UIView.animate(withDuration: 0.15) { self.scrim.alpha = 1 }
        Haptics.pick(view)
        UIAccessibility.post(notification: .screenChanged, argument: canvas)
    }

    /// Takes the question away unanswered, once it no longer applies.
    func dismiss() {
        for n in actions.indices { actions[n].run = {} }
        close(nil)
    }

    private func close(_ action: Action?) {
        guard scrim.owner != nil else { return }
        scrim.owner = nil
        UIView.animate(withDuration: 0.15, animations: { self.scrim.alpha = 0 }, completion: { _ in self.scrim.removeFromSuperview() })
        UIAccessibility.post(notification: .screenChanged, argument: nil)
        if let action, let choice, let chosen, action.title == actions.last?.title { return choice.run(chosen) }
        (action ?? actions.first)?.run()
    }

    func step(dt: Float, viewportPt: CGSize, safeArea: UIEdgeInsets, now: CFTimeInterval) -> Bool { false }

    func buildScene(ctx: RenderContext, viewportPt: CGSize, safeArea: UIEdgeInsets, scale: Float, isLightMode: Bool, activeTouchPt: CGPoint?, pressedID: String?) {
        let theme: Theme = isChat ? (isLightMode ? ChatTheme.light : .dark).dialog : isLightMode ? .light : .dark, pen = Pen(ctx: ctx, theme: theme, pressed: pressedID)
        ctx.clearColor = theme.paper + (Self.backdrop - theme.paper) * (isChat ? 0.4 : 0.5)
        let panel = CGRect(x: 0, y: 0, width: viewportPt.width - 4, height: viewportPt.height - 4)
        if isChat {
            var shade = pen
            shade.alpha = 1 / 3
            shade.fill(panel.offsetBy(dx: 4, dy: 4), Color(0x111020))
        } else {
            pen.fill(panel.offsetBy(dx: 4, dy: 4), theme.active)
        }
        pen.fill(panel, theme.border)
        pen.fill(panel.insetBy(dx: 1, dy: 1), theme.paper)
        if !quote.isEmpty {
            pen.fill(quoted, isLightMode ? ChatTheme.light.slate : ChatTheme.dark.slate)
            pen.fill(CGRect(x: quoted.minX, y: quoted.minY, width: 3, height: quoted.height), theme.border)
        }
        pen.ink(ink, dy: 0)
        pen.hit("dialog", panel, role: .staticText, label: label, isInteractive: false)
        for link in ink.links { pen.hit("link.\(link.id)", link.rect, role: .link, label: link.label, z: 1, radius: 4) }
        if let choice {
            let box = picker.frame, size = zoom(16), value = chosen.map { choice.options[$0] } ?? choice.placeholder
            pen.fill(box, theme.border)
            pen.fill(box.insetBy(dx: 1, dy: 1), theme.paper)
            pen.text(Fonts.fit(value, .regular, size, in: box.width - 36 - size), x: box.minX + 12, middle: box.midY, .regular, size, theme.ink)
            pen.icon(.chevron, size, at: CGPoint(x: box.maxX - 12 - size / 2, y: box.midY), theme.muted)
            pen.hit("dialog.choice", box, role: .popUpButton, label: choice.label, value: value, z: 1, radius: 0)
        }
        for (n, rect) in buttons.enumerated() { control(actions, n).draw(pen, rect, buttonZoom) }
    }

    private var buttonZoom: Zoom { isChat ? Zoom(text: zoom.text * 13 / 14) : zoom }

    private func control(_ actions: [Action], _ n: Int) -> Control {
        let isFirst = n == 0 && actions.count > 1
        return Control(id: "action.\(n)", title: actions[n].title, price: actions[n].price, isSecondary: isFirst && isChat, isQuiet: isFirst && !isChat,
                       isDanger: actions[n].isDanger, isEnabled: actions[n].isEnabled, padding: isChat ? 10 : 15, coinGap: isChat ? 8 : 4)
    }

    func handleTap(id: String, pointPt: CGPoint) {
        if let link = ink.links.first(where: { "link.\($0.id)" == id }) {
            if !open(link.url) { close(Action(title: link.label)) }
            return
        }
        #if os(iOS)
        if id == "dialog.choice" { return picker.performPrimaryAction() }
        #else
        if id == "dialog.choice", let choice { return pick(choice) }
        #endif
        guard id.hasPrefix("action."), let n = Int(id.dropFirst(7)), n < actions.count, actions[n].isEnabled else { return }
        close(actions[n])
    }
}
