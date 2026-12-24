#if os(macOS)
import AppKit
import Quartz

/// The Mac's text selection over glyphs that Metal draws: by character, word or paragraph, with Look Up, Services and the usual keys.
final class TextHost: PlainView, NSServicesMenuRequestor {
    private(set) var id: String?
    var shifts: [CGFloat] = [] { didSet { if shifts != oldValue { changed() } } }
    /// The highlight has to be drawn again.
    var changed: () -> Void = {}

    private var load: () -> BodyText = { BodyText(string: "", lines: []) }
    private var loaded: BodyText?
    private var text: BodyText {
        if let loaded { return loaded }
        let text = load()
        loaded = text
        return text
    }

    private enum Unit { case character, word, paragraph }
    private var unit = Unit.character
    /// What the selection grows from, and its moving end.
    private var anchor = NSRange(location: 0, length: 0)
    private var head = 0
    private var selected = NSRange(location: 0, length: 0) { didSet { if selected != oldValue { changed() } } }
    var hasSelection: Bool { selected.length > 0 }
    private var string: String { text.string.substring(with: selected) }

    override init(frame: NSRect = .zero) {
        super.init(frame: frame)
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ id: String, _ load: @escaping () -> BodyText) {
        clear()
        self.id = id
        self.load = load
        loaded = nil
    }

    func clear() {
        selected = NSRange(location: 0, length: 0)
        (anchor, head) = (selected, 0)
        if hasFocus { window?.makeFirstResponder(superview) }
        id = nil
        frame = .zero
    }

    // The page passes on the events, as links and buttons sit among the text.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override var acceptsFirstResponder: Bool { true }
    override func becomeFirstResponder() -> Bool {
        changed()
        return true
    }
    override func resignFirstResponder() -> Bool {
        changed()
        return true
    }

    // MARK: Geometry

    private func shift(_ line: BodyText.Line) -> CGFloat { line.code.flatMap { shifts.indices.contains($0.index) ? shifts[$0.index] : nil } ?? 0 }

    /// The last line starting at or before `index`.
    private func row(_ index: Int) -> Int {
        var low = 0, high = text.lines.count
        while low < high {
            let middle = (low + high) / 2
            if text.lines[middle].range.location <= index { low = middle + 1 } else { high = middle }
        }
        return max(0, low - 1)
    }

    /// The gap between characters nearest a point. Above the text is its start, and below it its end.
    private func index(at point: CGPoint) -> Int {
        guard let first = text.lines.first, let last = text.lines.last else { return 0 }
        if point.y < first.rect.minY { return 0 }
        if point.y > last.rect.maxY { return text.string.length }
        let line = text.lines.last { $0.rect.minY <= point.y } ?? first
        return line.index(at: point.x + shift(line))
    }

    /// The character under a point, for picking a word.
    private func character(at point: CGPoint) -> Int {
        let at = index(at: point)
        guard let line = text.lines.indices.contains(row(at)) ? text.lines[row(at)] : nil else { return at }
        return max(0, min(line.x(at: at) - shift(line) > point.x ? at - 1 : at, text.string.length - 1))
    }

    private func rects(_ range: NSRange) -> [CGRect] {
        text.lines.dropFirst(row(range.location)).prefix { $0.range.location < NSMaxRange(range) }.compactMap { line in
            let part = NSIntersectionRange(line.range, range)
            guard part.length > 0 else { return nil }
            let a = line.x(at: part.location), b = line.x(at: NSMaxRange(part))
            let rect = CGRect(x: min(a, b) - shift(line), y: line.rect.minY, width: abs(b - a), height: line.rect.height)
            guard let box = line.code?.rect else { return rect }
            let shown = rect.intersection(box)
            return shown.isEmpty ? nil : shown
        }
    }

    var highlights: [CGRect] { hasSelection ? rects(selected).map { $0.offsetBy(dx: frame.minX, dy: frame.minY) } : [] }

    // MARK: Pointer

    private func span(_ index: Int) -> NSRange {
        let string = text.string
        guard string.length > 0 else { return NSRange(location: 0, length: 0) }
        let at = min(max(0, index), string.length - 1)
        return switch unit {
        case .character: NSRange(location: min(max(0, index), string.length), length: 0)
        case .word: NSAttributedString(string: string as String).doubleClick(at: at)
        case .paragraph: string.paragraphRange(for: NSRange(location: at, length: 0))
        }
    }

    private func point(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }

    func press(_ event: NSEvent) {
        window?.makeFirstResponder(self)
        let point = point(event)
        unit = event.clickCount >= 3 ? .paragraph : event.clickCount == 2 ? .word : .character
        if event.modifierFlags.contains(.shift), hasSelection || anchor.length > 0 || head > 0 {
            unit = .character
            return extend(to: index(at: point))
        }
        anchor = span(unit == .character ? index(at: point) : character(at: point))
        head = NSMaxRange(anchor)
        selected = anchor
    }

