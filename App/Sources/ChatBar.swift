import MZCore
#if os(macOS)
import AppKit
#else
import UIKit
#endif
import ZeroKitCore

/// The box to write in at the foot of Home chat, with the names it suggests above it.
final class ChatBar {
    let field = TextArea()
    private(set) var draft = ChatDraft()
    var error: String? { didSet { if error != oldValue { measured = nil } } }
    var showsHelp = false
    var isSending = false
    /// Whether the member may write, once the room has told.
    enum Access { case unknown, reading, joined }
    var access = Access.unknown {
        didSet {
            guard access != oldValue else { return }
            field.isEditable = access == .joined
            if access != .joined {
                field.unfocus()
                closeNames()
                showsHelp = false
            }
            hasExpired = access == .reading && !draft.text.isEmpty
            measured = nil
        }
    }
    /// The draft outlived the pass.
    private var hasExpired = false
    var isJoining = false
    /// A paid message that may have gone through.
    var unconfirmed: String?
    /// What is left of the pass, and when it ends.
    var pass = (left: "", end: "")
    var terms = ChatTerms() {
        didSet {
            guard terms != oldValue else { return }
            draft.included = terms.included
            isPaid = ChatText.isLong(draft.text, included: terms.included)
            measured = nil
        }
    }
    private var showsBox: Bool { access == .joined || access == .reading && !draft.text.isEmpty }
    private(set) var speakers: [ChatLog.Row] = []
    /// Where the name being completed starts, while there is one.
    private(set) var completing: Int?
    private(set) var isPaid = false
    var find: (String) -> [ChatLog.Row] = { _ in [] }
    var changed: () -> Void = {}

    struct Frames {
        var error: (ink: Ink, height: CGFloat)?
        var note = CGRect.zero, join = CGRect.zero
        var entry = CGRect.zero, avatar = CGPoint.zero, field = CGRect.zero, send = CGRect.zero
        var hint: (ink: Ink, y: CGFloat)?
        var foot: CGFloat = 0
        /// Up to the padding at the bottom, which gives way to the home indicator.
        var height: CGFloat = 0
    }
    private var formats: (width: CGFloat, zoom: Zoom, ink: Ink, height: CGFloat)?
    private var measured: (width: CGFloat, zoom: Zoom, room: CGFloat, frames: Frames)?

    /// The lines around the box, laid out off the main thread since they can change during a scroll.
    private nonisolated struct Notes: Sendable {
        struct Key: Equatable, Sendable { let error: String?, note: String, included: Int, width, room: CGFloat, zoom: Zoom }
        let key: Key
        let error, note, hint: (ink: Ink, height: CGFloat)

        @concurrent static func make(_ key: Key) async -> Notes {
            func write(_ text: String, _ size: CGFloat, _ leading: CGFloat = 1.5, width: CGFloat? = nil) -> (ink: Ink, height: CGFloat) {
                var flow = Flow(key.zoom)
                flow.line([Markdown.Span(text: text)], x: 11, width: width ?? key.width - 22, size: size, leading: size * leading)
                return (flow.ink, flow.y)
            }
            return Notes(key: key, error: write(key.error ?? "", 14), note: write(key.note, 12, 1.4, width: key.room), hint: write("Long message · 3 streetcred. Up to \(key.included) characters and 3 nonempty lines are included.", 13))
        }
    }
    private var notes: Notes?
    private var noting: Notes.Key?

    private func note(_ key: Notes.Key) {
        guard notes?.key != key, noting != key else { return }
        noting = key
        Task { [weak self] in
            let notes = await Notes.make(key)
            guard let self, noting == key else { return }
            self.notes = notes
            (noting, measured) = (nil, nil)
            changed()
        }
    }

    init() {
        field.limit = ChatText.limit
        field.leading = 22 / 16
        field.sends = true
        field.textContainerInset = .zero
        #if os(iOS)
        field.returnKeyType = .send
        field.enablesReturnKeyAutomatically = true
        #endif
        field.name("Message Home")
        field.identify("chat.field")
        field.edited = { [weak self] in
            guard let self else { return }
            draft.edit(field.content)
            isPaid = ChatText.isLong(draft.text, included: terms.included)
            measured = nil
            suggest()
            changed()
        }
        field.moved = { [weak self] in
            self?.suggest()
            self?.changed()
        }
    }

