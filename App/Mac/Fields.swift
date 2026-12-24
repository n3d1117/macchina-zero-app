#if os(macOS)
import AppKit
import ZeroKitCore

/// A single-line field for an access key or a code.
final class KeyField: PlainView, NSTextFieldDelegate, FormField {
    var moved: () -> Void = {}
    var submitted: () -> Void = {}
    var edited: () -> Void = {}
    var limit = 64
    let label: String
    private let isCode: Bool
    private let field: NSTextField

    init(label: String, isCode: Bool = false) {
        (self.label, self.isCode) = (label, isCode)
        field = isCode ? NSTextField() : NSSecureTextField()
        super.init(frame: .zero)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.textColor = .theme(\.ink)
        field.contentType = isCode ? .oneTimeCode : .password
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.delegate = self
        field.setAccessibilityLabel(label)
        addSubview(field)
    }

    required init?(coder: NSCoder) { fatalError() }

    var text: String? {
        get { field.stringValue }
        set { field.stringValue = newValue ?? "" }
    }
    var content: String { field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) }
    override var hasFocus: Bool { field.currentEditor() != nil }
    @discardableResult override func focus() -> Bool { window?.makeFirstResponder(field) ?? false }
    override func identify(_ id: String) { field.setAccessibilityIdentifier(id) }

    override func layoutSubviews() {
        let height = field.intrinsicContentSize.height
        field.frame = CGRect(x: 10, y: ((bounds.height - height) / 2).rounded(), width: bounds.width - 20, height: height)
    }

    override func mouseDown(with event: NSEvent) { _ = focus() }

    func style(_ zoom: Zoom) {
        let font = NSFont.systemFont(ofSize: zoom(16))
        guard field.font != font else { return }
        field.font = font
        needsLayout = true
    }

    func caret(in view: NSView) -> CGRect? { convert(bounds, to: view) }
    func draw(_ pen: Pen, _ box: CGRect, isEnabled: Bool) { pen.field(box, isFocused: hasFocus, isEnabled: isEnabled) }

    func controlTextDidChange(_ note: Notification) {
        let kept = String(field.stringValue.filter { !isCode || ("0"..."9").contains($0) }.prefix(limit))
        if kept != field.stringValue { field.stringValue = kept }
        edited()
    }

    func controlTextDidBeginEditing(_ note: Notification) { moved() }
    func controlTextDidEndEditing(_ note: Notification) { moved() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(insertNewline): submitted()
        case #selector(insertTab): tab(back: false)
        case #selector(insertBacktab): tab(back: true)
        default: return false
        }
        return true
    }
}

/// The system's text view, over a box drawn in Metal.
final class TextArea: PlainView, NSTextViewDelegate, FormField {
    private final class Editor: NSTextView {
        var isBreaking = false
        var focused: () -> Void = {}

        override func becomeFirstResponder() -> Bool {
            defer { focused() }
            return super.becomeFirstResponder()
        }

        override func resignFirstResponder() -> Bool {
            let isLeaving = super.resignFirstResponder()
            if isLeaving {
                setSelectedRange(NSRange(location: selectedRange().location, length: 0))
                Task { focused() }
            }
            return isLeaving
        }

        override func paste(_ sender: Any?) {
            isBreaking = true
            pasteAsPlainText(sender)
            isBreaking = false
        }

        // The page scrolls to the caret itself, once it has made room.
        override func scrollRangeToVisible(_ range: NSRange) { if enclosingScrollView?.hasVerticalScroller == true { super.scrollRangeToVisible(range) } }
    }

    private final class Native: NSScrollView {
        var scrolls: Bool { hasVerticalScroller }
        override class var isCompatibleWithResponsiveScrolling: Bool { false }
        override func scrollWheel(with event: NSEvent) { if scrolls { super.scrollWheel(with: event) } else { nextResponder?.scrollWheel(with: event) } }
    }

