#if os(macOS)
import AppKit

protocol UIScrollViewDelegate: AnyObject {
    func scrollViewDidScroll(_ scrollView: UIScrollView)
    func scrollViewWillBeginDragging(_ scrollView: UIScrollView)
}

extension UIScrollViewDelegate {
    func scrollViewDidScroll(_ scrollView: UIScrollView) {}
    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {}
}

/// The system's scroll view, with its own momentum, bounce and scroll bars, over what Metal draws. It speaks UIKit's language to the pages.
class UIScrollView: PlainView {
    private final class Native: NSScrollView {
        weak var owner: UIScrollView?

        // Keeps scrolling on the main thread, where the page below is drawn in the same pass.
        override class var isCompatibleWithResponsiveScrolling: Bool { false }

        override func scrollWheel(with event: NSEvent) { if owner?.wheel(event) != true { super.scrollWheel(with: event) } }

        /// Scroll bars that always show go over the page, which is drawn at full width.
        override func tile() {
            super.tile()
            if contentView.frame != bounds { contentView.frame = bounds }
        }
    }

    /// Everything that scrolls. It covers the page, so it also gets the pointer and the keys.
    class Content: PlainView {
        override class var isCompatibleWithResponsiveScrolling: Bool { false }
    }

    weak var delegate: (any UIScrollViewDelegate)?
    private let native = Native()
    fileprivate var isLoose = false {
        didSet {
            guard !isLoose, slack != 0 else { return }
            slack = 0
            fill()
        }
    }
    private var slack: CGFloat = 0
    let content: Content
    var space: NSView { content }

    init(frame: NSRect = .zero, content: Content = Content()) {
        self.content = content
        super.init(frame: frame)
        native.owner = self
        native.drawsBackground = false
        native.automaticallyAdjustsContentInsets = false
        native.hasVerticalScroller = true
        native.autohidesScrollers = true
        native.horizontalScrollElasticity = .none
        native.verticalLineScroll = 24
        native.usesPredominantAxisScrolling = true
        native.documentView = content
        native.contentView.postsBoundsChangedNotifications = true
        super.addSubview(native)
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: native.contentView)
        NotificationCenter.default.addObserver(self, selector: #selector(steered), name: NSScrollView.didLiveScrollNotification, object: native)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func addSubview(_ view: NSView) { content.addSubview(view) }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        native.frame = bounds
        fill()
    }

    // MARK: Content

    var contentSize: CGSize = .zero { didSet { if contentSize != oldValue { fill() } } }

    private func fill() {
        let top = contentInset.top + slack, frame = CGRect(x: 0, y: -top, width: max(contentSize.width, bounds.width), height: max(contentSize.height + top + contentInset.bottom, bounds.height))
        guard content.frame != frame else { return }
        content.frame = frame
        content.setBoundsOrigin(CGPoint(x: 0, y: -top))
    }

    var contentInset = NSEdgeInsets.zero {
        didSet {
            guard contentInset != oldValue else { return }
            let offset = contentOffset
            fill()
            move(to: offset)
        }
    }

    /// Where the scroll bar runs.
    var verticalScrollIndicatorInsets = NSEdgeInsets.zero { didSet { if verticalScrollIndicatorInsets != oldValue { native.scrollerInsets = verticalScrollIndicatorInsets } } }

    var showsVerticalScrollIndicator: Bool {
        get { native.hasVerticalScroller }
        set { native.hasVerticalScroller = newValue }
    }
    var isScrollEnabled = true
    var alwaysBounceVertical = false { didSet { native.verticalScrollElasticity = alwaysBounceVertical ? .allowed : .automatic } }
    /// How much of a page stays in view when paging down.
    var overlap: CGFloat = 0

    // MARK: Position

    var contentOffset: CGPoint {
        get { native.contentView.bounds.origin }
        set {
            stop()
            isLoose = false
            move(to: newValue)
        }
    }

    fileprivate func move(to point: CGPoint) {
        guard point != native.contentView.bounds.origin else { return }
        if isLoose {
            slack = max(0, -contentInset.top - point.y)
            fill()
        }
        native.contentView.setBoundsOrigin(point)
        native.reflectScrolledClipView(native.contentView)
    }

    private var glide: (from: CGPoint, to: CGPoint, start: CFTimeInterval, link: CADisplayLink)?