    // MARK: Names

    func suggest() {
        guard field.hasFocus, field.markedTextRange == nil, field.selectedRange.length == 0, field.content == draft.text,
              let prefix = ChatDraft.prefix(in: draft.text, at: field.selectedRange.location) else {
            (completing, speakers) = (nil, [])
            return
        }
        completing = prefix.start
        speakers = find(prefix.name)
        if !speakers.isEmpty { showsHelp = false }
    }

    /// Someone was silenced or came back.
    func forgetNames() { if completing != nil { suggest() } }
    func closeNames() { (completing, speakers) = (nil, []) }

    /// Answers a message by naming its author where the caret is, or in place of the name being typed.
    func answer(_ row: ChatLog.Row) -> Bool {
        let selection = field.selectedRange, start = completing ?? selection.location
        guard access == .joined, let caret = draft.mention(row.name, row.id, replacing: NSRange(location: start, length: NSMaxRange(selection) - start)) else { return false }
        field.content = draft.text
        field.selectedRange = NSRange(location: caret, length: 0)
        closeNames()
        changed()
        return true
    }

    func action() -> ChatAction { draft.action() }
    func forget(_ ids: Set<String>) {
        draft.forget(ids)
        if speakers.contains(where: { ids.contains($0.id) }) { suggest() }
    }

    /// Empties the box once its text has been sent, unless it has changed since.
    func sent(_ text: String) {
        draft.confirm(text)
        if unconfirmed == text { unconfirmed = nil }
        guard draft.text == text else { return }
        clear()
    }

    func clear() {
        draft.clear()
        unconfirmed = nil
        field.content = ""
        hasExpired = false
        measured = nil
        closeNames()
    }

    // MARK: Layout

    /// Lays the box out in no more than the room there is, as long as a line fits.
    func layout(_ width: CGFloat, _ zoom: Zoom, room: CGFloat) -> Frames {
        if let measured, measured.width == width, measured.zoom == zoom, measured.room == room { return measured.frames }
        field.style(zoom)
        var frames = Frames(), y: CGFloat = 11
        let button = CGSize(width: 24 + Fonts.width("Join for \(terms.cost)", .monoBold, zoom(14)) + 10 + zoom.icon(17), height: max(36, zoom(20) + 12)), isStacked = zoom.isStacked, beside = width - (isStacked ? 22 : 31 + button.width)
        let about = hasExpired ? "Pass expired. Your draft is still here." : "Join for 8 hours to write, react and vote."
        note(Notes.Key(error: error, note: about, included: terms.included, width: width, room: beside, zoom: zoom))
        if error != nil, let notes, notes.key.error == error {
            let notice = notes.error
            frames.error = notice
            y += notice.height + 8
        }
        if access == .reading {
            let tall = zoom(13) * 1.4 + 2 + (notes?.note.height ?? zoom(12) * 1.4), height = max(tall, button.height)
            frames.note = CGRect(x: 11, y: isStacked ? y : y + (height - tall) / 2, width: beside, height: tall)
            if isStacked { y += tall + 8 }
            frames.join = CGRect(x: width - 11 - button.width, y: isStacked ? y : y + (height - button.height) / 2, width: button.width, height: button.height)
            y += (isStacked ? button.height : height) + 3
        }
        field.isHidden = !showsBox
        guard showsBox else {
            frames.height = y
            measured = (width, zoom, room, frames)
            return frames
        }
        let isReading = access == .reading
        if isReading { y += 8 }
        let coin = zoom.icon(16), side = zoom.icon(25), size = CGSize(width: isPaid ? 24 + Fonts.width("3", .monoBold, zoom(14)) + 3 + coin : 24 + zoom.icon(14), height: max(36, zoom(20) + 12))
        let left = 20 + side + 7, right = isReading ? width - 18 : width - 11 - 7 - size.width - 7
        let hint = isPaid && !isReading ? notes?.hint : nil, foot = isReading ? 0 : zoom.bar(16.5)
        let line = (zoom(16) * field.leading).rounded(.up), rest = y + 12 + (hint.map { 5 + $0.height } ?? 0) + 8 + foot
        let text = min(field.fitted(right - left), max(line, min((zoom(16) * field.leading * 6).rounded(.up), room - rest)))
        field.isScrollEnabled = field.fitted(right - left) > text
        let tall = max(isReading ? 0 : size.height, text) + 12, middle = y + max(50, tall) / 2
        frames.entry = CGRect(x: 11, y: y, width: width - 22, height: max(50, tall))
        frames.avatar = CGPoint(x: 20 + side / 2, y: middle)
        frames.field = CGRect(x: left, y: middle - text / 2, width: right - left, height: text)
        guard !isReading else {
            frames.height = frames.entry.maxY
            measured = (width, zoom, room, frames)
            return frames
        }
        frames.send = CGRect(x: right + 7, y: middle - size.height / 2, width: size.width, height: size.height)
        y = frames.entry.maxY
        if let hint {
            frames.hint = (hint.ink, y + 5)
            y += 5 + hint.height
        }
        frames.foot = y + 8 + foot / 2
        frames.height = y + 8 + foot
        measured = (width, zoom, room, frames)
        return frames
    }

