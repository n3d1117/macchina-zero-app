import CoreText
#if os(macOS)
import AppKit
#else
import UIKit
#endif

nonisolated struct BodyText {
    struct Line {
        struct Piece {
            let source: NSRange
            let start: Int
        }

        let line: CTLine
        let rect: CGRect
        nonisolated let range: NSRange
        let pieces: [Piece]
        var code: (index: Int, rect: CGRect)?

        func x(at index: Int) -> CGFloat {
            let index = min(max(index, range.location), NSMaxRange(range))
            let piece = pieces.last { $0.start <= index } ?? pieces[0]
            let source = min(max(index - piece.start, 0), piece.source.length) + piece.source.location
            return rect.minX + CTLineGetOffsetForStringIndex(line, source, nil)
        }

        func index(at x: CGFloat) -> Int {
            let source = CTLineGetStringIndexForPosition(line, CGPoint(x: x - rect.minX, y: 0))
            guard source != kCFNotFound else { return range.location }
            let piece = pieces.last { $0.source.location <= source } ?? pieces[0]
            return min(max(piece.start + min(max(source - piece.source.location, 0), piece.source.length), range.location), NSMaxRange(range))
        }
    }

    var string: NSString
    var lines: [Line]
}

#if os(iOS)
/// UIKit's own text selection over glyphs that Metal draws.
final class TextHost: UIView, UITextInput {
    private final class Position: UITextPosition {
        nonisolated let index: Int
        init(_ index: Int) { self.index = index }
        nonisolated override func isEqual(_ object: Any?) -> Bool { (object as? Position)?.index == index }
        nonisolated override var hash: Int { index }
    }

    private final class Span: UITextRange {
        nonisolated let range: NSRange
        init(_ range: NSRange) { self.range = range }
        override var isEmpty: Bool { range.length == 0 }
        override var start: UITextPosition { Position(range.location) }
        override var end: UITextPosition { Position(NSMaxRange(range)) }
        nonisolated override func isEqual(_ object: Any?) -> Bool { (object as? Span)?.range == range }
        nonisolated override var hash: Int { range.hashValue }
    }

    final class Highlight: UITextSelectionRect {
        private let frame: CGRect, isFirst, isLast: Bool
        init(_ frame: CGRect, isFirst: Bool, isLast: Bool) {
            self.frame = frame
            self.isFirst = isFirst
            self.isLast = isLast
        }
        override var rect: CGRect { frame }
        override var writingDirection: NSWritingDirection { .leftToRight }
        override var containsStart: Bool { isFirst }
        override var containsEnd: Bool { isLast }
        override var isVertical: Bool { false }
    }

