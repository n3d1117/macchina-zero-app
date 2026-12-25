import MZCore
#if os(macOS)
import AppKit
import ZeroKitMac
#else
import SafariServices
import UIKit
import ZeroKitIOS
#endif
import ZeroKitCore

protocol CanvasPage: ZeroKitIOSPageController {
    func draw(_ ctx: RenderContext, _ viewportPt: CGSize, top: CGFloat, isLightMode: Bool, pressedID: String?)
    func menu(for id: String) -> Menu?
    func browsed(_ id: String)
    func selectable(_ id: String) -> Selectable?
    func scrollCode(_ block: CodeBlock, to offset: CGFloat)
    func sliding()
    func chrome(_ ctx: RenderContext, _ viewportPt: CGSize, top: CGFloat, isLightMode: Bool, pressedID: String?, tab: CGFloat)
    var toolbar: Toolbar { get }
    var chromeHeight: CGFloat { get }
    var chromeReach: CGFloat { get }
    var chromeBottom: CGFloat { get }
}

extension CanvasPage {
    func chrome(_ ctx: RenderContext, _ viewportPt: CGSize, top: CGFloat, isLightMode: Bool, pressedID: String?, tab: CGFloat) {}
    var chromeHeight: CGFloat { 0 }
    var chromeReach: CGFloat { chromeHeight }
    var chromeBottom: CGFloat { chromeReach }
    func browsed(_ id: String) {}
    func selectable(_ id: String) -> Selectable? { nil }
    func scrollCode(_ block: CodeBlock, to offset: CGFloat) {}
    func sliding() {}
}

struct Selectable {
    let frame: CGRect
    let ink: Ink
    let shifts: [CGFloat]
    let text: () -> BodyText

    func contains(_ point: CGPoint) -> Bool {
        var point = CGPoint(x: point.x - frame.minX, y: point.y - frame.minY), lines = ink.lines[...]
        if let n = ink.codes.firstIndex(where: { $0.rect.contains(point) }) {
            point.x += shifts[n]
            lines = ink.lines[ink.codes[n].lines]
        }
        return lines.contains { $0.insetBy(dx: -8, dy: 0).contains(point) }
    }
}

struct Menu {
    enum Item {
        case open, copyLink(URL), share(URL), copyText(String), browse(URL)
        case tap(String, title: String, symbol: String)
    }

    var items: [Item]
    var regions: [String] = []
}

extension Menu {
    static func changes(_ id: String, _ canEdit: Bool, _ canAnonymize: Bool, _ canDelete: Bool, _ report: Report?) -> [Item] {
        var items: [Item] = []
        if canEdit { items.append(.tap("edit." + id, title: "Edit", symbol: "pencil")) }
        if canAnonymize { items.append(.tap("anonymize." + id, title: "Remove My Name", symbol: "person.crop.circle.badge.xmark")) }
        if canDelete { items.append(.tap("delete." + id, title: "Delete", symbol: "trash")) }
        if case .open = report { items.append(.tap("report." + id, title: "Report…", symbol: "flag")) }
        return items
    }
}

extension Menu.Item {
    static func opener(_ id: String, _ url: URL) -> Self {
        switch CanvasViewController.Route(url) {
        case .page(let path) where path.hasPrefix("/u/"): .tap(id, title: "Open Profile", symbol: "person.crop.circle")
        case .page(let path) where path.hasPrefix("/s/"): .tap(id, title: "Open Community", symbol: "folder")
        case .thread: .tap(id, title: "Open Discussion", symbol: "text.bubble")
        default: .tap(id, title: "Open Link", symbol: "safari")
        }
    }
}

#if os(iOS)
final class CanvasScrollView: UIScrollView {
    var target: (CGPoint) -> UIView? = { _ in nil }
    let code = CodeScroll()
    let menu = MenuScroll()

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === panGestureRecognizer, code.claims(panGestureRecognizer) || menu.claims(panGestureRecognizer) { return false }
        if gestureRecognizer === panGestureRecognizer, let pager = superview as? Pager, pager.isScrollEnabled,
           case let velocity = panGestureRecognizer.velocity(in: self), pager.isMoving || abs(velocity.x) > abs(velocity.y) { return false }
        return super.gestureRecognizerShouldBegin(gestureRecognizer)
    }

    /// The least offset a tab needs to keep the shared chrome where its sibling had it, however short its content.
    private var least: CGFloat?

    func reach(_ offset: CGFloat) {
        least = max(least ?? offset, offset)
        fit(contentSize)
    }

    func fit(_ size: CGSize) {
        let size = CGSize(width: size.width, height: max(size.height, least.map { $0 + bounds.height } ?? 0))
        if contentSize != size { contentSize = size }
    }

    private(set) var stopped: TimeInterval = -1

    /// A gliding scroll view claims the next touch before it moves, which would lock out a sideways swipe. Stop the glide first, as the touch would.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if isDecelerating, (superview as? Pager)?.isScrollEnabled == true, let event {
            setContentOffset(contentOffset, animated: false)
            stopped = event.timestamp
        }
        guard let hit = super.hitTest(point, with: event) else { return nil }
        guard hit === self || (hit as? TextHost)?.hasSelection == false else { return hit }
        return target(point) ?? self
    }

    var touched: (UITouch?) -> Void = { _ in }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesBegan(touches, with: event)
        touched(event?.allTouches?.count == 1 ? touches.first : nil)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesEnded(touches, with: event)
        touched(nil)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesCancelled(touches, with: event)
        touched(nil)
    }
}

extension CanvasViewController: UIGestureRecognizerDelegate, UIContextMenuInteractionDelegate, SFSafariViewControllerDelegate {}
#endif

class CanvasViewController: UIViewController, UIScrollViewDelegate, ZeroKitIOSPageController {
    let canvas = try! ZeroKitIOSCanvasView { name, size, _, scale in
        MainActor.assumeIsolated { Sprites.rasterize(name, size, scale) }
    }
    #if os(iOS)
    let scrollView = CanvasScrollView()
    #else
    let scrollView = CanvasScrollView(content: PageContent())
    var press: Press?
    #endif
    let pager = Pager()
    private(set) var tabs: Tabs?
    private(set) var tabIndex = 0
    let textHost = TextHost()
    #if os(iOS)
    private var highlight: Task<Void, Never>?
    private var flash: Task<Void, Never>?
    private var isFlashing = false
    private var touchedWhileGliding = false
    private var touchedWhileSelecting = false
    private var menuRegions: [String] = []
    #endif
    private var opening: Task<Void, Never>?
    private var isSubscribing = false
    let refresher = Refresher()
    private var revealComments = false

    var page: (any CanvasPage)?
    var subtitle: String? { nil }
    var address: String? { nil }
    var isSelecting: Bool { textHost.hasSelection }

