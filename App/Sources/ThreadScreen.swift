import MZCore
import UIKit
import ZeroKitCore
import ZeroKitIOS

final class ThreadScreen: ZeroKitIOSPageController {
    enum Action {
        case back
        case open(URL)
    }

    var perform: (Action) -> Void = { _ in }
    var retry: () -> Void = {}
    private let scrollView: UIScrollView
    private let atlas: GlyphAtlas
    private let scale: Float
    private let lead: StoryRow
    private var body: (ink: Ink, height: CGFloat)?
    private var incomingBody: (ink: Ink, height: CGFloat)?
    private var count: Int
    private var state = State.loading

    private enum State { case loading, done, failed }

    private var rows: [CommentLayout] = []
    private var collapsed: [Bool] = []
    private var ends: [Int] = []
    private var open: [Int] = []
    private var lastRoot = 0
    private var incoming: ArraySlice<CommentLayout> = []
    private var prepared = 0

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
    private static let messageHeight: CGFloat = 136
    private static let foldDuration: CFTimeInterval = 0.24

    init(story: Story, atlas: GlyphAtlas, scale: CGFloat, width: CGFloat, scrollView: UIScrollView) {
        self.scrollView = scrollView
        self.atlas = atlas
        self.scale = Float(scale)
        lead = StoryRow(story, width: width, scale: scale, now: Int(Date().timeIntervalSince1970), lead: true)
        count = story.commentCount
        if let name = lead.avatar, let portrait = lead.portrait, Sprites.avatars[name] == nil { Sprites.avatars[name] = portrait.source }
    }

    func receive(_ batch: ThreadBatch) {
        switch batch {
        case .body(let ink, let height, let count):
            incomingBody = (ink, height)
            prepared = 0
            self.count = count
        case .comments(let list): incoming += list
        case .done: state = .done
        case .failed: state = .failed
        }
    }

    func reload() {
        state = .loading
        rows = []; collapsed = []; ends = []; open = []; incoming = []; incomingBody = nil; links = [:]
        visible = []; tops = []; bottom = 0
        prepared = 0; lastRoot = 0; fold = nil; needsLayout = true
        retry()
    }

    // MARK: Geometry

    private var barTop: CGFloat {
        let top = HomeScreen.headerHeight + lead.height
        return top + (body.map { $0.height > 0 ? 7 + $0.height : 0 } ?? 0) + 14
    }

    private var commentsTop: CGFloat { barTop + 88 }

    private func end(_ i: Int) -> Int { min(ends[i], rows.count) }

    private func gap(_ i: Int) -> CGFloat {
        let depth = rows[i].depth
        if depth == 0 { return i == 0 ? 12 : 20 }
        let previous = rows[i - 1].depth
        return previous < depth ? 8 : previous == depth ? 14 : 22
    }

    private func height(_ i: Int) -> CGFloat { rows[i].height(next: i < lastRoot, collapsed: collapsed[i]) }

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
        let before = anchor < visible.count ? (visible[anchor], tops[anchor]) : nil
        (visible, tops, bottom) = layout()
        needsLayout = false
        guard anchored, let before, scrollView.contentOffset.y > 0, let k = index(of: before.0) else { return }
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
        let deadline = CACurrentMediaTime() + 0.0015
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
            let texts = [row.heading[0].texts, row.heading[1].texts, row.body.texts]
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
            _ = atlas.shapeLine(text: row.score, role: .monoMedium, sizePt: 12, scale: scale)
            if let name = row.avatar {
                if let portrait = row.portrait {
                    if Sprites.avatars[name] == nil { Sprites.avatars[name] = portrait.source }
                    Sprites.ready = (name, portrait.image)
                }
                _ = atlas.symbolEntry(name: name, pointSize: 30, scale: scale, keepsColor: true)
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
        if row.depth == 0 { lastRoot = i }
        needsLayout = true
    }

    // MARK: Frame

