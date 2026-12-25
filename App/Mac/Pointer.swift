#if os(macOS)
import AppKit
import ZeroKitCore

/// Everything that scrolls on a page. It covers the canvas, so the pointer and the keys arrive here.
final class PageContent: UIScrollView.Content {
    weak var page: CanvasViewController?

    init() {
        super.init(frame: .zero)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .cursorUpdate, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        if NSApp.currentEvent?.type == .scrollWheel { page?.adopt(at: convert(point, from: superview)) }
        return super.hitTest(point)
    }

    override func mouseDown(with event: NSEvent) { page?.pressed(event) }
    override func mouseDragged(with event: NSEvent) { page?.dragged(event) }
    override func mouseUp(with event: NSEvent) { page?.released(event) }
    override func mouseMoved(with event: NSEvent) { page?.hover(event.locationInWindow) }
    override func cursorUpdate(with event: NSEvent) { page?.hover(event.locationInWindow) }
    override func mouseExited(with event: NSEvent) {
        page?.canvas.pressedID = nil
        NSCursor.arrow.set()
    }
    override func menu(for event: NSEvent) -> NSMenu? { page?.menu(event) }
    override func quickLook(with event: NSEvent) { page?.define(event) }
    override func otherMouseUp(with event: NSEvent) {
        if event.buttonNumber == 3 { page?.navigationController?.popViewController(animated: true) } else { super.otherMouseUp(with: event) }
    }

    override func keyDown(with event: NSEvent) { interpretKeyEvents([event]) }
    override func doCommand(by selector: Selector) { if responds(to: selector) { perform(selector, with: nil) } else { nextResponder?.doCommand(by: selector) } }
    override func insertText(_ text: Any) { if text as? String == " " { page?.scrollView.scroll(.page(NSApp.currentEvent?.modifierFlags.contains(.shift) != true)) } }
    override func cancelOperation(_ sender: Any?) { _ = page?.accessibilityPerformEscape() }
    override func insertTab(_ sender: Any?) { tab(back: false) }
    override func insertBacktab(_ sender: Any?) { tab(back: true) }
    override func moveUp(_ sender: Any?) { page?.scrollView.scroll(.line(false)) }
    override func moveDown(_ sender: Any?) { page?.scrollView.scroll(.line(true)) }
    override func pageUp(_ sender: Any?) { page?.scrollView.scroll(.page(false)) }
    override func pageDown(_ sender: Any?) { page?.scrollView.scroll(.page(true)) }
    override func scrollPageUp(_ sender: Any?) { page?.scrollView.scroll(.page(false)) }
    override func scrollPageDown(_ sender: Any?) { page?.scrollView.scroll(.page(true)) }
    override func moveToBeginningOfDocument(_ sender: Any?) { page?.scrollView.scroll(.end(false)) }
    override func moveToEndOfDocument(_ sender: Any?) { page?.scrollView.scroll(.end(true)) }
    override func scrollToBeginningOfDocument(_ sender: Any?) { page?.scrollView.scroll(.end(false)) }
    override func scrollToEndOfDocument(_ sender: Any?) { page?.scrollView.scroll(.end(true)) }
}

extension CanvasViewController {
    /// What a press started: a tap on a region, or a selection.
    struct Press {
        var id: String?
        let start: CGPoint
        let event: NSEvent
        var isSelecting = false
        var scrolling: Timer?
    }

