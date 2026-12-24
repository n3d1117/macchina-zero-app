#if os(macOS)
import AppKit
import ZeroKitMac

// What the pages share with iOS, under the names they know it by.

typealias UIView = NSView
typealias UIColor = NSColor
typealias UIFont = NSFont
typealias UIEdgeInsets = NSEdgeInsets
typealias ZeroKitIOSCanvasView = ZeroKitMacCanvasView
typealias ZeroKitIOSPageController = ZeroKitMacPageController

extension NSEdgeInsets: @retroactive Equatable {
    nonisolated static var zero: NSEdgeInsets { NSEdgeInsets() }
    nonisolated public static func == (a: NSEdgeInsets, b: NSEdgeInsets) -> Bool { a.top == b.top && a.left == b.left && a.bottom == b.bottom && a.right == b.right }
}

extension CGRect {
    nonisolated func inset(by insets: NSEdgeInsets) -> CGRect {
        CGRect(x: minX + insets.left, y: minY + insets.top, width: max(0, width - insets.left - insets.right), height: max(0, height - insets.top - insets.bottom))
    }
}

struct UITraitCollection {
    enum Style { case light, dark }

    var userInterfaceStyle = Style.light
    var displayScale: CGFloat = 2
    var text: CGFloat = 1

    static var current: Self { Self(NSApp.effectiveAppearance, scale: NSScreen.main?.backingScaleFactor ?? 2) }

    init(_ appearance: NSAppearance, scale: CGFloat) {
        userInterfaceStyle = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .dark : .light
        displayScale = scale
        text = TextSize.scale
    }
}

extension NSColor {
    convenience init(_ color: @escaping (UITraitCollection) -> NSColor) {
        self.init(name: nil) { appearance in
            nonisolated(unsafe) let appearance = appearance
            return MainActor.assumeIsolated { color(UITraitCollection(appearance, scale: 2)) }
        }
    }
}

extension NSFont {
    nonisolated var lineHeight: CGFloat { ascender - descender + leading }
}

/// The View menu's Zoom In and Zoom Out, as the Mac has no text size of its own.
enum TextSize {
    static let changed = Notification.Name("MZTextSizeChanged")
    private static let key = "text-size"
    private static let sizes: [CGFloat] = [0.8, 0.9, 1, 1.1, 1.2, 1.35, 1.5, 1.75, 2]

    static private(set) var scale: CGFloat = {
        let saved = UserDefaults.standard.double(forKey: key)
        return saved > 0 ? saved : 1
    }()

    private static func next(_ step: Int) -> CGFloat? {
        let n = (sizes.indices.min { abs(sizes[$0] - scale) < abs(sizes[$1] - scale) } ?? 2) + step
        return sizes.indices.contains(n) ? sizes[n] : nil
    }

    static func canStep(_ step: Int) -> Bool { step == 0 ? scale != 1 : next(step) != nil }

    static func step(_ step: Int) {
        scale = step == 0 ? 1 : next(step) ?? scale
        UserDefaults.standard.set(scale, forKey: key)
        NotificationCenter.default.post(name: changed, object: nil)
    }
}

/// A view whose origin is at the top, like every view on iOS.
class PlainView: NSView {
    var isUserInteractionEnabled = true
    var backgroundColor: NSColor? { didSet { needsDisplay = true } }

    override init(frame: NSRect = .zero) {
        super.init(frame: frame)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = backgroundColor?.cgColor }

    override func setFrameSize(_ size: NSSize) {
        if size != frame.size { needsLayout = true }
        super.setFrameSize(size)
    }

    override func layout() {
        super.layout()
        layoutSubviews()
    }

    func layoutSubviews() {}

    override func hitTest(_ point: NSPoint) -> NSView? { isUserInteractionEnabled ? super.hitTest(point) : nil }
}

/// Covers the page until it is answered.
class ModalView: PlainView {
    private weak var before: NSResponder?

    override var acceptsFirstResponder: Bool { true }

    @discardableResult override func focus() -> Bool {
        before = window?.firstResponder
        return super.focus()
    }

    override func removeFromSuperview() {
        let window = window
        super.removeFromSuperview()
        if let window, window.firstResponder === window { window.makeFirstResponder(before) }
    }

    override func mouseDown(with event: NSEvent) { window?.makeFirstResponder(self) }
    override func mouseUp(with event: NSEvent) {}
    override func mouseDragged(with event: NSEvent) {}
    override func mouseMoved(with event: NSEvent) {}
    override func rightMouseDown(with event: NSEvent) {}
    override func scrollWheel(with event: NSEvent) {}
    override func cancelOperation(_ sender: Any?) { _ = accessibilityPerformEscape() }
    override func isAccessibilityModal() -> Bool { true }
    override func accessibilityPerformCancel() -> Bool { accessibilityPerformEscape() }

    func accessibilityPerformEscape() -> Bool { false }
    /// Return answers a question that has one obvious answer.
    func confirm() {}

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 36, 76: confirm()
        case 53: _ = accessibilityPerformEscape()
        default: break
        }
    }
}

extension NSView {
    var center: CGPoint {
        get { CGPoint(x: frame.midX, y: frame.midY) }
        set { setFrameOrigin(CGPoint(x: (newValue.x - frame.width / 2).rounded(), y: (newValue.y - frame.height / 2).rounded())) }
    }
    var alpha: CGFloat {
        get { alphaValue }
        set { alphaValue = newValue }
    }
    var traitCollection: UITraitCollection { UITraitCollection(effectiveAppearance, scale: window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2) }
    @objc(mzHasFocus) var hasFocus: Bool { window.map { $0.firstResponder === self } ?? false }
    /// Where dialogs over the whole window go.
    var topmost: NSView { window?.contentView ?? self }
    var unfolded: CGRect { bounds }

