import MZCore
import SafariServices
import UIKit
import ZeroKitCore
import ZeroKitIOS

protocol CanvasPage: ZeroKitIOSPageController {
    func draw(_ ctx: RenderContext, _ viewportPt: CGSize, top: CGFloat, isLightMode: Bool, pressedID: String?)
    func menu(for id: String) -> Menu?
    func browsed(_ id: String)
    func selectable(_ id: String) -> Selectable?
    func scrollCode(_ block: CodeBlock, to offset: CGFloat)
}

extension CanvasPage {
    func browsed(_ id: String) {}
    func selectable(_ id: String) -> Selectable? { nil }
    func scrollCode(_ block: CodeBlock, to offset: CGFloat) {}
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

final class CanvasScrollView: UIScrollView {
    var target: (CGPoint) -> UIView? = { _ in nil }
    let code = CodeScroll()

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === panGestureRecognizer, code.claims(panGestureRecognizer) { return false }
        return super.gestureRecognizerShouldBegin(gestureRecognizer)
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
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

class CanvasViewController: UIViewController, UIScrollViewDelegate, UIGestureRecognizerDelegate, UIContextMenuInteractionDelegate, SFSafariViewControllerDelegate {
    let canvas = try! ZeroKitIOSCanvasView { name, size, _, scale in
        MainActor.assumeIsolated { Sprites.rasterize(name, size, scale) }
    }
    let scrollView = CanvasScrollView()
    private let textHost = TextHost()
    private var highlight: Task<Void, Never>?
    private var flash: Task<Void, Never>?
    private var isFlashing = false
    private var touchedWhileGliding = false
    private var touchedWhileSelecting = false
    private var menuRegions: [String] = []
    private var opening: Task<Void, Never>?

    var page: (any CanvasPage)? { canvas.controller as? any CanvasPage }
    var subtitle: String? { nil }
    var address: String? { nil }
    var isSelecting: Bool { textHost.hasSelection }

    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }

    override func loadView() { view = canvas }

    override func viewDidLoad() {
        super.viewDidLoad()
        scrollView.delegate = self
        scrollView.alwaysBounceVertical = true
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.automaticallyAdjustsScrollIndicatorInsets = false
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        tap.delegate = self
        scrollView.addGestureRecognizer(tap)
        scrollView.touched = { [weak self] in self?.touched($0) }
        scrollView.addInteraction(UIContextMenuInteraction(delegate: self))
        scrollView.target = { [weak self] in self?.textTarget(at: $0) }
        scrollView.addSubview(textHost)
        scrollView.addSubview(scrollView.code)
        scrollView.addGestureRecognizer(scrollView.code.panGestureRecognizer)
        scrollView.code.find = { [weak self] in self?.code(at: $0) }
        scrollView.code.moved = { [weak self] in self?.codeMoved($0, to: $1) }
        view.addSubview(scrollView)
        canvas.onAccessibilityScroll = { [weak self] in self?.scroll($0) ?? false }
        canvas.onAccessibilityFocus = { [weak self] in self?.reveal($0) }
        canvas.accessibilityActions = { [weak self] in self?.accessibilityActions(for: $0) ?? [] }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        scrollView.frame = view.bounds
        scrollView.verticalScrollIndicatorInsets = view.safeAreaInsets
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        Session.shared.touch()
        canvas.requestRender()
        (navigationController as? Navigation)?.masthead.update()
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) { canvas.pressedID = nil }

    // MARK: Touch

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        touchedWhileGliding = scrollView.isDecelerating || scrollView.code.isDecelerating || scrollView.code.stopped == touch.timestamp
        touchedWhileSelecting = textHost.hasSelection
        return true
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        other is UITapGestureRecognizer && other.view === textHost
    }

    private func hit(_ point: CGPoint) -> HitRegion? { canvas.lastScene?.hitTest(pointPt: point) }

    private func region(_ point: CGPoint) -> HitRegion? { hit(point) ?? canvas.lastScene?.hitTest(pointPt: point, includeNonInteractive: true) }

    @objc private func tapped(_ tap: UITapGestureRecognizer) {
        guard !touchedWhileGliding else { return }
        if touchedWhileSelecting || textHost.hasSelection { return textHost.clear() }
        let point = tap.location(in: canvas)
        guard let id = region(point)?.id else { return }
        highlight?.cancel()
        isFlashing = true
        canvas.pressedID = id
        page?.handleTap(id: id, pointPt: point)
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
        highlight?.cancel()
        guard !isFlashing else { return }
        canvas.pressedID = nil
        guard let touch, !scrollView.isDecelerating, !textHost.hasSelection, let id = hit(touch.location(in: canvas))?.id else { return }
        highlight = Task {
            try? await Task.sleep(for: .milliseconds(70))
            if !Task.isCancelled, !scrollView.isDragging { canvas.pressedID = id }
        }
    }

    // MARK: Selection

    private func textTarget(at point: CGPoint) -> UIView? {
        guard !scrollView.isDragging, !scrollView.isDecelerating, !textHost.hasSelection,
              let region = region(scrollView.convert(point, to: canvas)), !region.isInteractive,
              let body = page?.selectable(region.id), body.contains(point) else { return nil }
        if textHost.id != region.id { textHost.show(region.id, body.text) }
        textHost.shifts = body.shifts
        textHost.frame = body.frame
        return textHost
    }

