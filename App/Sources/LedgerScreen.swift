import MZCore
#if os(macOS)
import AppKit
#else
import UIKit
#endif
import ZeroKitCore

/// The site's table of streetcred transactions.
nonisolated struct LedgerTable {
    struct Row {
        let rect: CGRect
        let label: String
        var ink: Ink
        var link: (rect: CGRect, url: URL, label: String)?
    }

    private(set) var rows: [Row] = []
    private(set) var head = Ink()
    private(set) var height: CGFloat = 0

    init(_ entries: [Ledger.Entry], x: CGFloat, width: CGFloat, zoom: Zoom, now: Int) {
        guard !entries.isEmpty else { return }
        let small = zoom.bar(12), size = zoom.bar(14), line = zoom.bar(21), end = x + width
        func write(_ string: String, _ x: CGFloat, _ middle: CGFloat, _ role: FontRole, _ size: CGFloat, _ tone: StoryRow.Tone, _ ink: inout Ink) {
            ink.texts.append(StoryRow.Text(string: string, x: x, baseline: middle + size * 0.35, role: role, size: size, tone: tone))
        }
        let lines = entries.map { entry in
            (age: entry.isDayOnly ? StoryRow.day(entry.time) : StoryRow.age(from: entry.time, to: now), change: entry.amount > 0 ? "+\(entry.amount)" : entry.amount < 0 ? "−\(-entry.amount)" : "0", after: String(entry.balance))
        }
        func column(_ title: CGFloat, _ widths: [CGFloat]) -> CGFloat { max(title, widths.max() ?? 0) + 6 }
        let change = column(Fonts.width("Change", .monoBold, small), Set(lines.map(\.change)).map { Fonts.width($0, .monoBold, size) })
        let after = column(Fonts.width("After", .monoBold, small), Set(lines.map(\.after)).map { Fonts.width($0, .mono, size) })
        let ages = column(Fonts.width("When", .bold, small), Set(lines.map(\.age)).map { Fonts.width($0, .regular, small) })
        // Large text puts the time under the activity instead of beside it.
        let isStacked = width - ages - change - after < zoom.bar(96), when = isStacked ? 0 : ages
        func right(_ string: String, _ edge: CGFloat, _ middle: CGFloat, _ role: FontRole, _ size: CGFloat, _ tone: StoryRow.Tone, _ ink: inout Ink) {
            write(string, edge - 3 - Fonts.width(string, role, size), middle, role, size, tone, &ink)
        }
        let top = zoom.bar(18) + 14
        if !isStacked { write("When", x + 3, top / 2, .bold, small, .muted, &head) }
        write("Activity", x + when + 3, top / 2, .bold, small, .muted, &head)
        right("Change", end - after, top / 2, .monoBold, small, .muted, &head)
        right("After", end, top / 2, .monoBold, small, .muted, &head)
        head.boxes.append(Ink.Box(rect: CGRect(x: x, y: top, width: width, height: 1), fill: .line))
        var y = top + 1
        for (entry, text) in zip(entries, lines) {
            var flow = Flow(Zoom(text: zoom.bar(1)))
            flow.y = y + 7
            let url = entry.link.flatMap { URL(string: $0.path, relativeTo: MZClient.site)?.absoluteURL }
            var spans = [Markdown.Span(text: entry.reason + (entry.link == nil ? "" : " "))]
            if let link = entry.link { spans.append(Markdown.Span(text: link.title, link: url)) }
            flow.line(spans, x: x + when + 3, width: width - when - change - after - 6, size: 14, leading: 21)
            if isStacked { flow.y += line }
            let bottom = max(flow.y, y + 7 + line) + 7, middle = (y + bottom) / 2
            var ink = flow.ink
            write(text.age, x + 3, isStacked ? bottom - 7 - line / 2 : middle, .regular, small, .muted, &ink)
            right(text.change, end - after, middle, entry.amount == 0 ? .mono : .monoBold, size, entry.amount > 0 ? .gain : entry.amount < 0 ? .voted : .ink, &ink)
            right(text.after, end, middle, .mono, size, .ink, &ink)
            ink.boxes.append(Ink.Box(rect: CGRect(x: x, y: bottom, width: width, height: 1), fill: .line))
            let bounds = ink.links.map(\.rect).reduce(CGRect.null) { $0.union($1) }
            rows.append(Row(rect: CGRect(x: x, y: y, width: width, height: bottom - y), label: "\(text.age), \(entry.reason) \(entry.link?.title ?? ""), \(text.change), \(entry.balance) after",
                            ink: ink, link: url.map { (bounds, $0, entry.link?.title ?? "") }))
            y = bottom + 1
        }
        height = y
    }

    @MainActor func draw(_ pen: Pen, y: CGFloat) {
        let low = -pen.margin, high = pen.ctx.viewportPt.height + pen.margin
        guard y + height > low, y < high else { return }
        pen.ink(head, dy: y)
        for (n, row) in rows.enumerated() where row.rect.maxY + y > low && row.rect.minY + y < high {
            pen.ink(row.ink, dy: y)
            pen.hit("entry.\(n)", row.rect.offsetBy(dx: 0, dy: y), role: .staticText, label: row.label, isInteractive: false)
            if let link = row.link { pen.hit("ledger.\(n)", link.rect.offsetBy(dx: 0, dy: y).insetBy(dx: -4, dy: -5), role: .link, label: link.label, z: 1, radius: 4) }
        }
    }

    func url(_ id: String) -> URL? {
        guard id.hasPrefix("ledger."), let n = Int(id.dropFirst(7)), n < rows.count else { return nil }
        return rows[n].link?.url
    }
}

