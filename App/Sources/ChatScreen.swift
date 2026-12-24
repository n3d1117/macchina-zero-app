import MZCore
#if os(macOS)
import AppKit
#else
import UIKit
#endif
import ZeroKitCore

/// Home chat: the site's room on a phone, from its title down to the box to write in.
final class ChatScreen: CanvasPage {
    static let title: CGFloat = 44, settings: CGFloat = 43
    private static let head: CGFloat = 48, foot: CGFloat = 10

    var act: (String) -> Void = { _ in }
    var go: (URL) -> Void = { _ in }
    var choose: (ChatRow, String) -> Void = { _, _ in }
    /// How far the keyboard reaches up the screen right now and once it has settled, and whether it is still moving.
    var rise: () -> (height: CGFloat, settled: CGFloat, isMoving: Bool) = { (0, 0, false) }
    var needsHistory: () -> Void = {}

    let bar: ChatBar
    var zoom: Zoom
    private let scrollView: UIScrollView
    private(set) var rows: [ChatRow] = []
    private var tops: [CGFloat] = []
    /// The room's text starts here in the scroll view. History grows upwards from it, so nothing already on screen has to move.
    private var origin: CGFloat = 0
    private var end: CGFloat = 0
    private var isPlaced = false

    var hasOlder = false
    /// Someone has written, even if only those the member has silenced.
    var hasMessages = false
    var status: String?
    var showsNews = true
    var hasSound = true
    var canSave = false
    var isClosed = false
    var isModerator = false
    var silenced: Set<String> = []
    /// What just happened, across the title, and who can be heard again.
    var toast: (text: String, undo: String?)?
    private var isJoined: Bool { bar.access == .joined }
    var me = ""
    var avatar: String?
    var vote: ChatPage.Vote?
    var isVoting = false
    var now: () -> Int = { 0 }

    /// The message being reacted to.
    private(set) var picking: String?
    private var pickedOffset: CGFloat = 0
    private(set) var lit: (id: String, mention: (row: String, n: Int)?, until: CFTimeInterval)?
    private(set) var reply: String?

    private var window: CGFloat = 0, base: CGFloat = 0, viewport = CGSize.zero, barHeight: CGFloat = 0, room: CGFloat = 0, top: CGFloat = 0
    private(set) var isPinned = true
    private var isGliding = false

    init(zoom: Zoom, scrollView: UIScrollView) {
        (self.zoom, self.scrollView) = (zoom, scrollView)
        bar = ChatBar()
    }

    var toolbar: Toolbar { Toolbar(showsTabs: false) }

    // MARK: Place

    private var isVoteLinked: Bool { vote.map { vote in !vote.passed && !silenced.contains(vote.target) && vote.source.map { row($0).map { !$0.row.isRemoved } ?? hasOlder } == true } ?? false }
    private var voteNote: String? { vote.flatMap { $0.target == me ? "You can’t vote on this" : $0.voted ? "You voted" : !isJoined ? "Read only" : $0.late ? "For members present at the start" : nil } }
    /// The height of the question, and of what stands below it.
    private var voteLines: (CGFloat, CGFloat) { (isVoteLinked ? 30 : zoom.bar(19.5), vote?.passed == true ? 0 : voteNote == nil ? 36 : zoom.bar(16)) }
    private var voteHeight: CGFloat {
        guard vote != nil else { return 0 }
        let (first, second) = voteLines
        return 13 + first + (second > 0 ? 3 + second : 0) + 1
    }
    private var chrome: CGFloat { window + Self.title + Self.settings + voteHeight }
    private var low: CGFloat { origin - chrome }
    private var high: CGFloat { max(low, end + barHeight - viewport.height) }
    private var barTop: CGFloat { viewport.height - barHeight }

    /// The part of the screen that shows messages.
    var log: CGRect { CGRect(x: 0, y: chrome, width: viewport.width, height: max(0, barTop - chrome)) }
    /// History loads well before the reader gets to its end, like the feeds, and further ahead of a reader who is on the way there.
    var isNearTop: Bool { isPlaced && scrollView.contentOffset.y - low < viewport.height * (isPinned ? 4 : 12) }
    var isShort: Bool { isPlaced && end - origin < log.height + 30 }

    private func index(_ id: String) -> Int? { rows.firstIndex { $0.id == id } }
    func row(_ id: String) -> ChatRow? { index(id).map { rows[$0] } }

    private func first(at y: CGFloat) -> Int {
        var low = 0, high = rows.count
        while low < high {
            let middle = (low + high) / 2
            if tops[middle] + rows[middle].height <= y { low = middle + 1 } else { high = middle }
        }
        return low
    }

