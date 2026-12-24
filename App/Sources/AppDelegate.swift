import MZCore
#if os(macOS)
import AppKit
#else
import SafariServices
import UIKit

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {}

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        let window = Window(windowScene: scene)
        Appearance.apply(window)
        window.rootViewController = Shell(Navigation(rootViewController: HomeViewController()))
        window.makeKeyAndVisible()
        self.window = window
    }
}

final class Window: UIWindow {
    private(set) var touchedAt: CGPoint?

    override func sendEvent(_ event: UIEvent) {
        if let touch = event.allTouches?.first(where: { $0.phase == .began }) {
            Session.shared.touch()
            touchedAt = touch.location(in: self)
        }
        super.sendEvent(event)
    }

    /// Swipes from the left edge belong to the system back gesture.
    var touchedAtEdge: Bool { (touchedAt?.x ?? .infinity) < 24 }
}

extension Navigation: UIGestureRecognizerDelegate, UINavigationControllerDelegate {}
#endif

final class Navigation: UINavigationController {
    private(set) lazy var masthead = Masthead(self)
    let toast = Toast()
    private var watching: Task<Void, Never>?

    override func viewDidLoad() {
        super.viewDidLoad()
        #if os(iOS)
        setNavigationBarHidden(true, animated: false)
        interactivePopGestureRecognizer?.delegate = self
        interactiveContentPopGestureRecognizer?.delegate = self
        delegate = self
        let isReading = { [weak self] in !(self?.presentedViewController is SFSafariViewController) && UIApplication.shared.applicationState != .background }
        #else
        let isReading = { [weak self] in !(self?.presentedViewController is WebSheet) && UIApplication.shared.applicationState == .active }
        #endif
        view.addSubview(toast.canvas)
        Session.shared.start(isReading: isReading) { [weak self] in
            guard let self else { return }
            masthead.canvas.requestRender()
            (presentedViewController as? Sheet)?.sessionChanged()
            for case let page as CanvasViewController in viewControllers {
                (page as? CommunitiesViewController)?.sessionChanged()
                page.canvas.requestRender()
            }
        }
        watchChat()
        NotificationCenter.default.addObserver(self, selector: #selector(returned), name: UIApplication.willEnterForegroundNotification, object: nil)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        view.bringSubviewToFront(toast.canvas)
        toast.layout(view.bounds.inset(by: UIEdgeInsets(top: 0, left: 0, bottom: max(view.safeAreaInsets.bottom, (topViewController as? CanvasViewController)?.covered ?? 0), right: 0)))
    }

    /// Asks whether anyone is talking on Home while its icon is on screen, as often as the site.
    private func watchChat() {
        watching?.cancel()
        watching = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            while !Task.isCancelled {
                if let self, showsChat, let isActive = try? await MZClient().isChatActive(), isActive != ChatPulse.isActive {
                    ChatPulse.isActive = isActive
                    for case let page as CanvasViewController in viewControllers { page.canvas.requestRender() }
                }
                try? await Task.sleep(for: .seconds(15))
            }
        }
    }

    private var showsChat: Bool {
        guard UIApplication.shared.applicationState == .active, presentedViewController == nil, let page = topViewController as? CanvasViewController, !(page is ChatViewController) else { return false }
        return page.page?.toolbar.community == nil && page.scrollView.contentOffset.y < 40
    }

    @objc private func returned() {
        watchChat()
        masthead.returned()
        Session.shared.opened()
    }

    #if os(macOS)
    override func shown() {
        masthead.canvas.requestRender()
        Session.shared.opened()
        view.window?.title = topViewController?.title ?? "Macchina Zero"
        guard let page = topViewController as? CanvasViewController, view.window?.firstResponder is NSText == false else { return }
        view.window?.makeFirstResponder(page.scrollView.space)
    }
    #else
    func navigationController(_ navigationController: UINavigationController, willShow viewController: UIViewController, animated: Bool) { masthead.canvas.requestRender() }

    func navigationController(_ navigationController: UINavigationController, didShow viewController: UIViewController, animated: Bool) { Session.shared.opened() }

    override var childForStatusBarStyle: UIViewController? { topViewController }

    // MARK: Keyboard

    override var keyCommands: [UIKeyCommand]? {
        guard presentedViewController == nil, topViewController is CanvasViewController,
              !(stage.subviews + (view.window?.subviews ?? [])).contains(where: \.accessibilityViewIsModal) else { return nil }
        func command(_ title: String, _ key: String, _ action: Selector) -> UIKeyCommand { UIKeyCommand(title: title, action: action, input: key, modifierFlags: .command) }
        return [command("Search", "f", #selector(pressedSearch)), command("New Story", "n", #selector(pressedSubmit)), command("Reload", "r", #selector(pressedReload)),
                command("Back", "[", #selector(pressedBack))]
            + Pen.tabTitles.enumerated().map { command($1, String($0 + 1), #selector(pressedTab)) }
    }

    private var top: CanvasViewController? { topViewController as? CanvasViewController }

    @objc private func pressedSearch() { top?.handleTap(id: "search", pointPt: .zero) }
    @objc private func pressedSubmit() { top?.handleTap(id: "submit", pointPt: .zero) }
    @objc private func pressedReload() { _ = top?.accessibilityPerformMagicTap() }
    @objc private func pressedBack() { if viewControllers.count > 1, transitionCoordinator == nil { popViewController(animated: true) } }
    @objc private func pressedTab(_ command: UIKeyCommand) { if let n = command.input.flatMap(Int.init) { top?.handleTap(id: "nav.\(n - 1)", pointPt: .zero) } }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard viewControllers.count > 1, transitionCoordinator == nil else { return false }
        guard gestureRecognizer === interactiveContentPopGestureRecognizer, let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
        if let page = topViewController as? CanvasViewController, page.isSelecting || (view.window as? Window)?.touchedAtEdge != true && (page.canPageBack && page.swipesTabs(pan) || page.scrollView.code.claims(pan)) { return false }
        let velocity = pan.velocity(in: view)
        return velocity.x > abs(velocity.y)
    }
    #endif
}