    func drag(_ event: NSEvent) { extend(to: unit == .character ? index(at: point(event)) : character(at: point(event))) }

    private func extend(to index: Int) {
        head = index
        selected = NSUnionRange(anchor, span(index))
    }

    private func isSelected(_ event: NSEvent) -> Bool { rects(selected).contains { $0.contains(point(event)) } }

    override func menu(for event: NSEvent) -> NSMenu? {
        if !isSelected(event) {
            unit = .word
            anchor = span(character(at: point(event)))
            head = NSMaxRange(anchor)
            selected = anchor
        }
        window?.makeFirstResponder(self)
        let menu = NSMenu(), words = string.trimmingCharacters(in: .whitespacesAndNewlines)
        if !words.isEmpty {
            let short = words.count > 28 ? words.prefix(27) + "…" : words[...]
            menu.addItem(ActionItem("Look Up “\(short)”") { [weak self] in self?.lookUp() })
            menu.addItem(.separator())
            menu.addItem(ActionItem("Copy") { [weak self] in self?.copy(nil) })
            menu.addItem(ActionItem("Share…") { [weak self] in
                guard let self, let rect = rects(selected).first else { return }
                NSSharingServicePicker(items: [string]).show(relativeTo: rect, of: self, preferredEdge: .minY)
            })
        }
        return menu
    }

    // MARK: Look Up

    private func lookUp() {
        guard hasSelection, let rect = rects(selected).first else { return }
        let line = text.lines[row(selected.location)], font = (CTLineGetGlyphRuns(line.line) as? [CTRun])?.first.flatMap { (CTRunGetAttributes($0) as NSDictionary)[kCTFontAttributeName] } ?? NSFont.systemFont(ofSize: 16)
        showDefinition(for: NSAttributedString(string: string, attributes: [.font: font]), at: CGPoint(x: rect.minX, y: rect.minY + rect.height * 0.75))
    }

    func define(_ event: NSEvent) {
        if !isSelected(event) {
            unit = .word
            anchor = span(character(at: point(event)))
            selected = anchor
        }
        lookUp()
    }

    // MARK: Keys

    @objc func copy(_ sender: Any?) { if hasSelection { UIPasteboard.general.string = string } }

    override func selectAll(_ sender: Any?) {
        anchor = NSRange(location: 0, length: 0)
        head = text.string.length
        selected = NSRange(location: 0, length: head)
    }

    override func keyDown(with event: NSEvent) { interpretKeyEvents([event]) }
    override func cancelOperation(_ sender: Any?) { clear() }
    override func doCommand(by selector: Selector) { if responds(to: selector) { perform(selector, with: nil) } else { superview?.doCommand(by: selector) } }
    override func insertText(_ text: Any) { superview?.insertText(text) }

    private func move(to index: Int) {
        unit = .character
        extend(to: min(max(0, index), text.string.length))
    }

    override func moveLeftAndModifySelection(_ sender: Any?) { if head > 0 { move(to: text.string.rangeOfComposedCharacterSequence(at: head - 1).location) } }
    override func moveRightAndModifySelection(_ sender: Any?) { if head < text.string.length { move(to: NSMaxRange(text.string.rangeOfComposedCharacterSequence(at: head))) } }
    override func moveWordLeftAndModifySelection(_ sender: Any?) { move(to: NSAttributedString(string: text.string as String).nextWord(from: head, forward: false)) }
    override func moveWordRightAndModifySelection(_ sender: Any?) { move(to: NSAttributedString(string: text.string as String).nextWord(from: head, forward: true)) }
    override func moveUpAndModifySelection(_ sender: Any?) { move(by: -1) }
    override func moveDownAndModifySelection(_ sender: Any?) { move(by: 1) }
    override func moveToBeginningOfLineAndModifySelection(_ sender: Any?) { if !text.lines.isEmpty { move(to: text.lines[row(head)].range.location) } }
    override func moveToEndOfLineAndModifySelection(_ sender: Any?) { if !text.lines.isEmpty { move(to: NSMaxRange(text.lines[row(head)].range)) } }
    override func moveToBeginningOfDocumentAndModifySelection(_ sender: Any?) { move(to: 0) }
    override func moveToEndOfDocumentAndModifySelection(_ sender: Any?) { move(to: text.string.length) }

    private func move(by lines: Int) {
        guard !text.lines.isEmpty else { return }
        let from = row(head), to = from + lines
        guard text.lines.indices.contains(to) else { return move(to: to < 0 ? 0 : text.string.length) }
        move(to: text.lines[to].index(at: text.lines[from].x(at: head)))
    }

    // MARK: Services

    override func validRequestor(forSendType send: NSPasteboard.PasteboardType?, returnType: NSPasteboard.PasteboardType?) -> Any? {
        send == .string && returnType == nil && hasSelection ? self : super.validRequestor(forSendType: send, returnType: returnType)
    }

    func writeSelection(to pasteboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        pasteboard.clearContents()
        return hasSelection && pasteboard.setString(string, forType: .string)
    }
}
#endif
