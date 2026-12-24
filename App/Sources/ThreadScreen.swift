import MZCore
#if os(macOS)
import AppKit
import ZeroKitMac
#else
import UIKit
import ZeroKitIOS
#endif
import ZeroKitCore

final class ThreadScreen: CanvasPage {
    enum Action {
        case open(URL)
    }

    var perform: (Action) -> Void = { _ in }
    var logIn: () -> Void = {}
    var showAccount: () -> Void = {}
    var retry: () -> Void = {}
    var sort: (Bool, Int?) -> Void = { _, _ in }
    let newest: Bool
    var layoutChanged: () -> Void = {}
    var vote: (Int, Votes.Request, @escaping () -> Void) -> Void = { _, _, _ in }
    var share: (URL, String) -> Void = { _, _ in }
    /// Puts a form's text field over the page.
    var host: (Composer) -> Void = { _ in }
    var post: (Composer, Bool) -> Void = { _, _ in }
    var edit: (Post) -> Void = { _ in }
    var delete: (Post) -> Void = { _ in }
    var anonymize: (Post) -> Void = { _ in }
    var report: (Post, Int) -> Void = { _, _ in }
    var separate: (Duplicate) -> Void = { _ in }
    var follow: (Bool) -> Void = { _ in }
    /// The linked comment changed, so the badge on the member's own moves.
    var retarget: ([Int]) -> Void = { _ in }
    private(set) var composer: Composer?
    private(set) var reply: Composer?
    private var isClosed: Bool
    var isSubscribed: Bool?
    var isFollowing = false
    var subscribe: () -> Void = {}
    var subscribing = false
    private var community: (name: String, mark: (rects: [CGRect], width: Int))?
    var banner: Banner?
    var communityName: String? { community?.name }
    private var spring = Spring()
    /// How far the opening details push the story and comments below the banner.
    private var push: CGFloat { (banner?.extra ?? 0) * max(0, spring.value) }
    private var bannerState: Pen.BannerState? {
        community.map { Pen.BannerState(layout: banner, open: spring.value, subscription: .of($0.name), busy: subscribing) }
    }
    /// The comment whose reaction panel is open.
    private var picking: Int? { didSet { if picking != oldValue { choosing = nil } } }
    /// The reaction sent from the open panel, lit until the site answers.
    private var choosing: ReactionKind?
    /// The comment and reaction whose label shows, like the site's hover tip.
    private var tip: (id: Int, n: Int)?
    private var safeArea = UIEdgeInsets.zero
    private let scrollView: UIScrollView
    private let atlas: GlyphAtlas
    private let scale: Float
    private var width: CGFloat { zoom.width }
    private(set) var zoom: Zoom
    private var lead: StoryRow
    private var body: LeadBody?
    private var incomingBody: LeadBody?
    private var count: Int
    private var state = State.loading
    private var isRetrying = false

    private enum State { case loading, done, failed }

    private var rows: [CommentLayout] = []
    private var collapsed: [Bool] = []
    private var ends: [Int] = []
    private var open: [Int] = []
    private var incoming: ArraySlice<CommentLayout> = []
    private var prepared = 0
    private var needsClamp = false

    private var visible: [Int] = []
    private var tops: [CGFloat] = []
    private var bottom: CGFloat = 0
    private var needsLayout = true

    private struct Fold {
        let row: Int
        let region: CGFloat
        let height: CGFloat
        let rows: [(index: Int, top: CGFloat)]
        let rowTop: CGFloat
        let closing: Bool
        let start: CFTimeInterval
        var openness: CGFloat = 1
    }
    private var fold: Fold?
    private var glide: (from: CGFloat, to: CGFloat, start: CFTimeInterval)?
    private static let glideDuration: CFTimeInterval = 0.55
    private(set) var current: Int? { didSet { if current != oldValue { retarget([oldValue, current].compactMap(\.self)) } } }
    private var target: Int?
    private static let foldDuration: CFTimeInterval = 0.24

    /// A sibling order takes the other's laid-out lead, so opening it mid-swipe lays out no text and puts its comments at the same height.
    init(story: Story, newest: Bool, like other: ThreadScreen?, atlas: GlyphAtlas, scale: CGFloat, zoom: Zoom, scrollView: UIScrollView) {
        self.newest = newest
        self.zoom = zoom
        self.scrollView = scrollView
        self.atlas = atlas
        self.scale = Float(scale)
        community = story.community.map { ($0, Wordmark.runs($0)) }
        banner = other?.banner
        isClosed = other?.isClosed ?? (!story.isPinned && Int(Date().timeIntervalSince1970) - story.time >= 14 * 86400)
        isSubscribed = other?.isSubscribed
        composer = other?.composer ?? Composer(root: story.id, parent: story.id)
        duplicate = other?.duplicate
        if let other, other.zoom == zoom {
            lead = other.lead
            body = other.body ?? other.incomingBody
            count = other.count
        } else {
            lead = StoryRow(story, width: zoom.width, scale: scale, zoom: zoom, now: Int(Date().timeIntervalSince1970), lead: true)
            count = story.commentCount
        }
        Sprites.keep(lead.avatar, lead.portrait)
    }

    func receive(_ batch: ThreadBatch) {
        switch batch {
        case .lead(let row): replace(lead: row)
        case .discussion(let header):
            if isClosed != header.isClosed { needsLayout = true }
            isClosed = header.isClosed
            isSubscribed = header.isSubscribed
        case .body(let body, let count):
            incomingBody = body
            prepared = 0
            self.count = count
        case .comments(let list): incoming += list
        case .banner(let fresh):
            banner = fresh
            if community == nil {
                community = (fresh.info.name, Wordmark.runs(fresh.info.name))
                needsLayout = true
            }
        case .done: (state, isRetrying) = (.done, false)
        case .failed: (state, isRetrying) = (.failed, false)
        }
    }

    func reload() {
        reset()
        retry()
    }

    func reset() {
        reply?.field.isHidden = true
        state = .loading
        glide = nil
        rows = []; collapsed = []; ends = []; open = []; incoming = []; incomingBody = nil; links = [:]; shifts = [:]
        picking = nil; tip = nil
        visible = []; tops = []; bottom = 0
        prepared = 0; fold = nil; needsLayout = true
    }

    // MARK: Text size

    func resize(_ zoom: Zoom) {
        finishFold()
        let offset = scrollView.contentOffset.y, before = commentsTop
        self.zoom = zoom
        shifts = [:]
        relayout()
        if offset > 0, offset < before { scrollView.contentOffset.y = offset / before * commentsTop }
    }