    private func code(_ id: String, _ matches: (Int, CGRect) -> Bool) -> CodeBlock? {
        guard let body = page?.selectable(id) else { return nil }
        for (n, code) in body.ink.codes.enumerated() {
            let frame = code.rect.offsetBy(dx: body.frame.minX, dy: body.frame.minY)
            if matches(n, frame) { return CodeBlock(id: id, index: n, frame: frame, width: code.width, offset: body.shifts[n]) }
        }
        return nil
    }

    private func code(at point: CGPoint) -> CodeBlock? {
        region(scrollView.convert(point, to: canvas)).flatMap { code($0.id) { $1.contains(point) } }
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
            case "communities" where path.count == 1 && query.isEmpty: self = .page("/communities")
            case "s":
                guard let route = scoped("s", ["new", "comments"]) else { return nil }
                self = route
            case "u":
                guard let route = scoped("u", ["stories", "comments"]) else { return nil }
                self = route
            case "item" where path.count >= 2:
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
                let story = try? await Self.story(id)
                guard let self, !Task.isCancelled, navigationController?.topViewController === self,
                      navigationController?.transitionCoordinator == nil, presentedViewController == nil else { return }
                if let story {
                    navigationController?.pushViewController(ThreadViewController(story: story, comment: comment, newest: newest), animated: true)
                } else {
                    browse(url)
                }
            }
        case nil: browse(url)
        }
    }

    func showInPlace(_ id: Int, comment: Int?, newest: Bool) -> Bool { false }

    func cancelOpening() { opening?.cancel() }

    func logIn() { present(UINavigationController(rootViewController: LoginViewController()), animated: true) }

    func showAccount() {
        guard case .member(let account) = Session.shared.state else { return }
        let sheet = UIAlertController(title: account.name, message: "\(account.balance) streetcred", preferredStyle: .actionSheet)
        sheet.addAction(UIAlertAction(title: "Log Out", style: .destructive) { _ in Session.shared.logOut() })
        sheet.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        sheet.popoverPresentationController?.sourceView = view
        sheet.popoverPresentationController?.sourceRect = canvas.lastScene?.hitRegions.first { $0.id == "account" }?.rectPt ?? view.bounds
        present(sheet, animated: true)
    }


    static func page(_ path: String) -> CanvasViewController { path == "/communities" ? CommunitiesViewController() : HomeViewController(path: path) }

    private func show(_ path: String) {
        guard let navigationController else { return }
        if address == path { return scrollView.setContentOffset(.zero, animated: true) }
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
        func base(_ path: String?) -> Substring? { path?.split(separator: "?").first.flatMap { $0.hasPrefix("/s/") || $0.hasPrefix("/u/") ? $0 : nil } }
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

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        opening?.cancel()
    }

    isolated deinit { opening?.cancel() }

    @concurrent private static func story(_ id: Int) async throws -> Story? {
        struct Found: Error { let story: Story? }
        do {
            try await MZClient().thread(id, isolation: nil) { if case .header(let header) = $0 { throw Found(story: header.story) } }
        } catch let found as Found {
            return found.story
        }
        return nil
    }

    func browse(_ url: URL) {
        guard presentedViewController == nil else { return }
        if ["http", "https"].contains(url.scheme?.lowercased()) {
            let safari = SFSafariViewController(url: url)
            safari.delegate = self
            present(safari, animated: true)
        } else {
            UIApplication.shared.open(url)
        }
    }

    func safariViewControllerDidFinish(_ controller: SFSafariViewController) { Session.shared.opened() }

    private func share(_ url: URL, from id: String) {
        let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        sheet.popoverPresentationController?.sourceView = view
        sheet.popoverPresentationController?.sourceRect = frame(of: id) ?? view.bounds
        present(sheet, animated: true)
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

    private func title(_ item: Menu.Item) -> (title: String, symbol: String) {
        switch item {
        case .open: ("Open", "text.bubble")
        case .copyLink: ("Copy Link", "link")
        case .share: ("Share…", "square.and.arrow.up")
        case .copyText: ("Copy Text", "doc.on.doc")
        case .browse: ("Open Link", "safari")
        case .tap(_, let title, let symbol): (title, symbol)
        }
    }

    private func run(_ item: Menu.Item, from id: String) {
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

    // MARK: VoiceOver

    private func accessibilityActions(for id: String) -> [UIAccessibilityCustomAction] {
        (page?.menu(for: id)?.items ?? []).compactMap { item in
            if case .open = item { return nil }
            return UIAccessibilityCustomAction(name: title(item).title) { [weak self] _ in
                self?.run(item, from: id)
                return true
            }
        }
    }

    private func move(to y: CGFloat) -> Bool {
        let target = min(max(0, y), max(0, scrollView.contentSize.height - scrollView.bounds.height))
        guard abs(target - scrollView.contentOffset.y) > 1 else { return false }
        scrollView.setContentOffset(CGPoint(x: 0, y: target), animated: false)
        canvas.renderNow()
        return true
    }

    private func scroll(_ direction: UIAccessibilityScrollDirection) -> Bool {
        let step = (view.bounds.height - view.safeAreaInsets.top) * 0.85
        let moved = switch direction {
        case .down, .previous: move(to: scrollView.contentOffset.y - step)
        case .up, .next: move(to: scrollView.contentOffset.y + step)
        default: false
        }
        if moved { UIAccessibility.post(notification: .pageScrolled, argument: nil) }
        return moved
    }

    private func reveal(_ rect: CGRect) {
        Session.shared.touch()
        let room = view.bounds.inset(by: view.safeAreaInsets), offset = scrollView.contentOffset.y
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