nonisolated extension Flow {
    /// "Earned today" with its coin, which the text wraps around.
    mutating func earned(_ ledger: Ledger, x: CGFloat, width: CGFloat) -> CGPoint {
        let size = zoom(14), coin = zoom.icon(16)
        var at = x, middle = y + zoom(21) / 2
        for (string, role) in [("Earned today ", FontRole.regular), ("\(ledger.earned) / \(ledger.limit)", .bold)] {
            if at > x, at + Fonts.width(string, role, size) + zoom(4) + coin > x + width {
                at = x
                y += zoom(21)
                middle += zoom(21)
            }
            ink.texts.append(StoryRow.Text(string: string, x: at, baseline: middle + size * 0.35, role: role, size: size, tone: .ink))
            at += Fonts.width(string, role, size)
        }
        let center = CGPoint(x: at + zoom(4) + coin / 2, y: middle), rest = (ledger.isLimited ? "Daily limit reached. " : "") + "Resets at midnight UTC."
        at += zoom(4) + coin
        if at + Fonts.width(" · " + rest, .regular, size) <= x + width {
            ink.texts.append(StoryRow.Text(string: " · " + rest, x: at, baseline: middle + size * 0.35, role: .regular, size: size, tone: .ink))
            y += zoom(21)
        } else {
            y += zoom(21)
            line([Markdown.Span(text: rest)], x: x, width: width, size: 14, leading: 21)
        }
        return center
    }
}

nonisolated struct LedgerLayout {
    let zoom: Zoom
    let entries: [Ledger.Entry]
    let page: LedgerPage
    private(set) var ink = Ink()
    private(set) var coins: [CGPoint] = []
    private(set) var labels: [(text: String, rect: CGRect, role: AXRole)] = []
    let table: LedgerTable
    private(set) var tableTop: CGFloat = 0
    private(set) var height: CGFloat = 0

    @concurrent static func make(_ page: LedgerPage, _ entries: [Ledger.Entry], width: CGFloat, zoom: Zoom) async -> LedgerLayout { LedgerLayout(page, entries, width: width, zoom: zoom) }

    private init(_ page: LedgerPage, _ entries: [Ledger.Entry], width: CGFloat, zoom: Zoom) {
        (self.page, self.entries, self.zoom) = (page, entries, zoom)
        let x = zoom.gutter, room = zoom.column(width)
        table = LedgerTable(entries, x: x, width: room, zoom: zoom, now: Int(Date().timeIntervalSince1970))
        let size = zoom(16), middle = zoom(24) / 2
        var flow = Flow(zoom)
        func label(_ top: CGFloat, _ text: String, _ role: AXRole = .staticText) { labels.append((text, CGRect(x: x, y: top, width: room, height: flow.y - top), role)) }
        flow.y = 17
        flow.line([Markdown.Span(text: "Streetcred history")], x: x, width: room, role: .bold, size: 22, leading: 28.6)
        label(17, "Streetcred history", .heading)
        flow.y += 22
        var top = flow.y
        flow.line([Markdown.Span(text: "Account", link: MZClient.site.appending(path: "account")), Markdown.Span(text: " · Available "), Markdown.Span(text: "\(page.balance)", style: .bold)], x: x, width: room, size: 16, leading: 24)
        var at = (flow.ink.lines.last?.maxX ?? x) + zoom(5)
        func wrap(_ wide: CGFloat) -> Bool {
            guard at + wide > x + room else { return false }
            at = x
            flow.y += zoom(24)
            return true
        }
        _ = wrap(zoom.icon(16))
        coins.append(CGPoint(x: at + zoom.icon(8), y: flow.y - middle))
        at += zoom.icon(16)
        if page.held > 0 {
            let held = "\(page.held) held", isWrapped = wrap(Fonts.width(" · " + held, .regular, size))
            flow.ink.texts.append(StoryRow.Text(string: isWrapped ? held : " · " + held, x: at, baseline: flow.y - middle + size * 0.35, role: .regular, size: size, tone: .ink))
        }
        label(top, "Available \(page.balance) streetcred" + (page.held > 0 ? ", \(page.held) held" : ""))
        flow.y += 15
        top = flow.y
        let note = "Only you can see your last 1,000 transactions. A hold reduces your available balance immediately. Opening the community spends that hold without charging you again."
        flow.line([Markdown.Span(text: note)], x: x, width: room, size: 16, leading: 24)
        label(top, note)
        flow.y += 15
        top = flow.y
        coins.append(flow.earned(page.ledger, x: x, width: room))
        label(top, "Earned today \(page.ledger.earned) of \(page.ledger.limit) streetcred. " + (page.ledger.isLimited ? "Daily limit reached. " : "") + "Resets at midnight UTC.")
        flow.y += 15
        tableTop = flow.y
        if entries.isEmpty {
            flow.line([Markdown.Span(text: "No transactions recorded yet.")], x: x, width: room, size: 16, leading: 24)
            label(tableTop, "No transactions recorded yet.")
        }
        flow.y += table.height + 15
        flow.line([Markdown.Span(text: "How streetcred works", link: URL(string: "about#streetcred", relativeTo: MZClient.site)?.absoluteURL)], x: x, width: room, size: 16, leading: 24)
        ink = flow.ink
        height = flow.y + 46
    }
}

