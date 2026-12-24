import MZCore
#if os(macOS)
import AppKit
#else
import UIKit
#endif
import ZeroKitCore

#if os(iOS)
/// A real text field for typing, the caret, selection and dictation. Its text is clear: the bar draws it in Metal, with room for the filter's badge.
final class SearchField: UITextField {
    /// The `site:` or `author:` the text starts with, and how much further everything after it sits.
    var prefix = 0
    var gap: CGFloat = 0
    var inset: CGFloat = 12
    enum Key { case escape, up, down }
    var pressed: (Key) -> Bool = { _ in false }
    var caret: Int? { selectedTextRange.map { offset(from: beginningOfDocument, to: $0.start) } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        autocorrectionType = .no
        autocapitalizationType = .none
        spellCheckingType = .no
        smartInsertDeleteType = .no
        smartDashesType = .no
        smartQuotesType = .no
        returnKeyType = .search
        textColor = .clear
    }

    required init?(coder: NSCoder) { fatalError() }

    override func textRect(forBounds bounds: CGRect) -> CGRect { bounds.inset(by: UIEdgeInsets(top: 0, left: inset, bottom: 0, right: 12 + (prefix > 0 ? gap : 0))) }
    override func editingRect(forBounds bounds: CGRect) -> CGRect { textRect(forBounds: bounds) }

    /// How far a long query has scrolled sideways.
    var scrolled: CGFloat { isEditing ? max(0, textRect(forBounds: bounds).minX - convert(super.caretRect(for: beginningOfDocument), from: textInputView).minX - 1) : 0 }

    private func shift(_ position: UITextPosition) -> CGFloat { prefix > 0 && offset(from: beginningOfDocument, to: position) >= prefix ? gap : 0 }

    override func caretRect(for position: UITextPosition) -> CGRect { super.caretRect(for: position).offsetBy(dx: shift(position), dy: 0) }

    private func widened(_ rect: CGRect, _ range: UITextRange) -> CGRect {
        let start = shift(range.start)
        return CGRect(x: rect.minX + start, y: rect.minY, width: rect.width + shift(range.end) - start, height: rect.height)
    }

    override func firstRect(for range: UITextRange) -> CGRect { widened(super.firstRect(for: range), range) }

    override func selectionRects(for range: UITextRange) -> [UITextSelectionRect] {
        super.selectionRects(for: range).map { TextHost.Highlight(widened($0.rect, range), isFirst: $0.containsStart, isLast: $0.containsEnd) }
    }

    private func unshifted(_ point: CGPoint) -> CGPoint {
        guard prefix > 0, let end = position(from: beginningOfDocument, offset: prefix), case let edge = super.caretRect(for: end).minX, point.x > edge else { return point }
        return CGPoint(x: max(edge, point.x - gap), y: point.y)
    }

    override func closestPosition(to point: CGPoint) -> UITextPosition? { super.closestPosition(to: unshifted(point)) }
    override func closestPosition(to point: CGPoint, within range: UITextRange) -> UITextPosition? { super.closestPosition(to: unshifted(point), within: range) }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let key: Key? = switch presses.first?.key?.keyCode {
        case .keyboardEscape: .escape
        case .keyboardUpArrow: .up
        case .keyboardDownArrow: .down
        default: nil
        }
        if markedTextRange == nil, let key, pressed(key) { return }
        super.pressesBegan(presses, with: event)
    }
}
#endif
/// The site's search bar. It slides out from under the toolbar of the page below, which stays drawn until the bar has settled.
final class Search: NSObject {
    private static let focus = Color(0xe27546)
    private static let limit = 259
    private static let filters = [(tag: "site:", hint: "domain.com", title: "Stories from a website", missing: "Enter a domain such as example.com."),
                                  (tag: "author:", hint: "username", title: "Stories by a user", missing: "Enter a username.")]

    let field = SearchField()
    /// The page search opened over. Nil when a link opened it.
    private(set) weak var base: CanvasViewController?
    /// How far that page was scrolled.
    private let lift: CGFloat
    private let showsTabs: Bool
    private var spring: Spring
    private var isAnimated: Bool
    private(set) var query: String?
    /// The site's words when there is nothing to list.
    var answer: String?
    var isBusy = false
    var submit: (String) -> Void = { _ in }
    var changed: () -> Void = {}
    var moved: () -> Void = {}
    var cancel: () -> Void = {}
    private var closed: (() -> Void)?
    private var zoom = Zoom(UITraitCollection.current)
    private var choice: Int?