    #if os(iOS)
    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }
    #endif

    override func loadView() { view = canvas }

    override func viewDidLoad() {
        super.viewDidLoad()
        canvas.controller = self
        canvas.rendersOnChangeOnly = true
        if tabs == nil { _ = siblings() }
        #if os(iOS)
        pager.allows = { [weak self] in self?.pages($0) ?? false }
        pager.began = { [weak self] in
            guard let self else { return }
            highlight?.cancel()
            cancelOpening()
            Dropdown.open = nil
            page?.sliding()
            canvas.pressedID = nil
            scrollView.setContentOffset(scrollView.contentOffset, animated: false)
            scrollView.showsVerticalScrollIndicator = false
            let position = pager.position
            for i in Int(position.rounded(.down)) - 1...Int(position.rounded(.up)) + 1 where i != tabIndex { _ = tabs?.page(i, from: self) }
        }
        pager.moved = { [weak self] in self?.canvas.requestRender() }
        pager.settled = { [weak self] in
            guard let self else { return }
            scrollView.showsVerticalScrollIndicator = true
            if $0 != tabIndex { tabs?.show($0, from: self) }
        }
        #endif
        scrollView.delegate = self
        scrollView.alwaysBounceVertical = true
        scrollView.addSubview(textHost)
        scrollView.addSubview(scrollView.code)
        scrollView.code.moved = { [weak self] in self?.codeMoved($0, to: $1) }
        view.addSubview(pager)
        pager.addSubview(scrollView)
        #if os(macOS)
        scrollView.addSubview(scrollView.menuList)
        scrollView.menuList.moved = { [weak self] in self?.canvas.requestRender() }
        wire()
        #else
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.automaticallyAdjustsScrollIndicatorInsets = false
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        tap.delegate = self
        scrollView.addGestureRecognizer(tap)
        scrollView.touched = { [weak self] in self?.touched($0) }
        scrollView.addInteraction(UIContextMenuInteraction(delegate: self))
        scrollView.target = { [weak self] in self?.textTarget(at: $0) }
        scrollView.addGestureRecognizer(scrollView.code.panGestureRecognizer)
        scrollView.addSubview(scrollView.menu)
        scrollView.addGestureRecognizer(scrollView.menu.panGestureRecognizer)
        scrollView.menu.canvas = canvas
        scrollView.menu.moved = { [weak self] in self?.canvas.requestRender() }
        scrollView.code.find = { [weak self] in self?.code(at: $0) }
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (self: CanvasViewController, _) in self.measure() }
        scrollView.addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hovered)))
        canvas.onAccessibilityScroll = { [weak self] in self?.scroll($0) ?? false }
        #endif
        canvas.onAccessibilityFocus = { [weak self] in self?.reveal($0) }
        canvas.accessibilityActions = { [weak self] in self?.accessibilityActions(for: $0) ?? [] }
        NotificationCenter.default.addObserver(self, selector: #selector(voteChanged), name: Votes.changed, object: nil)
        #if os(iOS)
        for name in [UIResponder.keyboardWillChangeFrameNotification, UIResponder.keyboardWillHideNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(keyboardMoved), name: name, object: nil)
        }
        #endif
        NotificationCenter.default.addObserver(self, selector: #selector(postChanged), name: Self.postsChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(viewerChanged), name: Session.viewerChanged, object: nil)
    }

    @objc func viewerChanged() {}

    /// Posted after the member publishes, edits or deletes something, with its story and whether the story itself changed.
    static let postsChanged = Notification.Name("MZPostsChanged")

    func announce(story: Int, isStory: Bool = false) { Self.announce(story: story, isStory: isStory, from: self) }

    /// Tells every page but the one it comes from, which may be gone already.
    static func announce(story: Int, isStory: Bool, from page: CanvasViewController?) {
        NotificationCenter.default.post(name: postsChanged, object: page, userInfo: ["story": story, "isStory": isStory])
    }

    @objc private func postChanged(_ note: Notification) {
        guard note.object as? CanvasViewController !== self, let story = note.userInfo?["story"] as? Int, let isStory = note.userInfo?["isStory"] as? Bool else { return }
        postsChanged(story, isStory: isStory)
    }

    func postsChanged(_ story: Int, isStory: Bool) {}

    @objc private func voteChanged(_ note: Notification) {
        guard let id = note.userInfo?["id"] as? Int, let result = note.userInfo?["result"] as? VoteResult else { return }
        apply(id, result)
    }

    func apply(_ id: Int, _ result: VoteResult) {}

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        pager.frame = view.bounds
        pager.fit(view.bounds.size)
        scrollView.frame = CGRect(origin: CGPoint(x: CGFloat(tabIndex) * view.bounds.width, y: 0), size: view.bounds.size)
        scrollView.verticalScrollIndicatorInsets = UIEdgeInsets(top: view.safeAreaInsets.top, left: 0, bottom: view.safeAreaInsets.bottom, right: 0)
        #if os(macOS)
        scrollView.overlap = view.safeAreaInsets.top + 24
        #endif
        measure()
    }

    override func viewIsAppearing(_ animated: Bool) {
        super.viewIsAppearing(animated)
        measure()
    }

    /// The text size and the width the page is laid out for.
    var fit: Zoom { Zoom(traitCollection, width: view.bounds.width) }
    private var fitted: Zoom?

    private func measure() {
        guard view.bounds.width > 0, case let fit = fit, fit != fitted else { return }
        fitted = fit
        resized()
        canvas.requestRender()
    }

    /// The text size or the width changed.
    func resized() {}

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        Session.shared.touch()
        canvas.requestRender()
        (navigationController as? Navigation)?.masthead.update()
        if refreshes { refresher.pulled(-scrollView.contentOffset.y, dragging: scrollView.isTracking) }
        #if os(macOS)
        canvas.afterDraw = { [weak self] in self?.hoverAgain() }
        #endif
        acknowledge()
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        revealComments = false
        canvas.pressedID = nil
        #if os(iOS)
        if refreshes { refresher.prepare() }
        #endif
    }

    #if os(iOS)
    func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint, targetContentOffset: UnsafeMutablePointer<CGPoint>) {
        guard refreshes, refresher.release() else { return }
        startRefresh()
        targetContentOffset.pointee.y = -refresher.rest
    }
    #endif

    // MARK: Refresh

    /// Reloads the page for a pull to refresh, and tells whether it worked.
    func refresh() async -> Bool { true }
    /// Forms hold what the member wrote, so they have nothing to reload.
    var refreshes: Bool { true }

    private func startRefresh() {
        scrollView.contentInset.top = refresher.rest
        canvas.requestRender()
        Task { [weak self] in
            guard let self else { return }
            refresher.finish(await refresh())
            canvas.requestRender()
        }
    }

    func reload(force: Bool = true) -> Bool {
        guard refreshes, refresher.release(force: force) else { return false }
        startRefresh()
        scrollView.setContentOffset(CGPoint(x: 0, y: -refresher.rest), animated: true)
        return true
    }

    #if os(iOS)
    override func accessibilityPerformMagicTap() -> Bool { reload() }
    #endif

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        #if os(iOS)
        traitOverrides.remove(UITraitDisplayScale.self)
        traitOverrides.remove(UITraitPreferredContentSizeCategory.self)
        #endif
    }

    override func didMove(toParent parent: UIViewController?) {
        super.didMove(toParent: parent)
        if parent == nil { tabs?.left() }
    }

    // MARK: Tabs

    func siblings() -> Tabs? {
        guard let address, case let paths = Tabs.paths(for: address), let i = paths.firstIndex(of: address) else { return nil }
        return Tabs(paths, self, at: i)
    }

    func join(_ tabs: Tabs, at index: Int) {
        self.tabs = tabs
        tabIndex = index
        pager.count = tabs.paths.count
        pager.index = index
    }

    /// Readies a sibling tab off screen, so it can be drawn mid-swipe.
    func prefetch(like page: CanvasViewController) {
        #if os(iOS)
        traitOverrides.displayScale = page.traitCollection.displayScale
        traitOverrides.preferredContentSizeCategory = page.traitCollection.preferredContentSizeCategory
        #endif
        view.frame = page.view.bounds
        view.layoutIfNeeded()
        begin(from: page)
    }

    func begin(from page: CanvasViewController) {}

    #if os(iOS)
    private func pages(_ pan: UIPanGestureRecognizer) -> Bool {
        guard jump == nil, !textHost.hasSelection, !scrollView.code.claims(pan), swipesTabs(pan) else { return false }
        return !(tabIndex == 0 && pan.velocity(in: view).x > 0 && (navigationController?.viewControllers.count ?? 0) > 1)
    }

    var canPageBack: Bool { pager.isScrollEnabled && pager.position > 0.001 }

    /// Tabs swipe only where the pages are, not on the chrome above them.
    func swipesTabs(_ pan: UIPanGestureRecognizer) -> Bool {
        guard !pager.isMoving, let page else { return true }
        return pan.location(in: view).y - pan.translation(in: view).y >= view.safeAreaInsets.top + page.chromeBottom - scrollView.contentOffset.y
    }

    #endif

    /// Scrolls a sibling so the shared chrome sits exactly where it does here: matched while the chrome shows, else past it and the collapsed masthead.
    func align(_ other: CanvasViewController) {
        guard let page, let theirs = other.page else { return }
        let reach = max(page.chromeReach, theirs.chromeReach), mine = max(0, scrollView.contentOffset.y), current = other.scrollView.contentOffset.y
        let target = mine < reach ? mine : max(current, reach + Masthead.shrink)
        guard abs(target - current) > 0.5 else { return }
        other.scrollView.reach(target)
        other.scrollView.contentOffset.y = target
    }

    private func shown(_ i: Int) -> CanvasViewController? { i == tabIndex ? self : tabs?.page(i, from: self) }

    private var jump: (from: Int, to: Int, start: CFTimeInterval)?
    private var wasAnimating = false

    /// Slides to a tapped tab. Like a far jump in Rally, only the two pages move, while the underline crosses every tab between.
    func slide(to i: Int) {
        guard let tabs, jump == nil, !pager.isMoving, let next = tabs.page(i, from: self) else { return }
        cancelOpening()
        #if os(macOS)
        tabs.show(i, from: self)
        #else
        guard !UIAccessibility.isReduceMotionEnabled else { return tabs.show(i, from: self) }
        highlight?.cancel()
        canvas.pressedID = nil
        scrollView.setContentOffset(scrollView.contentOffset, animated: false)
        scrollView.showsVerticalScrollIndicator = false
        align(next)
        jump = (tabIndex, i, 0)
        canvas.requestRender()
        #endif
    }

    private var isSliding: Bool { jump != nil || (tabs != nil && pager.isMoving) }

    /// The pages on screen, each with its offset in page widths, and the underline's tab position.
    private var slide: (pages: [(index: Int, offset: CGFloat)], tab: CGFloat) {
        if let jump {
            let t = min(1, (CACurrentMediaTime() - jump.start) / 0.32), eased = 1 - pow(1 - t, 3), direction: CGFloat = jump.to > jump.from ? 1 : -1
            return ([(jump.from, -direction * eased), (jump.to, direction * (1 - eased))], CGFloat(jump.from) + CGFloat(jump.to - jump.from) * eased)
        }
        guard tabs != nil, pager.isMoving else { return ([(tabIndex, 0)], CGFloat(tabIndex)) }
        let position = pager.position, low = Int(position.rounded(.down))
        return ([low, low + 1].filter { $0 >= 0 && $0 < pager.count && abs(CGFloat($0) - position) < 0.999 }.map { ($0, CGFloat($0) - position) }, min(max(0, position), CGFloat(pager.count - 1)))
    }

    func step(dt: Float, viewportPt: CGSize, safeArea: UIEdgeInsets, now: CFTimeInterval) -> Bool {
        var animating = false
        refresher.pixel = (Zoom(traitCollection).icon(2) * traitCollection.displayScale).rounded() / traitCollection.displayScale
        refresher.warm(scale: traitCollection.displayScale)
        if jump?.start == 0 { jump?.start = CACurrentMediaTime() }
        for (i, _) in slide.pages {
            guard let shown = shown(i) else { continue }
            if shown !== self { align(shown) }
            animating = (shown.page?.step(dt: dt, viewportPt: viewportPt, safeArea: safeArea, now: now) ?? false) || animating
            if shown.revealComments, let thread = shown.page as? ThreadScreen {
                let target = thread.chromeReach - thread.zoom.bar(87) - 1
                let limit = max(0, shown.scrollView.contentSize.height - viewportPt.height)
                let offset = min(target, limit)
                if shown.scrollView.contentOffset.y != offset { shown.scrollView.contentOffset.y = offset }
                if limit >= target { shown.revealComments = false }
            }
            animating = shown.refresher.step(shown.scrollView) || animating
        }
        if let jump, CACurrentMediaTime() - jump.start >= 0.32 {
            Task { @MainActor [weak self] in
                guard let self, self.jump != nil else { return }
                self.jump = nil
                scrollView.showsVerticalScrollIndicator = true
                tabs?.show(jump.to, from: self)
            }
        }
        defer { wasAnimating = animating || isSliding }
        return animating || isSliding || wasAnimating
    }

    func buildScene(ctx: RenderContext, viewportPt: CGSize, safeArea: UIEdgeInsets, scale: Float, isLightMode: Bool, activeTouchPt: CGPoint?, pressedID: String?) {
        guard let page else { return }
        guard isSliding else {
            page.buildScene(ctx: ctx, viewportPt: viewportPt, safeArea: safeArea, scale: scale, isLightMode: isLightMode, activeTouchPt: activeTouchPt, pressedID: pressedID)
            if refreshes { refresher.draw(ctx, width: viewportPt.width, top: safeArea.top, pull: -scrollView.contentOffset.y, scale: scale) }
            #if os(macOS)
            drawSelection(ctx)
            #endif
            return
        }
        let width = viewportPt.width, screen = CGRect(origin: .zero, size: viewportPt), slide = slide, offset = scrollView.contentOffset.y
        let away = slide.pages.first { $0.index == tabIndex }.map { min(1, abs($0.offset)) } ?? 1
        let pull = max(0, -offset) * (1 - away)
        for (i, offset) in slide.pages {
            guard let shown = shown(i), let other = shown.page else { continue }
            let shift = offset * width
            let band = CGRect(x: shift, y: 0, width: width, height: viewportPt.height).intersection(screen)
            guard !band.isEmpty else { continue }
            ctx.page(band, shift: shift, hits: shown === self)
            other.draw(ctx, viewportPt, top: safeArea.top + pull - max(0, shown.scrollView.contentOffset.y), isLightMode: isLightMode, pressedID: shown === self ? pressedID : nil)
            if shown === self {
                refresher.draw(ctx, width: width, top: safeArea.top, pull: pull, scale: scale)
            } else if pull > 0 {
                ctx.addRect(CGRect(x: 0, y: 0, width: width, height: safeArea.top + pull), fill: Theme.night)
            }
        }
        ctx.page(nil, shift: 0)
        page.chrome(ctx, viewportPt, top: safeArea.top + pull - max(0, offset), isLightMode: isLightMode, pressedID: pressedID, tab: slide.tab)
        let past = Float(min(1, max(0, (offset - page.chromeHeight) / 30)))
        Masthead.edge(ctx, safeArea: safeArea, offset: offset, tint: Theme.night + (ctx.clearColor - Theme.night) * past)
    }

    func handleTap(id: String, pointPt: CGPoint) {
        switch id {
        case "search": toggleSearch()
        case "inbox": show(Self.inbox)
        case "submit": submit()
        case "chat": show("/chat")
        case _ where id.hasPrefix("nav."):
            if let n = Int(id.dropFirst(4)) { switchTab(["/", "/new", "/comments", "/communities"][n]) }
        default: page?.handleTap(id: id, pointPt: pointPt)
        }
    }

    /// Opens search in place: its page takes over without a push, and draws this one below until the bar has slid out.
    func toggleSearch() {
        guard let navigationController, navigationController.topViewController === self, navigationController.transitionCoordinator == nil,
              presentedViewController == nil, !isSliding else { return }
        Dropdown.open = nil
        cancelOpening()
        textHost.clear()
        scrollView.setContentOffset(scrollView.contentOffset, animated: false)
        let search = HomeViewController(search: Search(over: self))
        navigationController.pushViewController(search, animated: false)
        search.swapIn()
    }

    /// Draws right away after an unanimated swap, so no frame shows the page unfinished.
    func swapIn() {
        guard let navigationController else { return }
        navigationController.view.layoutIfNeeded()
        view.setNeedsLayout()
        view.layoutIfNeeded()
        canvas.renderNow()
        (navigationController as? Navigation)?.masthead.update()
        UIAccessibility.post(notification: .screenChanged, argument: nil)
    }

    // MARK: Touch

    #if os(iOS)
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        touchedWhileGliding = scrollView.isDecelerating || isSliding || scrollView.code.isDecelerating || scrollView.code.stopped == touch.timestamp || scrollView.stopped == touch.timestamp
        touchedWhileSelecting = textHost.hasSelection
        return true
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        other is UITapGestureRecognizer && other.view === textHost
    }
    #endif

    func hit(_ point: CGPoint) -> HitRegion? { canvas.lastScene?.hitTest(pointPt: point) }

    func region(_ point: CGPoint) -> HitRegion? { hit(point) ?? canvas.lastScene?.hitTest(pointPt: point, includeNonInteractive: true) }

    #if os(iOS)
    @objc private func tapped(_ tap: UITapGestureRecognizer) {
        guard !touchedWhileGliding else { return }
        if touchedWhileSelecting || textHost.hasSelection { return textHost.clear() }
        let point = tap.location(in: canvas)
        guard let id = region(point)?.id else {
            view.endEditing(true)
            return
        }
        highlight?.cancel()
        isFlashing = true
        canvas.pressedID = id
        handleTap(id: id, pointPt: point)
        canvas.requestRender()
        flash?.cancel()
        flash = Task {
            try? await Task.sleep(for: .milliseconds(120))
            if Task.isCancelled { return }
            isFlashing = false
            canvas.pressedID = nil
        }
    }

    private func touched(_ touch: UITouch?) {
        if touch != nil { revealComments = false }
        highlight?.cancel()
        guard !isFlashing else { return }
        canvas.pressedID = nil
        guard let touch, !scrollView.isDecelerating, !textHost.hasSelection, let id = hit(touch.location(in: canvas))?.id else { return }
        highlight = Task {
            try? await Task.sleep(for: .milliseconds(70))
            if !Task.isCancelled, !scrollView.isDragging { canvas.pressedID = id }
        }
    }

    @objc private func hovered(_ hover: UIHoverGestureRecognizer) {
        guard !isFlashing else { return }
        let isOver = hover.state == .began || hover.state == .changed
        let id = isOver && !scrollView.isDragging && !scrollView.isDecelerating ? hit(hover.location(in: canvas))?.id : nil
        if canvas.pressedID != id { canvas.pressedID = id }
    }
    #endif

    // MARK: Selection

    #if os(iOS)
    private func textTarget(at point: CGPoint) -> UIView? {
        guard !scrollView.isDragging, !scrollView.isDecelerating, !textHost.hasSelection,
              let region = region(scrollView.convert(point, to: canvas)), !region.isInteractive,
              let body = page?.selectable(region.id), body.contains(point) else { return nil }
        if textHost.id != region.id { textHost.show(region.id, body.text) }
        textHost.shifts = body.shifts
        textHost.frame = body.frame
        return textHost
    }
    #endif

    private func code(_ id: String, _ matches: (Int, CGRect) -> Bool) -> CodeBlock? {
        guard let body = page?.selectable(id) else { return nil }
        for (n, code) in body.ink.codes.enumerated() {
            let frame = code.rect.offsetBy(dx: body.frame.minX, dy: body.frame.minY)
            if matches(n, frame) { return CodeBlock(id: id, index: n, frame: frame, width: code.width, offset: body.shifts[n]) }
        }
        return nil
    }

    func code(at point: CGPoint) -> CodeBlock? {
        region(scrollView.space.convert(point, to: canvas)).flatMap { code($0.id) { $1.contains(point) } }
    }

    private func codeMoved(_ block: CodeBlock, to offset: CGFloat) {
        page?.scrollCode(block, to: offset)
        if textHost.id == block.id, let shifts = page?.selectable(block.id)?.shifts { textHost.shifts = shifts }
        canvas.requestRender()
    }

    func layoutChanged() {
        if let block = scrollView.code.block { scrollView.code.follow(code(block.id) { n, _ in n == block.index }) }
        guard let id = textHost.id else { return }
        if let frame = page?.selectable(id)?.frame, frame.size == textHost.frame.size {
            if frame != textHost.frame { textHost.frame = frame }
        } else {
            textHost.clear()
        }
    }

    // MARK: Links

    /// Opens the unread replies if there are any, like the site.
    private static var inbox: String {
        if case .member(let account) = Session.shared.state, account.unread > 0 { "/replies?show=unread" } else { "/replies?show=comments" }
    }

    static func item(_ id: Int) -> URL { Site.item(id) }

    fileprivate enum Route {
        case page(String)
        case thread(Int, comment: Int?, newest: Bool)

        init?(_ url: URL) {
            guard ["http", "https"].contains(url.scheme?.lowercased()), let host = url.host()?.lowercased(), let site = MZClient.site.host(),
                  host == site || host == "www." + site else { return nil }
            let path = url.pathComponents.dropFirst().map { $0 }, query = URLComponents(url: url, resolvingAgainstBaseURL: true)?.queryItems ?? []
            let show = query.count == 1 && query[0].name == "show" ? query[0].value : nil
            func scoped(_ kind: String, _ modes: [String]) -> Self? {
                guard path.count == 2, query.isEmpty || modes.contains(show ?? ""),
                      let name = path[1].addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-_."))) else { return nil }
                return .page("/\(kind)/\(name)" + (show.map { "?show=\($0)" } ?? ""))
            }
            switch path.first {
            case nil where query.isEmpty: self = .page("/")
            case "new" where path.count == 1 && query.isEmpty: self = .page("/new")
            case "comments" where path.count == 1 && query.isEmpty: self = .page("/comments")
            case "chat" where path.count == 1 && query.isEmpty: self = .page("/chat")
            case "communities" where path.count == 1 && query.isEmpty: self = .page("/communities")
            case "following" where path.count == 1 && query.isEmpty: self = .page("/following")
            case "saved" where path.count == 1 && query.isEmpty: self = .page("/saved")
            case "account" where path.count == 1 && query.isEmpty: self = .page(url.fragment() == "avatar" ? "/account#avatar" : "/account")
            case "account" where path == ["account", "streetcred"] && query.isEmpty: self = .page("/account/streetcred")
            case "activity" where path.count == 1 && query.isEmpty: self = .page("/activity")
            case "replies" where path.count == 1:
                let show = query.first { $0.name == "show" }?.value ?? "all"
                guard ["unread", "comments", "subscribed", "all"].contains(show) else { return nil }
                self = .page("/replies?show=" + show + (query.contains { $0.name == "manage" } ? "&manage=1" : ""))
            case "search" where path.count == 1:
                // Unlike URLComponents, the site's links write spaces as pluses.
                let words = url.query(percentEncoded: true).flatMap { URLComponents(string: "?" + $0.replacing("+", with: "%20")) }?.queryItems?.first { $0.name == "q" }?.value
                self = .page(words.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : MZClient.search($0) } ?? "/search")
            case "s":
                guard let route = scoped("s", ["new", "comments"]) else { return nil }
                self = route
            case "u":
                guard let route = scoped("u", ["stories", "comments"]) else { return nil }
                self = route
            case "item" where path.count >= 2 && path.last != "rss":
                guard let id = Int(path[1]) else { return nil }
                let anchor = url.fragment().flatMap { $0.hasPrefix("c") ? Int($0.dropFirst()) : nil }
                self = .thread(id, comment: anchor ?? query.first { $0.name == "focus" || $0.name == "comment" }?.value.flatMap { Int($0) },
                               newest: anchor == nil && query.contains { $0.name == "show" && $0.value == "new" })
            default: return nil
            }
        }
    }

    func open(_ url: URL) {
        opening?.cancel()
        switch Route(url) {
        case .page(let path): show(path)
        case .thread(let id, let comment, let newest):
            guard !showInPlace(id, comment: comment, newest: newest) else { return }
            opening = Task { [weak self] in
                let header = try? await Self.header(id), story = header?.story
                guard let self, !Task.isCancelled, navigationController?.topViewController === self,
                      navigationController?.transitionCoordinator == nil, presentedViewController == nil else { return }
                if let story {
                    let thread = ThreadViewController(story: story, comment: comment, newest: newest, duplicate: header?.duplicate)
                    thread.revealComments = url.fragment() == "comments"
                    navigationController?.pushViewController(thread, animated: true)
                } else {
                    browse(url)
                }
            }
        case nil: browse(url)
        }
    }

    func showInPlace(_ id: Int, comment: Int?, newest: Bool) -> Bool { false }

    func cancelOpening() { opening?.cancel() }

    /// Like the banner's form: the button flips at once and settles on what the site answers.
    func toggleSubscription(_ name: String, busy: @escaping (Bool) -> Void) {
        guard !isSubscribing else { return }
        guard case .member(let account) = Session.shared.state else { return logIn() }
        let follow = !account.followed.contains(name), epoch = Session.shared.epoch
        Session.shared.follow(name, follow)
        isSubscribing = true
        busy(true)
        Task {
            defer {
                isSubscribing = false
                busy(false)
            }
            do {
                let data = try await MZClient().subscribe(name, follow, csrf: account.csrf)
                if let viewer = try? await Self.viewer(data) { Session.shared.receive(viewer, from: epoch) }
            } catch {
                guard epoch == Session.shared.epoch else { return }
                Session.shared.follow(name, !follow)
                if case ClientError.refused(let notice) = error { toast?.show(notice) } else { toast?.show("Please try again.") }
            }
        }
    }

    @concurrent private static func viewer(_ data: Data) async throws -> Viewer { try MZParser.viewer(data) }

    var toast: Toast? { (navigationController as? Navigation)?.toast ?? (navigationController as? Sheet)?.toast }

    /// Says why the site turned something down, or that it could not be reached.
    private static weak var rulesDialog: Dialog?
    private static var acceptedRules: RulesUpdate?
    private var unansweredRules: RulesUpdate?

    /// Shows the rules the site wants accepted, if they are why a page did not load.
    func askRules(_ error: any Error) {
        guard case ParseError.rules(let rules) = error, rules != Self.acceptedRules else { return }
        unansweredRules = rules
        askRules()
    }

    private func askRules() {
        guard let rules = unansweredRules, Self.rulesDialog == nil, view.window != nil, let navigationController, navigationController.topViewController === self else { return }
        let paragraphs = rules.paragraphs.map { $0.map { Markdown.Span(text: $0.text, style: $0.isBold ? .bold : [], link: $0.link.flatMap { URL(string: $0, relativeTo: MZClient.site)?.absoluteURL }) } }
        Self.rulesDialog = Dialog.show(in: navigationController.stage, title: rules.title, paragraphs: paragraphs, actions: [Dialog.Action(title: "Not now") { [weak self] in self?.unansweredRules = nil }, Dialog.Action(title: rules.button) { [weak self] in
            self?.unansweredRules = nil
            Task {
                do {
                    try await MZClient().accept(rules)
                    Self.acceptedRules = rules
                    NotificationCenter.default.post(name: Session.viewerChanged, object: nil)
                } catch { self?.fail(error) }
            }
        }], open: { [weak self] url in
            self?.open(url)
            return Route(url) == nil
        })
    }

    func fail(_ error: any Error, unsure: String = "Connection interrupted. Please try again.") {
        Self.fail(error, unsure: unsure, on: toast, from: self)
    }

    static func fail(_ error: any Error, unsure: String, on toast: Toast?, from page: CanvasViewController?) {
        if let page { Haptics.fail(page.view) }
        switch error {
        case ClientError.refused(let notice): toast?.show(notice)
        case ClientError.status, ClientError.wait: toast?.show("Please try again.")
        default: toast?.show(unsure)
        }
    }

    func logIn() { present(LoginViewController().framed, animated: true) }

    func confirmLogOut() {
        Dialog.show(in: view.topmost, title: "Log out?", paragraphs: [[Markdown.Span(text: "You’ll need your access key to log in again.")]],
                    actions: [Dialog.Action(title: "Cancel"), Dialog.Action(title: "Log out") { [weak self] in
                        self?.navigationController?.popToRootViewController(animated: true)
                        Session.shared.logOut()
                    }])
    }

    func showAccount() {
        guard case .member(let account) = Session.shared.state else { return }
        show("/u/" + account.name)
    }

    static func page(_ path: String) -> CanvasViewController {
        if path == "/communities" { return CommunitiesViewController() }
        if path == "/chat" { return ChatViewController() }
        if path == "/account/streetcred" { return LedgerViewController() }
        if path.hasPrefix("/account") { return AccountViewController(editing: path.hasSuffix("#avatar")) }
        guard path.split(separator: "?").first == "/search" else { return HomeViewController(path: path) }
        return HomeViewController(search: Search(query: URLComponents(string: path)?.queryItems?.first { $0.name == "q" }?.value))
    }

    private func show(_ path: String) {
        guard let navigationController else { return }
        if path.hasPrefix("/account") || path == "/chat", case .guest = Session.shared.state { return logIn() }
        if address == path { return scrollView.setContentOffset(.zero, animated: true) }
        if let i = tabs?.paths.firstIndex(of: path) { return slide(to: i) }
        if path == "/chat", let chat = navigationController.viewControllers.last(where: { $0 is ChatViewController }) {
            navigationController.popToViewController(chat, animated: true)
            return
        }
        // One account page at a time, as it may hold unsaved changes.
        if path.hasPrefix("/account"), !path.hasPrefix("/account/"), let account = navigationController.viewControllers.last(where: { $0 is AccountViewController }) as? AccountViewController {
            navigationController.popToViewController(account, animated: true)
            if path.hasSuffix("#avatar") { account.edit() }
            return
        }
        if (navigationController.viewControllers.first as? CanvasViewController)?.address == path {
            navigationController.popToRootViewController(animated: true)
        } else {
            navigationController.pushViewController(Self.page(path), animated: true)
        }
    }

    /// Tabs swap pages in place. Inside a community or a profile they keep the rest of the stack.
    func switchTab(_ path: String) {
        guard let navigationController else { return }
        guard address != path else {
            scrollView.setContentOffset(.zero, animated: true)
            return
        }
        if let i = tabs?.paths.firstIndex(of: path) { return slide(to: i) }
        func base(_ path: String?) -> Substring? { path?.split(separator: "?").first.flatMap { $0.hasPrefix("/s/") || $0.hasPrefix("/u/") || $0 == "/replies" ? $0 : nil } }
        var stack = navigationController.viewControllers
        if let mine = base(address), mine == base(path) {
            stack[stack.count - 1] = Self.page(path)
        } else if let match = stack.last(where: { ($0 as? CanvasViewController)?.address == path }) {
            navigationController.popToViewController(match, animated: true)
            return
        } else {
            stack = [Self.page(path)]
        }
        navigationController.setViewControllers(stack, animated: false)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        view.endEditing(true)
        Dropdown.open = nil
        #if os(macOS)
        press?.scrolling?.invalidate()
        press = nil
        #endif
    }

    // MARK: Keyboard

    /// Whether the page makes room for the keyboard by scrolling further.
    var insetsKeyboard: Bool { true }

    /// How much of the page the keyboard covers.
    private(set) var covered: CGFloat = 0

    #if os(iOS)
    @objc private func keyboardMoved(_ note: Notification) {
        guard isViewLoaded, let window = view.window, let frame = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue else { return }
        let local = view.convert(window.convert(frame, from: window.screen.coordinateSpace), from: window), isShown = note.name != UIResponder.keyboardWillHideNotification
        covered = isShown ? max(0, view.bounds.maxY - local.minY) : 0
        if insetsKeyboard { inset(max(0, covered - view.safeAreaInsets.bottom)) }
        let duration = note.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? TimeInterval ?? 0.25
        let curve = note.userInfo?[UIResponder.keyboardAnimationCurveUserInfoKey] as? UInt ?? 7
        keyboardChanged(duration, [UIView.AnimationOptions(rawValue: curve << 16), .beginFromCurrentState, .overrideInheritedDuration, .overrideInheritedCurve])
        if covered > 0 { revealCaret(animated: true) }
        canvas.requestRender()
    }


    /// UIKit would animate the fields to a new offset at once, ahead of what Metal draws. A scroll moves both.
    private func inset(_ bottom: CGFloat) {
        let offset = scrollView.contentOffset
        UIView.performWithoutAnimation {
            scrollView.contentInset.bottom = bottom
            if scrollView.contentOffset != offset { scrollView.contentOffset = offset }
        }
        let limit = max(0, scrollView.contentSize.height + bottom - scrollView.bounds.height)
        if offset.y > limit, !scrollView.isTracking { scrollView.setContentOffset(CGPoint(x: 0, y: limit), animated: true) }
    }
    #endif

    /// The field being edited, and as much below it as should stay in view, in the scroll view's coordinates.
    var typing: (field: any FormField, bottom: CGFloat)? { nil }

    /// Puts a form's field on this page. Sibling pages share one form, which follows the page on screen.
    func host(_ composer: Composer) {
        guard composer.field.superview !== scrollView.space else { return }
        composer.field.edited()
        composer.changed = { [weak self] in self?.formChanged() }
        composer.ticked = { [weak self] in self?.canvas.requestRender() }
        host(composer.field)
    }

    func host(_ field: any FormField) {
        scrollView.addSubview(field)
        #if os(iOS)
        // A sheet can't be dragged down while the keyboard follows the finger.
        scrollView.keyboardDismissMode = navigationController is Sheet ? .onDrag : .interactive
        #endif
        canvas.accessibleViews = scrollView.space.subviews.filter { $0 is any FormField || $0 is UISlider }
        field.moved = { [weak self] in
            // The form grows first, so the caret is measured where it ends up.
            self?.canvas.renderNow()
            self?.revealCaret()
        }
    }

    func formChanged() { canvas.requestRender() }

    #if os(iOS)
    func keyboardChanged(_ duration: TimeInterval, _ options: UIView.AnimationOptions) { navigationController?.view.setNeedsLayout() }
    #endif

    func edit(_ post: Post) { present(FormViewController.sheet(.edit(post), over: self), animated: true) }

    /// The community the page is in, which Submit posts to. Empty for Home.
    var community: String { "" }

    private func submit() {
        guard case .member = Session.shared.state else { return logIn() }
        present(Sheet(WriterViewController(StoryForm(community: community), over: self), heading: ("Writing in", Site.scope(community))), animated: true)
    }

    func revealCaret(animated: Bool = false) {
        guard let (field, bottom) = typing, let caret = field.caret(in: scrollView.space), !scrollView.isTracking else { return }
        let top = scrollView.contentOffset.y + view.safeAreaInsets.top + 8, floor = scrollView.contentOffset.y + view.bounds.height - max(covered, view.safeAreaInsets.bottom) - 8
        var delta: CGFloat = 0
        // A form that fits stays whole, with its buttons. Otherwise the caret leads.
        let wanted = bottom - caret.minY < floor - top ? max(bottom, caret.maxY) : caret.maxY
        if wanted > floor { delta = wanted - floor } else if caret.minY < top { delta = caret.minY - top }
        guard abs(delta) > 1 else { return }
        scrollView.setContentOffset(CGPoint(x: 0, y: max(0, scrollView.contentOffset.y + delta)), animated: animated || abs(delta) > 60)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        opening?.cancel()
        jump = nil
    }

    isolated deinit { opening?.cancel() }

    @concurrent static func header(_ id: Int) async throws -> ThreadHeader? {
        struct Found: Error { let header: ThreadHeader }
        do {
            try await MZClient().thread(id, isolation: nil) { if case .header(let header) = $0 { throw Found(header: header) } }
        } catch let found as Found {
            return found.header
        }
        return nil
    }

    func browse(_ url: URL) {
        guard presentedViewController == nil else { return }
        if ["http", "https"].contains(url.scheme?.lowercased()) {
            #if os(iOS)
            let safari = SFSafariViewController(url: url)
            safari.delegate = self
            present(safari, animated: true)
            #else
            UIApplication.shared.open(url)
            #endif
        } else {
            UIApplication.shared.open(url)
        }
    }

    #if os(iOS)
    func safariViewControllerDidFinish(_ controller: SFSafariViewController) { Session.shared.opened() }
    #endif

    func share(_ url: URL, from id: String) {
        #if os(macOS)
        share(url, at: frame(of: id) ?? CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1))
        #else
        let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        sheet.popoverPresentationController?.sourceView = view
        sheet.popoverPresentationController?.sourceRect = frame(of: id) ?? view.bounds
        present(sheet, animated: true)
        #endif
    }

    // MARK: Replies

    private var reading: Task<Void, Never>?
    private var settles = ContinuousClock.now

    /// Replies on screen that the member has not seen.
    var unreadInView: [Int] { [] }

    func read(_ ids: Set<Int>) {}

    /// Lets quick scrolling settle before acknowledging what came into view.
    func acknowledge(after delay: Duration = .milliseconds(750)) {
        guard case .member(let account) = Session.shared.state, account.unread > 0 else { return }
        settles = .now + delay
        guard reading == nil else { return }
        reading = Task { [weak self] in
            while let settles = self?.settles, settles > .now { try? await Task.sleep(until: settles) }
            guard let self else { return }
            let settled = settles, hasMore = await markRead()
            reading = nil
            if hasMore || settles != settled { acknowledge(after: delay) }
        }
    }

    /// Tells whether replies in view are still unread after a batch went through.
    private func markRead() async -> Bool {
        guard case .member(let account) = Session.shared.state, navigationController?.topViewController === self, UIApplication.shared.applicationState == .active else { return false }
        let ids = Array(unreadInView.prefix(100)), epoch = Session.shared.epoch
        guard !ids.isEmpty, let left = try? await MZClient().markRead(ids, csrf: account.csrf), epoch == Session.shared.epoch else { return false }
        Session.shared.update(unread: left)
        read(Set(ids))
        return !unreadInView.isEmpty
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if unansweredRules == Self.acceptedRules { unansweredRules = nil }
        askRules()
        acknowledge()
    }

    // MARK: Menus

    private func fullFrame(of ids: [String]) -> CGRect? {
        let all = canvas.lastScene?.hitRegions.filter { ids.contains($0.id) }.map(\.rectPt) ?? []
        guard var rect = all.first else { return nil }
        for other in all.dropFirst() { rect = rect.union(other) }
        return rect
    }

    private func frame(of id: String) -> CGRect? {
        let rect = fullFrame(of: [id])?.intersection(view.bounds.inset(by: UIEdgeInsets(top: view.safeAreaInsets.top, left: 0, bottom: 0, right: 0)))
        return rect?.isEmpty == false ? rect : nil
    }

    #if os(iOS)
    private func preview(of ids: [String]) -> (view: UIView, rect: CGRect)? {
        guard let page, var rect = fullFrame(of: ids) else { return nil }
        let room = view.bounds.inset(by: view.safeAreaInsets), height = min(rect.height, room.height)
        rect.origin.y = min(max(rect.minY, room.minY), rect.maxY - height)
        rect.size.height = height
        rect = rect.intersection(CGRect(x: 0, y: rect.minY, width: view.bounds.width, height: height))
        guard !rect.isEmpty else { return nil }
        let scale = traitCollection.displayScale, size = CGSize(width: view.bounds.width, height: rect.height), ctx = RenderContext(atlas: canvas.renderContext.atlas)
        ctx.beginFrame(viewportPt: size, scale: Float(scale), isLightMode: canvas.isLightMode)
        page.draw(ctx, size, top: view.safeAreaInsets.top - scrollView.contentOffset.y - rect.minY, isLightMode: canvas.isLightMode, pressedID: nil)
        let crop = CGRect(x: rect.minX * scale, y: 0, width: rect.width * scale, height: rect.height * scale).integral
        guard let image = try? canvas.compositor.encodeOffscreen(scene: ctx.finishScene()).image.cropping(to: crop),
              let image = image.copy(colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!) else { return nil }
        let imageView = UIImageView(image: UIImage(cgImage: image, scale: scale, orientation: .up))
        imageView.frame.size = rect.size
        return (imageView, rect)
    }
    #endif

    func title(_ item: Menu.Item) -> (title: String, symbol: String) {
        switch item {
        case .open: ("Open", "text.bubble")
        case .copyLink: ("Copy Link", "link")
        case .share: ("Share…", "square.and.arrow.up")
        case .copyText: ("Copy Text", "doc.on.doc")
        case .browse: ("Open Link", "safari")
        case .tap(_, let title, let symbol): (title, symbol)
        }
    }

    func run(_ item: Menu.Item, from id: String) {
        switch item {
        case .open: page?.handleTap(id: id, pointPt: .zero)
        case .copyLink(let url): UIPasteboard.general.url = url
        case .share(let url): share(url, from: id)
        case .copyText(let text): UIPasteboard.general.string = text
        case .browse(let url):
            page?.browsed(id)
            open(url)
        case .tap(let id, _, _): page?.handleTap(id: id, pointPt: .zero)
        }
        canvas.requestRender()
    }

    #if os(iOS)
    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        guard !textHost.hasSelection, let region = region(interaction.location(in: canvas)), let menu = page?.menu(for: region.id),
              region.isInteractive || page?.selectable(region.id)?.contains(interaction.location(in: scrollView)) != true else { return nil }
        let id = region.id
        menuRegions = menu.regions.isEmpty ? [id] : menu.regions
        return UIContextMenuConfiguration(identifier: id as NSString, actionProvider: { [weak self] _ in
            UIMenu(children: menu.items.map { item in
                let (title, symbol) = self?.title(item) ?? ("", "")
                return UIAction(title: title, image: UIImage(systemName: symbol)) { _ in self?.run(item, from: id) }
            })
        })
    }

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configuration: UIContextMenuConfiguration,
                                highlightPreviewForItemWithIdentifier identifier: any NSCopying) -> UITargetedPreview? {
        guard let (preview, rect) = preview(of: menuRegions) else { return nil }
        canvas.pressedID = nil
        let lines = (canvas.lastScene?.hitRegions ?? []).filter { $0.role == .link && menuRegions.contains($0.id) }
            .map { $0.rectPt.offsetBy(dx: -rect.minX, dy: -rect.minY) }
        let parameters = lines.isEmpty ? UIPreviewParameters() : UIPreviewParameters(textLineRects: lines.map(NSValue.init(cgRect:)))
        if lines.isEmpty {
            parameters.visiblePath = UIBezierPath(roundedRect: preview.bounds, cornerRadius: 8)
        } else {
            let mask = CAShapeLayer(), path = CGMutablePath(), paper = (canvas.isLightMode ? Theme.light : Theme.dark).paper
            path.addRects(lines.map { $0.insetBy(dx: -1, dy: 0) })
            mask.path = path
            preview.layer.mask = mask
            parameters.backgroundColor = UIColor(red: CGFloat(paper.x), green: CGFloat(paper.y), blue: CGFloat(paper.z), alpha: 1)
        }
        let center = canvas.convert(CGPoint(x: rect.midX, y: rect.midY), to: scrollView)
        return UITargetedPreview(view: preview, parameters: parameters, target: UIPreviewTarget(container: scrollView, center: center))
    }
    #endif

    // MARK: VoiceOver

    #if os(iOS)
    private func accessibilityActions(for id: String) -> [UIAccessibilityCustomAction] {
        (page?.menu(for: id)?.items ?? []).compactMap { item in
            if case .open = item { return nil }
            return UIAccessibilityCustomAction(name: title(item).title) { [weak self] _ in
                self?.run(item, from: id)
                return true
            }
        }
    }

    #else
    private func accessibilityActions(for id: String) -> [NSAccessibilityCustomAction] {
        (page?.menu(for: id)?.items ?? []).compactMap { item in
            if case .open = item { return nil }
            return NSAccessibilityCustomAction(name: title(item).title) { [weak self] in
                self?.run(item, from: id)
                return true
            }
        }
    }
    #endif

    /// The part of the screen that scrolls clear of the bars.
    var readable: CGRect { view.bounds.inset(by: view.safeAreaInsets) }

    private func move(to y: CGFloat) -> Bool {
        let low = refreshes ? 0 : -scrollView.contentInset.top, target = min(max(low, y), max(low, scrollView.contentSize.height + (refreshes ? 0 : scrollView.contentInset.bottom) - scrollView.bounds.height))
        guard abs(target - scrollView.contentOffset.y) > 1 else { return false }
        scrollView.setContentOffset(CGPoint(x: 0, y: target), animated: false)
        moved()
        canvas.renderNow()
        return true
    }

    #if os(iOS)
    private func scroll(_ direction: UIAccessibilityScrollDirection) -> Bool {
        if direction == .left || direction == .right {
            guard let tabs, case let i = tabIndex + (direction == .left ? 1 : -1), tabs.paths.indices.contains(i) else { return false }
            tabs.show(i, from: self)
            return true
        }
        let step = readable.height * 0.85
        let moved = switch direction {
        case .down, .previous: move(to: scrollView.contentOffset.y - step)
        case .up, .next: move(to: scrollView.contentOffset.y + step)
        default: false
        }
        if moved { UIAccessibility.post(notification: .pageScrolled, argument: nil) }
        return moved
    }
    #endif

    /// Whether what VoiceOver moved to scrolls with the page.
    func scrolls(_ rect: CGRect) -> Bool { true }
    /// The page has moved without a finger on it.
    func moved() {}

    private func reveal(_ rect: CGRect) {
        Session.shared.touch()
        guard scrolls(rect) else { return }
        let room = readable, offset = scrollView.contentOffset.y
        if rect.minY < room.minY || (rect.maxY > room.maxY && rect.minY > room.midY) {
            if move(to: offset + rect.minY - room.minY - 20) { UIAccessibility.post(notification: .layoutChanged, argument: nil) }
        }
    }

    override func accessibilityPerformEscape() -> Bool {
        if textHost.hasSelection {
            textHost.clear()
            return true
        }
        guard let navigationController, navigationController.viewControllers.count > 1 else { return false }
        navigationController.popViewController(animated: true)
        return true
    }
}
