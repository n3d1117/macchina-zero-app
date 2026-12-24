import UIKit
import ZeroKitCore
import ZeroKitIOS

/// The site's `dialog.panel`: a bordered paper panel with an offset shadow, over a dimmed page.
final class Dialog: NSObject, ZeroKitIOSPageController {
    struct Action {
        var title: String
        var price: Int?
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

    final class Scrim: UIView {
        fileprivate var owner: Dialog?
        override func accessibilityPerformEscape() -> Bool {
            owner?.close(nil)
            return true
        }
    }

    private static let backdrop = Color(0x17142b)
    private static let sizes: [UIContentSizeCategory] = [.extraSmall, .small, .medium, .large, .extraLarge, .extraExtraLarge, .extraExtraExtraLarge,
                                                         .accessibilityMedium, .accessibilityLarge, .accessibilityExtraLarge, .accessibilityExtraExtraLarge,
                                                         .accessibilityExtraExtraExtraLarge]
    private let scrim = Scrim()
    private let canvas = try! ZeroKitIOSCanvasView { name, size, _, scale in
        MainActor.assumeIsolated { Sprites.rasterize(name, size, scale) }
    }
    private var actions: [Action]
    private let choice: Choice?
    private var chosen: Int?
    private let picker = UIButton()
    private let paragraphs: [[Markdown.Span]]
    private let heading: String
    private let width: CGFloat
    private let label: String
    /// Tells whether the dialog stays up behind what the link opened.
    private var open: (URL) -> Bool = { _ in false }
    private var ink = Ink()
    private var buttons: [CGRect] = []
    private let zoom: Zoom
    /// With the choice that needs the most room.
    private var tallest: CGFloat = 0

    /// The first action cancels, like the site's autofocused Cancel.
    @discardableResult static func show(in view: UIView, title: String, paragraphs: [[Markdown.Span]], actions: [Action], choice: Choice? = nil, open: @escaping (URL) -> Bool = { _ in false }) -> Dialog {
        let room = view.bounds.inset(by: (view.window ?? view).safeAreaInsets).height - 32
        let smaller = Self.sizes.filter { $0 <= view.traitCollection.preferredContentSizeCategory }.reversed()
        var dialog = Dialog(title: title, paragraphs: paragraphs, actions: actions, choice: choice, zoom: Zoom(view.traitCollection), width: view.bounds.width)
        for size in smaller where dialog.tallest > room {
            dialog = Dialog(title: title, paragraphs: paragraphs, actions: actions, choice: choice, zoom: Zoom(UITraitCollection(preferredContentSizeCategory: size)), width: view.bounds.width)
        }
        dialog.open = open
        dialog.present(in: view)
        return dialog
    }

    private init(title: String, paragraphs: [[Markdown.Span]], actions: [Action], choice: Choice?, zoom: Zoom, width: CGFloat) {
        self.actions = actions
        self.choice = choice
        self.paragraphs = paragraphs
        self.width = min(zoom(410), width - 32)
        heading = title
        self.zoom = zoom
        label = ([title] + paragraphs.map { $0.map(\.text).joined() }).joined(separator: ". ")
        super.init()
        if let choice {
            self.actions[actions.count - 1].isEnabled = false
            picker.showsMenuAsPrimaryAction = true
            picker.preferredMenuElementOrder = .fixed
            // Only the menu is the system's. The canvas takes the taps and speaks for it.
            picker.isUserInteractionEnabled = false
            picker.isAccessibilityElement = false
            canvas.addSubview(picker)
            offer(choice)
            let last = actions.count - 1, titles = choice.options.indices.map(choice.title)
            self.actions[last].title = titles.max { Fonts.width($0, .monoMedium, 14) < Fonts.width($1, .monoMedium, 14) } ?? actions[last].title
            layout()
            tallest = canvas.bounds.height
            self.actions[last].title = actions[last].title
        }
        layout()
        tallest = max(tallest, canvas.bounds.height)
        canvas.controller = self
        canvas.rendersOnChangeOnly = true
    }

    private func offer(_ choice: Choice) {
        picker.menu = UIMenu(children: choice.options.enumerated().map { n, title in
            UIAction(title: title, state: n == chosen ? .on : .off) { [weak self] _ in self?.choose(n, choice) }
        })
    }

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
        let size = zoom(14), height = size * 1.35 + 20, widths = actions.indices.map { min(room, Self.control(actions, $0).width(zoom)) }
        var lines: [[Int]] = [[]], used: CGFloat = 0
        for (n, w) in widths.enumerated() {
            if !lines[lines.count - 1].isEmpty, used + 16 + w > room {
                lines.append([])
                used = 0
            }
            used += (lines[lines.count - 1].isEmpty ? 0 : 16) + w
            lines[lines.count - 1].append(n)
        }
        var y = flow.y
        buttons = []
        for line in lines {
            var x = width - 23 - line.map { widths[$0] }.reduce(0, +) - 16 * CGFloat(line.count - 1)
            for n in line {
                buttons.append(CGRect(x: x, y: y, width: widths[n], height: height))
                x += widths[n] + 16
            }
            y += height + 16
        }
        ink = flow.ink
        canvas.bounds.size = CGSize(width: width + 4, height: y - 16 + 23 + 4)
    }

    private func present(in view: UIView) {
        view.endEditing(true)
        scrim.owner = self
        scrim.frame = view.bounds
        scrim.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        scrim.backgroundColor = UIColor(red: CGFloat(Self.backdrop.x), green: CGFloat(Self.backdrop.y), blue: CGFloat(Self.backdrop.z), alpha: 0.5)
        scrim.accessibilityViewIsModal = true
        canvas.center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
        canvas.autoresizingMask = [.flexibleLeftMargin, .flexibleRightMargin, .flexibleTopMargin, .flexibleBottomMargin]
        scrim.addSubview(canvas)
        scrim.alpha = 0
        view.addSubview(scrim)
        UIView.animate(withDuration: 0.15) { self.scrim.alpha = 1 }
        Haptics.pick(view)
        UIAccessibility.post(notification: .screenChanged, argument: canvas)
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
        let theme: Theme = isLightMode ? .light : .dark, pen = Pen(ctx: ctx, theme: theme, pressed: pressedID)
        ctx.clearColor = theme.paper + (Self.backdrop - theme.paper) * 0.5
        let panel = CGRect(x: 0, y: 0, width: viewportPt.width - 4, height: viewportPt.height - 4)
        pen.fill(panel.offsetBy(dx: 4, dy: 4), theme.active)
        pen.fill(panel, theme.border)
        pen.fill(panel.insetBy(dx: 1, dy: 1), theme.paper)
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
        for (n, rect) in buttons.enumerated() { Self.control(actions, n).draw(pen, rect, zoom) }
    }

    private static func control(_ actions: [Action], _ n: Int) -> Control { Control(id: "action.\(n)", title: actions[n].title, price: actions[n].price, isQuiet: n == 0 && actions.count > 1, isEnabled: actions[n].isEnabled) }

    func handleTap(id: String, pointPt: CGPoint) {
        if let link = ink.links.first(where: { "link.\($0.id)" == id }) {
            if !open(link.url) { close(Action(title: link.label)) }
            return
        }
        if id == "dialog.choice" { return picker.performPrimaryAction() }
        guard id.hasPrefix("action."), let n = Int(id.dropFirst(7)), n < actions.count, actions[n].isEnabled else { return }
        close(actions[n])
    }
}
