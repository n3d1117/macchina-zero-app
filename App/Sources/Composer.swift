import MZCore
#if os(macOS)
import AppKit
#else
import UIKit
#endif
import ZeroKitCore

extension UIColor {
    convenience init(_ color: Color) { self.init(red: CGFloat(color.x), green: CGFloat(color.y), blue: CGFloat(color.z), alpha: 1) }

    static func theme(_ color: KeyPath<Theme, Color>) -> UIColor {
        let light = UIColor(Theme.light[keyPath: color]), dark = UIColor(Theme.dark[keyPath: color])
        return UIColor { $0.userInterfaceStyle == .dark ? dark : light }
    }
}

/// A form field. The system edits and draws its text, over a box drawn in Metal.
protocol FormField: UIView {
    /// The caret moved or the text changed, so it may need scrolling into view.
    var moved: () -> Void { get set }
    func style(_ zoom: Zoom)
    func draw(_ pen: Pen, _ box: CGRect, isEnabled: Bool)
    /// The caret in the coordinates of the page's scroll view.
    func caret(in view: UIView) -> CGRect?
}

extension Pen {
    func field(_ box: CGRect, isFocused: Bool, isEnabled: Bool) {
        if isFocused {
            fill(box.insetBy(dx: -5, dy: -5), TextArea.focus)
            fill(box.insetBy(dx: -2, dy: -2), theme.paper)
        }
        fill(box, isFocused ? theme.active : theme.border)
        fill(box.insetBy(dx: 1, dy: 1), isEnabled ? theme.paper : theme.tint)
    }
}

#if os(iOS)
/// A single-line field for an access key or a code.
final class KeyField: UITextField, UITextFieldDelegate, FormField {
    var moved: () -> Void = {}
    var submitted: () -> Void = {}
    var edited: () -> Void = {}
    var limit = 64

    init(label: String, isCode: Bool = false) {
        super.init(frame: .zero)
        isSecureTextEntry = !isCode
        textContentType = isCode ? .oneTimeCode : .password
        keyboardType = isCode ? .numberPad : .asciiCapable
        autocorrectionType = .no
        autocapitalizationType = .none
        returnKeyType = .go
        textColor = .theme(\.ink)
        tintColor = .theme(\.active)
        accessibilityLabel = label
        delegate = self
        addAction(UIAction { [weak self] _ in self?.edited() }, for: .editingChanged)
    }

    required init?(coder: NSCoder) { fatalError() }

    var label: String { accessibilityLabel ?? "" }
    var content: String { (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }

    override func textRect(forBounds bounds: CGRect) -> CGRect { bounds.insetBy(dx: 12, dy: 0) }
    override func editingRect(forBounds bounds: CGRect) -> CGRect { textRect(forBounds: bounds) }

    func style(_ zoom: Zoom) { font = .systemFont(ofSize: zoom(16)) }
    func caret(in view: UIView) -> CGRect? { convert(bounds, to: view) }
    func draw(_ pen: Pen, _ box: CGRect, isEnabled: Bool) { pen.field(box, isFocused: isFirstResponder, isEnabled: isEnabled) }

    func textField(_ textField: UITextField, shouldChangeCharactersIn range: NSRange, replacementString string: String) -> Bool {
        (text ?? "").utf16.count - range.length + string.utf16.count <= limit && (isSecureTextEntry || string.allSatisfy { ("0"..."9").contains($0) })
    }

    func textFieldDidBeginEditing(_ textField: UITextField) { moved() }
    func textFieldDidEndEditing(_ textField: UITextField) { moved() }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        submitted()
        return false
    }
}

final class TextArea: UITextView, UITextViewDelegate, FormField {
    static let focus = Color(0xe27546)
    var limit = Int.max
    var isSingleLine = false
    /// Return sends, but pasted text keeps its lines.
    var sends = false
    private var isBreaking = false
    var isMono = false
    var leading: CGFloat = 1.45
    var placeholder = ""
    var edited: () -> Void = {}
    var moved: () -> Void = {}
    var submitted: () -> Void = {}
    private var zoom: Zoom?
    private var lines: (key: String, width: CGFloat, zoom: Zoom, list: [String])?

