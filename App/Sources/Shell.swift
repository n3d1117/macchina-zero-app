#if os(iOS)
import UIKit

/// Holds the page stack in a centered column once the window is wider than the site's page, under a banner that spans it.
final class Shell: UIViewController {
    private static let page: CGFloat = 1060
    let navigation: Navigation

    init(_ navigation: Navigation) {
        self.navigation = navigation
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Scrolls the page from the margins beside it too.
    private final class Margins: UIView {
        var page: () -> UIView? = { nil }

        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
            let hit = super.hitTest(point, with: event)
            return hit === self ? page() ?? hit : hit
        }
    }

    override func loadView() {
        let margins = Margins()
        margins.page = { [weak self] in (self?.navigation.topViewController as? CanvasViewController)?.scrollView }
        margins.backgroundColor = UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 0.078, green: 0.082, blue: 0.114, alpha: 1) : UIColor(red: 0.906, green: 0.902, blue: 0.941, alpha: 1) }
        view = margins
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        addChild(navigation)
        view.addSubview(navigation.view)
        navigation.didMove(toParent: self)
        navigation.view.clipsToBounds = true
        view.addSubview(navigation.masthead.canvas)
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        let size = view.bounds.size, inset = max(view.safeAreaInsets.top, statusBar)
        let margin = size.width > Self.page + 48 ? ((size.width - Self.page) / 2).rounded() : 0
        Masthead.fit(width: size.width, inset: inset)
        let added = Masthead.height + inset - view.safeAreaInsets.top
        if navigation.additionalSafeAreaInsets.top != added { navigation.additionalSafeAreaInsets.top = added }
        let frame = CGRect(x: margin, y: 0, width: size.width - 2 * margin, height: size.height)
        if navigation.view.frame != frame { navigation.view.frame = frame }
        navigation.masthead.layout(width: size.width, inset: inset, margin: margin, clear: clear)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        view.bringSubviewToFront(navigation.masthead.canvas)
        for case let scrim as Dialog.Scrim in view.subviews { view.bringSubviewToFront(scrim) }
    }

    /// Full screen in landscape, an iPad's safe area can be shorter than its status bar.
    private var statusBar: CGFloat {
        guard let scene = view.window?.windowScene, view.bounds.size == scene.screen.bounds.size else { return 0 }
        return scene.statusBarManager?.statusBarFrame.height ?? 0
    }

    /// How far the camera and the clock reach in from each side of a banner that shares their strip.
    private var clear: (left: CGFloat, right: CGFloat) {
        if #available(iOS 27.1, *), Masthead.isStrip {
            let width = view.bounds.width
            let taken = view.reservedRegions(kind: .occlusion, options: []).map(\.frame).filter { $0.minY < Masthead.strip }
            return (taken.filter { $0.midX < width / 2 }.map(\.maxX).max() ?? 0, width - (taken.filter { $0.midX >= width / 2 }.map(\.minX).min() ?? width))
        }
        return (0, 0)
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        view.setNeedsLayout()
    }

    override var childForStatusBarStyle: UIViewController? { navigation }

    @available(iOS 27.1, *)
    override var preferredVerticalBarBehavior: UIVerticalBarBehavior { .disabled }

    /// Phones stay upright, all but the ones that fold.
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        guard traitCollection.userInterfaceIdiom == .phone else { return .all }
        let size = (view.window?.windowScene?.screen ?? .main).bounds.size
        return max(size.width, size.height) / min(size.width, size.height) > 1.6 ? .portrait : .all
    }
}

extension UINavigationController {
    /// Where dialogs over the whole stack go.
    var stage: UIView { parent?.viewIfLoaded ?? view }
}

extension UIView {
    /// The larger part of the view that no fold runs through.
    var unfolded: CGRect {
        if #available(iOS 27.1, *), let fold = reservedRegions(kind: .division, options: []).first?.frame {
            let safe = bounds.inset(by: safeAreaInsets)
            let parts = fold.width > fold.height
                ? [CGRect(x: safe.minX, y: safe.minY, width: safe.width, height: fold.minY - safe.minY), CGRect(x: safe.minX, y: fold.maxY, width: safe.width, height: safe.maxY - fold.maxY)]
                : [CGRect(x: safe.minX, y: safe.minY, width: fold.minX - safe.minX, height: safe.height), CGRect(x: fold.maxX, y: safe.minY, width: safe.maxX - fold.maxX, height: safe.height)]
            return parts[1].width * parts[1].height >= parts[0].width * parts[0].height ? parts[1] : parts[0]
        }
        return bounds
    }
}
#endif