    static let focus = Color(0xe27546)
    var textContainerInset = NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12) { didSet { editor.textContainerInset = inset } }
    private var inset: CGSize { CGSize(width: textContainerInset.left, height: textContainerInset.top) }
    var limit = Int.max
    var isSingleLine = false
    /// Return sends, but pasted text keeps its lines.
    var sends = false
    var isMono = false
    var leading: CGFloat = 1.45
    var placeholder = ""
    var edited: () -> Void = {}
    var moved: () -> Void = {}
    var submitted: () -> Void = {}
    private let native = Native()
    private let editor = Editor(usingTextLayoutManager: false)
    private var zoom: Zoom?
    private var lines: (key: String, width: CGFloat, zoom: Zoom, list: [String])?

    init() {
        super.init(frame: .zero)
        editor.drawsBackground = false
        editor.isRichText = false
        editor.importsGraphics = false
        editor.allowsUndo = true
        editor.usesFindBar = false
        // Markdown needs straight quotes and dashes, like a browser's text box.
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isContinuousSpellCheckingEnabled = true
        editor.textContainerInset = inset
        editor.textContainer?.lineFragmentPadding = 0
        editor.textContainer?.widthTracksTextView = true
        editor.isVerticallyResizable = true
        editor.maxSize = CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        editor.insertionPointColor = .theme(\.active)
        editor.delegate = self
        editor.focused = { [weak self] in
            guard let self else { return }
            hasFocus ? moved() : edited()
        }
        native.drawsBackground = false
        native.hasVerticalScroller = false
        native.autohidesScrollers = true
        native.verticalScrollElasticity = .none
        native.documentView = editor
        addSubview(native)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        native.frame = bounds
        editor.minSize = bounds.size
        if editor.frame.width != bounds.width || editor.frame.height < bounds.height { editor.setFrameSize(CGSize(width: bounds.width, height: max(bounds.height, isScrollEnabled ? editor.frame.height : 0))) }
    }

    // MARK: Text

    var text: String? {
        get { editor.string }
        set {
            editor.string = newValue ?? ""
            editor.undoManager?.removeAllActions(withTarget: editor.textStorage as Any)
            if let zoom {
                self.zoom = nil
                style(zoom)
            }
        }
    }
    var content: String {
        get { editor.string }
        set {
            guard newValue != editor.string else { return }
            text = newValue
            edited()
        }
    }
    var isBlank: Bool { content.allSatisfy(\.isWhitespace) }
    var isEditable: Bool {
        get { editor.isEditable }
        set { editor.isEditable = newValue }
    }
    override var isUserInteractionEnabled: Bool { didSet { isEditable = isUserInteractionEnabled } }
    var isScrollEnabled: Bool {
        get { native.hasVerticalScroller }
        set {
            guard newValue != native.hasVerticalScroller else { return }
            native.hasVerticalScroller = newValue
            native.verticalScrollElasticity = newValue ? .automatic : .none
        }
    }
    var selectedRange: NSRange {
        get { editor.selectedRange() }
        set { editor.setSelectedRange(newValue) }
    }
    var markedTextRange: NSRange? { editor.hasMarkedText() ? editor.markedRange() : nil }
    var contentSize: CGSize { editor.frame.size }
    var contentOffset: CGPoint { native.contentView.bounds.origin }

    func insertText(_ text: String) { editor.insertText(text, replacementRange: editor.selectedRange()) }
    func unmarkText() { editor.unmarkText() }
    func scrollRangeToVisible(_ range: NSRange) { editor.scrollRangeToVisible(range) }

    override var hasFocus: Bool { window.map { $0.firstResponder === editor } ?? false }
    @discardableResult override func focus() -> Bool { window?.makeFirstResponder(editor) ?? false }
    override func name(_ name: String?) { editor.setAccessibilityLabel(name) }
    override func identify(_ id: String) { editor.setAccessibilityIdentifier(id) }

    func style(_ zoom: Zoom) {
        guard zoom != self.zoom else { return }
        self.zoom = zoom
        let size = zoom(16), font = isMono ? NSFont.monospacedSystemFont(ofSize: size, weight: .regular) : .systemFont(ofSize: size), paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = size * leading
        paragraph.maximumLineHeight = size * leading
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .paragraphStyle: paragraph, .foregroundColor: NSColor.theme(\.ink), .baselineOffset: (size * leading - font.lineHeight) / 2]
        editor.textStorage?.setAttributes(attributes, range: NSRange(location: 0, length: (editor.string as NSString).length))
        editor.defaultParagraphStyle = paragraph
        editor.typingAttributes = attributes
    }

    func fitted(_ width: CGFloat) -> CGFloat {
        guard width > 0, let storage = editor.textStorage else { return 0 }
        let room = CGSize(width: width - 2 * inset.width, height: .greatestFiniteMagnitude), line = (zoom?(16) ?? 16) * leading
        let height = storage.length == 0 ? line : storage.boundingRect(with: room, options: [.usesLineFragmentOrigin, .usesFontLeading]).height
        return (max(line, height + (editor.string.hasSuffix("\n") ? line : 0)) + 2 * inset.height).rounded(.up)
    }

    func caret(in view: NSView) -> CGRect? {
        guard let manager = editor.layoutManager, let container = editor.textContainer else { return nil }
        let at = NSMaxRange(editor.selectedRange()), length = (editor.string as NSString).length
        manager.ensureLayout(for: container)
        var rect: CGRect
        if at >= length, manager.extraLineFragmentTextContainer != nil {
            rect = manager.extraLineFragmentRect
        } else if length == 0 {
            rect = CGRect(x: 0, y: 0, width: 2, height: (zoom?(16) ?? 16) * leading)
        } else {
            rect = manager.lineFragmentRect(forGlyphAt: manager.glyphIndexForCharacter(at: min(at, length - 1)), effectiveRange: nil)
        }
        rect = rect.offsetBy(dx: inset.width, dy: inset.height)
        let shown = editor.convert(rect, to: view).intersection(convert(bounds, to: view))
        return shown.isNull ? nil : shown
    }

    func draw(_ pen: Pen, _ box: CGRect, isEnabled: Bool = true) {
        let theme = pen.theme, zoom = zoom ?? Zoom(traitCollection)
        pen.field(box, isFocused: hasFocus, isEnabled: isEnabled)
        guard content.isEmpty, !placeholder.isEmpty else { return }
        let size = zoom(16), role: FontRole = isMono ? .mono : .regular
        if lines?.key != placeholder || lines?.width != box.width || lines?.zoom != zoom {
            lines = (placeholder, box.width, zoom, pen.ctx.atlas.wrapLines(text: placeholder, role: role, sizePt: size, maxWidthPt: box.width - 24).map(\.text))
        }
        let color = theme.paper == Theme.light.paper ? Color(0xa9a9a9) : Color(0xa1a2b6)
        for (n, line) in (lines?.list ?? []).enumerated() { pen.text(line, x: box.minX + 12, middle: box.minY + 10 + (CGFloat(n) + 0.5) * size * leading, role, size, color) }
    }

    // MARK: Editing

    func newLine() {
        editor.isBreaking = true
        editor.insertText("\n", replacementRange: editor.selectedRange())
        editor.isBreaking = false
    }

    func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(insertNewline):
            guard isSingleLine || sends else { return false }
            if sends, NSApp.currentEvent?.modifierFlags.contains(.shift) == true { newLine() } else { submitted() }
        case #selector(insertNewlineIgnoringFieldEditor), #selector(insertLineBreak):
            guard sends else { return false }
            newLine()
        // Like a browser's text box.
        case #selector(insertTab): tab(back: false)
        case #selector(insertBacktab): tab(back: true)
        case #selector(cancelOperation): nextResponder?.tryToPerform(selector, with: nil)
        default: return false
        }
        return true
    }

    func textView(_ textView: NSTextView, shouldChangeTextIn range: NSRange, replacementString string: String?) -> Bool {
        guard let string else { return true }
        var fitting = isSingleLine ? string.components(separatedBy: .newlines).joined(separator: " ") : string
        if limit != .max {
            let room = max(0, limit - content.unicodeScalars.count + (content as NSString).substring(with: range).unicodeScalars.count)
            if fitting.unicodeScalars.count > room { fitting = String(String.UnicodeScalarView(fitting.unicodeScalars.prefix(room))) }
        }
        guard fitting != string, !editor.hasMarkedText() else { return true }
        if !fitting.isEmpty { editor.insertText(fitting, replacementRange: range) }
        return false
    }

    func textDidChange(_ note: Notification) {
        edited()
        moved()
    }

    func textViewDidChangeSelection(_ note: Notification) { if hasFocus { moved() } }
}