    init() {
        super.init(frame: .zero, textContainer: nil)
        backgroundColor = .clear
        textColor = .theme(\.ink)
        tintColor = .theme(\.active)
        textContainerInset = UIEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)
        textContainer.lineFragmentPadding = 0
        contentInsetAdjustmentBehavior = .never
        isScrollEnabled = false
        scrollsToTop = false
        // Markdown needs straight quotes and dashes, like a browser's text box.
        smartQuotesType = .no
        smartDashesType = .no
        delegate = self
    }

    required init?(coder: NSCoder) { fatalError() }

    var content: String {
        get { text ?? "" }
        set {
            guard newValue != text else { return }
            text = newValue
            if let zoom {
                self.zoom = nil
                style(zoom)
            }
            edited()
        }
    }
    var isBlank: Bool { content.allSatisfy(\.isWhitespace) }

    func style(_ zoom: Zoom) {
        guard zoom != self.zoom else { return }
        self.zoom = zoom
        let size = zoom(16), font = isMono ? UIFont.monospacedSystemFont(ofSize: size, weight: .regular) : .systemFont(ofSize: size), paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = size * leading
        paragraph.maximumLineHeight = size * leading
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .paragraphStyle: paragraph, .foregroundColor: UIColor.theme(\.ink), .baselineOffset: (size * leading - font.lineHeight) / 2]
        let selection = selectedRange
        attributedText = NSAttributedString(string: content, attributes: attributes)
        selectedRange = selection
        typingAttributes = attributes
    }

    func fitted(_ width: CGFloat) -> CGFloat { sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height.rounded(.up) }

    func caret(in view: UIView) -> CGRect? {
        guard let end = selectedTextRange?.end, case let rect = caretRect(for: end), rect.maxY.isFinite else { return nil }
        let shown = convert(rect, to: view).intersection(convert(bounds, to: view))
        return shown.isNull ? nil : shown
    }

    func draw(_ pen: Pen, _ box: CGRect, isEnabled: Bool = true) {
        let theme = pen.theme, zoom = zoom ?? Zoom(traitCollection)
        pen.field(box, isFocused: isFirstResponder, isEnabled: isEnabled)
        guard content.isEmpty, !placeholder.isEmpty else { return }
        let size = zoom(16), role: FontRole = isMono ? .mono : .regular
        if lines?.key != placeholder || lines?.width != box.width || lines?.zoom != zoom {
            lines = (placeholder, box.width, zoom, pen.ctx.atlas.wrapLines(text: placeholder, role: role, sizePt: size, maxWidthPt: box.width - 24).map(\.text))
        }
        let color = theme.paper == Theme.light.paper ? Color(0xa9a9a9) : Color(0xa1a2b6)
        for (n, line) in (lines?.list ?? []).enumerated() { pen.text(line, x: box.minX + 12, middle: box.minY + 10 + (CGFloat(n) + 0.5) * size * leading, role, size, color) }
    }

    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText string: String) -> Bool {
        if isSingleLine || sends && !isBreaking, string == "\n" {
            submitted()
            return false
        }
        var fitting = isSingleLine ? string.components(separatedBy: .newlines).joined(separator: " ") : string
        if limit != .max {
            let room = max(0, limit - content.unicodeScalars.count + (content as NSString).substring(with: range).unicodeScalars.count)
            if fitting.unicodeScalars.count > room { fitting = String(String.UnicodeScalarView(fitting.unicodeScalars.prefix(room))) }
        }
        guard fitting != string, markedTextRange == nil else { return true }
        if !fitting.isEmpty { insertText(fitting) }
        return false
    }

    override func paste(_ sender: Any?) {
        isBreaking = true
        super.paste(sender)
        isBreaking = false
    }

    func newLine() {
        isBreaking = true
        insertText("\n")
        isBreaking = false
    }

    func textViewDidChange(_ textView: UITextView) {
        edited()
        moved()
    }

    func textViewDidChangeSelection(_ textView: UITextView) { if isFirstResponder { moved() } }
    func textViewDidBeginEditing(_ textView: UITextView) { moved() }
    func textViewDidEndEditing(_ textView: UITextView) { edited() }
}
#endif
/// The site's block button, with an optional streetcred price.
struct Control {
    let id, title: String
    var price: Int?
    var note: String?
    var isSecondary = false
    /// The price only tops up an earlier one.
    var isExtension = false
    /// The note goes under the title.
    var isStacked = false
    /// Disabled controls of the comment editor turn gray.
    var isGray = false
    /// A dialog's Cancel, which casts no shadow.
    var isQuiet = false
    var isDanger = false
    var isEnabled = true
    var padding: CGFloat = 15
    var coinGap: CGFloat = 4