    func place(_ frames: Frames, top: CGFloat) {
        let frame = frames.field.offsetBy(dx: 0, dy: top)
        let isResized = field.frame.size != frame.size
        if field.frame != frame { field.frame = frame }
        if isResized, field.isScrollEnabled { field.scrollRangeToVisible(field.selectedRange) }
    }

    // MARK: Drawing

    func draw(_ pen: Pen, _ chat: ChatTheme, _ frames: Frames, top: CGFloat, zoom: Zoom, avatar: String?) {
        let width = pen.ctx.viewportPt.width, height = pen.ctx.viewportPt.height
        pen.fill(CGRect(x: 0, y: top, width: width, height: height - top), chat.slate)
        pen.fill(CGRect(x: 0, y: top, width: width, height: 1), chat.rule)
        func ink(_ ink: Ink, _ dy: CGFloat, _ color: Color) { for text in ink.texts { pen.text(text.string, x: text.x, baseline: dy + text.baseline, text.role, text.size, color) } }
        if let notice = frames.error, let error {
            ink(notice.ink, top + 11, chat.text)
            pen.hit("chat.error", CGRect(x: 11, y: top + 11, width: width - 22, height: notice.height), role: .staticText, label: error, isInteractive: false)
        }
        if access == .reading { drawAccess(pen, chat, frames, top: top, zoom: zoom) }
        guard showsBox else { return }
        let entry = frames.entry.offsetBy(dx: 0, dy: top), isFocused = field.hasFocus
        pen.fill(entry, isFocused ? chat.active : chat.border)
        pen.fill(entry.insetBy(dx: isFocused ? 2 : 1, dy: isFocused ? 2 : 1), chat.paper)
        pen.hit("chat.entry", entry, z: 1, highlights: false)
        if let avatar { pen.image(avatar, zoom.icon(25), at: CGPoint(x: frames.avatar.x, y: top + frames.avatar.y)) }
        if field.content.isEmpty {
            pen.text(Fonts.fit("Message #home…", .regular, zoom(16), in: frames.field.width), x: frames.field.minX, middle: top + frames.field.midY, .regular, zoom(16), chat.stamp)
        }
        guard access == .joined else { return }
        let send = frames.send.offsetBy(dx: 0, dy: top), canSend = !isSending
        var button = pen
        button.alpha *= canSend ? 1 : 0.6
        if canSend { pen.fill(send.offsetBy(dx: 2, dy: 2), Color(0xad7231)) }
        button.fill(send, Theme.sun)
        if isPaid {
            button.text("3", x: send.minX + 12, middle: send.midY, .monoBold, zoom(14), Theme.night)
            button.image("coin", zoom.icon(16), at: CGPoint(x: send.maxX - 12 - zoom.icon(8), y: send.midY))
        } else {
            button.icon(.send, zoom.icon(14), at: CGPoint(x: send.midX, y: send.midY), Theme.night)
        }
        pen.hit("chat.send", send.insetBy(dx: -4, dy: -5), label: isPaid ? "Send for 3 streetcred" : "Send", value: canSend ? nil : "dimmed", z: 2, isInteractive: canSend, radius: 0)
        if let hint = frames.hint {
            ink(hint.ink, top + hint.y, chat.gold)
            pen.hit("chat.price", CGRect(x: 11, y: top + hint.y, width: width - 22, height: frames.foot - hint.y - 14), role: .staticText, label: hint.ink.plain, isInteractive: false)
        }
        let size = zoom.bar(11), help = "Formatting help"
        pen.text(help, x: 11, middle: top + frames.foot, .semibold, size, chat.active)
        pen.hit("chat.help", CGRect(x: 5, y: top + frames.foot - 15, width: Fonts.width(help, .semibold, size) + 12, height: 30), label: help, value: showsHelp ? "expanded" : "collapsed", z: 2, radius: 4)
        let left = Fonts.width(pass.left, .monoMedium, size)
        pen.text(pass.left, x: width - 11 - left, middle: top + frames.foot, .monoMedium, size, chat.active)
        pen.hit("chat.pass", CGRect(x: width - 11 - left, y: top + frames.foot - 10, width: left, height: 20), role: .staticText, label: "\(pass.left), chat pass ends at \(pass.end)", isInteractive: false)
    }