    private func stop() {
        glide?.link.invalidate()
        glide = nil
    }

    func setContentOffset(_ point: CGPoint, animated: Bool) {
        stop()
        guard animated, window != nil, !UIAccessibility.isReduceMotionEnabled, point != contentOffset else {
            isLoose = false
            return move(to: point)
        }
        let link = displayLink(target: self, selector: #selector(step))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        glide = (contentOffset, point, CACurrentMediaTime(), link)
        link.add(to: .main, forMode: .common)
    }

    @objc private func step(_ link: CADisplayLink) {
        guard let glide else { return }
        let t = min(1, max(0, link.targetTimestamp - glide.start) / 0.35), eased = 1 - pow(1 - t, 3)
        move(to: CGPoint(x: glide.from.x + (glide.to.x - glide.from.x) * eased, y: glide.from.y + (glide.to.y - glide.from.y) * eased))
        guard t == 1 else { return }
        isLoose = false
        stop()
    }

    @objc private func scrolled() { delegate?.scrollViewDidScroll(self) }

    // MARK: Gesture

    private(set) var isTracking = false
    private var isCoasting = false
    /// Wheels, scroll bars and keys have no gesture to follow, so each move counts for a moment.
    private var steeredUntil: CFTimeInterval = 0
    var isDecelerating: Bool { isCoasting || CACurrentMediaTime() < steeredUntil }
    var isDragging: Bool { isTracking }

    private func steer(for time: CFTimeInterval = 0.2) { steeredUntil = max(steeredUntil, CACurrentMediaTime() + time) }

    @objc private func steered() {
        guard !isTracking, !isCoasting else { return }
        steer()
        delegate?.scrollViewDidScroll(self)
    }

    /// Tells whether the event was for something else.
    func wheel(_ event: NSEvent) -> Bool {
        stop()
        switch event.phase {
        case .began, .mayBegin:
            if event.phase == .began || !isTracking { delegate?.scrollViewWillBeginDragging(self) }
            (isTracking, isCoasting) = (true, false)
        case .ended, .cancelled: isTracking = false
        case [] where event.momentumPhase == []:
            delegate?.scrollViewWillBeginDragging(self)
            if isScrollEnabled { steer() }
        default: break
        }
        if event.momentumPhase != [] { isCoasting = event.momentumPhase != .ended && event.momentumPhase != .cancelled }
        return !isScrollEnabled
    }

    override func scrollWheel(with event: NSEvent) { native.scrollWheel(with: event) }

    enum Step { case line(Bool), page(Bool), end(Bool) }

    /// Goes on from where a glide is heading, so held keys keep moving.
    func scroll(_ step: Step) {
        let top = -contentInset.top, bottom = max(top, contentSize.height + contentInset.bottom - bounds.height), from = glide?.to.y ?? contentOffset.y
        let page = bounds.height - overlap
        let y = switch step {
        case .line(let isDown): from + (isDown ? 48 : -48)
        case .page(let isDown): from + (isDown ? page : -page)
        case .end(let isDown): isDown ? bottom : top
        }
        steer(for: 0.4)
        setContentOffset(CGPoint(x: 0, y: min(max(top, y), bottom)), animated: true)
    }
}

/// A scroll view inside the page. It only takes the wheel, and hands the page every gesture that isn't along its own axis.
class InnerScroll: UIScrollView, UIScrollViewDelegate {
    private let isHorizontal: Bool
    private var isMine: Bool?

    init(isHorizontal: Bool) {
        self.isHorizontal = isHorizontal
        super.init(frame: .zero)
        delegate = self
        showsVerticalScrollIndicator = false
    }

    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { NSApp.currentEvent?.type == .scrollWheel ? super.hitTest(point) : nil }

    override func wheel(_ event: NSEvent) -> Bool {
        if event.phase == .began || event.phase == .mayBegin || event.phase == [] && event.momentumPhase == [] { isMine = nil }
        if isMine == nil, event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0 { isMine = (abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)) == isHorizontal }
        guard isMine == false else { return super.wheel(event) }
        nextResponder?.scrollWheel(with: event)
        return true
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {}
}

/// Moves wide code blocks sideways.
final class CodeScroll: InnerScroll {
    var moved: (CodeBlock, CGFloat) -> Void = { _, _ in }
    private(set) var block: CodeBlock?