    private static var widths: [String: CGFloat] = [:]

    func width(_ zoom: Zoom) -> CGFloat {
        let key = "\(title)|\(price ?? -1)|\(note ?? "")|\(padding)|\(coinGap)|\(zoom.text)|\(isExtension)|\(isStacked)"
        if let width = Self.widths[key] { return width }
        let width = measure(zoom)
        Self.widths[key] = width
        return width
    }

    private func measure(_ zoom: Zoom) -> CGFloat {
        let size = zoom(14)
        return padding * 2 + Fonts.width(title, .monoMedium, size) + (price.map { 10 + Fonts.width((isExtension ? "+" : "") + String($0), .monoMedium, size) + coinGap + zoom.icon(16) } ?? 0)
            + (isExtension ? Fonts.width(" for length", .monoMedium, size) : 0) + (isStacked ? 0 : note.map { 18 + Fonts.width($0, .monoMedium, zoom(12)) } ?? 0)
    }

    func draw(_ pen: Pen, _ rect: CGRect, _ zoom: Zoom, z: Int = 3) {
        // A title too long for the screen shrinks to fit.
        let wide = width(zoom), zoom = wide > rect.width + 1 ? Zoom(text: zoom.text * max(0.1, (rect.width - padding * 2) / (wide - padding * 2))) : zoom
        var pen = pen
        let theme = pen.theme, size = zoom(14), isGray = isGray && !isEnabled, ink = isGray ? theme.muted : isSecondary || isQuiet ? theme.ink : isDanger ? Color(0xffffff) : theme.paper
        pen.alpha *= isEnabled || isGray ? 1 : 0.6
        if !isQuiet, !isGray {
            pen.fill(CGRect(x: rect.maxX, y: rect.minY + 2, width: 2, height: rect.height), theme.ink)
            pen.fill(CGRect(x: rect.minX + 2, y: rect.maxY, width: rect.width - 2, height: 2), theme.ink)
        }
        pen.fill(rect, isGray ? theme.line : isQuiet ? theme.tint : isSecondary ? theme.border : isDanger ? Color(0x9e3325) : theme.active)
        if isSecondary { pen.fill(rect.insetBy(dx: 1, dy: 1), theme.tint) }
        var x = rect.midX - (width(zoom) - padding * 2) / 2
        let middle = isStacked && note != nil ? rect.midY - zoom(10) : rect.midY
        func write(_ text: String, _ size: CGFloat) {
            pen.text(text, x: x, middle: middle, .monoMedium, size, ink)
            x += pen.ctx.atlas.measureWidth(text: text, role: .monoMedium, sizePt: size)
        }
        write(title, size)
        if let price {
            x += 10
            write((isExtension ? "+" : "") + String(price), size)
            pen.image("coin", zoom.icon(16), at: CGPoint(x: x + coinGap + zoom.icon(8), y: middle))
            x += coinGap + zoom.icon(16)
            if isExtension { write(" for length", size) }
        }
        if let note, isStacked {
            pen.text(note, x: rect.midX - pen.ctx.atlas.measureWidth(text: note, role: .monoMedium, sizePt: zoom(12)) / 2, middle: rect.midY + zoom(10), .monoMedium, zoom(12), ink)
        } else if let note {
            pen.fill(CGRect(x: x + 9, y: rect.midY - size / 2, width: 1, height: size), ink)
            x += 18
            write(note, zoom(12))
        }
        let label = [title, price.map { "\($0) streetcred" }, note].compactMap(\.self).joined(separator: ", ")
        pen.hit(id, rect, label: label, value: isEnabled ? nil : "dimmed", z: z, isInteractive: isEnabled, radius: 0, tint: isSecondary || isQuiet ? nil : theme.paper)
    }
}

