#if os(macOS)
import AppKit

/// Holds the page stack in a centered column once the window is wider than the site's page, under a banner that spans it.
final class Shell: UIViewController {
    private static let page: CGFloat = 1060
    let navigation: Navigation

    init(_ navigation: Navigation) {
        self.navigation = navigation
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Scrolls the page from the margins and the banner too.
    private final class Margins: PlainView {
        var page: () -> NSView? = { nil }
        override func scrollWheel(with event: NSEvent) { page()?.scrollWheel(with: event) }
    }

    override func loadView() {
        let margins = Margins(frame: CGRect(x: 0, y: 0, width: 1000, height: 820))
        margins.page = { [weak self] in (self?.navigation.topViewController as? CanvasViewController)?.scrollView }
        margins.backgroundColor = NSColor { $0.userInterfaceStyle == .dark ? NSColor(red: 0.078, green: 0.082, blue: 0.114, alpha: 1) : NSColor(red: 0.906, green: 0.902, blue: 0.941, alpha: 1) }
        view = margins
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        addChild(navigation)
        view.addSubview(navigation.view)
        navigation.view.clipsToBounds = true
        navigation.masthead.canvas.movesWindow = true
        view.addSubview(navigation.masthead.canvas)
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        let size = view.bounds.size, inset = view.safeAreaInsets.top
        let margin = size.width > Self.page + 48 ? ((size.width - Self.page) / 2).rounded() : 0
        Masthead.fit(width: size.width, inset: inset)
        if navigation.additionalSafeAreaInsets.top != Masthead.height { navigation.additionalSafeAreaInsets.top = Masthead.height }
        let frame = CGRect(x: margin, y: 0, width: size.width - 2 * margin, height: size.height)
        if navigation.view.frame != frame { navigation.view.frame = frame }
        navigation.masthead.layout(width: size.width, inset: inset, margin: margin, clear: (0, 0))
    }
}

extension UINavigationController {
    /// Where dialogs over the whole stack go.
    var stage: NSView { view.topmost }
}
#endif