    func fits(_ batch: ThreadBatch) -> Bool {
        switch batch {
        case .lead(let row): row.zoom == zoom
        case .body(let body, _): body.zoom == zoom
        case .comments(let list): list.first.map { $0.zoom == zoom } ?? true
        case .banner(let banner): banner.zoom == zoom
        case .discussion, .done, .failed: true
        }
    }

    struct Stale {
        var lead: Story?
        var body: String?
        var comments: [Comment]
        var names: [Int: String]
    }

    func stale() -> Stale? {
        let all = rows + incoming, old = all.filter { $0.zoom != zoom }.map(\.comment)
        let text = (incomingBody ?? body).flatMap { $0.zoom == zoom ? nil : $0.markdown }
        let story = lead.zoom == zoom ? nil : lead.story
        guard story != nil || text != nil || !old.isEmpty else { return nil }
        let names = Dictionary(all.compactMap { row in row.live ? row.comment.author.map { (row.id, $0.name) } : nil }, uniquingKeysWith: { $1 })
        return Stale(lead: story, body: text, comments: old, names: names)
    }

    func replace(body fresh: LeadBody?, comments: [CommentLayout]) {
        finishFold()
        if needsLayout { relayout() }
        let offset = scrollView.contentOffset.y, anchor = firstVisible(at: offset), leadHeight = commentsTop
        let part = offset < leadHeight || anchor >= visible.count ? nil : (offset - tops[anchor]) / (gap(visible[anchor]) + height(visible[anchor]))
        if let fresh { if incomingBody != nil { incomingBody = fresh } else { body = fresh } }
        let fresh = Dictionary(comments.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        for i in rows.indices {
            guard var row = fresh[rows[i].id] else { continue }
            Sprites.keep(row.avatar, row.portrait)
            row.portrait = nil
            rows[i] = row
        }
        incoming = incoming.map { fresh[$0.id] ?? $0 }[...]
        prepared = 0
        relayout(anchored: false)
        guard offset > 0 else { return }
        if let part {
            scrollView.contentOffset.y = tops[anchor] + part * (gap(visible[anchor]) + height(visible[anchor]))
        } else if offset < leadHeight {
            scrollView.contentOffset.y = offset / leadHeight * commentsTop
        }
        needsClamp = true
    }

    private func clamp(to height: CGFloat) {
        guard needsClamp, state != .loading, incoming.isEmpty, incomingBody == nil, fold == nil, !scrollView.isTracking, !scrollView.isDecelerating else { return }
        needsClamp = false
        let limit = max(0, height - scrollView.bounds.height)
        if scrollView.contentOffset.y > limit { scrollView.contentOffset.y = limit }
    }

    // MARK: Message

    private var message: String? {
        switch state {
        case .failed: "Could not load the comments. Tap to try again."
        case .loading where isRetrying && rows.isEmpty && incoming.isEmpty: "Retrying…"
        case .done where rows.isEmpty && incoming.isEmpty: "No comments yet."
        default: nil
        }
    }

    private func messageLines(_ message: String) -> [String] {
        atlas.wrapLines(text: message, role: .regular, sizePt: zoom(15), maxWidthPt: width - 28).map(\.text)
    }

    private func messageHeight(_ lines: Int) -> CGFloat { max(136, CGFloat(lines) * zoom(22) + 60) }

    private var messageTop: CGFloat { rows.isEmpty ? commentsTop : bottom + (fold.map { $0.height * $0.openness } ?? 0) }

    // MARK: Geometry

    private var head: CGFloat { noticeTop + (notice?.height ?? 0) }
    private var noticeTop: CGFloat { Pen.toolbarHeight(zoom, community: community != nil, tabs: false) }

    /// The site's answer to a link it already has, with the text the member meant to publish.
    private(set) var duplicate: Duplicate?
    private var noticed: (zoom: Zoom, isClosed: Bool, layout: FormLayout, height: CGFloat)?

    func show(_ duplicate: Duplicate) {
        self.duplicate = duplicate
        if !duplicate.text.isEmpty { composer?.review(duplicate.text, anonymous: duplicate.isAnonymous) }
        needsLayout = true
    }

    func dropDuplicate() {
        guard duplicate != nil else { return }
        (duplicate, noticed) = (nil, nil)
        needsLayout = true
    }

    private var notice: (layout: FormLayout, height: CGFloat)? {
        guard let duplicate else { return nil }
        if let noticed, noticed.zoom == zoom, noticed.isClosed == isClosed { return (noticed.layout, noticed.height) }
        var page = FormLayout(zoom, x: 18, width: width - 32)
        page.flow.y = 14
        page.text([Markdown.Span(text: "This link was already posted here.", style: .bold), Markdown.Span(text: " No vote or charge." + (duplicate.suggestsUpvote ? " Consider upvoting the original (2 streetcred)." : ""))], size: 14, leading: 21)
        if !duplicate.text.isEmpty {
            page.flow.y += 6
            if isClosed {
                page.text([Markdown.Span(text: "Your unpublished text", style: .bold)], size: 14, leading: 21)
                page.text(duplicate.text, size: 14, leading: 21, tone: .muted)
            } else {
                page.text("Review your comment draft below. Nothing has been published.", size: 14, leading: 21)
                page.link("notice.draft", "Go to comment draft", x: 18, middle: page.flow.y + 6 + zoom(10.5), size: zoom(14))
                page.flow.y += 6 + zoom(21)
            }
        }
        if duplicate.confirmation != nil {
            page.flow.y += 6
            page.link("notice.separate", "Publish separately", x: 18, middle: page.flow.y + zoom(10.5), size: zoom(14), font: .semibold)
            page.flow.y += zoom(21)
        }
        page.flow.y += 14
        noticed = (zoom, isClosed, page, page.flow.y)
        return (page, page.flow.y)
    }

    private var barTop: CGFloat {
        let top = head + lead.height
        return top + (body.map { $0.height > 0 ? 7 + $0.height : 0 } ?? 0) + 14
    }

    private var composeTop: CGFloat { barTop + zoom.bar(87) + 1 }
    private var commentsTop: CGFloat { composeTop + composeHeight }
    private var isGuest: Bool { if case .guest = Session.shared.state { true } else { false } }

    private var formX: CGFloat { LeadBody.x(zoom) }
    private var formWidth: CGFloat { LeadBody.measure(width, zoom) }

    private var composeHeight: CGFloat {
        if isClosed { return zoom(21) + 29 }
        if isGuest { return zoom(16) * 1.45 * 3 + 20 + 8 + zoom(21) + 29 }
        return (composer?.height(formWidth, zoom) ?? 0) + 29
    }

    private func end(_ i: Int) -> Int { min(ends[i], rows.count) }

    private func gap(_ i: Int) -> CGFloat {
        let depth = rows[i].depth
        if depth == 0 { return i == 0 ? 12 : 20 }
        let previous = rows[i - 1].depth
        return previous < depth ? 8 : previous == depth ? 14 : 22
    }

    private func height(_ i: Int) -> CGFloat { rows[i].height(collapsed: collapsed[i]) + (collapsed[i] ? 0 : replyHeight(i)) }

    private func replyHeight(_ i: Int) -> CGFloat {
        guard let reply, reply.parent == rows[i].id, rows[i].live else { return 0 }
        return 12 + reply.height(rows[i].measure, zoom)
    }

    /// Forms change height as their text grows, so what follows moves along without the page scrolling.
    func formChanged() { needsLayout = true }

    private var replyRow: Int? { reply.flatMap { reply in rows.firstIndex { $0.id == reply.parent } } }

    private func placeForms() {
        guard scrollView.window != nil else { return }
        if let composer {
            let pager = scrollView.superview as? Pager, slid = pager.map { ($0.position - CGFloat($0.index)) * width } ?? 0
            host(composer)
            composer.place(at: CGPoint(x: formX + slid, y: safeArea.top + push + composeTop + 14), width: formWidth, zoom: zoom, isHidden: isClosed || isGuest)
        }
        guard let reply else { return }
        host(reply)
        if let i = replyRow, fold == nil, !collapsed[i], let k = index(of: i) {
            reply.place(at: CGPoint(x: rows[i].contentX, y: safeArea.top + push + tops[k] + gap(i) + rows[i].height(collapsed: false) + 12), width: rows[i].measure, zoom: zoom, isHidden: false)
        } else {
            reply.place(at: .zero, width: 0, zoom: zoom, isHidden: true)
        }
    }

    /// The form being typed in, and where it ends in the scroll view.
    var typing: (field: any FormField, bottom: CGFloat)? {
        if let composer, composer.field.hasFocus { return (composer.field, safeArea.top + push + commentsTop - 15) }
        guard let reply, reply.field.hasFocus else { return nil }
        return (reply.field, reply.field.frame.minY + reply.height(reply.field.frame.width, zoom) - reply.layout(reply.field.frame.width, zoom).field.minY)
    }

    func openReply(to id: Int) {
        if reply?.parent != id {
            reply?.field.removeFromSuperview()
            reply = Composer(root: lead.story.id, parent: id)
        }
        relayout()
        placeForms()
        reply?.field.focus()
    }

    func closeReply() {
        reply?.field.removeFromSuperview()
        reply = nil
        relayout()
    }

    func names() -> [Int: String] {
        Dictionary(rows.compactMap { row in row.live ? row.comment.author.map { (row.id, $0.name) } : nil }, uniquingKeysWith: { $1 })
    }

    func comments(_ ids: Set<Int>) -> [Comment] { (rows + incoming).filter { ids.contains($0.id) }.map(\.comment) }

    func unread(from top: CGFloat, to bottom: CGFloat) -> [Int] {
        visible.indices.compactMap { k in
            let i = visible[k], y = safeArea.top + push + tops[k]
            return rows[i].comment.isUnread && !collapsed[i] && y < bottom && y + gap(i) + height(i) > top ? rows[i].id : nil
        }
    }

    private func layout() -> (visible: [Int], tops: [CGFloat], bottom: CGFloat) {
        var visible: [Int] = [], tops: [CGFloat] = []
        visible.reserveCapacity(rows.count)
        tops.reserveCapacity(rows.count)
        var y = commentsTop, i = 0
        while i < rows.count {
            visible.append(i)
            tops.append(y)
            y += gap(i) + height(i)
            i = collapsed[i] ? end(i) : i + 1
        }
        return (visible, tops, rows.isEmpty ? y : y + 8)
    }

    private func relayout(anchored: Bool = true) {
        let anchor = firstVisible(at: scrollView.contentOffset.y)
        let before = anchor < visible.count ? (visible[anchor], tops[anchor]) : nil, leadBottom = tops.first ?? 0
        (visible, tops, bottom) = layout()
        needsLayout = false
        defer { layoutChanged() }
        guard anchored, let before, scrollView.contentOffset.y > max(0, leadBottom), let k = index(of: before.0) else { return }
        let delta = tops[k] - before.1
        if abs(delta) > 0.01 { scrollView.contentOffset.y += delta }
    }

    private func index(of row: Int) -> Int? {
        var low = 0, high = visible.count
        while low < high {
            let middle = (low + high) / 2
            if visible[middle] < row { low = middle + 1 } else { high = middle }
        }
        return low < visible.count && visible[low] == row ? low : nil
    }

    private func firstVisible(at y: CGFloat) -> Int {
        var low = 0, high = visible.count
        while low < high {
            let middle = (low + high) / 2
            if tops[middle] + gap(visible[middle]) + height(visible[middle]) <= y { low = middle + 1 } else { high = middle }
        }
        return low
    }

    // MARK: Streaming

    /// Rows only appear once their glyphs are in the atlas, so drawing never waits for rasterization.
    private func prepareRows() {
        let deadline = CACurrentMediaTime() + (target == nil || scrollView.isTracking || scrollView.isDecelerating ? 0.0015 : 0.006)
        while let lead = incomingBody, CACurrentMediaTime() < deadline {
            if prepared < lead.ink.texts.count {
                let text = lead.ink.texts[prepared]
                _ = atlas.shapeLine(text: text.string, role: text.role, sizePt: text.size, scale: scale)
                prepared += 1
            } else {
                body = lead
                incomingBody = nil
                prepared = 0
                needsLayout = true
            }
        }
        guard incomingBody == nil else { return }
        while var row = incoming.first, CACurrentMediaTime() < deadline {
            let texts = [row.heading.texts, row.body.texts]
            var k = prepared
            var shaped = false
            for list in texts {
                if k < list.count {
                    let text = list[k]
                    _ = atlas.shapeLine(text: text.string, role: text.role, sizePt: text.size, scale: scale)
                    shaped = true
                    break
                }
                k -= list.count
            }
            if shaped {
                prepared += 1
                continue
            }
            _ = atlas.shapeLine(text: row.score, role: .monoMedium, sizePt: row.zoom.icon(12), scale: scale)
            for badge in row.reactions {
                _ = atlas.shapeLine(text: badge.count, role: .monoMedium, sizePt: row.zoom.icon(12), scale: scale)
                _ = atlas.symbolEntry(name: badge.icon, pointSize: row.zoom.icon(16), scale: scale, keepsColor: true)
            }
            if let name = row.avatar {
                if let portrait = row.portrait {
                    Sprites.keep(name, portrait)
                    Sprites.ready = (name, portrait.image)
                }
                _ = atlas.symbolEntry(name: name, pointSize: row.zoom.icon(30), scale: scale, keepsColor: true)
                Sprites.ready = nil
                row.portrait = nil
            }
            incoming.removeFirst()
            reveal(row)
            prepared = 0
        }
    }

    private func reveal(_ row: CommentLayout) {
        let i = rows.count
        while let last = open.last, rows[last].depth >= row.depth {
            ends[last] = i
            open.removeLast()
        }
        rows.append(row)
        collapsed.append(false)
        ends.append(.max)
        open.append(i)
        needsLayout = true
    }

    // MARK: Frame

    func step(dt: Float, viewportPt: CGSize, safeArea: UIEdgeInsets, now: CFTimeInterval) -> Bool {
        let preparing = !incoming.isEmpty || incomingBody != nil
        self.safeArea = safeArea
        if fold == nil { prepareRows() }
        if needsLayout, fold == nil { relayout() }
        if fold == nil, let i = targetRow { unfold(i) }
        if var f = fold {
            let t = min(1, (now - f.start) / Self.foldDuration)
            let eased = 1 - pow(1 - t, 3)
            f.openness = f.closing ? 1 - eased : eased
            fold = f
            if t >= 1 { finishFold() }
        }
        let springing = spring.step(dt)
        placeForms()
        var total = bottom + (fold.map { $0.height * $0.openness } ?? 0)
        if state == .loading { total = max(total, commentsTop + 160) }
        if let message { total = messageTop + messageHeight(messageLines(message).count) }
        total += push
        clamp(to: safeArea.top + total + safeArea.bottom)
        let height = max(safeArea.top + total + safeArea.bottom, min(scrollView.contentSize.height, scrollView.contentOffset.y + viewportPt.height))
        let size = CGSize(width: viewportPt.width, height: height)
        if scrollView.contentSize != size { scrollView.contentSize = size }
        if target != nil { seek() }
        if let g = glide {
            if scrollView.isTracking {
                glide = nil
            } else {
                let t = min(1, (now - g.start) / Self.glideDuration)
                let eased = t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2
                scrollView.contentOffset.y = g.from + (g.to - g.from) * eased
                if t >= 1 { glide = nil }
            }
        }
        return preparing || springing || fold != nil || glide != nil || (target != nil && state != .failed) || scrollView.isTracking || scrollView.isDecelerating
    }

    private func finishFold() {
        guard let f = fold else { return }
        fold = nil
        if !f.closing { collapsed[f.row] = false }
        relayout(anchored: needsLayout)
    }

    private func toggle(_ i: Int, now: CFTimeInterval = CACurrentMediaTime()) {
        picking = nil
        finishFold()
        if needsLayout { relayout() }
        guard let k = index(of: i) else { return }
        let closing = !collapsed[i]
        collapsed[i] = false
        let expanded = layout()
        collapsed[i] = true
        (visible, tops, bottom) = layout()
        let rowTop = tops[k] + gap(i)
        let region = rowTop + rows[i].headingHeight + CommentLayout.gap
        let start = expanded.visible.firstIndex(of: i)! + 1
        var inside: [(Int, CGFloat)] = []
        let last = end(i)
        for n in start..<expanded.visible.count {
            guard expanded.visible[n] < last else { break }
            inside.append((expanded.visible[n], expanded.tops[n]))
        }
        fold = Fold(row: i, region: region, height: expanded.bottom - bottom, rows: inside, rowTop: rowTop, closing: closing, start: now,
                    openness: closing ? 1 : 0)
        layoutChanged()
    }

    // MARK: Drawing

    func buildScene(ctx: RenderContext, viewportPt: CGSize, safeArea: UIEdgeInsets, scale: Float, isLightMode: Bool, activeTouchPt: CGPoint?, pressedID: String?) {
        draw(ctx, viewportPt, top: safeArea.top - scrollView.contentOffset.y, isLightMode: isLightMode, pressedID: pressedID)
        let offset = scrollView.contentOffset.y, past = Float(min(1, max(0, (offset - head) / 30)))
        Masthead.edge(ctx, safeArea: safeArea, offset: offset, tint: Theme.night + (ctx.clearColor - Theme.night) * past)
    }

    func draw(_ ctx: RenderContext, _ viewportPt: CGSize, top: CGFloat, isLightMode: Bool, pressedID: String?) {
        var pen = Pen(ctx: ctx, theme: isLightMode ? .light : .dark, pressed: pressedID)
        let width = viewportPt.width
        ctx.clearColor = pen.theme.paper
        if ctx.pagePt == nil {
            if top + head + push > -pen.margin { pen.toolbar(width: width, y: top, zoom: zoom, toolbar) }
        }
        let top = top + push
        if ctx.pagePt == nil { drawLead(pen, width, top + head, tab: newest ? 1 : 0) }

        let shift = fold.map { $0.height * $0.openness } ?? 0
        let view = (low: -top - pen.margin, high: viewportPt.height - top + pen.margin)
        var k = firstVisible(at: view.low - shift)
        while k < visible.count {
            let i = visible[k]
            var y = tops[k]
            if let fold, i > fold.row { y += shift }
            if y > view.high { break }
            if y + gap(i) + height(i) + (fold?.row == i ? shift : 0) >= view.low { draw(i, pen, y + top, part: fold?.row == i ? .heading : .all) }
            k += 1
        }
        if let fold, fold.openness > 0.001 {
            pen.alpha = Float(fold.openness)
            pen.clip = CGRect(x: 0, y: fold.region + top, width: width, height: fold.height * fold.openness)
            if fold.region < view.high, fold.region + fold.height > view.low {
                draw(fold.row, pen, fold.rowTop - gap(fold.row) + top, part: .body)
                for (i, y) in fold.rows {
                    if y >= min(view.high, fold.region + fold.height * fold.openness) { break }
                    if y + gap(i) + height(i) > view.low { draw(i, pen, y + top, part: .all) }
                }
            }
            pen.alpha = 1
            pen.clip = nil
        }
        if fold == nil, let id = picking, let i = rows.firstIndex(where: { $0.id == id }), !collapsed[i], let k = index(of: i) {
            let row = rows[i], y = tops[k] + top + gap(i) + row.headingHeight + CommentLayout.gap + row.bodyHeight
            pen.reactionPicker(row, reactionsTop: y, ceiling: safeArea.top + 8, id: String(i), choosing: choosing)
        }
        if fold == nil, let tip, let i = rows.firstIndex(where: { $0.id == tip.id }), !collapsed[i], let k = index(of: i) {
            let row = rows[i]
            pen.reactionTip(row, tip.n, reactionsTop: tops[k] + top + gap(i) + row.headingHeight + CommentLayout.gap + row.bodyHeight)
        }
        if let message {
            let lines = messageLines(message), y = messageTop + top, height = messageHeight(lines.count)
            for (n, line) in lines.enumerated() {
                let w = atlas.measureWidth(text: line, role: .regular, sizePt: zoom(15))
                pen.text(line, x: (width - w) / 2, middle: y + height / 2 + (CGFloat(n) - CGFloat(lines.count - 1) / 2) * zoom(22),
                         .regular, zoom(15), pen.theme.muted)
            }
            if state == .failed { pen.hit("retry", CGRect(x: 0, y: y, width: width, height: height), label: message) }
        }
    }

    var toolbar: Toolbar { Toolbar(community: community, banner: bannerState, showsTabs: false) }
    var chromeHeight: CGFloat { head + push }
    var chromeReach: CGFloat { commentsTop + push }

    func chrome(_ ctx: RenderContext, _ viewportPt: CGSize, top: CGFloat, isLightMode: Bool, pressedID: String?, tab: CGFloat) {
        let pen = Pen(ctx: ctx, theme: isLightMode ? .light : .dark, pressed: pressedID)
        if top + head + push > -pen.margin { pen.toolbar(width: viewportPt.width, y: top, zoom: zoom, toolbar) }
        drawLead(pen, viewportPt.width, top + head + push, tab: tab)
    }

    func lacks(_ id: Int) -> Bool { state == .done && !rows.contains { $0.id == id } && !incoming.contains { $0.id == id } }

    private func drawLead(_ pen: Pen, _ width: CGFloat, _ top: CGFloat, tab: CGFloat) {
        guard commentsTop + top > -pen.margin else { return }
        let theme = pen.theme, y = top, row = lead
        if let notice {
            let rect = CGRect(x: 0, y: y - notice.height, width: width, height: notice.height)
            pen.fill(rect, theme.tint)
            pen.fill(CGRect(x: 0, y: rect.minY, width: 4, height: rect.height), theme.voted)
            notice.layout.draw(pen, y: rect.minY)
        }
        let zoom = row.zoom, left = row.left
        pen.votes(row.score, row.story.ballot, zoom, x: row.votes, top: y + zoom.icon(32), step: 24, id: "lead")
        let actions = y + (row.footer ?? 20 + zoom(zoom.isWide ? 20 : 17) * 1.35 / 2), side: CGFloat = zoom.isWide ? 18 : 0
        pen.bookmark(row.story.isSaved, zoom.icon(19), at: CGPoint(x: row.footer == nil ? width - zoom.icon(58 + side) : left + zoom.icon(9), y: actions), width: zoom.icon(34), height: zoom.icon(40), id: "lead")
        pen.share(zoom.icon(19), at: CGPoint(x: row.footer == nil ? width - zoom.icon(24 + side) : left + zoom.icon(43), y: actions), width: zoom.icon(34), height: zoom.icon(40), id: "lead")
        if let badge = row.moderator { pen.fill(badge.offsetBy(dx: 0, dy: y), theme.active) }
        for text in row.texts { pen.text(text.string, x: text.x, baseline: y + text.baseline, text.role, text.size, theme.color(text.tone)) }
        if let avatar = row.avatar { pen.image(avatar, zoom.icon(30), at: CGPoint(x: row.avatarCenter.x, y: y + row.avatarCenter.y)) }
        if let author = row.author {
            links["author.lead"] = Site.profile(row.story.author.name)
            pen.hit("author.lead", author.offsetBy(dx: 0, dy: y), role: .link, label: row.story.author.name, z: 1)
        }
        if let tag = row.tag, let community = row.story.community {
            links["tag.lead"] = Site.community(community)
            pen.hit("tag.lead", tag.offsetBy(dx: 0, dy: y), role: .link, label: "/" + community, z: 1)
        }
        pen.changes("lead", edit: row.edit, anonymize: row.anonymize, delete: row.delete, report: row.report, isStory: true, canReport: row.story.report != .sent, dy: y)
        let titles = row.texts.filter { $0.role == .semibold }
        if let url = row.story.url.flatMap(URL.init(string:)), let last = titles.last {
            let rect = CGRect(x: left, y: y + 10, width: width - left - (zoom.isStacked ? 14 : zoom.icon(zoom.isWide ? 114 : 80)), height: last.baseline + zoom(8) - 10)
            pen.hit("story", rect, role: .link, label: row.label)
            links["story"] = url
        } else {
            pen.hit("story", CGRect(x: left, y: y + 10, width: width - left - (zoom.isStacked ? 14 : zoom.icon(zoom.isWide ? 114 : 80)), height: (titles.last?.baseline ?? 20) + zoom(8) - 10),
                    role: .heading, label: row.label, isInteractive: false)
        }

        var bar = y + row.height + 14
        if let body, body.height > 0 {
            let dy = y + row.height + 7
            pen.ink(body.ink, dy: dy, shifts: shifts("body.lead", body.ink))
            pen.hit("body.lead", CGRect(x: formX, y: dy, width: formWidth, height: body.height), role: .staticText, label: body.ink.plain, isInteractive: false)
            register(body.ink, prefix: "lead", dy: dy, pen)
            bar += 7 + body.height
        }
        pen.hit("post", CGRect(x: 0, y: y, width: width, height: bar - y), z: -1, isInteractive: false)
        pen.fill(CGRect(x: 0, y: bar, width: width, height: zoom.bar(87)), theme.tint)
        pen.fill(CGRect(x: 0, y: bar + zoom.bar(87), width: width, height: 1), theme.line)
        let heading = "\(count) \(count == 1 ? "comment" : "comments")"
        var x = formX, labels: [(title: String, x: CGFloat, middle: CGFloat)] = [], lines: [CGRect] = []
        let size = zoom.bar(13)
        for (n, title) in ["Thread", "Newest"].enumerated() {
            let bold = atlas.measureWidth(text: title, role: .bold, sizePt: size), w = max(bold, atlas.measureWidth(text: title, role: .regular, sizePt: size))
            labels.append((title, x, bar + zoom.bar(61)))
            lines.append(CGRect(x: x, y: bar + zoom.bar(69), width: bold, height: 1.5))
            pen.hit("sort.\(n)", CGRect(x: x - 6, y: bar + zoom.bar(44), width: w + 12, height: zoom.bar(34)), role: .tab, label: title, z: 1, radius: 4,
                    isSelected: newest == (n == 1))
            x += w + 12
        }
        pen.tabs(labels, .bold, size, current: newest ? 1 : 0, selected: tab)
        if let line = Pen.slide(lines, to: tab) { pen.fill(line, theme.ink) }
        let follow = isGuest ? nil : isSubscribed.map { $0 ? "Unsubscribe" : "Subscribe" }, w = follow.map { atlas.measureWidth(text: $0, role: .semibold, sizePt: size) }
        let feed = zoom.icon(16) + 5 + atlas.measureWidth(text: "RSS", role: .monoMedium, sizePt: size), edge = width - zoom.edge
        let wide = atlas.measureWidth(text: heading, role: .bold, sizePt: zoom.bar(22)), room = edge - formX - 14 - (w.map { $0 + 14 } ?? 0)
        // Large text leaves no room for the feed beside the count.
        let fits = wide + feed <= room, middle = bar + zoom.bar(fits ? 28 : 61)
        pen.text(heading, x: formX, middle: bar + zoom.bar(28), .bold, zoom.bar(22) * min(1, room / wide), theme.ink)
        if let label = follow, let w {
            let x = edge - w - (fits ? feed + 14 : 0)
            pen.text(label, x: x, middle: bar + zoom.bar(28), .semibold, size, theme.active, opacity: isFollowing ? 0.65 : 1)
            pen.hit("follow", CGRect(x: x - 7, y: bar + zoom.bar(8), width: w + 14, height: zoom.bar(38)), label: label,
                    value: isSubscribed == true ? "Stop receiving replies to this post" : "Receive new top-level comments in your inbox", z: 1, radius: 4)
        }
        let start = edge - feed
        pen.image("rss", zoom.icon(16), at: CGPoint(x: start + zoom.icon(8), y: middle))
        pen.text("RSS", x: start + zoom.icon(16) + 5, middle: middle, .monoMedium, size, theme.active)
        links["rss"] = Site.item(lead.story.id).appending(path: "rss")
        pen.hit("rss", CGRect(x: start - 7, y: middle - zoom.bar(19), width: feed + 14, height: zoom.bar(38)), role: .link, label: "RSS", z: 1, radius: 4)
        drawForm(pen, width, bar + zoom.bar(87) + 1)
    }

    private func drawForm(_ pen: Pen, _ width: CGFloat, _ y: CGFloat) {
        let theme = pen.theme, height = composeHeight
        pen.fill(CGRect(x: 0, y: y + height - 1, width: width, height: 1), theme.line)
        if isClosed {
            pen.text("This discussion is closed.", x: formX, middle: y + 14 + zoom(10.5), .regular, zoom(14), theme.ink)
            pen.hit("closed", CGRect(x: 0, y: y, width: width, height: height), role: .staticText, label: "This discussion is closed.", isInteractive: false)
        } else if isGuest {
            let box = CGRect(x: formX, y: y + 14, width: formWidth, height: zoom(16) * 1.45 * 3 + 20)
            pen.fill(box, theme.border)
            pen.fill(box.insetBy(dx: 1, dy: 1), theme.tint)
            pen.text("Log in to comment", x: formX + 12, middle: box.minY + 10 + zoom(16) * 0.725, .regular, zoom(16), theme.muted)
            pen.text("Log in to comment", x: formX, middle: box.maxY + 8 + zoom(10.5), .regular, zoom(14), theme.active)
            pen.hit("login", CGRect(x: 0, y: y, width: width, height: height), label: "Log in to comment")
        } else {
            composer?.draw(pen, x: formX, y: y + 14, width: formWidth, zoom: zoom)
        }
    }

    private var links: [String: URL] = [:]
    private var shifts: [String: [Int: CGFloat]] = [:]

    func scrollCode(_ block: CodeBlock, to offset: CGFloat) { shifts[block.id, default: [:]][block.index] = offset }

    private func shifts(_ id: String, _ ink: Ink) -> [CGFloat] { ink.codes.indices.map { shifts[id]?[$0] ?? 0 } }

    private func register(_ ink: Ink, prefix: String, dy: CGFloat, _ pen: Pen) {
        for link in ink.links where link.rect.maxY + dy > -pen.margin && link.rect.minY + dy < pen.ctx.viewportPt.height + pen.margin {
            let id = "\(prefix).\(link.id)"
            links[id] = link.url
            pen.hit(id, link.rect.offsetBy(dx: 0, dy: dy), role: .link, label: link.label, z: 2, radius: 4)
        }
    }

    private enum Part { case all, heading, body }

    private func draw(_ i: Int, _ pen: Pen, _ blockTop: CGFloat, part: Part) {
        let row = rows[i], zoom = row.zoom, theme = pen.theme, top = blockTop + gap(i)
        let isCollapsed = collapsed[i] && fold?.row != i || (fold?.row == i && fold!.openness < 0.5)
        let width = self.width
        if row.id == current {
            let from = part == .body ? row.headingHeight + 4 : -4, isOpen = part != .heading && (!collapsed[i] || fold?.row == i)
            pen.fill(CGRect(x: row.rowX - 4, y: top + from, width: row.right - row.rowX + 8, height: (isOpen ? row.height(collapsed: false) : row.headingHeight) + 4 - from), theme.selected)
        }
        if part != .body {
            if row.depth == 0, i > 0 {
                pen.fill(CGRect(x: 0, y: blockTop + 7, width: width, height: 1), theme.line)
            } else if row.depth > 0, rows[i - 1].depth > row.depth {
                pen.fill(CGRect(x: row.rowX, y: blockTop + 7, width: row.right - row.rowX, height: 1), theme.line)
            }
            if row.depth > 0, rows[i - 1].depth < row.depth {
                pen.fill(CGRect(x: row.rowX - 3, y: top - 4, width: 2, height: 13), theme.border)
                pen.fill(CGRect(x: row.rowX - 3, y: top + 7, width: 8, height: 2), theme.border)
            }
            pen.commentHead(row, top: top, collapsed: isCollapsed, id: String(i))
            let label = collapsed[i] ? "[+ \(end(i) - i)]" : "[−]"
            let w = atlas.measureWidth(text: label, role: .mono, sizePt: zoom.icon(14))
            let edge = row.right - zoom.icon(19) + atlas.measureWidth(text: "[−]", role: .mono, sizePt: zoom.icon(14)) / 2
            pen.text(label, x: edge - w, middle: top + row.avatarCenter.y, .mono, zoom.icon(14), theme.active)

            pen.hit("fold.\(i)", CGRect(x: row.rowX, y: top - 4, width: width - row.rowX, height: row.headingHeight + 8), label: row.label,
                    value: (row.id == current ? "linked comment, " : "") + (collapsed[i] ? "collapsed, \(end(i) - i) comments" : "expanded"), highlights: false)
            if let parent = row.parent {
                pen.hit("parent.\(i)", parent.rect.offsetBy(dx: 0, dy: top), role: .link, label: "Go to parent comment", z: 1)
            }
            pen.changes(String(i), edit: row.edit, anonymize: row.anonymize, delete: row.delete, isStory: false, dy: top)
            if let author = row.author, let name = row.comment.author?.name {
                links["author.\(i)"] = Site.profile(name)
                pen.hit("author.\(i)", author.offsetBy(dx: 0, dy: top), role: .link, label: name, z: 1)
            }
        }
        guard part != .heading, !collapsed[i] || fold?.row == i else { return }
        let bodyTop = top + row.headingHeight + CommentLayout.gap
        pen.ink(row.body, dy: bodyTop, shifts: shifts("body.\(i)", row.body))
        pen.hit("comment.\(i)", CGRect(x: row.rowX, y: bodyTop, width: width - row.rowX, height: row.height(collapsed: false) - row.headingHeight - CommentLayout.gap),
                z: -1, isInteractive: false)
        pen.hit("body.\(i)", CGRect(x: row.contentX, y: bodyTop, width: row.right - row.contentX, height: row.bodyHeight),
                role: .staticText, label: row.body.plain, isInteractive: false)
        register(row.body, prefix: "c\(i)", dy: bodyTop, pen)
        if let reply, reply.parent == row.id { reply.draw(pen, x: row.contentX, y: top + row.height(collapsed: false) + 12, width: row.measure, zoom: zoom) }
        guard row.live else { return }
        let reactionsTop = bodyTop + row.bodyHeight
        pen.commentFooter(row, top: reactionsTop, share: true, picking: picking == row.id, id: String(i))
        if !row.reactions.isEmpty {
            pen.hit("reactions.\(i)", CGRect(x: row.contentX, y: reactionsTop, width: row.right - row.contentX, height: row.reactionsHeight),
                    role: .staticText, label: row.reactionsLabel, isInteractive: false)
        }
    }

    private func save(_ id: String, _ isSaved: Bool) -> Menu.Item { .tap("save." + id, title: isSaved ? "Remove Bookmark" : "Save", symbol: isSaved ? "bookmark.slash" : "bookmark") }

    func menu(for id: String) -> Menu? {
        if ["post", "story", "body.lead"].contains(id) {
            let link = CanvasViewController.item(lead.story.id)
            var items: [Menu.Item] = links["story"] == nil ? [] : [.tap("story", title: "Open Link", symbol: "safari")]
            if let body, body.height > 0 { items.append(.copyText(body.ink.plain.trimmingCharacters(in: .newlines))) }
            items.append(save("lead", lead.story.isSaved))
            items += Menu.changes("lead", lead.story.canEdit, lead.story.canAnonymize, lead.story.canDelete, lead.story.report)
            return Menu(items: items + [.copyLink(link), .share(link)], regions: ["post"])
        }
        if let url = links[id] { return Menu(items: [.opener(id, url), .copyLink(url), .share(url)]) }
        let parts = id.split(separator: ".")
        guard let i = parts.last.flatMap({ Int($0) }), i < rows.count, ["fold", "parent", "comment", "body", "reactions"].contains(parts[0]) else { return nil }
        var items: [Menu.Item] = rows[i].live ? [.copyText(rows[i].body.plain.trimmingCharacters(in: .newlines))] : []
        items.append(.tap("fold.\(i)", title: collapsed[i] ? "Expand" : "Collapse", symbol: collapsed[i] ? "chevron.down" : "chevron.up"))
        if rows[i].parent != nil { items.append(.tap("parent.\(i)", title: "Go to Parent", symbol: "arrow.turn.left.up")) }
        if rows[i].live {
            if rows[i].comment.canReply { items.append(.tap("reply.\(i)", title: "Reply", symbol: "arrowshape.turn.up.left")) }
            items.append(save(String(i), rows[i].comment.isSaved))
            items += Menu.changes(String(i), rows[i].comment.canEdit, rows[i].comment.canAnonymize, rows[i].comment.canDelete, rows[i].comment.report)
        }
        let link = Site.comment(rows[i].id, story: lead.story.id)
        items += [.copyLink(link), .share(link)]
        return Menu(items: items, regions: ["fold.\(i)", "comment.\(i)"])
    }

    func selectable(_ id: String) -> Selectable? {
        guard fold == nil, id.hasPrefix("body.") else { return nil }
        let width = width
        if id == "body.lead" {
            guard let body, body.height > 0 else { return nil }
            return Selectable(frame: CGRect(x: 0, y: safeArea.top + push + head + lead.height + 7, width: width, height: body.height), ink: body.ink, shifts: shifts(id, body.ink),
                              text: { ThreadLayout.text(body.markdown, story: true, x: LeadBody.x(body.zoom), width: LeadBody.measure(width, body.zoom), zoom: body.zoom) })
        }
        guard let i = Int(id.dropFirst(5)), i < rows.count, rows[i].live, !collapsed[i], let k = index(of: i) else { return nil }
        let row = rows[i], y = safeArea.top + push + tops[k] + gap(i) + row.headingHeight + CommentLayout.gap
        return Selectable(frame: CGRect(x: 0, y: y, width: width, height: row.bodyHeight), ink: row.body, shifts: shifts(id, row.body),
                          text: { ThreadLayout.text(row.comment.markdown, story: false, x: row.contentX, width: row.measure, zoom: row.zoom) })
    }

    // MARK: Input

    func handleTap(id: String, pointPt: CGPoint) {
        let parts = id.split(separator: ".")
        if let field = typing?.field, !["composer", "reply"].contains(parts.first) {
            field.unfocus()
            if ["fold", "comment", "body", "post", "reactions"].contains(parts.first) { return }
        }
        switch parts.first {
        case "info":
            spring.target = spring.target == 0 ? 1 : 0
            return
        case "subscribe": return subscribe()
        case "follow": return isSubscribed.map { follow(!$0) } ?? ()
        case "composer", "reply":
            guard let form = parts.first == "reply" ? reply : composer else { break }
            switch parts.last {
            case "named": return post(form, false)
            case "anonymous": return post(form, true)
            case "help": return form.toggleHelp()
            case "cancel": return closeReply()
            case "policy": return perform(.open(Site.privacy("comments")))
            case "area":
                typing?.field.unfocus()
                return
            default: break
            }
        case "community": return community.map { perform(.open(Site.community($0.name))) } ?? ()
        case "founder":
            if let n = parts.last.flatMap({ Int($0) }), let banner, n < banner.founders.count { perform(.open(Site.profile(banner.founders[n].founder.name))) }
            return
        default: break
        }
        let shown = tip?.id ?? picking
        if !["react", "pick", "picker"].contains(parts.first) { picking = nil }
        tip = nil
        if let shown, ["fold", "comment", "body", "reactions"].contains(parts.first), let i = parts.last.flatMap({ Int($0) }), i < rows.count, rows[i].id == shown { return }
        switch parts.first {
        case "badge":
            guard parts.count == 3, let i = Int(parts[1]), i < rows.count, let n = Int(parts[2]) else { return }
            tip = (rows[i].id, n)
        case "up", "down":
            let up = parts[0] == "up"
            if parts.last == "lead" { return vote(lead.story.id, .arrow(up: up, lead.story.ballot), {}) }
            guard let i = parts.last.flatMap({ Int($0) }), i < rows.count else { return }
            vote(rows[i].id, .arrow(up: up, rows[i].comment.ballot), {})
        case "save":
            if parts.last == "lead" { return vote(lead.story.id, .save, {}) }
            guard let i = parts.last.flatMap({ Int($0) }), i < rows.count else { return }
            vote(rows[i].id, .save, {})
        case "share":
            if parts.last == "lead" { return share(Site.item(lead.story.id), id) }
            guard let i = parts.last.flatMap({ Int($0) }), i < rows.count else { return }
            share(Site.comment(rows[i].id, story: lead.story.id), id)
        case "reply":
            guard let i = parts.last.flatMap({ Int($0) }), i < rows.count else { return }
            isGuest ? logIn() : openReply(to: rows[i].id)
        case "edit", "delete", "anonymize", "report":
            let story = lead.story
            var reported = story.report
            var post = Post(id: story.id, story: story.id, title: story.title, community: story.community ?? "")
            if parts.last != "lead" {
                guard let i = parts.last.flatMap({ Int($0) }), i < rows.count else { return }
                post = Post(id: rows[i].id, story: story.id)
                reported = rows[i].comment.report
            }
            switch parts[0] {
            case "edit": edit(post)
            case "delete": delete(post)
            case "anonymize": anonymize(post)
            default: if case .open(let version) = reported { report(post, version) }
            }
        case "notice":
            guard let duplicate else { return }
            parts.last == "separate" ? separate(duplicate) : scrollView.setContentOffset(CGPoint(x: 0, y: min(barTop + push, max(0, scrollView.contentSize.height - scrollView.bounds.height))), animated: true)
        case "react":
            guard let i = parts.last.flatMap({ Int($0) }), i < rows.count else { return }
            picking = picking == rows[i].id ? nil : rows[i].id
            if picking != nil { Haptics.pick(scrollView) }
        case "pick":
            guard parts.count == 3, let i = Int(parts[1]), i < rows.count, let kind = ReactionKind(rawValue: String(parts[2])) else { return }
            guard choosing == nil else { return }
            choosing = kind
            let id = rows[i].id
            vote(id, .react(kind)) { [weak self] in if self?.picking == id { self?.picking = nil } }
        case "picker": break
        case "retry":
            reload()
            isRetrying = true
        case "login": logIn()
        case "account": showAccount()
        case "sort": if (parts.last == "1") != newest { sort(!newest, nil) }
        case "fold", "comment", "body", "reactions":
            if let i = parts.last.flatMap({ Int($0) }), i < rows.count {
                toggle(i)
                if fold?.closing == true { revealHeading(i) }
            }
        case "parent":
            guard let i = parts.last.flatMap({ Int($0) }), i < rows.count, let id = rows[i].parent?.id else { return }
            if newest { sort(false, id) } else if let parent = rows.firstIndex(where: { $0.id == id }) { scroll(to: parent) }
        default:
            if let url = links[id] { perform(.open(url)) }
        }
    }

    private func revealHeading(_ i: Int) {
        guard let k = index(of: i) else { return }
        let heading = tops[k] + gap(i) + push
        if scrollView.contentOffset.y > heading { scrollView.setContentOffset(CGPoint(x: 0, y: max(0, heading - 12)), animated: true) }
    }

    // MARK: Votes

    /// The story or comment a vote changed, with what a fresh layout of it needs.
    func revised(_ id: Int, _ result: VoteResult) -> (story: Story?, comment: Comment?, names: [Int: String]) {
        if id == lead.story.id {
            var story = lead.story
            story.apply(result)
            return (story, nil, [:])
        }
        guard var comment = (rows.first { $0.id == id } ?? incoming.first { $0.id == id })?.comment else { return (nil, nil, [:]) }
        comment.apply(result)
        let names = Dictionary(rows.compactMap { row in row.live ? row.comment.author.map { (row.id, $0.name) } : nil }, uniquingKeysWith: { $1 })
        return (nil, comment, names)
    }

    func replace(lead row: StoryRow) {
        guard row.id == lead.id else { return }
        Sprites.keep(row.avatar, row.portrait)
        if row.height != lead.height { needsLayout = true }
        lead = row
    }

    func jump(to id: Int?) {
        current = id
        target = id
        guard id == nil else { return }
        glide = nil
        scrollView.setContentOffset(.zero, animated: true)
    }

    /// Waits for the whole thread before moving to a linked comment.
    private func seek() {
        guard !scrollView.isTracking else { return target = nil }
        guard scrollView.window != nil, fold == nil, state != .loading, incoming.isEmpty, incomingBody == nil else { return }
        guard let row = targetRow else {
            if state == .done { target = nil }
            return
        }
        target = nil
        scroll(to: row)
    }

    private var targetRow: Int? { target.flatMap { id in rows.firstIndex { $0.id == id } } }

    private func unfold(_ i: Int) {
        let hidden = (0..<i).filter { collapsed[$0] && end($0) > i }
        guard !hidden.isEmpty else { return }
        for n in hidden { collapsed[n] = false }
        relayout(anchored: false)
    }

    private func scroll(to i: Int) {
        target = nil
        finishFold()
        if needsLayout { relayout() }
        unfold(i)
        guard let k = index(of: i) else { return }
        let top = tops[k] + gap(i) + push, height = self.height(i), room = scrollView.bounds.height - safeArea.top - safeArea.bottom
        let target = height > room - 24 ? top - 12 : top + height / 2 - room / 2
        let limit = max(0, max(scrollView.contentSize.height, safeArea.top + bottom + safeArea.bottom) - scrollView.bounds.height)
        let to = min(limit, max(0, target)), from = min(max(scrollView.contentOffset.y, to - room), to + room)
        scrollView.setContentOffset(CGPoint(x: 0, y: from), animated: false)
        glide = abs(to - from) < 1 ? nil : (from, to, CACurrentMediaTime())
    }
}