/// The site's comment form, under a story or under the comment it answers.
final class Composer {
    /// Unsent text by the post it answers. It outlives the form, so Cancel, a sibling tab or a lost connection never loses it.
    private static var drafts: [Int: String] = [:]
    private static let live = NSHashTable<Composer>.weakObjects()
    static let hint = "Please use AI only for minor grammar corrections."
    static let limit = 4000

    static let deletion = [Markdown.Span(text: "You can delete a signed comment for 7 days, then remove your name for free. "),
                           Markdown.Span(text: "The text stays after account deletion.", link: Site.privacy("comments"))]

    let root, parent: Int
    let field = TextArea()
    let lock = PostLock()
    /// Why the site did not take the comment.
    private(set) var error: String? { didSet { refresh() } }
    private var refused: String?
    var isBusy = false { didSet { field.isEditable = !isBusy } }
    var changed: () -> Void = {}
    var ticked: () -> Void = {}
    /// Set for a draft the site handed back with an existing discussion.
    var isAnonymousDraft = false
    private var isDraft = false
    /// The comment already being written here, which a returned draft must not replace.
    private var keepsDraft = false
    private var showsHelp = false
    private var help: (width: CGFloat, zoom: Zoom, ink: Ink, height: CGFloat)?
    private var fitted: (width: CGFloat, zoom: Zoom, height: CGFloat)?

    var isReply: Bool { root != parent }

    init(root: Int, parent: Int) {
        (self.root, self.parent) = (root, parent)
        field.placeholder = Self.hint
        field.limit = Self.limit
        field.name(root == parent ? "Comment" : "Reply")
        field.identify(root == parent ? "composer.field" : "reply.field")
        field.text = Self.drafts[parent]
        field.edited = { [weak self] in
            guard let self else { return }
            if !keepsDraft { Self.drafts[parent] = field.content.isEmpty ? nil : field.content }
            fitted = nil
            if error != nil, field.content != refused { error = nil }
            refresh()
        }
        lock.changed = { [weak self] in self?.refresh() }
        lock.ticked = { [weak self] in self?.ticked() }
        Self.live.add(self)
    }

    private func refresh() {
        version += 1
        changed()
    }

    /// Shown until the text changes or is sent again.
    func show(_ notice: String?) {
        refused = field.content
        error = notice
    }

    func clear() {
        error = nil
        if !keepsDraft { Self.drafts[parent] = nil }
        (isDraft, isAnonymousDraft, keepsDraft) = (false, false, false)
        field.limit = Self.limit
        field.content = Self.drafts[parent] ?? ""
    }

    /// Text meant for a new story, which may be too long for a comment.
    func review(_ text: String, anonymous: Bool) {
        (isDraft, isAnonymousDraft, keepsDraft) = (true, anonymous, !field.isBlank)
        field.limit = max(Self.limit, text.unicodeScalars.count)
        field.content = text
    }

    static func forget() {
        drafts = [:]
        for composer in live.allObjects {
            composer.lock.stop()
            composer.clear()
        }
    }

    private var balance: Int? { if case .member(let account) = Session.shared.state { account.balance } else { nil } }
    private var isLocked: Bool { balance.map { $0 < 1 } ?? false }
    private var isTooLong: Bool { field.content.unicodeScalars.count > Self.limit }

    private var canPost: Bool { !isBusy && !isTooLong && !lock.isOn }

    var controls: [Control] {
        let balance = balance ?? 0, padding: CGFloat = isReply ? 8 : 15, id = isReply ? "reply" : "composer"
        let named = Control(id: "\(id).named", title: "Comment", price: 1, isEnabled: balance >= 1 && canPost, padding: padding)
        let anonymous = Control(id: "\(id).anonymous", title: "Comment anonymously", price: 12, isSecondary: true, isEnabled: balance >= 12 && canPost, padding: padding)
        return isAnonymousDraft ? [anonymous, named] : [named, anonymous]
    }