    private func drawAccess(_ pen: Pen, _ chat: ChatTheme, _ frames: Frames, top: CGFloat, zoom: Zoom) {
        let area = frames.note.offsetBy(dx: 0, dy: top), size = zoom(13)
        pen.text("Read only", x: area.minX, middle: area.minY + size * 0.7, .monoBold, size, chat.text)
        if let note = notes?.note.ink {
            for text in note.texts { pen.text(text.string, x: text.x, baseline: area.minY + size * 1.4 + 2 + text.baseline, text.role, text.size, chat.hint) }
            pen.hit("chat.access", area, role: .staticText, label: "Read only. " + note.plain.trimmingCharacters(in: .newlines), isInteractive: false)
        }
        let join = frames.join.offsetBy(dx: 0, dy: top)
        var button = pen
        button.alpha *= isJoining ? 0.65 : 1
        button.fill(join.offsetBy(dx: 2, dy: 2), Color(0xad7231))
        button.fill(join, Theme.sun)
        button.text("Join for \(terms.cost)", x: join.minX + 12, middle: join.midY, .monoBold, zoom(14), Theme.night)
        button.image("coin", zoom.icon(17), at: CGPoint(x: join.maxX - 12 - zoom.icon(8.5), y: join.midY))
        pen.hit("chat.join", join.insetBy(dx: -4, dy: -5), label: "Join for \(terms.cost) streetcred", value: isJoining ? "dimmed" : nil, z: 2, isInteractive: !isJoining, radius: 0)
    }

    private static let help: [Markdown.Span] = [
        Markdown.Span(text: "**bold**", style: .bold), Markdown.Span(text: " · "), Markdown.Span(text: "_italic_", style: .italic),
        Markdown.Span(text: " · `code` · [label](https://example.com) · > quote · * list · ``` code block"),
    ]

    func drawHelp(_ pen: Pen, _ chat: ChatTheme, bottom: CGFloat, zoom: Zoom) {
        let width = pen.ctx.viewportPt.width
        if formats?.width != width || formats?.zoom != zoom {
            var flow = Flow(zoom)
            flow.line(Self.help, x: 29, width: width - 58, size: 14, leading: 21)
            formats = (width, zoom, flow.ink, flow.y)
        }
        guard let formats else { return }
        let box = CGRect(x: 14, y: bottom - formats.height - 30, width: width - 28, height: formats.height + 30)
        pen.fill(box.offsetBy(dx: 2, dy: 2), chat.border)
        pen.fill(box, chat.border)
        pen.fill(box.insetBy(dx: 1, dy: 1), chat.paper)
        for text in formats.ink.texts { pen.text(text.string, x: text.x, baseline: box.minY + 15 + text.baseline, text.role, text.size, chat.text) }
        pen.hit("chat.formats", box, role: .staticText, label: formats.ink.plain, z: 8, highlights: false)
    }
}

#if os(iOS)
extension TextArea {
    /// A hardware keyboard sends with Return, so a new line takes Shift.
    override var keyCommands: [UIKeyCommand]? {
        guard sends else { return super.keyCommands }
        let command = UIKeyCommand(action: #selector(breakLine), input: "\r", modifierFlags: .shift)
        command.wantsPriorityOverSystemBehavior = true
        return [command]
    }

    @objc private func breakLine() { newLine() }
}
#endif
