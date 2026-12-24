#if os(macOS)
import AppKit
import MZCore
import WebKit
import ZeroKitCore
import ZeroKitMac

/// The button that closes a sheet, over its night bar.
private func closer(_ target: AnyObject, _ action: Selector) -> NSButton {
    let button = NSButton(image: NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close")!, target: target, action: action)
    button.bezelStyle = .circular
    button.keyEquivalent = "\u{1b}"
    button.appearance = NSAppearance(named: .darkAqua)
    button.frame = CGRect(x: 14, y: 8, width: 28, height: 28)
    return button
}

/// A form in a sheet, under a night bar with what is being written and the member's streetcred.
final class Sheet: UINavigationController, ZeroKitMacPageController {
    private static let height: CGFloat = 44
    let toast = Toast()
    private let bar = try! ZeroKitMacCanvasView { name, size, _, scale in
        MainActor.assumeIsolated { Sprites.rasterize(name, size, scale) }
    }
    private let heading: (text: String, scope: String)

    init(_ page: CanvasViewController, heading: (text: String, scope: String)) {
        self.heading = heading
        super.init(nibName: nil, bundle: nil)
        setViewControllers([page], animated: false)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        additionalSafeAreaInsets.top = Self.height
        bar.controller = self
        bar.rendersOnChangeOnly = true
        view.addSubview(bar)
        view.addSubview(closer(self, #selector(close)))
        view.addSubview(toast.canvas)
        NotificationCenter.default.addObserver(self, selector: #selector(close), name: Session.viewerChanged, object: nil)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        bar.frame = CGRect(x: 0, y: 0, width: view.bounds.width, height: Self.height)
        toast.layout(view.bounds)
    }

    func sessionChanged() {
        bar.requestRender()
        for case let page as CanvasViewController in viewControllers { page.canvas.requestRender() }
    }

    @objc func close() { if presentingViewController != nil { dismiss(animated: true) } }

    func step(dt: Float, viewportPt: CGSize, safeArea: NSEdgeInsets, now: CFTimeInterval) -> Bool { false }

    func buildScene(ctx: RenderContext, viewportPt: CGSize, safeArea: NSEdgeInsets, scale: Float, isLightMode: Bool, activeTouchPt: CGPoint?, pressedID: String?) {
        let pen = Pen(ctx: ctx, theme: .dark, pressed: pressedID), width = viewportPt.width, middle = Self.height / 2, size = Zoom(traitCollection).bar(14)
        ctx.clearColor = Theme.night
        let label = heading.scope.isEmpty ? heading.text : heading.text + " " + heading.scope
        let text = heading.scope.isEmpty ? heading.text : heading.text + " ", start = 56 + Fonts.width(text, .monoMedium, size)
        let scope = Fonts.fit(heading.scope, .monoBold, size, in: max(20, width - 130 - start)), end = start + Fonts.width(scope, .monoBold, size)
        pen.text(text, x: 56, middle: middle, .monoMedium, size, Color(0xfff8df))
        pen.text(scope, x: start, middle: middle, .monoBold, size, Theme.sun)
        pen.hit("heading", CGRect(x: 56, y: middle - 20, width: end - 56, height: 40), role: .heading, label: label, isInteractive: false)
        if case .member(let account) = Session.shared.state { pen.account(account, width: width - 6, tools: end + 12, y: middle - 19.5, opens: false) }
    }

    func handleTap(id: String, pointPt: CGPoint) {}
}

/// Puts the site's own page under a bar that closes it.
final class WebSheet: UIViewController {
    private let page: LoginViewController

    init(_ page: LoginViewController) {
        self.page = page
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        (view as? PlainView)?.backgroundColor = NSColor(Theme.night)
        addChild(page)
        view.addSubview(page.view)
        view.addSubview(closer(self, #selector(close)))
    }

    override func viewDidLayoutSubviews() { page.view.frame = CGRect(x: 0, y: 44, width: view.bounds.width, height: view.bounds.height - 44) }
    @objc private func close() { page.close() }
}
#endif