    private var note: String? {
        if isLocked { return "You need 1 streetcred to comment. " + (Session.shared.isLimited ? "You can earn more after midnight UTC." : "Keep reading to earn it.") }
        return isTooLong ? "Your entire text is here. Shorten it to 4,000 characters before posting a comment." : nil
    }

    // MARK: Layout

    struct Frames {
        var title: CGFloat?
        var field = CGRect.zero
        var note: (ink: Ink, y: CGFloat)?
        var summary: CGRect?
        var help: (ink: Ink, y: CGFloat)?
        var deletion: (ink: Ink, y: CGFloat)?
        var wait: (room: PostLock.Room, y: CGFloat)?
        var error: (ink: Ink, box: CGRect)?
        var buttons: [CGRect] = []
        var cancel: CGRect?
        var height: CGFloat = 0
    }

    private struct Key: Equatable {
        let width: CGFloat, zoom: Zoom, isDraft, isAnonymous, showsHelp, isLocked: Bool, note: String?, version: Int
    }

    private var version = 0
    private var cached: (key: Key, frames: Frames)?

    func layout(_ width: CGFloat, _ zoom: Zoom) -> Frames {
        let key = Key(width: width, zoom: zoom, isDraft: isDraft, isAnonymous: isAnonymousDraft, showsHelp: showsHelp, isLocked: isLocked, note: note, version: version)
        if let cached, cached.key == key { return cached.frames }
        let frames = measure(width, zoom)
        cached = (key, frames)
        return frames
    }

    private func measure(_ width: CGFloat, _ zoom: Zoom) -> Frames {
        var frames = Frames(), y: CGFloat = 0
        let small = zoom(isReply ? 13 : 14), line = small * 1.5
        if isDraft, !field.isBlank {
            frames.title = line / 2
            y += line + 8
        }
        field.style(zoom)
        if fitted?.width != width || fitted?.zoom != zoom { fitted = (width, zoom, field.fitted(width)) }
        frames.field = CGRect(x: 0, y: y, width: width, height: max(90, zoom(16) * 1.45 * 3 + 20, fitted?.height ?? 0).rounded())
        y = frames.field.maxY + 8
        if let note {
            var flow = Flow(zoom)
            flow.line([Markdown.Span(text: note)], x: 0, width: width, tone: .muted, size: 12, leading: 18)
            frames.note = (flow.ink, y)
            y += flow.y + 8
        }
        if !isLocked {
            frames.summary = CGRect(x: 0, y: y, width: Fonts.width("Formatting help", .regular, zoom(13)), height: zoom(19.5) + 10)
            y += zoom(19.5) + 10
            if showsHelp {
                if help?.width != width || help?.zoom != zoom {
                    var flow = Flow(zoom)
                    flow.line(Self.help, x: 0, width: width, tone: .muted, size: 12.5, leading: 19)
                    help = (width, zoom, flow.ink, flow.y)
                }
                if let help {
                    frames.help = (help.ink, y)
                    y += help.height
                }
            }
            y += 8
        }
        func write(_ spans: [Markdown.Span], x: CGFloat = 0, width: CGFloat, tone: StoryRow.Tone, size: CGFloat) -> (ink: Ink, height: CGFloat) {
            var flow = Flow(zoom)
            flow.line(spans, x: x, width: width, tone: tone, size: size, leading: size * 1.5)
            return (flow.ink, flow.y)
        }
        let deletion = write(Self.deletion, width: width, tone: .muted, size: 13)
        frames.deletion = (deletion.ink, y)
        y += deletion.height + 8
        if lock.isOn {
            let room = lock.room(width, small)
            frames.wait = (room, y)
            y += room.height + 8
        }
        if let error {
            let notice = write([Markdown.Span(text: error)], x: 16, width: width - 28, tone: .ink, size: isReply ? 13 : 14)
            frames.error = (notice.ink, CGRect(x: 0, y: y, width: width, height: notice.height + 24))
            y += notice.height + 32
        }
        var x: CGFloat = 0
        let gap: CGFloat = isReply ? 8 : 14, tall = max(isReply ? 44 : 42, zoom(14) * 1.5 + 21)
        func place(_ wide: CGFloat) -> CGRect {
            if x > 0, x + wide > width {
                x = 0
                y += tall + 10
            }
            defer { x += wide + gap }
            return CGRect(x: x, y: y, width: min(wide, width - 2), height: tall)
        }
        frames.buttons = controls.map { place($0.width(zoom)) }
        if isReply { frames.cancel = place(Fonts.width("Cancel", .regular, zoom(13)) + 8) }
        frames.height = y + tall + 6
        return frames
    }