    func wire() {
        (scrollView.content as? PageContent)?.page = self
        canvas.isUserInteractionEnabled = false
        textHost.changed = { [weak self] in self?.canvas.requestRender() }
        scrollView.back = { [weak self] event in
            guard let self, !textHost.hasSelection || !hasPress else { return false }
            return navigationController?.swipeBack(event) ?? false
        }
        if refreshes { scrollView.release = { [weak self] in self?.reload(force: false) ?? false } }
        NotificationCenter.default.addObserver(self, selector: #selector(resizeText), name: TextSize.changed, object: nil)
    }

    @objc private func resizeText() { view.needsLayout = true }

    private var hasPress: Bool { press != nil }
    private func point(_ window: CGPoint) -> CGPoint { canvas.convert(window, from: nil) }

    /// Points the text selection at the body under the pointer, if any.
    private func target(_ window: CGPoint) -> Bool {
        let point = scrollView.space.convert(window, from: nil), at = canvas.convert(window, from: nil)
        for region in canvas.lastScene?.hitRegions ?? [] where region.rectPt.contains(at) && region.clipRectPt?.contains(at) != false {
            guard let body = page?.selectable(region.id), body.contains(point) else { continue }
            if textHost.id != region.id { textHost.show(region.id, body.text) }
            textHost.shifts = body.shifts
            textHost.frame = body.frame
            return true
        }
        return false
    }

    func adopt(at point: CGPoint) {
        if let list = Dropdown.list, list.content > list.frame.height + 0.5, case let frame = scrollView.space.convert(list.frame, from: canvas), frame.contains(point) {
            scrollView.menuList.adopt(list, at: frame)
        } else {
            scrollView.menuList.frame = .zero
            if let block = code(at: point) { scrollView.code.adopt(block) }
        }
    }

    func pressed(_ event: NSEvent) {
        Session.shared.touch()
        let at = point(event.locationInWindow), hit = hit(at)
        press = Press(id: region(at)?.id, start: event.locationInWindow, event: event)
        if hit == nil, target(event.locationInWindow) {
            press?.isSelecting = true
            return textHost.press(event)
        }
        canvas.pressedID = hit?.id
        if hit == nil {
            textHost.clear()
            // A field keeps the focus until a click lands outside its form.
            if typing == nil { view.window?.makeFirstResponder(scrollView.content) }
        }
    }

    func dragged(_ event: NSEvent) {
        guard let press else { return }
        if !press.isSelecting, hypot(event.locationInWindow.x - press.start.x, event.locationInWindow.y - press.start.y) > 4 {
            canvas.pressedID = nil
            // Text can be selected starting on a link.
            guard press.id != nil, target(press.start) else {
                self.press?.id = nil
                return
            }
            self.press?.isSelecting = true
            textHost.press(press.event)
        }
        guard self.press?.isSelecting == true else { return }
        textHost.drag(event)
        guard scrollView.content.autoscroll(with: event), press.scrolling == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] timer in
            let isOn = MainActor.assumeIsolated {
                guard let self, self.press?.isSelecting == true, let window = self.view.window,
                      let event = NSEvent.mouseEvent(with: .leftMouseDragged, location: window.mouseLocationOutsideOfEventStream, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { return false }
                if self.scrollView.content.autoscroll(with: event) { self.textHost.drag(event) }
                return true
            }
            if !isOn { timer.invalidate() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.press?.scrolling = timer
    }

    func released(_ event: NSEvent) {
        guard let press else { return }
        self.press = nil
        press.scrolling?.invalidate()
        defer { hover(event.locationInWindow) }
        let at = point(event.locationInWindow)
        if press.isSelecting, textHost.hasSelection || event.clickCount > 1 { return }
        guard let id = press.id, region(at)?.id == id else {
            if press.id == nil, !press.isSelecting { view.endEditing(true) }
            return
        }
        handleTap(id: id, pointPt: at)
        canvas.requestRender()
    }

    func hover(_ window: CGPoint) {
        guard press == nil else { return }
        guard isExposed(window) else { return canvas.pressedID = nil }
        let hit = hit(point(window))
        canvas.pressedID = hit?.id
        aim(window, hit)
    }

    private func isExposed(_ window: CGPoint) -> Bool {
        guard let root = view.window?.contentView else { return false }
        let top = root.hitTest(root.superview?.convert(window, from: nil) ?? window)
        if let top, top === scrollView.content || top.isDescendant(of: scrollView.code) || top.isDescendant(of: scrollView.menuList) { return true }
        if top == nil || top is ModalView || top is NSScroller { NSCursor.arrow.set() }
        return false
    }

    private func aim(_ window: CGPoint, _ hit: HitRegion?) {
        if hit?.isClickable == true { return NSCursor.pointingHand.set() }
        let at = point(window), place = scrollView.space.convert(window, from: nil)
        let isText = (hit.map { [$0] } ?? canvas.lastScene?.hitRegions ?? []).contains { $0.rectPt.contains(at) && page?.selectable($0.id)?.contains(place) == true }
        (isText ? NSCursor.iBeam : .arrow).set()
    }

    /// The pointer rests while the page moves below it.
    func hoverAgain() {
        guard let window = view.window, window.isKeyWindow, press == nil, case let at = window.mouseLocationOutsideOfEventStream, view.bounds.contains(point(at)), isExposed(at) else { return }
        let hit = hit(point(at))
        if canvas.pressedID != nil, hit?.id != canvas.pressedID { canvas.pressedID = nil }
        aim(at, hit)
    }

    // MARK: Menus

    private func items(for id: String) -> [NSMenuItem] {
        (page?.menu(for: id)?.items ?? []).map { item in
            let (title, symbol) = title(item)
            return ActionItem(title, symbol: symbol) { [weak self] in self?.run(item, from: id) }
        }
    }

    func menu(_ event: NSEvent) -> NSMenu? {
        let at = point(event.locationInWindow), region = region(at)
        if hit(at) == nil, target(event.locationInWindow) { return textHost.menu(for: event) }
        guard let region, case let items = items(for: region.id), !items.isEmpty else { return nil }
        let menu = NSMenu()
        items.forEach(menu.addItem)
        return menu
    }

    func define(_ event: NSEvent) { if target(event.locationInWindow) { textHost.define(event) } }

    // MARK: Drawing

    /// The selection, behind the text and in the system's color.
    func drawSelection(_ ctx: RenderContext) {
        let rects = textHost.highlights
        guard !rects.isEmpty else { return }
        let isActive = textHost.hasFocus && view.window?.isKeyWindow == true
        var fill = Color(0)
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            if let color = (isActive ? NSColor.selectedTextBackgroundColor : .unemphasizedSelectedTextBackgroundColor).usingColorSpace(.sRGB) {
                fill = Color(Float(color.redComponent), Float(color.greenComponent), Float(color.blueComponent), 1)
            }
        }
        for rect in rects { ctx.addRect(rect.offsetBy(dx: 0, dy: -scrollView.contentOffset.y), fill: fill) }
    }

    // MARK: Sharing

    func share(_ item: Any, at rect: CGRect) { NSSharingServicePicker(items: [item]).show(relativeTo: rect, of: canvas, preferredEdge: .minY) }

    func export(_ file: URL) {
        guard let window = view.window else {
            try? FileManager.default.removeItem(at: file)
            return
        }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = file.lastPathComponent
        panel.beginSheetModal(for: window) { answer in
            defer { try? FileManager.default.removeItem(at: file) }
            guard answer == .OK, let place = panel.url else { return }
            do { try Data(contentsOf: file).write(to: place, options: .atomic) } catch { NSAlert(error: error).beginSheetModal(for: window) }
        }
    }
}
#endif
