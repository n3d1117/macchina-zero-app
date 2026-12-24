#if os(macOS)
import AppKit
#else
import UIKit
#endif

struct CodeBlock {
    let id: String
    let index: Int
    let frame: CGRect
    let width: CGFloat
    let offset: CGFloat
}

#if os(iOS)
/// Moves wide code blocks sideways. It never takes touches itself: its pan recognizer lives on the page's scroll view.
final class CodeScroll: UIScrollView, UIScrollViewDelegate, UIGestureRecognizerDelegate {
    var find: (CGPoint) -> CodeBlock? = { _ in nil }
    var moved: (CodeBlock, CGFloat) -> Void = { _, _ in }
    private(set) var block: CodeBlock?
    private(set) var stopped: TimeInterval = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        scrollsToTop = false
        showsVerticalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        delegate = self
    }

    required init?(coder: NSCoder) { fatalError() }

    private func adopt(_ new: CodeBlock) {
        if block?.id != new.id || block?.index != new.index { release() }
        block = nil
        frame = new.frame
        contentSize = CGSize(width: new.width, height: new.frame.height)
        setContentOffset(CGPoint(x: min(max(0, new.offset), new.width - new.frame.width), y: 0), animated: false)
        block = new
        moved(new, contentOffset.x)
    }

    func release() {
        guard let old = block else { return }
        block = nil
        let rest = min(max(0, contentOffset.x), old.width - old.frame.width)
        setContentOffset(CGPoint(x: rest, y: 0), animated: false)
        moved(old, rest)
        frame = .zero
    }

    func follow(_ new: CodeBlock?) {
        guard let new, new.width == block?.width, new.frame.size == frame.size else { return release() }
        if frame != new.frame { frame = new.frame }
    }

    func claims(_ pan: UIPanGestureRecognizer) -> Bool {
        guard let superview else { return false }
        let velocity = pan.velocity(in: superview), point = pan.location(in: superview), moved = pan.translation(in: superview)
        guard abs(velocity.x) > abs(velocity.y), let found = find(CGPoint(x: point.x - moved.x, y: point.y - moved.y)) else { return false }
        return velocity.x < 0 || found.offset > 0
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === panGestureRecognizer else { return super.gestureRecognizerShouldBegin(gestureRecognizer) }
        return claims(panGestureRecognizer) && super.gestureRecognizerShouldBegin(gestureRecognizer)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard gestureRecognizer === panGestureRecognizer, !isDragging else { return true }
        guard let superview, let found = find(touch.location(in: superview)) else { return false }
        if isDecelerating { stopped = touch.timestamp }
        adopt(found)
        return true
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        if let block { moved(block, contentOffset.x) }
    }
}
#endif