    func height(_ width: CGFloat, _ zoom: Zoom) -> CGFloat { layout(width, zoom).height }

    /// Moves the text field over its box. The origin is in the scroll view's coordinates.
    func place(at origin: CGPoint, width: CGFloat, zoom: Zoom, isHidden: Bool) {
        if field.isHidden != isHidden { field.isHidden = isHidden }
        guard !isHidden else { return }
        let frame = layout(width, zoom).field.offsetBy(dx: origin.x, dy: origin.y)
        if field.frame != frame { field.frame = frame }
        let isEnabled = !isLocked || isDraft
        if field.isUserInteractionEnabled != isEnabled { field.isUserInteractionEnabled = isEnabled }
    }

    // MARK: Drawing

    func draw(_ pen: Pen, x: CGFloat, y: CGFloat, width: CGFloat, zoom: Zoom) {
        let theme = pen.theme, id = isReply ? "reply" : "composer", frames = layout(width, zoom)
        guard y < pen.ctx.viewportPt.height + pen.margin, y + frames.height > -pen.margin else { return }
        pen.hit("\(id).area", CGRect(x: x, y: y - 6, width: width, height: frames.height + 6), z: 1, highlights: false)
        if let title = frames.title { pen.text("Comment draft" + (isAnonymousDraft ? " · Anonymous" : ""), x: x, middle: y + title, .bold, zoom(isReply ? 13 : 14), theme.ink) }
        field.draw(pen, frames.field.offsetBy(dx: x, dy: y), isEnabled: !isLocked || isDraft)
        func ink(_ ink: Ink, _ dy: CGFloat) {
            var moved = ink
            for i in moved.texts.indices { moved.texts[i].x += x }
            for i in moved.boxes.indices { moved.boxes[i].rect.origin.x += x }
            pen.ink(moved, dy: dy)
        }
        if let note = frames.note { ink(note.ink, y + note.y) }
        if let summary = frames.summary?.offsetBy(dx: x, dy: y) {
            pen.text("Formatting help", x: x, middle: summary.midY, .regular, zoom(13), theme.active)
            pen.hit("\(id).help", summary.insetBy(dx: -6, dy: -4), label: "Formatting help", value: showsHelp ? "expanded" : "collapsed", z: 3, radius: 4)
        }
        if let help = frames.help { ink(help.ink, y + help.y) }
        if let deletion = frames.deletion {
            ink(deletion.ink, y + deletion.y)
            pen.hit("\(id).note", CGRect(x: x, y: y + deletion.y, width: width, height: deletion.ink.lines.last?.maxY ?? 0), role: .staticText, label: deletion.ink.plain.trimmingCharacters(in: .newlines), z: 2, isInteractive: false)
            for link in deletion.ink.links { pen.hit("\(id).policy", link.rect.offsetBy(dx: x, dy: y + deletion.y).insetBy(dx: -4, dy: -4), role: .link, label: link.label, z: 3, radius: 4) }
        }
        if let wait = frames.wait { lock.draw(pen, "\(id).wait", x: x, y: y + wait.y, width: width, wait.room) }
        if let notice = frames.error {
            let box = notice.box.offsetBy(dx: x, dy: y)
            pen.fill(box, theme.tint)
            pen.fill(CGRect(x: box.minX, y: box.minY, width: 4, height: box.height), theme.voted)
            ink(notice.ink, box.minY + 12)
            pen.hit("\(id).error", box, role: .staticText, label: error ?? "", z: 2, isInteractive: false)
        }
        for (control, rect) in zip(controls, frames.buttons) { control.draw(pen, rect.offsetBy(dx: x, dy: y), zoom) }
        if let cancel = frames.cancel?.offsetBy(dx: x, dy: y) {
            pen.text("Cancel", x: cancel.minX + 4, middle: cancel.midY, .regular, zoom(13), theme.active)
            pen.hit("\(id).cancel", cancel, label: "Cancel reply", z: 3, radius: 4)
        }
    }