final class LedgerScreen: CanvasPage {
    var loadNext: (String) -> Void = { _ in }
    var go: (URL) -> Void = { _ in }
    var act: (String) -> Void = { _ in }
    var layout: LedgerLayout?
    var hasFailed = false
    var zoom: Zoom
    private let scrollView: UIScrollView

    init(zoom: Zoom, scrollView: UIScrollView) {
        self.zoom = zoom
        self.scrollView = scrollView
    }

    private var top: CGFloat { Pen.toolbarHeight(zoom, community: false, tabs: false) }

    func step(dt: Float, viewportPt: CGSize, safeArea: UIEdgeInsets, now: CFTimeInterval) -> Bool {
        let size = CGSize(width: viewportPt.width, height: safeArea.top + self.top + (layout?.height ?? 0) + (hasFailed ? 160 : 0) + safeArea.bottom)
        if scrollView.contentSize != size { scrollView.contentSize = size }
        if let next = layout?.page.next, !hasFailed, size.height - viewportPt.height - scrollView.contentOffset.y < viewportPt.height * 2 { loadNext(next) }
        return scrollView.isTracking || scrollView.isDecelerating
    }

    func buildScene(ctx: RenderContext, viewportPt: CGSize, safeArea: UIEdgeInsets, scale: Float, isLightMode: Bool, activeTouchPt: CGPoint?, pressedID: String?) {
        draw(ctx, viewportPt, top: safeArea.top - scrollView.contentOffset.y, isLightMode: isLightMode, pressedID: pressedID)
        let offset = scrollView.contentOffset.y, past = Float(min(1, max(0, (offset - self.top) / 30)))
        Masthead.edge(ctx, safeArea: safeArea, offset: offset, tint: Theme.night + (ctx.clearColor - Theme.night) * past)
    }

    func draw(_ ctx: RenderContext, _ viewportPt: CGSize, top: CGFloat, isLightMode: Bool, pressedID: String?) {
        let pen = Pen(ctx: ctx, theme: isLightMode ? .light : .dark, pressed: pressedID), width = viewportPt.width, y = top + self.top
        ctx.clearColor = pen.theme.paper
        if top > 0 { pen.fill(CGRect(x: 0, y: 0, width: width, height: top), Theme.night) }
        if y > -pen.margin { pen.toolbar(width: width, y: top, zoom: zoom, toolbar) }
        if hasFailed { pen.retry(width: width, y: y + (layout?.height ?? 0), zoom: zoom) }
        guard let layout else { return }
        pen.ink(layout.ink, dy: y)
        for coin in layout.coins { pen.image("coin", layout.zoom.icon(16), at: CGPoint(x: coin.x, y: y + coin.y)) }
        layout.table.draw(pen, y: y + layout.tableTop)
        for (n, label) in layout.labels.enumerated() { pen.hit("label.\(n)", label.rect.offsetBy(dx: 0, dy: y), role: label.role, label: label.text, isInteractive: false) }
        for link in layout.ink.links { pen.hit("link.\(link.id)", link.rect.offsetBy(dx: 0, dy: y).insetBy(dx: -4, dy: -5), role: .link, label: link.label, z: 1, radius: 4) }
    }