    func resize(_ size: CGSize) { setFrameSize(size) }
    func setNeedsLayout() { needsLayout = true }
    func layoutIfNeeded() { layoutSubtreeIfNeeded() }
    func bringSubviewToFront(_ view: NSView) { if subviews.last !== view, view.superview === self { addSubview(view, positioned: .above, relativeTo: nil) } }
    @objc(mzName:) func name(_ name: String?) { setAccessibilityLabel(name) }
    @objc(mzIdentify:) func identify(_ id: String) { setAccessibilityIdentifier(id) }
    @objc(mzFocus) @discardableResult func focus() -> Bool { window?.makeFirstResponder(self) ?? false }
    @objc(mzUnfocus) @discardableResult func unfocus() -> Bool { hasFocus && giveBack() }

    /// Tab goes through the fields from top to bottom, like in a browser.
    func tab(back: Bool) {
        guard let root = window?.contentView else { return }
        func fields(_ view: NSView) -> [NSView] {
            if view.isHidden { return [] }
            if view is any FormField { return view.isUserInteraction ? [view] : [] }
            return view.subviews.flatMap(fields)
        }
        let all = fields(root).map { (view: $0, at: $0.convert($0.bounds, to: root)) }
            .sorted { root.isFlipped ? $0.at.minY < $1.at.minY : $0.at.maxY > $1.at.maxY }.map(\.view)
        guard let now = all.firstIndex(where: \.hasFocus) else {
            all.first?.focus()
            return
        }
        all[(now + (back ? -1 : 1) + all.count) % all.count].focus()
    }

    private var isUserInteraction: Bool { (self as? PlainView)?.isUserInteractionEnabled ?? true }

    /// Hands the keys to the page around a field, so they scroll it again.
    func giveBack() -> Bool { window?.makeFirstResponder(sequence(first: self, next: \.superview).first { $0 is PageContent }) ?? false }

    /// Takes the focus away from a field on this view.
    @discardableResult func endEditing(_ force: Bool) -> Bool {
        guard let editor = window?.firstResponder as? NSText, editor.isEditable, editor.isDescendant(of: self) else { return false }
        return editor.giveBack()
    }

    static func animate(withDuration duration: TimeInterval, animations: @escaping () -> Void, completion: (@Sendable @MainActor (Bool) -> Void)? = nil) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.allowsImplicitAnimation = true
            animations()
        } completionHandler: { MainActor.assumeIsolated { completion?(true) } }
    }

    static func performWithoutAnimation(_ change: () -> Void) { change() }
}

extension NSView.AutoresizingMask { static let fills: Self = [.width, .height] }

enum UIAccessibility {
    enum Notification { case announcement, screenChanged, layoutChanged }

    static var isVoiceOverRunning: Bool { NSWorkspace.shared.isVoiceOverEnabled }
    static var isReduceMotionEnabled: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    static func post(notification: Notification, argument: Any?) {
        guard isVoiceOverRunning, let window = NSApp.keyWindow ?? NSApp.mainWindow else { return }
        switch notification {
        case .announcement:
            guard let text = argument as? String else { return }
            NSAccessibility.post(element: window, notification: .announcementRequested, userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        case .screenChanged, .layoutChanged: NSAccessibility.post(element: window, notification: .layoutChanged)
        }
    }
}

struct UIApplication {
    enum State { case active, inactive, background }

    static let shared = UIApplication()
    static let willResignActiveNotification = NSApplication.willResignActiveNotification
    static let didEnterBackgroundNotification = NSApplication.didHideNotification
    static let willEnterForegroundNotification = Notification.Name("it.ned.macchinazero.returned")

    var applicationState: State {
        guard !NSApp.isHidden, NSApp.windows.contains(where: { $0.canBecomeMain && $0.isVisible && !$0.isMiniaturized }) else { return .background }
        return NSApp.isActive ? .active : .inactive
    }
    func open(_ url: URL) { NSWorkspace.shared.open(url) }
}

struct UIPasteboard {
    static let general = UIPasteboard()

    var string: String? {
        get { NSPasteboard.general.string(forType: .string) }
        nonmutating set { write(newValue.map { [$0 as NSString] } ?? []) }
    }
    var url: URL? {
        get { nil }
        nonmutating set { write(newValue.map { [$0 as NSURL, $0.absoluteString as NSString] } ?? []) }
    }

    private func write(_ objects: [any NSPasteboardWriting]) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects(objects)
    }
}

/// Macs are quiet, but for the alert sound when something can't be done.
enum Haptics {
    static func tap(_ view: NSView) {}
    static func confirm(_ view: NSView) {}
    static func pick(_ view: NSView) {}
    static func fail(_ view: NSView) { NSSound.beep() }
}

nonisolated func UIGraphicsPushContext(_ context: CGContext) {
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
}

nonisolated func UIGraphicsPopContext() { NSGraphicsContext.restoreGraphicsState() }

/// A menu item that runs a closure.
func ActionItem(_ title: String, symbol: String? = nil, isOn: Bool = false, run: @escaping () -> Void) -> NSMenuItem {
    let item = NSMenuItem(title: title, action: #selector(Runner.run), keyEquivalent: ""), runner = Runner(run)
    item.target = runner
    // The item doesn't keep its target.
    item.representedObject = runner
    item.image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
    item.state = isOn ? .on : .off
    return item
}

private final class Runner: NSObject {
    private let action: () -> Void
    init(_ action: @escaping () -> Void) { self.action = action }
    @objc func run() { action() }
}
#endif
