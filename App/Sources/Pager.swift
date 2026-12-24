#if os(macOS)
import AppKit
#else
import UIKit
#endif

#if os(iOS)
/// Drives sideways swipes between sibling tabs. It moves no views: the canvas draws both pages, and the page under the finger swaps in once it settles.
final class Pager: UIScrollView, UIScrollViewDelegate {
    var count = 1 { didSet { isScrollEnabled = count > 1 } }
    var index = 0
    var allows: (UIPanGestureRecognizer) -> Bool = { _ in true }
    var began: () -> Void = {}
    var moved: () -> Void = {}
    var settled: (Int) -> Void = { _ in }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isPagingEnabled = true
        isScrollEnabled = false
        delaysContentTouches = false
        scrollsToTop = false
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        delegate = self
    }

    required init?(coder: NSCoder) { fatalError() }

    var position: CGFloat { bounds.width > 0 ? contentOffset.x / bounds.width : CGFloat(index) }
    var isMoving: Bool { isDragging || isDecelerating || abs(position - CGFloat(index)) > 0.0005 }

    func fit(_ size: CGSize) {
        let content = CGSize(width: size.width * CGFloat(count), height: size.height)
        if contentSize != content { contentSize = content }
        if !isTracking, !isDecelerating { contentOffset.x = CGFloat(index) * size.width }
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === panGestureRecognizer else { return super.gestureRecognizerShouldBegin(gestureRecognizer) }
        let velocity = panGestureRecognizer.velocity(in: self)
        guard isMoving || abs(velocity.x) > abs(velocity.y), (window as? Window)?.touchedAtEdge != true else { return false }
        return allows(panGestureRecognizer) && super.gestureRecognizerShouldBegin(gestureRecognizer)
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) { began() }

    func scrollViewDidScroll(_ scrollView: UIScrollView) { moved() }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { settle() }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { settle() }

    private func settle() {
        guard !isTracking else { return }
        settled(min(max(0, Int(position.rounded())), count - 1))
    }
}
#endif
/// Sibling tab pages, kept alive while any of them is on the navigation stack.
final class Tabs {
    let paths: [String]
    private let make: (Int) -> CanvasViewController
    private var pages: [CanvasViewController?]

    init(_ paths: [String], _ page: CanvasViewController, at index: Int, make: ((Int) -> CanvasViewController)? = nil) {
        self.paths = paths
        self.make = make ?? { CanvasViewController.page(paths[$0]) }
        pages = paths.map { _ in nil }
        pages[index] = page
        page.join(self, at: index)
    }

    static func paths(for path: String) -> [String] {
        let base = path.split(separator: "?").first.map(String.init) ?? path
        if base.hasPrefix("/s/") { return [base, base + "?show=new", base + "?show=comments"] }
        if base.hasPrefix("/u/") { return [base, base + "?show=stories", base + "?show=comments"] }
        if base == "/replies" { return ["unread", "comments", "subscribed", "all"].map { "/replies?show=" + $0 } }
        return ["/", "/new", "/comments", "/communities"]
    }

    func loaded(_ i: Int) -> CanvasViewController? { pages.indices.contains(i) ? pages[i] : nil }

    func page(_ i: Int, from current: CanvasViewController) -> CanvasViewController? {
        guard pages.indices.contains(i) else { return nil }
        if let page = pages[i] {
            if page !== current, page.view.bounds.size != current.view.bounds.size {
                page.view.frame = current.view.bounds
                page.view.layoutIfNeeded()
            }
            return page
        }
        let page = make(i)
        page.join(self, at: i)
        pages[i] = page
        page.prefetch(like: current)
        return page
    }

    func show(_ i: Int, from current: CanvasViewController) {
        guard let navigationController = current.navigationController, navigationController.topViewController === current,
              let page = page(i, from: current) else { return }
        current.align(page)
        var stack = navigationController.viewControllers
        stack[stack.count - 1] = page
        navigationController.setViewControllers(stack, animated: false)
        page.swapIn()
    }

    func left() {
        Task { @MainActor in
            if !pages.contains(where: { $0?.parent != nil }) { pages = pages.map { _ in nil } }
        }
    }
}