    init(over base: CanvasViewController? = nil, query: String? = nil) {
        self.base = base
        self.query = query
        lift = max(0, base?.scrollView.contentOffset.y ?? 0)
        showsTabs = base?.page?.toolbar.showsTabs ?? true
        isAnimated = base != nil && lift < 120 && !UIAccessibility.isReduceMotionEnabled
        spring = Spring(value: isAnimated ? 0 : 1, target: 1)
        super.init()
        if let base { zoom = base.fit }
        field.text = query
        field.name("Search by title keyword, site or author")
        field.identify("search.field")
        #if os(iOS)
        field.delegate = self
        field.addTarget(self, action: #selector(edited), for: [.editingChanged, .editingDidBegin, .editingDidEnd])
        #else
        field.edited = { [weak self] in self?.edited() }
        field.submitted = { [weak self] in self?.entered() }
        #endif
        field.pressed = { [weak self] in self?.pressed($0) ?? false }
        edited()
    }

    // MARK: Motion

    private var shown: CGFloat { min(1, max(0, spring.value)) }
    var isOpen: Bool { spring.target == 1 }
    var isSettled: Bool { isOpen && shown == 1 }

    /// Glides between this page's own scroll position and the one below.
    func offset(_ scrolled: CGFloat) -> CGFloat { scrolled + (lift - scrolled) * (1 - shown) }

    func close(_ done: @escaping () -> Void) {
        guard isOpen else { return }
        closesMenu = showsMenu
        spring.target = 0
        closed = done
        field.unfocus()
        if !isAnimated || UIAccessibility.isReduceMotionEnabled { spring = Spring() }
        changed()
    }

    func step(_ dt: Float, width: CGFloat, inset: CGFloat, scrolled: CGFloat, zoom: Zoom) -> Bool {
        let moving = spring.step(min(dt, 1 / 60))
        place(width: width, inset: inset, scrolled: scrolled, zoom: zoom)
        if moving { moved() }
        if !isOpen, spring.value < 0.002, let closed {
            self.closed = nil
            Task { @MainActor in closed() }
        }
        return moving
    }

    // MARK: Layout

    private var size: CGFloat { zoom.bar(16) }
    private var side: CGFloat { (zoom.bar(23.2) + 20.8).rounded() }
    private var bar: CGFloat { side + 34 }
    private var strip: CGFloat { Pen.toolbarHeight(zoom, community: false, tabs: showsTabs) }
    /// What the page below adds to the toolbar: a community's banner, which folds away.
    private var extra: CGFloat { base?.page.map { max(0, $0.chromeHeight - strip) } ?? 0 }
    var height: CGFloat { strip + bar }
    var push: CGFloat { (extra - bar) * (1 - shown) }
    private var seam: CGFloat { strip + extra * (1 - shown) }

    private var measured: (title: String, zoom: Zoom, width: CGFloat)?

    private func frames(_ width: CGFloat) -> (box: CGRect, button: CGRect, title: String) {
        let title = width > 500 ? "Search stories" : "Search", tall = (zoom.bar(14) * 1.35 + 20).rounded()
        if measured?.title != title || measured?.zoom != zoom { measured = (title, zoom, Fonts.width(title, .monoMedium, zoom.bar(14)).rounded(.up) + 30) }
        let w = measured?.width ?? 0, y = seam + 17 - bar * (1 - shown)
        let room = width - 2 * zoom.edge - 12 - w, box = CGRect(x: zoom.edge, y: y, width: width > 500 ? min(350, room) : room, height: side)
        return (box, CGRect(x: box.maxX + 12, y: box.midY - tall / 2, width: w, height: tall), title)
    }

    private func place(width: CGFloat, inset: CGFloat, scrolled: CGFloat, zoom: Zoom) {
        if zoom != self.zoom || field.font?.pointSize != zoom.bar(16) {
            self.zoom = zoom
            field.font = .systemFont(ofSize: size)
            field.gap = size * 0.8
            field.setNeedsLayout()
        }
        let frame = frames(width).box.offsetBy(dx: 0, dy: inset + scrolled - offset(scrolled))
        if field.frame != frame { field.frame = frame }
        if field.alpha != shown { field.alpha = shown }
        #if os(iOS)
        let tint = field.traitCollection.userInterfaceStyle == .dark ? UIColor(red: 0.76, green: 0.71, blue: 1, alpha: 1) : UIColor(red: 0.32, green: 0.27, blue: 0.66, alpha: 1)
        if field.tintColor != tint { field.tintColor = tint }
        #endif
    }

    // MARK: Editing

    private var text: String { field.text ?? "" }
    private var filter: Int? { Self.filters.firstIndex { text.lowercased().hasPrefix($0.tag) } }
    private var isBare: Bool { filter.map { text.count == Self.filters[$0].tag.count } ?? false }
    private var showsMenu: Bool { (isOpen ? field.hasFocus : closesMenu) && text.isEmpty && Dropdown.open == nil }
    private var closesMenu = false

    @objc private func edited() {
        let prefix = filter.map { Self.filters[$0].tag.utf16.count } ?? 0
        if prefix != field.prefix {
            field.prefix = prefix
            field.inset = prefix > 0 ? 14 : 12
            #if os(iOS)
            field.setNeedsLayout()
            field.layoutIfNeeded()
            field.selectedTextRange = field.selectedTextRange
            #else
            field.gap = size * 0.8
            #endif
        }
        if field.hasFocus { Dropdown.open = nil }
        if !text.isEmpty || !field.hasFocus { choice = nil }
        changed()
    }

    private func entered() { if text.isEmpty, let choice { pick(Self.filters[choice].tag) } else { go() } }

    #if os(iOS)
    func textFieldDidChangeSelection(_ textField: UITextField) { changed() }

    func textField(_ textField: UITextField, shouldChangeCharactersIn range: NSRange, replacementString string: String) -> Bool {
        let room = Self.limit - text.utf16.count + range.length
        guard string.utf16.count > max(room, range.length), field.markedTextRange == nil else { return true }
        var cut = string
        while cut.utf16.count > room, !cut.isEmpty { cut.removeLast() }
        if !cut.isEmpty { field.insertText(cut) }
        return false
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        entered()
        return false
    }
    #endif

    private func pressed(_ key: SearchField.Key) -> Bool {
        switch key {
        case .escape: cancel()
        case .down where showsMenu: choice = choice.map { ($0 + 1) % Self.filters.count } ?? 0
        case .up where showsMenu: choice = choice.map { ($0 + Self.filters.count - 1) % Self.filters.count } ?? Self.filters.count - 1
        default: return false
        }
        changed()
        return true
    }

    private func pick(_ tag: String) {
        field.focus()
        field.text = tag
        edited()
    }

    private func go() {
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if typed.isEmpty {
            field.focus()
        } else if let filter, isBare {
            field.focus()
            Haptics.fail(field)
            UIAccessibility.post(notification: .announcement, argument: Self.filters[filter].missing)
        } else {
            field.unfocus()
            query = typed
            submit(typed)
        }
    }

    /// Whether the tap was meant for the bar. Any other tap puts the keyboard away, and goes on.
    func tap(_ id: String) -> Bool {
        if id == "search.go" {
            go()
        } else if id.hasPrefix("search.pick.") {
            pick(String(id.dropFirst(12)))
        } else {
            field.unfocus()
            return id == "search.outside"
        }
        return true
    }

    // MARK: Drawing

    /// The toolbar, the page below while it still shows, and the bar. Returns the pen for this page's own rows.
    func draw(_ pen: Pen, _ viewport: CGSize, top: CGFloat, isLightMode: Bool, toolbar zoom: Zoom) -> Pen {
        var state = base?.page?.toolbar ?? Toolbar()
        state.showsTabs = showsTabs
        if top + strip + extra > -pen.margin { pen.toolbar(width: viewport.width, y: top, zoom: zoom, state, searching: shown, highlights: isSettled) }
        var content = pen
        if shown < 1 {
            let edge = top + seam + bar * shown, below = CGRect(x: 0, y: edge, width: viewport.width, height: max(0, viewport.height - edge))
            if let page = base?.page {
                let start = edge - page.chromeHeight, paper = pen.ctx.clearColor
                pen.ctx.page(below, shift: 0, hits: false)
                page.draw(pen.ctx, viewport, top: start, isLightMode: isLightMode, pressedID: nil)
                page.chrome(pen.ctx, viewport, top: start, isLightMode: isLightMode, pressedID: nil, tab: CGFloat(base?.tabIndex ?? 0))
                pen.ctx.page(nil, shift: 0)
                pen.ctx.clearColor = paper
            }
            pen.ctx.addRect(below, fill: pen.theme.paper, opacity: Float(min(1, 2 * shown)), layer: .cards)
            content.alpha = Float(max(0, 2 * shown - 1))
            content.layer = .cardOverlays
        }
        if top + height > -pen.margin { drawBar(pen, viewport.width, top) }
        if field.hasFocus { pen.hit("search.outside", CGRect(origin: .zero, size: viewport), z: -1, highlights: false) }
        return content
    }

    private func drawBar(_ pen: Pen, _ width: CGFloat, _ top: CGFloat) {
        var pen = pen
        let theme = pen.theme, frames = frames(width), box = frames.box.offsetBy(dx: 0, dy: top), button = frames.button.offsetBy(dx: 0, dy: top)
        let isFocused = field.hasFocus && isOpen, floor = CGRect(x: 0, y: top + seam, width: width, height: bar)
        pen.clip = floor
        pen.fill(CGRect(x: 0, y: box.minY - 17, width: width, height: bar), theme.tint)
        pen.fill(CGRect(x: 0, y: box.maxY + 16, width: width, height: 1), theme.line)
        if isFocused {
            pen.fill(box.insetBy(dx: -5, dy: -5), Self.focus)
            pen.fill(box.insetBy(dx: -2, dy: -2), theme.tint)
        }
        pen.fill(box, isFocused ? theme.active : theme.border)
        pen.fill(box.insetBy(dx: 1, dy: 1), theme.paper)

        pen.alpha = isBusy ? 0.65 : 1
        pen.fill(button.offsetBy(dx: 2, dy: 2), theme.ink)
        pen.fill(button, theme.active)
        let label = pen.ctx.atlas.measureWidth(text: frames.title, role: .monoMedium, sizePt: zoom.bar(14))
        pen.text(frames.title, x: button.midX - label / 2, middle: button.midY, .monoMedium, zoom.bar(14), theme.paper)
        pen.hit("search.go", button, label: "Search stories", z: 1, radius: 0, tint: theme.paper)
        pen.alpha = 1

        pen.clip = box.insetBy(dx: 1, dy: 1).intersection(floor)
        drawText(pen, box)
        if showsMenu { menu(pen, box, width, below: floor.minY) }
    }

    private func drawText(_ pen: Pen, _ box: CGRect) {
        let theme = pen.theme, atlas = pen.ctx.atlas, text = text
        guard !text.isEmpty else { return pen.text("Search by keyword", x: box.minX + 12, middle: box.midY, .regular, size, theme.muted) }
        #if os(macOS)
        // The field writes its own text here, over the badge.
        guard let filter else { return }
        #else
        guard let filter else { return pen.text(text, x: box.minX + 12 - field.scrolled, middle: box.midY, .regular, size, theme.ink) }
        #endif
        let count = Self.filters[filter].tag.count, tag = String(text.prefix(count)), rest = String(text.dropFirst(count))
        let x = box.minX + 14 - field.scrolled, end = x + atlas.measureWidth(text: tag, role: .regular, sizePt: size)
        // Moving the caret into the filter shows it as plain text, like the site.
        let caret = field.hasFocus ? field.caret ?? count : count
        if caret >= count { pen.fill(CGRect(x: x - 6, y: box.minY + 8, width: end - x + 12, height: box.height - 16), Theme.sun) }
        #if os(iOS)
        pen.text(tag, x: x, middle: box.midY, .regular, size, caret >= count ? Theme.night : theme.ink)
        if !rest.isEmpty { pen.text(rest, x: end + field.gap, middle: box.midY, .regular, size, theme.ink) }
        #endif
        if rest.isEmpty, caret >= count {
            pen.text(Self.filters[filter].hint, x: end + field.gap + 3, middle: box.midY, .regular, size, theme.muted)
        }
    }

    private func menu(_ pen: Pen, _ box: CGRect, _ width: CGFloat, below seam: CGFloat) {
        var pen = pen
        pen.clip = shown < 1 ? CGRect(x: 0, y: seam, width: width, height: pen.ctx.viewportPt.height) : nil
        pen.alpha = Float(max(0, 2 * shown - 1))
        pen.layer = .overlay
        let theme = pen.theme, row = zoom.icon(44), font = zoom.icon(14)
        let rect = CGRect(x: box.minX, y: box.maxY + 6, width: width > 500 ? box.width : width - 28, height: 2 * row + 10)
        let tags = Self.filters.map { pen.ctx.atlas.measureWidth(text: $0.tag, role: .monoMedium, sizePt: font) }
        // Nothing overlaps, so the panel fades as one.
        pen.fill(CGRect(x: rect.maxX, y: rect.minY + 3, width: 3, height: rect.height), theme.active)
        pen.fill(CGRect(x: rect.minX + 3, y: rect.maxY, width: rect.width - 3, height: 3), theme.active)
        pen.fill(CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: 1), theme.border)
        pen.fill(CGRect(x: rect.minX, y: rect.maxY - 1, width: rect.width, height: 1), theme.border)
        pen.fill(CGRect(x: rect.minX, y: rect.minY + 1, width: 1, height: rect.height - 2), theme.border)
        pen.fill(CGRect(x: rect.maxX - 1, y: rect.minY + 1, width: 1, height: rect.height - 2), theme.border)
        pen.fill(rect.insetBy(dx: 1, dy: 1), theme.paper)
        pen.hit("search.outside", rect, z: 9, highlights: false)
        for (n, filter) in Self.filters.enumerated() {
            let line = CGRect(x: rect.minX + 5, y: rect.minY + 5 + row * CGFloat(n), width: rect.width - 10, height: row), id = "search.pick." + filter.tag
            let isLit = pen.pressed == id || choice == n
            if isLit { pen.fill(line, theme.tint) }
            let tall = font * 1.35 + 4
            pen.fill(CGRect(x: line.minX + 10, y: line.midY - tall / 2, width: tags[n] + 12, height: tall), Theme.sun)
            pen.text(filter.tag, x: line.minX + 16, middle: line.midY, .monoMedium, font, Theme.night)
            pen.text(filter.title, x: line.minX + 10 + max(zoom.icon(80), (tags.max() ?? 0) + 20), middle: line.midY, .regular, font, isLit ? theme.active : theme.ink)
            pen.hit(id, line, label: filter.tag + " " + filter.title, z: 10, highlights: false, isSelected: choice == n)
        }
    }