/// The search bar's text. The bar draws only the filter's badge, behind it.
final class SearchField: PlainView, NSTextFieldDelegate {
    enum Key { case escape, up, down }

    /// The `site:` or `author:` the text starts with, and how much further everything after it sits.
    var prefix = 0 { didSet { if prefix != oldValue { color() } } }
    var gap: CGFloat = 0 { didSet { if gap != oldValue { color() } } }
    var inset: CGFloat = 12 { didSet { needsLayout = true } }
    var pressed: (Key) -> Bool = { _ in false }
    var edited: () -> Void = {}
    var submitted: () -> Void = {}
    private let field = NSTextField()
    private var isBadged = false

    init() {
        super.init(frame: .zero)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.textColor = .theme(\.ink)
        field.isAutomaticTextCompletionEnabled = false
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.delegate = self
        addSubview(field)
        NotificationCenter.default.addObserver(self, selector: #selector(moved), name: NSTextView.didChangeSelectionNotification, object: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// The badge goes while the caret is inside it.
    @objc private func moved(_ note: Notification) {
        guard prefix > 0, let editor, note.object as? NSTextView === editor, !isComposing, isBadged != (editor.selectedRange().location >= prefix) else { return }
        color()
        edited()
    }

    var font: NSFont? {
        get { field.font }
        set {
            field.font = newValue
            color()
            needsLayout = true
        }
    }
    var text: String? {
        get { field.stringValue }
        set {
            field.stringValue = newValue ?? ""
            field.currentEditor()?.selectedRange = NSRange(location: field.stringValue.utf16.count, length: 0)
            color()
        }
    }
    private var editor: NSTextView? { field.currentEditor() as? NSTextView }
    var isComposing: Bool { editor?.hasMarkedText() ?? false }
    var caret: Int? { editor?.selectedRange().location }
    /// How far a long query has scrolled sideways.
    var scrolled: CGFloat { editor.map { max(0, $0.enclosingScrollView?.contentView.bounds.minX ?? ($0.superview as? NSClipView)?.bounds.minX ?? 0) } ?? 0 }

    /// The badge is as yellow in the dark, so what it holds stays dark. A wider last letter leaves room after it.
    private func color() {
        guard let font else { return }
        let line = NSMutableParagraphStyle()
        line.lineBreakMode = .byClipping
        let plain: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.theme(\.ink), .paragraphStyle: line]
        let storage = editor?.textStorage ?? NSMutableAttributedString(string: field.stringValue)
        storage.setAttributes(plain, range: NSRange(location: 0, length: storage.length))
        isBadged = prefix > 0 && prefix <= storage.length && (caret ?? prefix) >= prefix
        if isBadged {
            storage.addAttribute(.foregroundColor, value: NSColor(Theme.night), range: NSRange(location: 0, length: prefix))
            storage.addAttribute(.kern, value: gap, range: NSRange(location: prefix - 1, length: 1))
        }
        if let editor { editor.typingAttributes = plain } else { field.attributedStringValue = storage }
    }

    override var hasFocus: Bool { field.currentEditor() != nil }

    @discardableResult override func focus() -> Bool {
        guard let window else { return false }
        guard !hasFocus, window.makeFirstResponder(field) else { return hasFocus }
        editor?.selectedRange = NSRange(location: field.stringValue.utf16.count, length: 0)
        editor?.insertionPointColor = .theme(\.active)
        color()
        edited()
        return true
    }

    @discardableResult override func unfocus() -> Bool { hasFocus && giveBack() }
    override func name(_ name: String?) { field.setAccessibilityLabel(name) }
    override func identify(_ id: String) { field.setAccessibilityIdentifier(id) }

    override func layoutSubviews() {
        let height = field.intrinsicContentSize.height
        // The cell starts its text two points in.
        field.frame = CGRect(x: inset - 2, y: ((bounds.height - height) / 2).rounded(), width: max(0, bounds.width - inset - 8), height: height)
    }

    override func mouseDown(with event: NSEvent) { _ = focus() }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .iBeam) }

    func controlTextDidChange(_ note: Notification) {
        if !isComposing, case var cut = field.stringValue, cut.utf16.count > 259 {
            while cut.utf16.count > 259 { cut.removeLast() }
            field.stringValue = cut
        }
        edited()
        color()
    }

    func controlTextDidBeginEditing(_ note: Notification) { edited() }
    func controlTextDidEndEditing(_ note: Notification) {
        Task {
            color()
            edited()
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard !isComposing else { return false }
        switch selector {
        case #selector(insertNewline):
            submitted()
            return true
        case #selector(cancelOperation): return pressed(.escape)
        case #selector(moveUp): return pressed(.up)
        case #selector(moveDown): return pressed(.down)
        default: return false
        }
    }
}

