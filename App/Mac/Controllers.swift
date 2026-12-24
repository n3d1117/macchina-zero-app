#if os(macOS)
import AppKit

/// Gives AppKit's view controllers the life cycle the pages were written for.
class UIViewController: NSViewController {
    override func loadView() { view = PlainView() }

    var traitCollection: UITraitCollection { view.traitCollection }
    var navigationController: UINavigationController? { parent as? UINavigationController ?? (parent as? UIViewController)?.navigationController }
    /// Pages swap at once, so nothing is ever halfway.
    var transitionCoordinator: Any? { nil }
    var presentedViewController: NSViewController? { presentedViewControllers?.last }
    var additionalSafeAreaInsets: NSEdgeInsets {
        get { view.additionalSafeAreaInsets }
        set { view.additionalSafeAreaInsets = newValue }
    }

    func viewWillAppear(_ animated: Bool) {}
    func viewIsAppearing(_ animated: Bool) {}
    func viewDidAppear(_ animated: Bool) {}
    func viewWillDisappear(_ animated: Bool) {}
    func viewDidDisappear(_ animated: Bool) {}
    func viewWillLayoutSubviews() {}
    func viewDidLayoutSubviews() {}
    func didMove(toParent parent: UIViewController?) {}
    func accessibilityPerformEscape() -> Bool { false }

    override func viewWillAppear() {
        super.viewWillAppear()
        viewWillAppear(false)
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        view.layoutSubtreeIfNeeded()
        appear()
        viewDidAppear(false)
    }

    private var hasAppeared = false

    /// Runs before the first frame when a page swaps in, and with AppKit's own callback otherwise.
    fileprivate func appear() {
        guard !hasAppeared else { return }
        hasAppeared = true
        viewIsAppearing(false)
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        viewWillDisappear(false)
    }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        hasAppeared = false
        viewDidDisappear(false)
    }

    override func viewWillLayout() {
        super.viewWillLayout()
        viewWillLayoutSubviews()
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        viewDidLayoutSubviews()
    }

    override func cancelOperation(_ sender: Any?) { if !accessibilityPerformEscape() { nextResponder?.tryToPerform(#selector(cancelOperation), with: sender) } }

    func present(_ page: NSViewController, animated: Bool) {
        guard presentedViewController == nil, let window = view.window else { return }
        let room = window.contentLayoutRect.size
        page.preferredContentSize = CGSize(width: min(680, max(360, room.width - 40)), height: min(720, max(420, room.height - 40)))
        presentAsSheet(page)
    }

    func dismiss(animated: Bool) {
        if let sheet = presentedViewController { return sheet.presentingViewController?.dismiss(sheet) ?? () }
        // A page inside a sheet names the sheet's presenter too.
        if let presentingViewController, presentingViewController.presentedViewControllers?.contains(self) == true { return presentingViewController.dismiss(self) }
        (parent as? UIViewController)?.dismiss(animated: animated)
    }
}

/// A stack of pages that swap in place, with the Mac's two-finger swipe back.
class UINavigationController: UIViewController {
    private(set) var viewControllers: [UIViewController] = []
    var topViewController: UIViewController? { viewControllers.last }
    /// AppKit only tells the page that presented it.
    override var presentedViewController: NSViewController? { super.presentedViewController ?? topViewController?.presentedViewController }
    private var swiping: UIViewController?

    convenience init(rootViewController page: UIViewController) {
        self.init(nibName: nil, bundle: nil)
        setViewControllers([page], animated: false)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        show()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if swiping == nil, let page = topViewController?.view, page.frame != view.bounds { page.frame = view.bounds }
    }

    func setViewControllers(_ pages: [UIViewController], animated: Bool) {
        let gone = viewControllers.filter { !pages.contains($0) }
        for page in pages where page.parent !== self { addChild(page) }
        viewControllers = pages
        if let page = swiping, page !== pages.last {
            swiping = nil
            page.view.frame = view.bounds
        }
        if isViewLoaded { show() }
        for page in gone {
            page.removeFromParent()
            page.didMove(toParent: nil)
        }
    }

    private func show() {
        guard let page = topViewController else { return }
        let old = children.filter { $0 !== page && $0.isViewLoaded && $0.view.superview === view }, isIn = page.view.superview === view
        guard !isIn || !old.isEmpty else { return }
        page.view.frame = view.bounds
        if !isIn { view.addSubview(page.view, positioned: .below, relativeTo: nil) }
        for page in old { page.view.removeFromSuperview() }
        view.layoutSubtreeIfNeeded()
        if view.window != nil { page.appear() }
        shown()
    }

    /// Another page came to the front.
    func shown() {}

    func pushViewController(_ page: UIViewController, animated: Bool) { setViewControllers(viewControllers + [page], animated: animated) }
    func popViewController(animated: Bool) { if viewControllers.count > 1 { setViewControllers(viewControllers.dropLast(), animated: animated) } }
    func popToRootViewController(animated: Bool) { setViewControllers(Array(viewControllers.prefix(1)), animated: animated) }
    func popToViewController(_ page: UIViewController, animated: Bool) {
        if let n = viewControllers.firstIndex(of: page) { setViewControllers(Array(viewControllers[...n]), animated: animated) }
    }

    /// Follows two fingers to the page below, like Safari. Tells whether the gesture is taken.
    func swipeBack(_ event: NSEvent) -> Bool {
        guard viewControllers.count > 1, swiping == nil, NSEvent.isSwipeTrackingFromScrollEventsEnabled, let page = topViewController else { return false }
        let under = viewControllers[viewControllers.count - 2]
        swiping = page
        under.view.frame = view.bounds
        view.addSubview(under.view, positioned: .below, relativeTo: page.view)
        event.trackSwipeEvent(options: [.lockDirection, .clampGestureAmount], dampenAmountThresholdMin: 0, max: 1) { [weak self] amount, phase, isComplete, stop in
            MainActor.assumeIsolated {
                guard let self, self.swiping === page else { return stop.pointee = true }
                page.view.setFrameOrigin(CGPoint(x: (self.view.bounds.width * max(0, amount)).rounded(), y: 0))
                guard isComplete else { return }
                self.swiping = nil
                page.view.frame = self.view.bounds
                if amount >= 1 { self.popViewController(animated: false) } else { under.view.removeFromSuperview() }
            }
        }
        return true
    }
}
#endif