    var toolbar: Toolbar { Toolbar(showsTabs: false) }
    var chromeHeight: CGFloat { self.top }

    private func url(_ id: String) -> URL? { layout?.table.url(id) ?? layout?.ink.links.first { "link.\($0.id)" == id }?.url }

    func handleTap(id: String, pointPt: CGPoint) {
        if let url = url(id) { go(url) } else { act(id) }
    }

    func menu(for id: String) -> Menu? { url(id).map { Menu(items: [.opener(id, $0), .copyLink($0), .share($0)]) } }
}

extension Pen {
    func retry(width: CGFloat, y: CGFloat, zoom: Zoom) {
        let message = "Tap to retry", w = ctx.atlas.measureWidth(text: message, role: .monoMedium, sizePt: zoom.bar(15))
        text(message, x: (width - w) / 2, middle: y + 80, .monoMedium, zoom.bar(15), theme.muted)
        hit("retry", CGRect(x: 0, y: y, width: width, height: 160), label: "Could not load. Retry")
    }
}

final class LedgerViewController: CanvasViewController {
    private lazy var screen = LedgerScreen(zoom: fit, scrollView: scrollView)
    private var loading: Task<Void, Never>?
    private var latest: (page: LedgerPage, entries: [Ledger.Entry])?
    private var asked = 0
    private var shown = 0
    private let epoch = Session.shared.epoch

    override var address: String? { "/account/streetcred" }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Streetcred history"
        page = screen
        screen.go = { [weak self] in self?.open($0) }
        screen.loadNext = { [weak self] in self?.load($0) }
        screen.act = { [weak self] id in
            guard let self else { return }
            switch id {
            case "account": showAccount()
            case "login": logIn()
            case "retry":
                screen.hasFailed = false
                load(screen.layout?.page.next ?? "/account/streetcred")
            default: break
            }
        }
    }

    override func resized() {
        screen.zoom = fit
        if let latest { Task { await show(latest.page, latest.entries) } }
    }

    isolated deinit { loading?.cancel() }

    override func viewIsAppearing(_ animated: Bool) {
        super.viewIsAppearing(animated)
        if screen.layout == nil { load("/account/streetcred") }
    }

    override func viewerChanged() {
        guard epoch == Session.shared.epoch else {
            navigationController?.leave(self)
            return
        }
        screen.hasFailed = false
        load(screen.layout?.page.next ?? "/account/streetcred")
    }

    private func show(_ page: LedgerPage, _ entries: [Ledger.Entry]) async {
        latest = (page, entries)
        asked += 1
        let turn = asked, layout = await LedgerLayout.make(page, entries, width: view.bounds.width, zoom: screen.zoom)
        guard !Task.isCancelled, turn > shown else { return }
        shown = turn
        screen.layout = layout
        canvas.requestRender()
    }

    private func load(_ path: String) {
        guard loading == nil else { return }
        loading = Task { [weak self] in
            do {
                let page = try await MZClient().ledger(path)
                guard let self, !Task.isCancelled else { return }
                // The first page keeps the head, as the later ones say the same.
                await show(page, (path == "/account/streetcred" ? [] : screen.layout?.entries ?? []) + page.ledger.entries)
            } catch {
                guard let self, !Task.isCancelled else { return }
                screen.hasFailed = true
                askRules(error)
            }
            guard !Task.isCancelled else { return }
            self?.loading = nil
            self?.canvas.requestRender()
        }
    }

    override func refresh() async -> Bool {
        loading?.cancel()
        var isDone = false
        let task = Task {
            do {
                let page = try await MZClient().ledger("/account/streetcred")
                guard !Task.isCancelled else { return }
                screen.hasFailed = false
                await show(page, page.ledger.entries)
                isDone = true
            } catch {
                if !Task.isCancelled { askRules(error) }
            }
        }
        loading = task
        await task.value
        if loading == task { loading = nil }
        return isDone
    }
}

extension UINavigationController {
    /// Takes a member's page away once someone else, or nobody, is logged in.
    func leave(_ page: UIViewController) {
        let stack = viewControllers.filter { $0 !== page }
        if stack.count < viewControllers.count, !stack.isEmpty { setViewControllers(stack, animated: topViewController === page) }
    }
}