enum Keyboard {
    static func show(for field: SearchField) { field.focus() }
}

/// The system's slider, as the avatar editor knows it.
final class UISlider: NSSlider {
    var changed: () -> Void = {}

    init() {
        super.init(frame: .zero)
        target = self
        action = #selector(slid)
        isContinuous = true
    }

    required init?(coder: NSCoder) { fatalError() }

    var minimumValue: Float { get { Float(minValue) } set { minValue = Double(newValue) } }
    var maximumValue: Float { get { Float(maxValue) } set { maxValue = Double(newValue) } }
    var value: Float { get { floatValue } set { floatValue = newValue } }
    @objc private func slid() { changed() }
}

/// Takes the pointer over the drawing.
final class Easel: PlainView {
    var began: (CGPoint) -> Void = { _ in }
    var moved: (CGPoint, CGPoint) -> Void = { _, _ in }
    /// How much two fingers have spread since the last call.
    var pinched: (CGFloat) -> Void = { _ in }
    var ended: () -> Void = {}
    var crops = false
    private var last = CGPoint.zero

    init() { super.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError() }

    private func point(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(superview)
        last = point(event)
        began(last)
    }

    override func mouseDragged(with event: NSEvent) {
        let point = point(event)
        moved(point, last)
        last = point
    }

    override func mouseUp(with event: NSEvent) { ended() }
    override func magnify(with event: NSEvent) {
        if crops { pinched(1 + event.magnification) }
        if event.phase == .ended { ended() }
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: crops ? .openHand : .crosshair) }
}
#endif