    init() { super.init(isHorizontal: true) }

    func adopt(_ new: CodeBlock) {
        guard block?.id != new.id || block?.index != new.index || frame != new.frame else { return }
        block = nil
        frame = new.frame
        contentSize = CGSize(width: new.width, height: new.frame.height)
        contentOffset = CGPoint(x: min(max(0, new.offset), new.width - new.frame.width), y: 0)
        block = new
    }

    private func release() {
        block = nil
        frame = .zero
    }

    func follow(_ new: CodeBlock?) {
        guard let new, new.width == block?.width, new.frame.size == frame.size else { return release() }
        if frame != new.frame { frame = new.frame }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func scrollViewDidScroll(_ scrollView: UIScrollView) { if let block { moved(block, contentOffset.x) } }
}

/// Scrolls a long subscription list.
final class MenuScroll: InnerScroll {
    var moved: () -> Void = {}

    init() { super.init(isHorizontal: false) }

    func adopt(_ list: (frame: CGRect, content: CGFloat), at frame: CGRect) {
        self.frame = frame
        contentSize = CGSize(width: list.frame.width, height: list.content)
        let offset = min(max(0, Dropdown.offset), list.content - list.frame.height)
        if contentOffset.y != offset { contentOffset.y = offset }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard Dropdown.list != nil else { return }
        Dropdown.offset = contentOffset.y
        moved()
    }
}

/// Tabs swap at a click, so nothing pages sideways.
final class Pager: PlainView {
    var count = 1
    var index = 0
    let isMoving = false
    let isScrollEnabled = false
    var position: CGFloat { CGFloat(index) }

    func fit(_ size: CGSize) { setBoundsOrigin(CGPoint(x: CGFloat(index) * size.width, y: 0)) }
}

final class CanvasScrollView: UIScrollView {
    let code = CodeScroll()
    let menuList = MenuScroll()
    /// Whether two fingers moving right from here go back a page, and does it.
    var back: (NSEvent) -> Bool = { _ in false }
    var release: (() -> Bool)?
    private var pull: CGFloat = 0
    private var isLetGo = false
    private var isDecided = false
    private var least: CGFloat?

    func reach(_ offset: CGFloat) {
        least = max(least ?? offset, offset)
        fit(contentSize)
    }

    func fit(_ size: CGSize) {
        let size = CGSize(width: size.width, height: max(size.height, least.map { $0 + bounds.height } ?? 0))
        if contentSize != size { contentSize = size }
    }

    override func wheel(_ event: NSEvent) -> Bool {
        if event.phase == .mayBegin || event.phase == .began { isDecided = false }
        if !isDecided, !event.phase.isDisjoint(with: [.began, .changed]), event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0 {
            isDecided = true
            if event.scrollingDeltaX > abs(event.scrollingDeltaY), back(event) {
                if pull > 0 {
                    pull = 0
                    setContentOffset(CGPoint(x: 0, y: -contentInset.top), animated: true)
                }
                return true
            }
        }
        return drag(event) || super.wheel(event)
    }

    private func drag(_ event: NSEvent) -> Bool {
        guard let release, isScrollEnabled else { return false }
        let top = -contentInset.top, height = bounds.height, reach = height / 0.55 * (1 / (1 - min(0.9, max(0, top - contentOffset.y) / height)) - 1)
        if isLoose, event.phase == [], event.momentumPhase == [] { return true }
        if event.phase == .mayBegin || event.phase == .began || event.phase == [] && event.momentumPhase == [] {
            pull = event.phase == [] ? 0 : reach
            isLoose = pull > 0
            isLetGo = false
        }
        if isLetGo { return true }
        if event.phase == .changed, pull > 0 || contentOffset.y <= top && event.scrollingDeltaY > 0 {
            _ = super.wheel(event)
            pull = max(0, (pull > 0 ? pull : reach) + event.scrollingDeltaY)
            isLoose = pull > 0
            move(to: CGPoint(x: 0, y: top - height * (1 - 1 / (pull * 0.55 / height + 1))))
            return true
        }
        guard pull > 0, event.phase == .ended || event.phase == .cancelled else { return false }
        _ = super.wheel(event)
        (pull, isLetGo) = (0, true)
        if event.phase == .cancelled || !release() { setContentOffset(CGPoint(x: 0, y: top), animated: true) }
        return true
    }
}
#endif
