import MZCore
import SafariServices
import UIKit
import ZeroKitCore
import ZeroKitIOS

protocol CanvasPage: ZeroKitIOSPageController {
    func menu(for id: String) -> Menu?
    func browsed(_ id: String)
    func selectable(_ id: String) -> (frame: CGRect, text: () -> BodyText)?
}

extension CanvasPage {
    func browsed(_ id: String) {}
    func selectable(_ id: String) -> (frame: CGRect, text: () -> BodyText)? { nil }
}

struct Menu {
    enum Item {
        case open, copyLink(URL), share(URL), copyText(String), browse(URL)
        case tap(String, title: String, symbol: String)
    }

    var items: [Item]
}

final class CanvasScrollView: UIScrollView {
    var target: (CGPoint) -> UIView? = { _ in nil }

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

class CanvasViewController: UIViewController, UIScrollViewDelegate, UIGestureRecognizerDelegate, UIContextMenuInteractionDelegate {
    let canvas = try! ZeroKitIOSCanvasView { name, size, _, scale in
        MainActor.assumeIsolated { Sprites.rasterize(name, size, scale) }
    }
    let scrollView = CanvasScrollView()
    private let textHost = TextHost()
    private var highlight: Task<Void, Never>?
    private var flash: Task<Void, Never>?
    private var isFlashing = false
    private var touchedWhileGliding = false
    private var menuID: String?

    var page: (any CanvasPage)? { canvas.controller as? any CanvasPage }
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

    func scrollViewDidScroll(_ scrollView: UIScrollView) { canvas.requestRender() }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) { canvas.pressedID = nil }

    // MARK: Touch

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        touchedWhileGliding = scrollView.isDecelerating
        return true
    }

    private func hit(_ point: CGPoint) -> HitRegion? { canvas.lastScene?.hitTest(pointPt: point) }

    @objc private func tapped(_ tap: UITapGestureRecognizer) {
        guard !touchedWhileGliding else { return }
        if textHost.hasSelection { return textHost.clear() }
        let point = tap.location(in: canvas)
        guard let id = hit(point)?.id else { return }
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
        let point = scrollView.convert(point, to: canvas)
        guard !scrollView.isDragging, !scrollView.isDecelerating, !textHost.hasSelection, hit(point) == nil,
              let region = canvas.lastScene?.hitTest(pointPt: point, includeNonInteractive: true),
              let (frame, text) = page?.selectable(region.id) else { return nil }
        if textHost.id != region.id { textHost.show(region.id, text) }
        textHost.frame = frame
        return textHost
    }

    func layoutChanged() {
        guard let id = textHost.id else { return }
        if let frame = page?.selectable(id)?.frame, frame.size == textHost.frame.size {
            if frame != textHost.frame { textHost.frame = frame }
        } else {
            textHost.clear()
        }
    }

    // MARK: Links

    static func item(_ id: Int) -> URL { MZClient.site.appending(path: "item/\(id)") }

    func browse(_ url: URL) {
        guard presentedViewController == nil else { return }
        if ["http", "https"].contains(url.scheme?.lowercased()) {
            present(SFSafariViewController(url: url), animated: true)
        } else {
            UIApplication.shared.open(url)
        }
    }

    private func share(_ url: URL, from id: String) {
        let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        sheet.popoverPresentationController?.sourceView = view
        sheet.popoverPresentationController?.sourceRect = frame(of: id) ?? view.bounds
        present(sheet, animated: true)
    }

    // MARK: Menus

    private func frame(of id: String) -> CGRect? {
        let all = canvas.lastScene?.hitRegions.filter { $0.id == id }.map(\.rectPt) ?? []
        guard var rect = all.first else { return nil }
        for other in all.dropFirst() { rect = rect.union(other) }
        rect = rect.intersection(view.bounds.inset(by: UIEdgeInsets(top: view.safeAreaInsets.top, left: 0, bottom: 0, right: 0)))
        return rect.isEmpty ? nil : rect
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
            browse(url)
        case .tap(let id, _, _): page?.handleTap(id: id, pointPt: .zero)
        }
        canvas.requestRender()
    }

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        guard !textHost.hasSelection, let id = hit(interaction.location(in: canvas))?.id, let menu = page?.menu(for: id) else { return nil }
        menuID = id
        return UIContextMenuConfiguration(identifier: id as NSString, actionProvider: { [weak self] _ in
            UIMenu(children: menu.items.map { item in
                let (title, symbol) = self?.title(item) ?? ("", "")
                return UIAction(title: title, image: UIImage(systemName: symbol)) { _ in self?.run(item, from: id) }
            })
        })
    }

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configuration: UIContextMenuConfiguration,
                                highlightPreviewForItemWithIdentifier identifier: any NSCopying) -> UITargetedPreview? {
        guard let id = menuID, let rect = frame(of: id) else { return nil }
        canvas.pressedID = nil
        guard let snapshot = canvas.resizableSnapshotView(from: rect, afterScreenUpdates: false, withCapInsets: .zero) else { return nil }
        let parameters = UIPreviewParameters()
        parameters.visiblePath = UIBezierPath(roundedRect: snapshot.bounds, cornerRadius: 8)
        let center = canvas.convert(CGPoint(x: rect.midX, y: rect.midY), to: scrollView)
        return UITargetedPreview(view: snapshot, parameters: parameters, target: UIPreviewTarget(container: scrollView, center: center))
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
