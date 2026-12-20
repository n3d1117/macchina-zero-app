import UIKit

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {}

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: scene)
        window.rootViewController = Navigation(rootViewController: HomeViewController())
        window.makeKeyAndVisible()
        self.window = window
    }
}

final class Navigation: UINavigationController, UIGestureRecognizerDelegate {
    override func viewDidLoad() {
        super.viewDidLoad()
        setNavigationBarHidden(true, animated: false)
        interactivePopGestureRecognizer?.delegate = self
        interactiveContentPopGestureRecognizer?.delegate = self
    }

    override var childForStatusBarStyle: UIViewController? { topViewController }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard viewControllers.count > 1, transitionCoordinator == nil else { return false }
        guard gestureRecognizer === interactiveContentPopGestureRecognizer, let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
        if let page = topViewController as? CanvasViewController, page.isSelecting || page.scrollView.code.claims(pan) { return false }
        let velocity = pan.velocity(in: view)
        return velocity.x > abs(velocity.y)
    }
}
