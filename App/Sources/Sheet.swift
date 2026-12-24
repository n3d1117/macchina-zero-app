#if os(iOS)
import UIKit
import ZeroKitIOS
import ZeroKitCore

/// A form in a sheet, under a night bar with the system's close button, what is being written and the member's streetcred.
final class Sheet: UINavigationController, ZeroKitIOSPageController {
    let toast = Toast()
    private let bar = try! ZeroKitIOSCanvasView { name, size, _, scale in
        MainActor.assumeIsolated { Sprites.rasterize(name, size, scale) }
    }
    private let heading: (text: String, scope: String)
    /// How much of the sheet the keyboard covers.
    var covered: CGFloat = 0 { didSet { placeToast() } }

    init(_ page: CanvasViewController, heading: (text: String, scope: String)) {
        self.heading = heading
        super.init(nibName: nil, bundle: nil)
        setViewControllers([page], animated: false)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        let clear = UINavigationBarAppearance()
        clear.configureWithTransparentBackground()
        navigationBar.standardAppearance = clear
        navigationBar.scrollEdgeAppearance = clear
        navigationBar.overrideUserInterfaceStyle = .dark
        bar.controller = self
        bar.rendersOnChangeOnly = true
        view.addSubview(bar)
        view.addSubview(toast.canvas)
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (self: Sheet, _) in self.bar.requestRender() }
        NotificationCenter.default.addObserver(self, selector: #selector(close), name: Session.viewerChanged, object: nil)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        view.bringSubviewToFront(bar)
        view.bringSubviewToFront(navigationBar)
        view.bringSubviewToFront(toast.canvas)
        let frame = CGRect(x: 0, y: 0, width: view.bounds.width, height: middle * 2)
        fit()
        if bar.frame != frame {
            bar.frame = frame
            bar.requestRender()
        }
        placeToast()
    }

    override func setViewControllers(_ viewControllers: [UIViewController], animated: Bool) {
        for case let page as CanvasViewController in viewControllers {
            page.navigationItem.titleView = UIView()
            page.navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in self?.close() })
            page.scrollView.topEdgeEffect.isHidden = true
        }
        super.setViewControllers(viewControllers, animated: animated)
        if isViewLoaded { fit() }
    }

    /// The close button sits at the top of the system's bar.
    private var middle: CGFloat { navigationBar.frame.minY + 22 }

    private func fit() {
        let missing = middle * 2 - navigationBar.frame.maxY
        for page in viewControllers where page.additionalSafeAreaInsets.top != missing { page.additionalSafeAreaInsets.top = missing }
    }

    func sessionChanged() {
        bar.requestRender()
        for case let page as CanvasViewController in viewControllers { page.canvas.requestRender() }
    }

    @objc func close() { presentingViewController?.dismiss(animated: true) }

    private func placeToast() {
        toast.layout(view.bounds.inset(by: UIEdgeInsets(top: 0, left: 0, bottom: max(covered, view.safeAreaInsets.bottom), right: 0)))
    }

    func step(dt: Float, viewportPt: CGSize, safeArea: UIEdgeInsets, now: CFTimeInterval) -> Bool { false }

    func buildScene(ctx: RenderContext, viewportPt: CGSize, safeArea: UIEdgeInsets, scale: Float, isLightMode: Bool, activeTouchPt: CGPoint?, pressedID: String?) {
        let pen = Pen(ctx: ctx, theme: .dark, pressed: pressedID), width = viewportPt.width, middle = middle, size = Zoom(traitCollection).bar(14)
        ctx.clearColor = Theme.night
        let label = heading.scope.isEmpty ? heading.text : heading.text + " " + heading.scope
        // Large type leaves room for the community alone.
        let isShort = !heading.scope.isEmpty && 72 + Fonts.width(label, .monoBold, size) > width - 130
        let text = heading.scope.isEmpty ? Fonts.fit(heading.text, .monoMedium, size, in: width - 202) : isShort ? "" : heading.text + " ", start = 72 + Fonts.width(text, .monoMedium, size)
        let scope = Fonts.fit(heading.scope, .monoBold, size, in: max(20, width - 130 - start)), end = start + Fonts.width(scope, .monoBold, size)
        pen.text(text, x: 72, middle: middle, .monoMedium, size, Color(0xfff8df))
        pen.text(scope, x: start, middle: middle, .monoBold, size, Theme.sun)
        pen.hit("heading", CGRect(x: 72, y: middle - 20, width: end - 72, height: 40), role: .heading, label: label, isInteractive: false)
        if case .member(let account) = Session.shared.state { pen.account(account, width: width - 6, tools: end + 12, y: middle - 19.5, opens: false) }
    }

    func handleTap(id: String, pointPt: CGPoint) {}
}
#endif