    private(set) var id: String?
    var shifts: [CGFloat] = [] {
        didSet {
            guard hasSelection, shifts != oldValue else { return }
            inputDelegate?.selectionWillChange(self)
            inputDelegate?.selectionDidChange(self)
        }
    }
    private var load: () -> BodyText = { BodyText(string: "", lines: []) }
    private var loaded: BodyText?
    private var text: BodyText {
        if let loaded { return loaded }
        let text = load()
        loaded = text
        return text
    }
    private var selected: NSRange?
    private let interaction = UITextInteraction(for: .nonEditable)

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        interaction.textInput = self
        addInteraction(interaction)
    }

    required init?(coder: NSCoder) { fatalError() }

    var hasSelection: Bool { (selected?.length ?? 0) > 0 }

    func show(_ id: String, _ load: @escaping () -> BodyText) {
        clear()
        self.id = id
        self.load = load
        loaded = nil
    }

    func clear() {
        if selected != nil { selectedTextRange = nil }
        if isFirstResponder { resignFirstResponder() }
        id = nil
        frame = .zero
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.insetBy(dx: hasSelection ? -24 : 0, dy: hasSelection ? -24 : 0).contains(point)
    }

    override var canBecomeFirstResponder: Bool { true }
    override var inputView: UIView? { UIView() }
    var isEditable: Bool { false }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        switch action {
        case #selector(copy(_:)): hasSelection
        case #selector(selectAll(_:)): (selected?.length ?? 0) < text.string.length
        case #selector(cut(_:)), #selector(paste(_:)), #selector(delete(_:)): false
        default: super.canPerformAction(action, withSender: sender)
        }
    }

    override func copy(_ sender: Any?) {
        if let selectedTextRange { UIPasteboard.general.string = text(in: selectedTextRange) }
    }

    override func selectAll(_ sender: Any?) { selectedTextRange = Span(NSRange(location: 0, length: text.string.length)) }

    // MARK: UITextInput

    weak var inputDelegate: UITextInputDelegate?
    lazy var tokenizer: UITextInputTokenizer = UITextInputStringTokenizer(textInput: self)
    var markedTextRange: UITextRange? { nil }
    var markedTextStyle: [NSAttributedString.Key: Any]?
    var hasText: Bool { text.string.length > 0 }
    var beginningOfDocument: UITextPosition { Position(0) }
    var endOfDocument: UITextPosition { Position(text.string.length) }

    var selectedTextRange: UITextRange? {
        get { selected.map(Span.init) }
        set {
            inputDelegate?.selectionWillChange(self)
            selected = (newValue as? Span)?.range
            inputDelegate?.selectionDidChange(self)
        }
    }

    func insertText(_ text: String) {}
    func deleteBackward() {}
    func replace(_ range: UITextRange, withText text: String) {}
    func setMarkedText(_ markedText: String?, selectedRange: NSRange) {}
    func unmarkText() {}
    func baseWritingDirection(for position: UITextPosition, in direction: UITextStorageDirection) -> NSWritingDirection { .natural }
    func setBaseWritingDirection(_ writingDirection: NSWritingDirection, for range: UITextRange) {}

    private func shift(_ line: BodyText.Line) -> CGFloat { line.code.flatMap { shifts.indices.contains($0.index) ? shifts[$0.index] : nil } ?? 0 }

    private func index(_ position: UITextPosition) -> Int { (position as? Position)?.index ?? 0 }

    func text(in range: UITextRange) -> String? {
        (range as? Span).map { text.string.substring(with: NSIntersectionRange($0.range, NSRange(location: 0, length: text.string.length))) }
    }

    func textRange(from: UITextPosition, to: UITextPosition) -> UITextRange? {
        let a = index(from), b = index(to)
        return Span(NSRange(location: min(a, b), length: abs(a - b)))
    }

    func position(from position: UITextPosition, offset: Int) -> UITextPosition? {
        let target = index(position) + offset
        return (0...text.string.length).contains(target) ? Position(target) : nil
    }

    func position(from position: UITextPosition, in direction: UITextLayoutDirection, offset: Int) -> UITextPosition? {
        switch direction {
        case .left: return self.position(from: position, offset: -offset)
        case .right: return self.position(from: position, offset: offset)
        default:
            let from = index(position), n = row(from) + (direction == .up ? -offset : offset)
            guard text.lines.indices.contains(n) else { return nil }
            return Position(text.lines[n].index(at: text.lines[row(from)].x(at: from)))
        }
    }

    func compare(_ position: UITextPosition, to other: UITextPosition) -> ComparisonResult {
        let a = index(position), b = index(other)
        return a < b ? .orderedAscending : a > b ? .orderedDescending : .orderedSame
    }

    func offset(from: UITextPosition, to: UITextPosition) -> Int { index(to) - index(from) }

    func position(within range: UITextRange, farthestIn direction: UITextLayoutDirection) -> UITextPosition? {
        direction == .left || direction == .up ? range.start : range.end
    }

    func characterRange(byExtending position: UITextPosition, in direction: UITextLayoutDirection) -> UITextRange? {
        let at = index(position) - (direction == .left || direction == .up ? 1 : 0)
        guard at >= 0, at < text.string.length else { return nil }
        return Span(text.string.rangeOfComposedCharacterSequence(at: at))
    }

    /// The last line starting at or before `index`.
    private func row(_ index: Int) -> Int {
        var low = 0, high = text.lines.count
        while low < high {
            let middle = (low + high) / 2
            if text.lines[middle].range.location <= index { low = middle + 1 } else { high = middle }
        }
        return max(0, low - 1)
    }

    func caretRect(for position: UITextPosition) -> CGRect {
        guard !text.lines.isEmpty else { return .zero }
        let line = text.lines[row(index(position))]
        var x = line.x(at: index(position)) - shift(line)
        if let box = line.code?.rect { x = min(max(x, box.minX), box.maxX) }
        return CGRect(x: x - 1, y: line.rect.minY, width: 2, height: line.rect.height)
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

    func firstRect(for range: UITextRange) -> CGRect { (range as? Span).flatMap { rects($0.range).first } ?? caretRect(for: range.start) }

    func selectionRects(for range: UITextRange) -> [UITextSelectionRect] {
        let all = (range as? Span).map { rects($0.range) } ?? []
        return all.enumerated().map { Highlight($1, isFirst: $0 == 0, isLast: $0 == all.count - 1) }
    }

    func closestPosition(to point: CGPoint) -> UITextPosition? {
        guard let line = text.lines.last(where: { $0.rect.minY <= point.y }) ?? text.lines.first else { return beginningOfDocument }
        let at = line.index(at: point.x + shift(line))
        guard at > 0, at < text.string.length else { return Position(at) }
        let character = text.string.rangeOfComposedCharacterSequence(at: at)
        return Position(character.location)
    }

    func closestPosition(to point: CGPoint, within range: UITextRange) -> UITextPosition? {
        guard let span = range as? Span, let at = closestPosition(to: point) else { return nil }
        return Position(min(max(index(at), span.range.location), NSMaxRange(span.range)))
    }

    func characterRange(at point: CGPoint) -> UITextRange? {
        guard let at = closestPosition(to: point), index(at) < text.string.length else { return nil }
        return Span(text.string.rangeOfComposedCharacterSequence(at: index(at)))
    }
}
#endif