    func toggleHelp() {
        showsHelp.toggle()
        changed()
    }

    static let help: [Markdown.Span] = {
        func code(_ text: String) -> Markdown.Span { Markdown.Span(text: text, style: .code) }
        func plain(_ text: String) -> Markdown.Span { Markdown.Span(text: text) }
        return inline + [plain(" · "), code("* item"), plain(", "), code("- item"), plain(" or "), code("+ item"), plain(" for bullets · "), code("[label](https://example.com)"),
                         plain(" · "), code(">"), plain(" quote · "), code("```"), plain(" code block · "), code("```python"), plain(" highlighting")]
    }()

    static let inline: [Markdown.Span] = [
        Markdown.Span(text: "**bold**", style: .bold), Markdown.Span(text: " · "), Markdown.Span(text: "*italic*", style: .italic), Markdown.Span(text: " or "),
        Markdown.Span(text: "_italic_", style: .italic), Markdown.Span(text: " · "), Markdown.Span(text: "***both***", style: [.bold, .italic]), Markdown.Span(text: " · "),
        Markdown.Span(text: "`code`", style: .code), Markdown.Span(text: " · "), Markdown.Span(text: "\\*", style: .code), Markdown.Span(text: " literal star"),
    ]
}

extension CanvasViewController {
    static var anonymousPrice: Int { 12 }

    func confirmAnonymous(_ post: @escaping () -> Void) {
        Dialog.show(in: view.topmost, title: "Post anonymously?", paragraphs: [
            [Markdown.Span(text: "This costs \(Self.anonymousPrice) streetcred in total. You’ll get a random name. Your public profile and spending total won’t change.")],
            [Markdown.Span(text: "You can’t edit or delete the post, earn streetcred from it or receive reply notifications.")],
        ], actions: [Dialog.Action(title: "Cancel"), Dialog.Action(title: "Post", price: Self.anonymousPrice, run: post)])
    }

    /// Posts what a composer holds. The draft goes only once the site has taken it.
    func post(_ composer: Composer, anonymous: Bool, done: @escaping (Int) -> Void) {
        guard case .member(let account) = Session.shared.state else { return logIn() }
        guard !composer.isBusy else { return }
        guard !composer.lock.isOn else { return Haptics.fail(view) }
        guard !composer.field.isBlank else {
            Haptics.fail(view)
            composer.field.focus()
            return
        }
        let send = { [weak self] in
            composer.isBusy = true
            composer.show(nil)
            self?.canvas.requestRender()
            let text = composer.field.content, epoch = Session.shared.epoch
            Task { [weak self] in
                defer {
                    composer.isBusy = false
                    self?.canvas.requestRender()
                }
                do {
                    let id = try await MZClient().comment(text, root: composer.root, parent: composer.parent, anonymous: anonymous, csrf: account.csrf)
                    guard epoch == Session.shared.epoch else { return }
                    composer.clear()
                    composer.field.unfocus()
                    guard let self else { return }
                    Haptics.confirm(view)
                    done(id)
                } catch {
                    guard epoch == Session.shared.epoch else { return }
                    if let self { Haptics.fail(view) }
                    if case ClientError.wait(let seconds) = error { return composer.lock.start(seconds) }
                    let notice = if case ClientError.refused(let notice) = error { notice } else { "Could not confirm publication. Check the discussion before trying again." }
                    composer.show(notice)
                    UIAccessibility.post(notification: .announcement, argument: notice)
                }
            }
        }
        composer.field.unfocus()
        if anonymous { confirmAnonymous(send) } else { send() }
    }
}