    func step(dt: Float, viewportPt: CGSize, safeArea: UIEdgeInsets, now: CFTimeInterval) -> Bool {
        let preparing = !incoming.isEmpty || incomingBody != nil
        if fold == nil { prepareRows() }
        if needsLayout, fold == nil { relayout() }
        if var f = fold {
            let t = min(1, (now - f.start) / Self.foldDuration)
            let eased = 1 - pow(1 - t, 3)
            f.openness = f.closing ? 1 - eased : eased
            fold = f
            if t >= 1 { finishFold() }
        }
        var total = bottom + (fold.map { $0.height * $0.openness } ?? 0)
        if state != .done || rows.isEmpty { total = max(total, commentsTop + 160) }
        if state == .failed, !rows.isEmpty { total += Self.messageHeight }
        let height = max(safeArea.top + total + safeArea.bottom, min(scrollView.contentSize.height, scrollView.contentOffset.y + viewportPt.height))
        let size = CGSize(width: viewportPt.width, height: height)
        if scrollView.contentSize != size { scrollView.contentSize = size }
        return preparing || fold != nil || scrollView.isTracking || scrollView.isDecelerating
    }

    private func finishFold() {
        guard let f = fold else { return }
        fold = nil
        if !f.closing { collapsed[f.row] = false }
        relayout(anchored: needsLayout)
    }

    private func toggle(_ i: Int, now: CFTimeInterval = CACurrentMediaTime()) {
        finishFold()
        if needsLayout { relayout() }
        guard let k = index(of: i) else { return }
        let closing = !collapsed[i]
        collapsed[i] = false
        let expanded = layout()
        collapsed[i] = true
        (visible, tops, bottom) = layout()
        let rowTop = tops[k] + gap(i)
        let region = rowTop + rows[i].headingHeight[i < lastRoot ? 1 : 0] + CommentLayout.gap
        let start = expanded.visible.firstIndex(of: i)! + 1
        var inside: [(Int, CGFloat)] = []
        let last = end(i)
        for n in start..<expanded.visible.count {
            guard expanded.visible[n] < last else { break }
            inside.append((expanded.visible[n], expanded.tops[n]))
        }
        fold = Fold(row: i, region: region, height: expanded.bottom - bottom, rows: inside, rowTop: rowTop, closing: closing, start: now,
                    openness: closing ? 1 : 0)
    }

    // MARK: Drawing

    func buildScene(ctx: RenderContext, viewportPt: CGSize, safeArea: UIEdgeInsets, scale: Float, isLightMode: Bool, activeTouchPt: CGPoint?, pressedID: String?) {
        var pen = Pen(ctx: ctx, theme: isLightMode ? .light : .dark)
        let width = viewportPt.width, top = safeArea.top - scrollView.contentOffset.y
        ctx.clearColor = pen.theme.paper
        if top > 0 { pen.fill(CGRect(x: 0, y: 0, width: width, height: top), Theme.sky) }
        if top + HomeScreen.headerHeight > 0 {
            pen.header(width: width, y: top, isLight: isLightMode, masthead: HomeScreen.masthead, selected: nil)
            ctx.registerHit(HitRegion(id: "back", rectPt: CGRect(x: 0, y: top + 74, width: 54, height: 39), label: "Back"))
        }
        drawLead(pen, width, top)

        let shift = fold.map { $0.height * $0.openness } ?? 0
        let view = (low: -top, high: viewportPt.height - top)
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
        if state == .failed || (state == .done && rows.isEmpty && incoming.isEmpty) {
            let message = state == .failed ? "Could not load the comments. Tap to try again." : "No comments yet."
            let w = atlas.measureWidth(text: message, role: .regular, sizePt: 15)
            let messageTop = (rows.isEmpty ? commentsTop : bottom + shift) + top
            pen.text(message, x: max(14, (width - w) / 2), middle: messageTop + Self.messageHeight / 2, .regular, 15, pen.theme.muted)
            if state == .failed { ctx.registerHit(HitRegion(id: "retry", rectPt: CGRect(x: 0, y: messageTop, width: width, height: Self.messageHeight), label: message)) }
        }
        pen.fill(CGRect(x: 0, y: 0, width: width, height: safeArea.top), Theme.sky, layer: .overlay)
    }

    private func color(_ tone: StoryRow.Tone, _ theme: Theme) -> Color {
        switch tone {
        case .ink: theme.ink
        case .muted: theme.muted
        case .active: theme.active
        case .paper: theme.paper
        }
    }

    private func draw(_ ink: Ink, _ pen: Pen, dy: CGFloat) {
        let theme = pen.theme, high = pen.ctx.viewportPt.height
        for box in ink.boxes where box.rect.maxY + dy > 0 && box.rect.minY + dy < high {
            let fill = switch box.fill {
            case .tint: theme.tint
            case .border: theme.border
            case .active: theme.active
            }
            let rect = box.rect.offsetBy(dx: 0, dy: dy)
            if box.round {
                pen.ctx.addRect(rect, radiusPt: Float(rect.width / 2), fill: .zero, border: fill, borderWidthPt: 1, opacity: pen.alpha, clipPt: pen.clip)
            } else {
                pen.fill(rect, fill)
            }
        }
        for text in ink.texts where text.baseline + dy > -40 && text.baseline + dy < high + 40 {
            pen.text(text.string, x: text.x, baseline: dy + text.baseline, text.role, text.size, color(text.tone, theme))
        }
    }

