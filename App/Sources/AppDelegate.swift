import SafariServices
import MZCore
import UIKit

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {}

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        let window = Window(windowScene: scene)
        Appearance.apply(window)
        window.rootViewController = Navigation(rootViewController: HomeViewController())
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

final class Navigation: UINavigationController, UIGestureRecognizerDelegate, UINavigationControllerDelegate {
    private(set) lazy var masthead = Masthead(self)
    let toast = Toast()
    private var watching: Task<Void, Never>?

    override func viewDidLoad() {
        super.viewDidLoad()
        setNavigationBarHidden(true, animated: false)
        interactivePopGestureRecognizer?.delegate = self
        interactiveContentPopGestureRecognizer?.delegate = self
        delegate = self
        additionalSafeAreaInsets.top = Masthead.height
        view.addSubview(masthead.canvas)
        view.addSubview(toast.canvas)
        Session.shared.start(isReading: { [weak self] in !(self?.presentedViewController is SFSafariViewController) && UIApplication.shared.applicationState != .background }) { [weak self] in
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
        view.bringSubviewToFront(masthead.canvas)
        view.bringSubviewToFront(toast.canvas)
        for case let scrim as Dialog.Scrim in view.subviews { view.bringSubviewToFront(scrim) }
        toast.layout(view.bounds.inset(by: UIEdgeInsets(top: 0, left: 0, bottom: max(view.safeAreaInsets.bottom, (topViewController as? CanvasViewController)?.covered ?? 0), right: 0)))
        masthead.layout(width: view.bounds.width, inset: view.window?.safeAreaInsets.top ?? 0)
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

    func navigationController(_ navigationController: UINavigationController, willShow viewController: UIViewController, animated: Bool) { masthead.canvas.requestRender() }

    func navigationController(_ navigationController: UINavigationController, didShow viewController: UIViewController, animated: Bool) { Session.shared.opened() }

    override var childForStatusBarStyle: UIViewController? { topViewController }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard viewControllers.count > 1, transitionCoordinator == nil else { return false }
        guard gestureRecognizer === interactiveContentPopGestureRecognizer, let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
        if let page = topViewController as? CanvasViewController, page.isSelecting || (view.window as? Window)?.touchedAtEdge != true && (page.canPageBack && page.swipesTabs(pan) || page.scrollView.code.claims(pan)) { return false }
        let velocity = pan.velocity(in: view)
        return velocity.x > abs(velocity.y)
    }
}
