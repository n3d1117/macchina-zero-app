import SafariServices
import UIKit

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {}

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        let window = Window(windowScene: scene)
        window.rootViewController = Navigation(rootViewController: HomeViewController())
        window.makeKeyAndVisible()
        self.window = window
    }
}

final class Window: UIWindow {
    override func sendEvent(_ event: UIEvent) {
        if event.allTouches?.contains(where: { $0.phase == .began }) == true { Session.shared.touch() }
        super.sendEvent(event)
    }
}

final class Navigation: UINavigationController, UIGestureRecognizerDelegate, UINavigationControllerDelegate {
    private(set) lazy var masthead = Masthead(self)

    override func viewDidLoad() {
        super.viewDidLoad()
        setNavigationBarHidden(true, animated: false)
        interactivePopGestureRecognizer?.delegate = self
        interactiveContentPopGestureRecognizer?.delegate = self
        delegate = self
        additionalSafeAreaInsets.top = Masthead.height
        view.addSubview(masthead.canvas)
        Session.shared.start(isReading: { [weak self] in !(self?.presentedViewController is SFSafariViewController) && UIApplication.shared.applicationState != .background }) { [weak self] in
            guard let self else { return }
            masthead.canvas.requestRender()
            for case let page as CanvasViewController in viewControllers {
                (page as? CommunitiesViewController)?.sessionChanged()
                page.canvas.requestRender()
            }
        }
        NotificationCenter.default.addObserver(self, selector: #selector(returned), name: UIApplication.willEnterForegroundNotification, object: nil)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        view.bringSubviewToFront(masthead.canvas)
        masthead.layout(width: view.bounds.width, inset: view.window?.safeAreaInsets.top ?? 0)
    }

    @objc private func returned() {
        masthead.returned()
        Session.shared.opened()
    }

    func navigationController(_ navigationController: UINavigationController, willShow viewController: UIViewController, animated: Bool) { masthead.canvas.requestRender() }

    func navigationController(_ navigationController: UINavigationController, didShow viewController: UIViewController, animated: Bool) { Session.shared.opened() }

    override var childForStatusBarStyle: UIViewController? { topViewController }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard viewControllers.count > 1, transitionCoordinator == nil else { return false }
        guard gestureRecognizer === interactiveContentPopGestureRecognizer, let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
        if let page = topViewController as? CanvasViewController, page.isSelecting || page.canPageBack || page.scrollView.code.claims(pan) { return false }
        let velocity = pan.velocity(in: view)
        return velocity.x > abs(velocity.y)
    }
}