    private func drawLead(_ pen: Pen, _ width: CGFloat, _ top: CGFloat) {
        guard commentsTop + top > 0 else { return }
        let theme = pen.theme, y = HomeScreen.headerHeight + top, row = lead
        pen.icon(.up, 18, at: CGPoint(x: 21, y: y + 32), theme.muted)
        pen.centered(row.score, x: 21, middle: y + 56, theme.muted)
        pen.icon(.down, 18, at: CGPoint(x: 21, y: y + 80), theme.muted)
        let first = y + 20 + 17 * 1.35 / 2
        pen.icon(.save, 19, at: CGPoint(x: width - 58, y: first), theme.muted, opacity: 0.78)
        pen.icon(.share, 19, at: CGPoint(x: width - 24, y: first), theme.muted, opacity: 0.78)
        if let badge = row.moderator { pen.fill(badge.offsetBy(dx: 0, dy: y), theme.active) }
        for text in row.texts { pen.text(text.string, x: text.x, baseline: y + text.baseline, text.role, text.size, color(text.tone, theme)) }
        if let avatar = row.avatar { pen.image(avatar, 30, at: CGPoint(x: row.avatarCenter.x, y: y + row.avatarCenter.y)) }
        let titles = row.texts.filter { $0.role == .semibold }
        if let url = row.story.url.flatMap(URL.init(string:)), let last = titles.last {
            let rect = CGRect(x: StoryRow.left, y: y + 10, width: width - 123 - StoryRow.left + 43, height: last.baseline + 8)
            pen.ctx.registerHit(HitRegion(id: "story", rectPt: rect, role: .link, label: row.story.title, value: url.absoluteString))
            links["story"] = url
        } else {
            pen.ctx.registerHit(HitRegion(id: "story", rectPt: CGRect(x: StoryRow.left, y: y + 10, width: width - 80, height: (titles.last?.baseline ?? 20) + 8),
                                          role: .heading, label: row.story.title, isInteractive: false))
        }

        var bar = y + row.height + 14
        if let body, body.height > 0 {
            let dy = y + row.height + 7
            draw(body.ink, pen, dy: dy)
            register(body.ink, prefix: "lead", dy: dy, pen)
            bar += 7 + body.height
        }
        pen.fill(CGRect(x: 0, y: bar, width: width, height: 87), theme.tint)
        pen.fill(CGRect(x: 0, y: bar + 87, width: width, height: 1), theme.line)
        pen.text("\(count) \(count == 1 ? "comment" : "comments")", x: 14, middle: bar + 28, .bold, 22, theme.ink)
        let thread = atlas.measureWidth(text: "Thread", role: .bold, sizePt: 13)
        pen.text("Thread", x: 14, middle: bar + 61, .bold, 13, theme.ink)
        pen.fill(CGRect(x: 14, y: bar + 69, width: thread, height: 1.5), theme.ink)
        pen.text("Newest", x: 26 + thread, middle: bar + 61, .regular, 13, theme.active)
    }

    private var links: [String: URL] = [:]

    private func register(_ ink: Ink, prefix: String, dy: CGFloat, _ pen: Pen) {
        for (n, link) in ink.links.enumerated() where link.rect.maxY + dy > 0 && link.rect.minY + dy < pen.ctx.viewportPt.height {
            let id = "\(prefix).\(n)"
            links[id] = link.url
            pen.ctx.registerHit(HitRegion(id: id, rectPt: link.rect.offsetBy(dx: 0, dy: dy), clipRectPt: pen.clip, zOrder: 2, role: .link,
                                          label: link.url.absoluteString, isEnabled: pen.alpha > 0.5))
        }
    }

    private enum Part { case all, heading, body }