    // MARK: Messages

    private var words: [(text: String, role: FontRole)] {
        if let answer { return answer.split(separator: " ").map { (String($0), .regular) } }
        guard query == nil else { return [] }
        return "Enter a word from a story title, or try".split(separator: " ").map { (String($0), .regular) } + [("site:example.com", .mono), ("or", .regular), ("author:marta.", .mono)]
    }

    private var wrapped: (key: String, width: CGFloat, zoom: Zoom, lines: [[(text: String, role: FontRole, x: CGFloat)]])?

    private func lines(_ width: CGFloat) -> [[(text: String, role: FontRole, x: CGFloat)]] {
        let key = answer ?? (query == nil ? "tips" : "")
        if let wrapped, wrapped.key == key, wrapped.width == width, wrapped.zoom == zoom { return wrapped.lines }
        let size = zoom(16), space = Fonts.width("a a", .regular, size) - Fonts.width("aa", .regular, size), room = width - 28
        var lines: [[(text: String, role: FontRole, x: CGFloat)]] = [], line: [(text: String, role: FontRole, x: CGFloat)] = [], used: CGFloat = 0
        func wrap() {
            let left = (width - used) / 2
            lines.append(line.map { ($0.text, $0.role, $0.x + left) })
            (line, used) = ([], 0)
        }
        for var word in words {
            var w = Fonts.width(word.text, word.role, size)
            if !line.isEmpty, used + space + w > room { wrap() }
            while w > room, word.text.count > 1 {
                var head = word.text
                while head.count > 1, Fonts.width(head, word.role, size) > room { head.removeLast() }
                line = [(head, word.role, 0)]
                used = Fonts.width(head, word.role, size)
                wrap()
                word.text = String(word.text.dropFirst(head.count))
                w = Fonts.width(word.text, word.role, size)
            }
            let x = line.isEmpty ? 0 : used + space
            line.append((word.text, word.role, x))
            used = x + w
        }
        if !line.isEmpty { wrap() }
        wrapped = (key, width, zoom, lines)
        return lines
    }

    func messageHeight(_ width: CGFloat) -> CGFloat {
        let count = lines(width).count
        return count == 0 ? 0 : 104 + CGFloat(count) * zoom(24) + 56
    }

    /// The site's first view, or its answer when it has nothing to list.
    func drawMessage(_ pen: Pen, width: CGFloat, y: CGFloat) {
        let lines = lines(width)
        guard !lines.isEmpty else { return }
        for (n, line) in lines.enumerated() {
            for word in line { pen.text(word.text, x: word.x, middle: y + 104 + (CGFloat(n) + 0.5) * zoom(24), word.role, zoom(16), pen.theme.muted) }
        }
        pen.hit("search.message", CGRect(x: 14, y: y + 104, width: width - 28, height: CGFloat(lines.count) * zoom(24)), role: .staticText,
                label: words.map(\.text).joined(separator: " "), isInteractive: false)
    }
}

#if os(iOS)
extension Search: UITextFieldDelegate {}
#endif