    /// Takes new messages, holding still the one being acted on, or else the first in view.
    func show(_ new: [ChatRow], holding held: String? = nil) {
        var anchor: (n: Int, y: CGFloat)?
        if !rows.isEmpty {
            let places = Dictionary(new.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a }), start = held.flatMap(index) ?? picking.flatMap(index) ?? first(at: scrollView.contentOffset.y + chrome)
            for n in Array(start..<rows.count) + (0..<start).reversed() {
                guard let place = places[rows[n].id] else { continue }
                anchor = (place, tops[n])
                break
            }
        }
        rows = new
        tops = Array(repeating: 0, count: new.count)
        if new.isEmpty {
            (origin, end) = (0, Self.head + Self.foot)
        } else {
            let (n, y) = anchor ?? (0, isPlaced ? origin + Self.head : Self.head)
            tops[n] = y
            for i in stride(from: n + 1, to: new.count, by: 1) { tops[i] = tops[i - 1] + new[i - 1].height }
            for i in stride(from: n - 1, through: 0, by: -1) { tops[i] = tops[i + 1] - new[i].height }
            origin = tops[0] - Self.head
            end = tops[new.count - 1] + new[new.count - 1].height + Self.foot
        }
        if let picking, row(picking)?.row.isRemoved != false { self.picking = nil }
        if let lit, index(lit.mention?.row ?? lit.id) == nil { self.lit = nil }
        if let reply, index(reply) == nil { self.reply = nil }
        fit()
        if !isPlaced, viewport.height > 0 {
            isPlaced = !rows.isEmpty
            scrollView.contentOffset.y = high
        } else if held != nil {
            settle()
            moved()
        } else if isPinned, picking == nil, !isMoving {
            isGliding = true
        } else if !isMoving {
            settle()
        }
    }

    /// Stops at the first message the reader has missed, unless it is in view from the end already.
    func meet() {
        guard let n = index(ChatLog.Row.mark.id), tops[n] < high + chrome else { return }
        (isPinned, isGliding) = (false, false)
        scrollView.contentOffset.y = min(high, tops[n] - chrome)
    }

    func clear() {
        show([])
        (isPlaced, isPinned, isGliding) = (false, true, false)
        (vote, lit, reply, picking) = (nil, nil, nil, nil)
    }

    private var isMoving: Bool { scrollView.isTracking || scrollView.isDragging || scrollView.isDecelerating }

    /// The scroll view starts at zero, but the text may start above that and end below the last whole screen. The insets make up the difference.
    private func fit() {
        let size = CGSize(width: viewport.width, height: max(1, end)), offset = scrollView.contentOffset
        let insets = UIEdgeInsets(top: -low, left: 0, bottom: barHeight + end - size.height, right: 0)
        guard scrollView.contentSize != size || scrollView.contentInset != insets else { return }
        UIView.performWithoutAnimation {
            scrollView.contentSize = size
            scrollView.contentInset = insets
            scrollView.verticalScrollIndicatorInsets = UIEdgeInsets(top: chrome, left: 0, bottom: barHeight, right: 0)
            if scrollView.contentOffset != offset { scrollView.contentOffset = offset }
        }
    }

    private func settle() {
        let y = min(max(scrollView.contentOffset.y, low), high)
        if y != scrollView.contentOffset.y { scrollView.contentOffset.y = y }
    }

    func scrolled() {
        if isMoving {
            isPinned = high - scrollView.contentOffset.y < 24
            isGliding = false
        }
        if abs(scrollView.contentOffset.y - pickedOffset) > 0.5, isMoving {
            picking = nil
            if lit?.mention != nil { lit = nil }
        }
    }

    func moved() {
        isPinned = high - scrollView.contentOffset.y < 24
        isGliding = false
    }

    func follow(animated: Bool = true) {
        isPinned = true
        reply = nil
        lit = nil
        scrollView.setContentOffset(scrollView.contentOffset, animated: false)
        if animated, !UIAccessibility.isReduceMotionEnabled { isGliding = true } else { scrollView.contentOffset.y = high }
    }

    /// Brings a message to the middle, if it is not in view already. Tells whether it had to.
    @discardableResult func reveal(_ id: String) -> Bool {
        guard let n = index(id) else { return false }
        let y = tops[n] - scrollView.contentOffset.y
        guard y < log.minY || y + rows[n].height > log.maxY else { return false }
        let target = min(max(tops[n] + min(rows[n].height, log.height) / 2 - log.midY, low), high)
        isPinned = high - target < 24
        isGliding = false
        scrollView.setContentOffset(CGPoint(x: 0, y: target), animated: !UIAccessibility.isReduceMotionEnabled)
        return true
    }

    func step(dt: Float, viewportPt: CGSize, safeArea: UIEdgeInsets, now: CFTimeInterval) -> Bool {
        window = max(0, safeArea.top - Masthead.height)
        base = safeArea.top
        let isResized = viewport != viewportPt, isFirst = barHeight == 0
        viewport = viewportPt
        let (lift, settled, isRising) = rise()
        room = viewport.height - window - Self.title - Self.settings - max(settled + 8, safeArea.bottom) - 40
        let frames = bar.layout(viewport.width, zoom, room: room)
        let height = frames.height + max(8, safeArea.bottom - lift) + lift, change = height - barHeight, drop = chrome - top
        (barHeight, top) = (height, chrome)
        fit()
        bar.place(frames, top: barTop)
        if !isPlaced, !rows.isEmpty {
            isPlaced = true
            scrollView.contentOffset.y = high
        } else if isFirst || isResized {
            if isPinned { scrollView.contentOffset.y = high } else { settle() }
        } else if change != 0 || drop != 0, !isMoving {
            scrollView.contentOffset.y += change - (isPinned ? 0 : drop)
            settle()
        }
        if isGliding, !isMoving {
            let left = high - scrollView.contentOffset.y
            isGliding = abs(left) > 0.5
            scrollView.contentOffset.y = isGliding ? scrollView.contentOffset.y + left * (1 - exp(-CGFloat(dt) * 16)) : high
        }
        if let lit, now >= lit.until { self.lit = nil }
        if hasOlder, isNearTop { needsHistory() }
        return isMoving || isGliding || isRising
    }

    // MARK: Drawing

    func buildScene(ctx: RenderContext, viewportPt: CGSize, safeArea: UIEdgeInsets, scale: Float, isLightMode: Bool, activeTouchPt: CGPoint?, pressedID: String?) {
        let chat: ChatTheme = isLightMode ? .light : .dark
        var pen = Pen(ctx: ctx, theme: isLightMode ? .light : .dark, pressed: pressedID)
        ctx.clearColor = chat.paper
        drawTop(pen, chat)
        pen.clip = log
        let places = drawLog(pen, chat, dy: -scrollView.contentOffset.y, from: log.minY, to: log.maxY)
        pen.clip = nil
        bar.draw(pen, chat, bar.layout(viewport.width, zoom, room: room), top: barTop, zoom: zoom, avatar: avatar)
        pen.layer = .cardOverlays
        if !rows.isEmpty { drawReturn(pen, chat) }
        pen.layer = .overlay
        if let lit, let mention = lit.mention { drawSource(pen, chat, lit.id, mention, places) }
        if bar.showsHelp { bar.drawHelp(pen, chat, bottom: barTop + 6, zoom: zoom) }
        if !bar.speakers.isEmpty { drawSpeakers(pen, chat) }
        if let picking { drawPicker(pen, chat, picking) }
    }

    /// Only the messages, for the preview of a menu.
    func draw(_ ctx: RenderContext, _ viewportPt: CGSize, top: CGFloat, isLightMode: Bool, pressedID: String?) {
        let chat: ChatTheme = isLightMode ? .light : .dark
        ctx.clearColor = chat.paper
        _ = drawLog(Pen(ctx: ctx, theme: isLightMode ? .light : .dark, pressed: pressedID), chat, dy: top - base, from: 0, to: viewportPt.height)
    }

    private func symbol(_ name: String, _ size: CGFloat, at center: CGPoint, _ color: Color, _ pen: Pen) {
        pen.ctx.drawSymbol("chat." + name, centerXPt: Float(center.x), centerYPt: Float(center.y), pointSize: size, color: color, clipPt: pen.clip, layer: pen.layer)
    }

    private func drawTop(_ pen: Pen, _ chat: ChatTheme) {
        let width = viewport.width, middle = window + Self.title / 2, isNarrow = width <= 400, size: CGFloat = isNarrow ? 11 : 12, atlas = pen.ctx.atlas, light = Color(0xe2dfff)
        pen.fill(CGRect(x: 0, y: 0, width: width, height: window + Self.title), Theme.night)
        if let toast {
            let size = min(zoom(14), 20), undo = toast.undo == nil ? 0 : max(44, Fonts.width("Undo", .bold, size)) + 18, text = cut(toast.text, .regular, size, in: width - 24 - undo), wide = Fonts.width(text, .regular, size)
            let x = (width - wide - undo) / 2
            pen.text(text, x: x, middle: middle, .regular, size, Color(0xffffff))
            pen.hit("toast", CGRect(x: 0, y: window, width: width - undo, height: Self.title), role: .staticText, label: toast.text, isInteractive: false)
            if undo > 0 {
                let box = CGRect(x: x + wide + 18, y: window, width: undo - 18, height: Self.title)
                pen.text("Undo", x: box.midX - Fonts.width("Undo", .bold, size) / 2, middle: middle, .bold, size, Theme.sun)
                pen.hit("toast.undo", box.insetBy(dx: -6, dy: 0), label: "Undo", radius: 0, tint: Theme.nightText)
            }
        } else {
            let edge: CGFloat = isNarrow ? 7 : 12
            pen.icon(.leave, 16, at: CGPoint(x: edge + 12, y: middle), Theme.nightText)
            pen.hit("chat.back", CGRect(x: 0, y: window, width: edge + 24 + edge / 2, height: Self.title), label: "Back", radius: 0, tint: Theme.nightText)
            let mark = edge + 24 + edge
            pen.image("chat.room", 76, at: CGPoint(x: mark + 38, y: middle))
            pen.hit("chat.title", CGRect(x: mark, y: window, width: 76, height: Self.title), role: .heading, label: "Home chat", isInteractive: false)
            let status = status ?? "Connecting…", x = mark + 76 + edge, wide = atlas.measureWidth(text: status, role: .monoMedium, sizePt: size)
            pen.ctx.addRect(CGRect(x: x, y: middle - 3.5, width: 7, height: 7), radiusPt: 3.5, fill: Color(0x6cf4b4))
            pen.text(status, x: x + 14, middle: middle, .monoMedium, size, light)
            pen.hit("chat.status", CGRect(x: x, y: window + 8, width: wide + 14, height: 28), role: .staticText, label: status, isInteractive: false)
            let life = width <= 360 ? ["Last 1,000", "messages"] : ["Last 1,000 messages"], right = width - (isNarrow ? 8 : 12), long = life.map { atlas.measureWidth(text: $0, role: .mono, sizePt: size) }
            for (n, line) in life.enumerated() { pen.text(line, x: right - long[n], middle: middle + (CGFloat(n) - CGFloat(life.count - 1) / 2) * size * 1.35, .mono, size, light) }
            pen.hit("chat.life", CGRect(x: right - (long.max() ?? 0), y: window + 8, width: long.max() ?? 0, height: 28), role: .staticText, label: "Last 1,000 messages", isInteractive: false)
        }

        let y = window + Self.title, line = y + (Self.settings - 1) / 2
        pen.fill(CGRect(x: 0, y: y, width: width, height: Self.settings), chat.slate)
        pen.fill(CGRect(x: 0, y: y + Self.settings - 1, width: width, height: 1), chat.rule)
        let silencing = atlas.measureWidth(text: "Silenced Users", role: .monoMedium, sizePt: 12), count = silenced.isEmpty ? "" : String(silenced.count)
        symbol("silenced", 20, at: CGPoint(x: 24, y: line), chat.hint, pen)
        pen.text("Silenced Users", x: 39, middle: line, .monoMedium, 12, chat.hint)
        pen.text(count, x: 44 + silencing, middle: line, .monoBold, 12, chat.active)
        pen.hit("chat.silenced", CGRect(x: 7, y: y, width: 44 + silencing + (count.isEmpty ? 0 : atlas.measureWidth(text: count, role: .monoBold, sizePt: 12)), height: Self.settings - 1), label: "Silenced Users", value: count.isEmpty ? nil : count, radius: 0)
        for (n, id) in ["chat.news", "chat.sound", "chat.save"].enumerated() {
            let box = CGRect(x: width - 8 - 44 - CGFloat(2 - n) * 48, y: y, width: 44, height: Self.settings - 1), center = CGPoint(x: box.midX, y: line)
            switch id {
            case "chat.news": pen.icon(.news, 20, at: center, chat.hint)
            case "chat.sound": symbol("speaker", 20, at: center, chat.hint, pen)
            default:
                symbol("save", 20, at: center, canSave ? chat.active : chat.stamp, pen)
                pen.hit(id, box, label: "Save chat as .txt", value: canSave ? nil : "dimmed", isInteractive: canSave, radius: 0)
                continue
            }
            let isOn = id == "chat.news" ? showsNews : hasSound
            if !isOn {
                symbol("halo", 29, at: center, chat.slate, pen)
                symbol("strike", 29, at: center, chat.hint, pen)
            }
            pen.hit(id, box, role: .toggle, label: id == "chat.news" ? "Home news" : "Mention sound", value: isOn ? "on" : "off", radius: 0)
        }
        if let vote { draw(vote, pen, chat, y: y + Self.settings) }
    }

    private func draw(_ vote: ChatPage.Vote, _ pen: Pen, _ chat: ChatTheme, y: CGFloat) {
        let width = viewport.width, size = zoom.bar(13), small = zoom.bar(12), box = CGRect(x: 0, y: y, width: width, height: voteHeight), (first, second) = voteLines
        pen.fill(box, chat.mix(chat.gold, 0.07))
        pen.fill(CGRect(x: 0, y: box.maxY - 1, width: width, height: 1), chat.rule)
        pen.fill(CGRect(x: 0, y: y, width: 4, height: box.height - 1), chat.gold)
        let title = vote.passed ? "@\(vote.target) was banned from Home chat for 1 hour." : "Ban @\(vote.target) from chat for 1 hour?", line = y + 5 + first / 2
        let isLinked = isVoteLinked, link = isLinked ? pen.ctx.atlas.measureWidth(text: "View message", role: .regular, sizePt: size) : 0
        pen.text(cut(title, .bold, size, in: width - 24 - (isLinked ? link + 8 : 0)), x: 12, middle: line, .bold, size, chat.text)
        pen.hit("vote.title", CGRect(x: 0, y: y, width: width - link - 20, height: 36), role: .staticText, label: title, isInteractive: false)
        if isLinked {
            pen.text("View message", x: width - 12 - link, middle: line, .regular, size, chat.accent)
            pen.fill(CGRect(x: width - 12 - link, y: line + size * 0.35 + 3, width: link, height: 1), chat.accent)
            pen.hit("vote.source", CGRect(x: width - 18 - link, y: line - 18, width: link + 12, height: 36), label: "View message", z: 1, radius: 4)
        }
        guard !vote.passed else { return }
        let row = y + 5 + first + 3 + second / 2, seconds = max(0, (vote.ends - now() + 999) / 1000), clock = "\(seconds / 60):" + (seconds % 60 < 10 ? "0" : "") + "\(seconds % 60)", count = "\(vote.yes) / \(vote.need) votes"
        let note = voteNote
        let a = pen.ctx.atlas.measureWidth(text: count, role: .monoMedium, sizePt: small), b = pen.ctx.atlas.measureWidth(text: clock, role: .monoMedium, sizePt: small)
        let button = pen.ctx.atlas.measureWidth(text: "Vote for 1", role: .monoBold, sizePt: size) + 5 + 16 + 22, last = note.map { min(width - a - b - 40, pen.ctx.atlas.measureWidth(text: $0, role: .semibold, sizePt: size)) } ?? button
        pen.text(count, x: 12, middle: row, .monoMedium, small, chat.text)
        pen.text(clock, x: 12 + a + (width - 24 - a - b - last) / 2, middle: row, .monoMedium, small, chat.gold)
        pen.hit("vote.count", CGRect(x: 0, y: row - 18, width: width - last - 20, height: 36), role: .staticText, label: "\(count), \(clock) left", isInteractive: false)
        if let note {
            pen.text(cut(note, .semibold, size, in: last), x: width - 12 - last, middle: row, .semibold, size, chat.hint)
            pen.hit("vote.note", CGRect(x: width - 12 - last, y: row - 18, width: last, height: 36), role: .staticText, label: note, isInteractive: false)
        } else {
            let box = CGRect(x: width - 12 - button, y: row - 18, width: button, height: 36)
            var pen = pen
            pen.alpha *= isVoting ? 0.65 : 1
            pen.fill(box.offsetBy(dx: 2, dy: 2), chat.ink)
            pen.fill(box, chat.active)
            pen.text("Vote for 1", x: box.minX + 11, middle: box.midY, .monoBold, size, chat.paper)
            pen.image("coin", 16, at: CGPoint(x: box.maxX - 19, y: box.midY))
            pen.hit("vote.yes", box, label: "Vote for 1 streetcred", value: isVoting ? "dimmed" : nil, z: 1, isInteractive: !isVoting, radius: 0, tint: chat.paper)
        }
    }

    /// Draws what is in view, and tells where each message went.
    private func drawLog(_ pen: Pen, _ chat: ChatTheme, dy: CGFloat, from: CGFloat, to: CGFloat) -> [String: CGFloat] {
        let edge = origin + dy + 10 + 19
        if isPlaced || rows.isEmpty, status != nil, !isClosed, edge > from - 20, edge < to + 20 {
            let title = hasOlder ? "Scroll up for earlier messages" : !hasMessages ? "No messages yet" : "Start of chat history"
            let size = zoom.bar(12), wide = pen.ctx.atlas.measureWidth(text: title, role: .mono, sizePt: size), x = (viewport.width - wide) / 2
            pen.text(title, x: x, middle: edge, .mono, size, chat.hint)
            for start in [24, viewport.width - x + 16] {
                for dash in stride(from: start, to: start + x - 40 - 3, by: 5) { pen.fill(CGRect(x: dash, y: edge, width: 3, height: 1), chat.border) }
            }
            pen.hit("chat.edge", CGRect(x: x, y: edge - 14, width: wide, height: 28), role: .staticText, label: title, isInteractive: false)
        }
        var places: [String: CGFloat] = [:]
        for n in first(at: from - dy - pen.margin)..<rows.count {
            let y = tops[n] + dy
            if y > to + pen.margin { break }
            places[rows[n].id] = y
            if rows[n].isMark { drawMark(pen, chat, y: y, above: n + 1 < rows.count ? rows[n + 1] : nil) } else { draw(rows[n], pen, chat, y: y) }
        }
        return places
    }

    /// Belongs to the message below, and wears its colours.
    private func drawMark(_ pen: Pen, _ chat: ChatTheme, y: CGFloat, above row: ChatRow?) {
        let size = zoom.bar(12), height = 21 + zoom.bar(14), middle = y + 9 + zoom.bar(7), wide = pen.ctx.atlas.measureWidth(text: "New messages", role: .monoBold, sizePt: size), x = (viewport.width - wide) / 2
        if let row, row.isAddressed {
            let mine = chat.names[ChatText.color(me)]
            pen.fill(CGRect(x: 0, y: y, width: viewport.width, height: height), chat.mix(mine, picking == row.id ? 0.12 : 0.08))
            pen.fill(CGRect(x: 0, y: y, width: 3, height: height), mine)
        }
        pen.text("New messages", x: x, middle: middle, .monoBold, size, chat.active)
        for start in [10, x + wide + 16] { pen.fill(CGRect(x: start, y: middle, width: x - 26, height: 1), chat.active) }
        pen.hit("chat.mark", CGRect(x: 0, y: y, width: viewport.width, height: height), role: .staticText, label: "New messages", isInteractive: false)
    }

    private func draw(_ row: ChatRow, _ pen: Pen, _ chat: ChatTheme, y: CGFloat) {
        let rect = CGRect(x: 0, y: y, width: viewport.width, height: row.height), id = row.id, zoom = row.zoom
        if row.row.isNews {
            pen.fill(rect, chat.mix(chat.gold, 0.05))
            pen.icon(.news, zoom.icon(16), at: CGPoint(x: row.left - 24 + zoom.icon(8), y: y + 2 + row.line / 2), chat.gold)
        } else if row.row.isRemoved {
            pen.hit("row." + id, rect, role: .staticText, label: row.label, isInteractive: false)
        } else {
            let mine = chat.names[ChatText.color(me)]
            if lit?.id == id {
                pen.fill(rect, chat.mix(chat.names[row.tint], 0.1))
            } else if row.isAddressed {
                pen.fill(rect, chat.mix(mine, picking == id ? 0.12 : 0.08))
            } else if picking == id {
                pen.fill(rect, chat.slate)
            }
            if row.isAddressed { pen.fill(CGRect(x: 0, y: y, width: 3, height: row.height), mine) }
            pen.hit("row." + id, rect, role: .staticText, label: row.label, highlights: false)
            if let avatar = Self.avatars[row.row.name] { pen.image(avatar, zoom.icon(20), at: CGPoint(x: row.avatarCenter.x, y: y + row.avatarCenter.y)) }
            pen.hit("face." + id, CGRect(x: 0, y: y, width: row.left - 1, height: max(24, row.line + 4)), label: "View profile of \(row.row.name)", z: 1, radius: 4, tint: chat.names[row.tint])
        }

        var text = pen
        if let cut = row.cut {
            let shown = CGRect(x: 0, y: y, width: viewport.width, height: cut)
            text.clip = pen.clip.map { $0.intersection(shown) } ?? shown
        }
        for box in row.boxes {
            var color = chat.color(box.tone)
            if case .tint = box.tone { color.w = 0.11 }
            let rect = box.rect.offsetBy(dx: 0, dy: y)
            if box.isRing {
                pen.ctx.addRect(rect, radiusPt: Float(rect.width / 2), fill: .zero, border: color, borderWidthPt: 1, clipPt: text.clip, layer: pen.layer)
            } else {
                pen.ctx.addRect(rect, radiusPt: box.isRound ? Float(rect.width / 2) : 0, fill: color, clipPt: text.clip, layer: pen.layer)
            }
        }
        for arrow in row.arrows {
            pen.ctx.drawSymbol("chat.answer", centerXPt: Float(arrow.center.x), centerYPt: Float(y + arrow.center.y), pointSize: zoom(15) * 0.94, color: chat.color(arrow.tone), clipPt: text.clip, layer: pen.layer)
        }
        func write(_ line: ChatRow.Text, _ pen: Pen) {
            var pen = pen
            pen.alpha *= line.opacity
            pen.text(line.string, x: line.x, baseline: y + line.baseline, line.role, line.size, chat.color(line.tone))
        }
        for line in row.texts { write(line, text) }
        for line in row.tail { write(line, pen) }
        for link in row.links { text.hit("link.\(id)|\(link.id)", link.rect.offsetBy(dx: 0, dy: y).insetBy(dx: -3, dy: 0), role: .link, label: link.label, z: 2, radius: 4) }
        guard !row.row.name.isEmpty else { return }
        if isJoined { text.hit("nick." + id, row.nick.offsetBy(dx: 0, dy: y).insetBy(dx: -3, dy: -2), label: "Reply to \(row.row.name)", z: 1, radius: 4, tint: chat.names[row.tint]) }
        for (n, mention) in row.mentions.enumerated() where mention.isLinked {
            text.hit("mention.\(id)|\(n)", mention.rect.offsetBy(dx: 0, dy: y).insetBy(dx: -2, dy: -2), label: "Go to the message by \(mention.name)", z: 2, radius: 4)
        }
        for chip in row.chips {
            let rect = chip.rect.offsetBy(dx: 0, dy: y)
            pen.ctx.addRect(rect, radiusPt: 4, fill: chat.react, border: chip.isMine ? chat.accent : chat.rule, borderWidthPt: 1, clipPt: pen.clip, layer: pen.layer)
            pen.image(chip.kind.rawValue, zoom.icon(16), at: CGPoint(x: rect.minX + 5 + zoom.icon(8), y: rect.midY))
            pen.text(chip.count, x: rect.minX + 9 + zoom.icon(16), middle: rect.midY, .monoMedium, zoom(12), chip.isMine ? chat.active : chat.hint)
            pen.hit("chip.\(id)|\(chip.kind.rawValue)", rect.insetBy(dx: -1, dy: -5), role: isJoined ? .button : .staticText, label: "\(chip.kind.title), \(chip.count)", z: 2, isInteractive: isJoined, radius: 4, isSelected: chip.isMine)
        }
        if let fold = row.fold { pen.hit("fold." + id, fold.offsetBy(dx: 0, dy: y).insetBy(dx: -4, dy: -3), label: row.key.isOpen ? "Show less" : "Show more", z: 2, radius: 4) }
    }

    /// The names of the pictures of who has spoken.
    static var avatars: [String: String] = [:]

    private func drawReturn(_ pen: Pen, _ chat: ChatTheme) {
        let isBack = reply != nil
        guard isBack || !isPinned && high - scrollView.contentOffset.y >= 24, log.height > 60 else { return }
        let title = isBack ? "↓ Back to reply" : "↓ Back to live", size = zoom.bar(13), width = pen.ctx.atlas.measureWidth(text: title, role: .monoMedium, sizePt: size) + 26, height = size * 1.3 + 18
        let box = CGRect(x: viewport.width - 24 - width, y: barTop - 10 - height, width: width, height: height)
        pen.fill(box.offsetBy(dx: 2, dy: 2), chat.ink)
        pen.fill(box, chat.active)
        pen.text(title, x: box.minX + 13, middle: box.midY, .monoMedium, size, chat.paper)
        pen.hit(isBack ? "chat.reply" : "chat.live", box, label: String(title.dropFirst(2)), z: 6, radius: 0, tint: chat.paper)
    }

    private struct Cut: Hashable { let text: String, role: FontRole, size, room: CGFloat }
    private var cuts: [Cut: String] = [:]

    private func cut(_ text: String, _ role: FontRole, _ size: CGFloat, in room: CGFloat) -> String {
        let key = Cut(text: String(text.prefix(300)), role: role, size: size, room: room)
        if let made = cuts[key] { return made }
        if cuts.count > 40 { cuts = [:] }
        let made = Fonts.fit(key.text, role, size, in: room)
        cuts[key] = made
        return made
    }

    /// A message in one line: who, what, and when.
    private func excerpt(_ row: ChatRow, _ pen: Pen, _ chat: ChatTheme, _ box: CGRect, isStacked: Bool = false) -> CGFloat {
        let pad: CGFloat = 9, size = zoom(13), side = zoom.icon(23), middle = isStacked ? box.minY + 6 + side / 2 : box.midY
        if let avatar = Self.avatars[row.row.name] { pen.image(avatar, side, at: CGPoint(x: box.minX + pad + side / 2, y: middle)) }
        var x = box.minX + pad + side + 7
        let name = "@" + row.row.name, time = pen.ctx.atlas.measureWidth(text: row.time, role: .mono, sizePt: zoom(12))
        pen.text(name, x: x, middle: middle, .monoBold, size, chat.names[row.tint])
        x += pen.ctx.atlas.measureWidth(text: name, role: .monoBold, sizePt: size) + 7
        let text = row.plain
        if isStacked {
            pen.text(row.time, x: x, middle: middle, .mono, zoom(12), chat.stamp)
            pen.text(cut(text, .regular, zoom(14), in: box.width - pad * 2), x: box.minX + pad, middle: box.maxY - 6 - zoom(10.5), .regular, zoom(14), chat.text)
        } else {
            pen.text(row.time, x: box.maxX - pad - time, middle: middle, .mono, zoom(12), chat.stamp)
            let room = box.maxX - pad - time - 7 - x
            if room > 20 { pen.text(cut(text, .regular, zoom(14), in: room), x: x, middle: middle, .regular, zoom(14), chat.text) }
        }
        return middle
    }

    private func panel(_ box: CGRect, _ pen: Pen, _ chat: ChatTheme, shadow: CGFloat) {
        var shade = pen
        shade.alpha *= Float(shadow)
        shade.fill(box.offsetBy(dx: 3, dy: 3), Color(0x100f23))
        pen.fill(box, chat.border)
        pen.fill(box.insetBy(dx: 1, dy: 1), chat.paper)
    }

    private func drawSpeakers(_ pen: Pen, _ chat: ChatTheme) {
        let tall = max(44, zoom.icon(23) + 21), room = max(tall, barTop + 5 - window - 8), shown = bar.speakers.prefix(max(1, Int((min(room, tall * 5 + 2) - 2) / tall))).compactMap { row($0.id) }
        guard !shown.isEmpty else { return }
        let box = CGRect(x: 10, y: barTop + 5 - tall * CGFloat(shown.count) - 2, width: viewport.width - 20, height: tall * CGFloat(shown.count) + 2)
        panel(box, pen, chat, shadow: 0.22)
        for (n, row) in shown.enumerated() {
            let line = CGRect(x: box.minX + 1, y: box.minY + 1 + CGFloat(n) * tall, width: box.width - 2, height: tall)
            if n == 0 {
                pen.fill(line, chat.mix(chat.names[row.tint], 0.09))
                pen.fill(CGRect(x: line.minX, y: line.minY, width: 3, height: tall), chat.names[row.tint])
            }
            _ = excerpt(row, pen, chat, line)
            pen.hit("speaker." + row.id, line, label: "Reply to \(row.row.name): \(row.row.text)", z: 9, radius: 0, isSelected: n == 0)
        }
    }

    private func canBan(_ row: ChatRow) -> Bool { isJoined && row.row.name != me && vote == nil && !isVoting }

    private func drawPicker(_ pen: Pen, _ chat: ChatTheme, _ id: String) {
        guard let n = index(id) else { return }
        let row = rows[n], center = CGPoint(x: row.add.x, y: tops[n] - scrollView.contentOffset.y + row.add.y), width = min(viewport.width - 8, 274), side = (width - 10) / 6, height: CGFloat = 54
        let bottom = viewport.height - max(rise().height, base > 0 ? 8 : 0) - 4, above = center.y - 12 - height - 3
        let box = CGRect(x: max(4, min(viewport.width - 4, center.x + 14) - width), y: max(window + 4, above >= window + 4 ? above : min(center.y + 15, bottom - height)), width: width, height: height)
        panel(box, pen, chat, shadow: 0.31)
        pen.hit("picker", box, role: .staticText, label: "Reactions", z: 9, highlights: false)
        for (k, kind) in ReactionKind.allCases.enumerated() {
            let cell = CGRect(x: box.minX + 5 + CGFloat(k) * side, y: box.minY + 5, width: side, height: 44), isMine = row.row.mine == kind
            pen.image(kind.rawValue, 24, at: CGPoint(x: cell.midX, y: cell.midY))
            pen.hit("pick." + kind.rawValue, cell, label: isMine ? "Remove \(kind.title)" : kind.title, z: 10, radius: 0, isSelected: isMine)
        }
    }

    /// Points from a mention to the message it answers, or shows that message when it is out of view.
    private func drawSource(_ pen: Pen, _ chat: ChatTheme, _ id: String, _ mention: (row: String, n: Int), _ places: [String: CGFloat]) {
        guard let from = index(mention.row), mention.n < rows[from].mentions.count, let at = places[mention.row] else { return }
        let rect = rows[from].mentions[mention.n].rect.offsetBy(dx: 0, dy: at)
        if let source = index(id), let y = places[id], y >= log.minY - 0.5, y + rows[source].height <= log.maxY + 0.5 {
            let color = chat.names[rows[source].tint], top = y + rows[source].avatarCenter.y, height = rect.midY - top
            guard height > 0 else { return }
            for line in [CGRect(x: 2, y: top, width: 5, height: 2), CGRect(x: 2, y: top, width: 2, height: height), CGRect(x: 2, y: top + height - 2, width: 5, height: 2)] { pen.fill(line.intersection(log), color) }
            return
        }
        let name = rows[from].mentions[mention.n].name, color = chat.names[ChatText.color(name)], source = row(id), size = zoom(13)
        let width = min(510, viewport.width - 12), height = source == nil ? max(44, zoom(21) + 12) : 12 + zoom.icon(23) + 7 + zoom(21)
        let box = CGRect(x: max(6, min(viewport.width - width - 6, rect.minX - 8)), y: rect.minY > window + height + 12 ? rect.minY - height - 6 : rect.maxY + 6, width: width, height: height)
        panel(box, pen, chat, shadow: 0.22)
        pen.fill(CGRect(x: box.minX, y: box.minY, width: 3, height: height), color)
        let go = "Go to line ↑", wide = pen.ctx.atlas.measureWidth(text: go, role: .monoMedium, sizePt: size)
        var middle = box.midY
        if let source {
            middle = excerpt(source, pen, chat, box, isStacked: true)
        } else {
            pen.text(cut("Earlier message by @\(name)", .regular, zoom(14), in: width - wide - 36), x: box.minX + 12, middle: middle, .regular, zoom(14), chat.text)
        }
        pen.hit("source", box, role: .staticText, label: source?.label ?? "Earlier message by \(name)", z: 9, highlights: false)
        pen.text(go, x: box.maxX - 13 - wide, middle: middle, .monoMedium, size, chat.accent)
        pen.hit("source.go", CGRect(x: box.maxX - 22 - wide, y: middle - 20, width: wide + 20, height: 40), label: "Go to line", z: 10, radius: 4)
    }

    // MARK: Touch

    /// The parts of a region's name: what it is, of which message, and which one of several.
    static func parts(_ id: String) -> (kind: Substring, row: String, item: String?) {
        guard let dot = id.firstIndex(of: ".") else { return (id[...], "", nil) }
        let rest = id[id.index(after: dot)...], bar = rest.lastIndex(of: "|")
        return (id[..<dot], String(rest[..<(bar ?? rest.endIndex)]), bar.map { String(rest[rest.index(after: $0)...]) })
    }

    func url(_ id: String) -> URL? {
        let (kind, name, item) = Self.parts(id)
        guard kind == "link", let n = item.flatMap({ Int($0) }) else { return nil }
        return row(name)?.links.first { $0.id == n }?.url
    }

    func closePopups() {
        (picking, lit) = (nil, nil)
        bar.showsHelp = false
    }

    func pick(_ id: String) {
        (picking, lit) = (id, nil)
        pickedOffset = scrollView.contentOffset.y
    }

    func light(_ id: String, from mention: (row: String, n: Int)? = nil, for time: CFTimeInterval = 3.2) { lit = (id, mention, CACurrentMediaTime() + time) }
    func answered(_ id: String) { reply = id }
    func returned() { reply = nil }

    func handleTap(id: String, pointPt: CGPoint) {
        let (kind, name, item) = Self.parts(id)
        if !["picker", "pick", "add"].contains(kind) { picking = nil }
        if !["source", "mention"].contains(kind) { lit = nil }
        switch kind {
        case "add": pick(name)
        case "link": if let url = url(id) { go(url) }
        case "nick", "face", "chip", "fold", "mention": if let row = row(name) { choose(row, item.map { "\(kind)|\($0)" } ?? String(kind)) }
        case "row", "picker": break
        default: act(id)
        }
    }

    func menu(for id: String) -> Menu? {
        if let url = url(id) { return Menu(items: [.opener(id, url), .copyLink(url), .share(url)]) }
        let (kind, name, _) = Self.parts(id)
        guard ["row", "nick", "face"].contains(kind), let row = row(name), !row.row.name.isEmpty else { return nil }
        let isMine = row.row.name == me
        var items: [Menu.Item] = isJoined ? [.tap("nick." + name, title: "Reply", symbol: "arrowshape.turn.up.left"), .tap("add." + name, title: "React…", symbol: "face.smiling")] : []
        items += [.copyText(row.row.text), .tap("face." + name, title: "View Profile", symbol: "person.crop.circle")]
        if row.fold != nil, !row.key.isOpen { items.append(.tap("fold." + name, title: "Show More", symbol: "chevron.down")) }
        if !isMine { items.append(.tap("silence." + name, title: "Silence for Yourself", symbol: "speaker.slash")) }
        if isModerator { items.append(.tap("remove." + name, title: "Remove…", symbol: "trash")) }
        if canBan(row) { items.append(.tap("ban." + name, title: "Propose Ban…", symbol: "hand.raised")) }
        return Menu(items: items, regions: ["row." + name])
    }
}