    private func draw(_ i: Int, _ pen: Pen, _ blockTop: CGFloat, part: Part) {
        let row = rows[i], theme = pen.theme, top = blockTop + gap(i)
        let next = i < lastRoot ? 1 : 0, isCollapsed = collapsed[i] && fold?.row != i || (fold?.row == i && fold!.openness < 0.5)
        let width = row.right + 8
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
            let center = row.rowX + 18
            if isCollapsed {
                pen.centered(row.score, x: center, middle: top + 15, theme.muted)
            } else {
                pen.icon(.up, 18, at: CGPoint(x: center, y: top + 10), theme.muted)
                pen.centered(row.score, x: center, middle: top + 31, theme.muted)
                pen.icon(.down, 18, at: CGPoint(x: center, y: top + 52), theme.muted)
            }
            draw(row.heading[next], pen, dy: top)
            if let avatar = row.avatar { pen.image(avatar, 30, at: CGPoint(x: row.avatarCenter.x, y: top + row.avatarCenter.y)) }
            let label = collapsed[i] ? "[+ \(end(i) - i)]" : "[−]"
            let w = atlas.measureWidth(text: label, role: .mono, sizePt: 14)
            pen.text(label, x: row.right - 19 - w / 2, middle: top + 15, .mono, 14, theme.active)

            let headingHeight = row.headingHeight[next]
            pen.ctx.registerHit(HitRegion(id: "fold.\(i)", rectPt: CGRect(x: row.rowX, y: top - 4, width: width - row.rowX, height: headingHeight + 8),
                                          clipRectPt: pen.clip, role: .button, label: heading(row, next: next),
                                          value: collapsed[i] ? "collapsed, \(end(i) - i) comments" : "expanded"))
            if next == 1, let rect = row.next {
                pen.ctx.registerHit(HitRegion(id: "next.\(i)", rectPt: rect.offsetBy(dx: 0, dy: top), clipRectPt: pen.clip, zOrder: 1, role: .link, label: "Next branch"))
            }
            if let parent = row.parent {
                pen.ctx.registerHit(HitRegion(id: "parent.\(parent.id)", rectPt: parent.rect.offsetBy(dx: 0, dy: top), clipRectPt: pen.clip, zOrder: 1, role: .link, label: "Go to the parent comment"))
            }
        }
        guard part != .heading, !collapsed[i] || fold?.row == i else { return }
        let bodyTop = top + row.headingHeight[next] + CommentLayout.gap
        draw(row.body, pen, dy: bodyTop)
        register(row.body, prefix: "c\(i)", dy: bodyTop, pen)
        pen.ctx.registerHit(HitRegion(id: "body.\(i)", rectPt: CGRect(x: row.contentX, y: bodyTop, width: row.right - row.contentX, height: row.bodyHeight),
                                      clipRectPt: pen.clip, role: .staticText, label: row.body.texts.map(\.string).joined(separator: " "), isInteractive: false))
        guard row.live else { return }
        let middle = bodyTop + row.bodyHeight + 16.5
        pen.icon(.save, 16, at: CGPoint(x: row.contentX + 12, y: middle), theme.muted, opacity: 0.78)
        pen.icon(.share, 16, at: CGPoint(x: row.contentX + 39.4, y: middle), theme.muted, opacity: 0.78)
        pen.icon(.bubble, 16, at: CGPoint(x: row.contentX + 74, y: middle), theme.muted)
        pen.text("Reply", x: row.contentX + 87.3, middle: middle, .regular, 13, theme.muted)
    }

    private func heading(_ row: CommentLayout, next: Int) -> String {
        row.heading[next].texts.map(\.string).filter { $0 != "MOD" && $0 != "next ↓" }.joined(separator: " ")
    }

    // MARK: Input

    func handleTap(id: String, pointPt: CGPoint) {
        let parts = id.split(separator: ".")
        switch parts.first {
        case "back": perform(.back)
        case "retry": reload()
        case "fold": if let i = parts.last.flatMap({ Int($0) }), i < rows.count { toggle(i) }
        case "next":
            if let i = parts.last.flatMap({ Int($0) }), i < rows.count, let root = rows[(i + 1)...].firstIndex(where: { $0.depth == 0 }) { scroll(to: root) }
        case "parent":
            if let id = parts.last.flatMap({ Int($0) }), let i = rows.firstIndex(where: { $0.id == id }) { scroll(to: i) }
        default:
            if let url = links[id] { perform(.open(url)) }
        }
    }

    private func scroll(to i: Int) {
        finishFold()
        guard let k = index(of: i) else { return }
        let target = tops[k] + gap(i) - 12
        let limit = max(0, scrollView.contentSize.height - scrollView.bounds.height)
        scrollView.setContentOffset(CGPoint(x: 0, y: min(limit, max(0, target))), animated: true)
    }
}
