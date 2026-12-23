import MZCore
import UIKit
import ZeroKitCore
import ZeroKitIOS

nonisolated struct CommunitiesLayout {
    struct Entry {
        let name: String
        let label: String
        let rect: CGRect
        let folder: CGPoint
    }

    struct Block {
        let rect: CGRect
        let label: String
        let role: AXRole
    }

    let zoom: Zoom
    private(set) var ink = Ink()
    private(set) var entries: [Entry] = []
    private(set) var proposals: [Entry] = []
    private(set) var blocks: [Block] = []
    private(set) var height: CGFloat = 0

    static let login = MZClient.site.appending(path: "login")

    init(_ page: CommunitiesPage, guest: Bool, width: CGFloat, zoom: Zoom, now: Int) {
        self.zoom = zoom
        let x: CGFloat = 14, room = width - 28
        var flow = Flow(zoom)
        func span(_ text: String, bold: Bool = false, link: URL? = nil) -> Markdown.Span {
            Markdown.Span(text: text, style: bold ? .bold : [], link: link)
        }
        func block(_ spans: [Markdown.Span], role: AXRole = .staticText, font: FontRole = .regular, tone: StoryRow.Tone = .ink, size: CGFloat = 16, leading: CGFloat = 24, top: CGFloat = 15, bottom: CGFloat = 15) {
            flow.y += top
            let start = flow.y, plain = spans.map(\.text).joined()
            flow.line(spans, x: x, width: room, tone: tone, role: font, size: size, leading: leading)
            if spans.count != 1 || spans.first?.link == nil {
                blocks.append(Block(rect: CGRect(x: x, y: start, width: room, height: flow.y - start), label: plain, role: role))
            }
            flow.y += bottom
        }
        func heading(_ text: String, size: CGFloat, top: CGFloat, bottom: CGFloat) {
            block([span(text)], role: .heading, font: .bold, size: size, leading: size * 1.33, top: top, bottom: bottom)
        }

        flow.y = 17
        heading("Communities", size: 22, top: 0, bottom: 22)
        block([span("Each community is completely separate from "), span("Home", link: MZClient.site), span(". "),
               span("Community stories never enter the Home ranking.", bold: true),
               span(" Popular communities have at least one story in the past 7 days. Start a community only if you have a group of people ready to run it and keep the discussion going.")],
              top: 0)
        block([span("Subscribe to add a community to the "), span("Communities", bold: true),
               span(" menu and see recent stories below the Home list. Choose "), span("Following", link: MZClient.site.appending(path: "following")),
               span(" to read all your subscriptions together, newest first.")], top: 0, bottom: 24)

        if page.communities.isEmpty {
            block([span("No community has posted a story in the past 7 days.")], top: 0, bottom: 30)
        } else {
            heading("Popular communities", size: 17, top: 0, bottom: 12)
            let size = zoom(15), small = zoom.bar(12), row = max(42, zoom(15) * 1.35 + 12)
            for community in page.communities {
                let top = flow.y, middle = top + row / 2
                let count = "\(community.postCount) \(community.postCount == 1 ? "post" : "posts")", countWidth = Fonts.width(count, .monoMedium, small)
                let pill = CGRect(x: x + room - 4 - countWidth - 12, y: middle - (small * 1.35 + 6) / 2, width: countWidth + 12, height: small * 1.35 + 6)
                let name = Fonts.fit("/" + community.name, .semibold, size, in: pill.minX - 8 - (x + 36))
                flow.ink.texts.append(StoryRow.Text(string: name, x: x + 36, baseline: middle + size * 0.35, role: .semibold, size: size, tone: .active))
                flow.ink.boxes.append(Ink.Box(rect: pill, fill: .highlight))
                flow.ink.texts.append(StoryRow.Text(string: count, x: pill.minX + 6, baseline: middle + small * 0.35, role: .monoMedium, size: small, tone: .ink))
                flow.ink.boxes.append(Ink.Box(rect: CGRect(x: x, y: top + row, width: room, height: 1), fill: .line))
                entries.append(Entry(name: community.name, label: "/\(community.name), \(count)", rect: CGRect(x: x, y: top, width: room, height: row),
                                     folder: CGPoint(x: x + 16, y: middle)))
                flow.y += row + 1
            }
            flow.y += 30
        }

        heading("Proposals", size: 17, top: 0, bottom: 0)
        if let total = page.votesRequired ?? page.proposals.first?.votesRequired {
            let backers = total - 1
            block([span("Opening a community takes "), span("\(total) votes within 7 days", bold: true),
                   span(". The proposer casts the first vote and needs \(backers) \(backers == 1 ? "backer" : "backers"). Each person sets aside 8 streetcred.")])
        }
        block([span("You can have three proposals open at a time and start five per UTC day, including cancellations.")], top: 0)
        block([span("Backers can withdraw for a refund. If the creator cancels or time runs out, everyone gets a refund. When the community opens, payments are final and all founders can moderate and vote on roles in that community.")], top: 0)
        block([span("If you propose or back a community, you’ll automatically subscribe when it opens unless you already follow 32 communities. You can unsubscribe at any time.")], top: 0, bottom: 0)
        flow.y += 15
        for proposal in page.proposals {
            let top = flow.y
            flow.ink.boxes.append(Ink.Box(rect: CGRect(x: x, y: top, width: room, height: 1), fill: .line))
            flow.y += 11
            let meta = "\(proposal.votes)/\(proposal.votesRequired) votes · \(Self.remaining(proposal.expires - now))"
            flow.line([span("/" + proposal.name, bold: true, link: Site.community(proposal.name)), span(" by "), span(proposal.creator, link: Site.profile(proposal.creator))],
                      x: x, width: room, size: 14, leading: 21)
            flow.line([span(meta)], x: x, width: room, tone: .muted, size: 13, leading: 19.5)
            flow.y += 10
            proposals.append(Entry(name: proposal.name, label: "/\(proposal.name) by \(proposal.creator), \(meta)", rect: CGRect(x: x, y: top, width: room, height: flow.y - top), folder: .zero))
        }
        if guest { block([span("Log in to propose or back a community", link: Self.login)], top: page.proposals.isEmpty ? 0 : 15, bottom: 0) }
        height = flow.y + 46
        ink = flow.ink
    }

    static func remaining(_ seconds: Int) -> String {
        let minutes = (max(0, seconds) + 59) / 60, hours = minutes / 60
        if hours >= 24 { return hours % 24 == 0 ? "\(hours / 24)d left" : "\(hours / 24)d \(hours % 24)h left" }
        if minutes % 60 == 0 { return "\(hours)h left" }
        if minutes < 60 { return "\(minutes)m left" }
        return String(format: "%dh %02dm left", hours, minutes % 60)
    }
}

final class CommunitiesScreen: CanvasPage {
    var loadNext: (String) -> Void = { _ in }
    var go: (URL) -> Void = { _ in }
    var browse: (URL) -> Void = { _ in }
    var tab: (String) -> Void = { _ in }
    var logIn: () -> Void = {}
    var showAccount: () -> Void = {}
    private let scrollView: UIScrollView
    private let atlas: GlyphAtlas
    private let scale: Float
    var zoom: Zoom
    private var layout: CommunitiesLayout?
    private var incoming: CommunitiesLayout?
    private var prepared = 0
    private var next: String?
    private var failed = false
    private var isRetrying = false
    private var links: [String: URL] = [:]

    init(atlas: GlyphAtlas, scale: CGFloat, zoom: Zoom, scrollView: UIScrollView) {
        self.atlas = atlas
        self.scale = Float(scale)
        self.zoom = zoom
        self.scrollView = scrollView
    }


    func show(_ fresh: CommunitiesLayout, next: String?) {
        self.next = next
        incoming = fresh
        prepared = 0
    }

    func loaded() { (failed, isRetrying) = (false, false) }

    func fail() { (failed, isRetrying) = (true, false) }

    private static let top = Pen.toolbarHeight(community: false)

    private func prepare() {
        guard let fresh = incoming else { return }
        let deadline = CACurrentMediaTime() + 0.0015
        while prepared < fresh.ink.texts.count, CACurrentMediaTime() < deadline {
            let text = fresh.ink.texts[prepared]
            _ = atlas.shapeLine(text: text.string, role: text.role, sizePt: text.size, scale: scale)
            prepared += 1
        }
        guard prepared == fresh.ink.texts.count else { return }
        _ = atlas.symbolEntry(name: "folder", pointSize: fresh.zoom.icon(24), scale: scale, keepsColor: true)
        let old = layout, offset = scrollView.contentOffset.y
        layout = fresh
        incoming = nil
        if let old, old.zoom != fresh.zoom, offset > 0 { scrollView.contentOffset.y = offset * (fresh.height + Self.top) / (old.height + Self.top) }
    }

    private var message: String? {
        guard failed else { return nil }
        return isRetrying ? "Retrying…" : "Tap to retry"
    }

    func step(dt: Float, viewportPt: CGSize, safeArea: UIEdgeInsets, now: CFTimeInterval) -> Bool {
        let preparing = incoming != nil
        prepare()
        let height = Self.top + (layout?.height ?? 0) + (failed ? 160 : 0)
        let size = CGSize(width: viewportPt.width, height: safeArea.top + height + safeArea.bottom)
        if scrollView.contentSize != size { scrollView.contentSize = size }
        if let next, !failed, incoming == nil, size.height - viewportPt.height - scrollView.contentOffset.y < viewportPt.height * 2 { loadNext(next) }
        return preparing || scrollView.isTracking || scrollView.isDecelerating
    }

    func buildScene(ctx: RenderContext, viewportPt: CGSize, safeArea: UIEdgeInsets, scale: Float, isLightMode: Bool, activeTouchPt: CGPoint?, pressedID: String?) {
        draw(ctx, viewportPt, top: safeArea.top - scrollView.contentOffset.y, isLightMode: isLightMode, pressedID: pressedID)
        let offset = scrollView.contentOffset.y, past = Float(min(1, max(0, (offset - Self.top) / 30)))
        Masthead.edge(ctx, safeArea: safeArea, offset: offset, tint: Theme.night + (ctx.clearColor - Theme.night) * past)
    }

    func draw(_ ctx: RenderContext, _ viewportPt: CGSize, top: CGFloat, isLightMode: Bool, pressedID: String?) {
        let pen = Pen(ctx: ctx, theme: isLightMode ? .light : .dark, pressed: pressedID)
        let width = viewportPt.width
        ctx.clearColor = pen.theme.paper
        if top > 0 { pen.fill(CGRect(x: 0, y: 0, width: width, height: top), Theme.night) }
        if ctx.pagePt == nil, top + Self.top > -pen.margin { pen.toolbar(width: width, y: top, zoom: zoom, toolbar) }
        let y = top + Self.top
        if let message {
            let retry = y + (layout?.height ?? 0)
            let w = atlas.measureWidth(text: message, role: .monoMedium, sizePt: zoom.bar(15))
            pen.text(message, x: max(14, (width - w) / 2), middle: retry + 80, .monoMedium, zoom.bar(15), pen.theme.muted)
            pen.hit("retry", CGRect(x: 0, y: retry, width: width, height: 160), label: "Could not load communities. Retry")
        }
        guard let layout else { return }
        let low = -pen.margin, high = viewportPt.height + pen.margin
        pen.ink(layout.ink, dy: y)
        for (n, entry) in layout.entries.enumerated() {
            let rect = entry.rect.offsetBy(dx: 0, dy: y)
            guard rect.maxY > low, rect.minY < high else { continue }
            pen.image("folder", layout.zoom.icon(24), at: CGPoint(x: entry.folder.x, y: y + entry.folder.y))
            pen.hit("entry.\(n)", rect, role: .link, label: entry.label, radius: 0)
        }
        for (n, proposal) in layout.proposals.enumerated() {
            let rect = proposal.rect.offsetBy(dx: 0, dy: y)
            guard rect.maxY > low, rect.minY < high else { continue }
            pen.hit("proposal.\(n)", rect, role: .link, label: proposal.label, radius: 0)
        }
        for (n, block) in layout.blocks.enumerated() {
            let rect = block.rect.offsetBy(dx: 0, dy: y)
            guard rect.maxY > low, rect.minY < high else { continue }
            pen.hit("block.\(n)", rect, role: block.role, label: block.label, isInteractive: false)
        }
        for link in layout.ink.links {
            let rect = link.rect.offsetBy(dx: 0, dy: y)
            guard rect.maxY > low, rect.minY < high else { continue }
            links["link.\(link.id)"] = link.url
            pen.hit("link.\(link.id)", rect, role: .link, label: link.label, z: 1, radius: 4)
        }
        if ctx.pagePt == nil { pen.dropdowns(width: width, tabs: top + 40, height: viewportPt.height, zoom: zoom, path: "/communities") }
    }

    var toolbar: Toolbar { Toolbar(selected: 3) }
    var chromeHeight: CGFloat { Self.top }
    var chromeReach: CGFloat { Self.top + 30 }

    func chrome(_ ctx: RenderContext, _ viewportPt: CGSize, top: CGFloat, isLightMode: Bool, pressedID: String?, tab: CGFloat) {
        let pen = Pen(ctx: ctx, theme: isLightMode ? .light : .dark, pressed: pressedID)
        if top + Self.top > -pen.margin { pen.toolbar(width: viewportPt.width, y: top, zoom: zoom, Toolbar(selected: tab)) }
    }

    private func index(_ id: String, _ prefix: String) -> Int? {
        guard id.hasPrefix(prefix + ".") else { return nil }
        return Int(id.dropFirst(prefix.count + 1))
    }

    private func proposal(_ name: String) -> URL { Site.community(name) }

    func handleTap(id: String, pointPt: CGPoint) {
        if Dropdown.tap(id, go: tab) { return }
        switch id {
        case "login": return logIn()
        case "account": return showAccount()
        case "retry":
            isRetrying = true
            return loadNext(next ?? "/communities")
        default: break
        }
        if let n = index(id, "tab") { return tab(["/", "/new", "/comments", "/communities"][min(n, 3)]) }
        guard let layout else { return }
        if let n = index(id, "entry"), n < layout.entries.count { return go(Site.community(layout.entries[n].name)) }
        if let n = index(id, "proposal"), n < layout.proposals.count { return browse(proposal(layout.proposals[n].name)) }
        guard let url = links[id] else { return }
        if url == CommunitiesLayout.login { return logIn() }
        if layout.proposals.contains(where: { proposal($0.name) == url }) { return browse(url) }
        go(url)
    }

    func menu(for id: String) -> Menu? {
        guard let layout else { return nil }
        if let n = index(id, "entry"), n < layout.entries.count {
            let url = Site.community(layout.entries[n].name)
            return Menu(items: [.tap(id, title: "Open Community", symbol: "folder"), .copyLink(url), .share(url)])
        }
        let url: URL
        if let n = index(id, "proposal"), n < layout.proposals.count {
            url = proposal(layout.proposals[n].name)
        } else if let link = links[id], link != CommunitiesLayout.login {
            url = link
        } else {
            return nil
        }
        if layout.proposals.contains(where: { proposal($0.name) == url }) {
            return Menu(items: [.tap(id, title: "Open Proposal", symbol: "safari"), .copyLink(url), .share(url)])
        }
        return Menu(items: [.opener(id, url), .copyLink(url), .share(url)])
    }
}

final class CommunitiesViewController: CanvasViewController {
    private lazy var screen = CommunitiesScreen(atlas: canvas.renderContext.atlas, scale: traitCollection.displayScale, zoom: Zoom(traitCollection), scrollView: scrollView)
    private let client = MZClient()
    private var directory: CommunitiesPage?
    private var loading: Task<Void, Never>?
    private var fitting: Task<Void, Never>?
    private var visited: Set<String> = []
    private var guest = true
    private var hasAppeared = false
    private var isRefreshing = false

    override var address: String? { "/communities" }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Communities"
        page = screen
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (self: CommunitiesViewController, _) in
            self.screen.zoom = Zoom(self.traitCollection)
            self.relayout()
        }
        screen.loadNext = { [weak self] path in self?.load(path) }
        screen.go = { [weak self] url in self?.open(url) }
        screen.browse = { [weak self] url in self?.browse(url) }
        screen.tab = { [weak self] path in self?.switchTab(path) }
        screen.logIn = { [weak self] in self?.logIn() }
        screen.showAccount = { [weak self] in self?.showAccount() }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        sessionChanged()
        canvas.requestRender()
    }

    override func viewIsAppearing(_ animated: Bool) {
        super.viewIsAppearing(animated)
        begin(from: self)
    }

    override func begin(from page: CanvasViewController) {
        guard !hasAppeared else { return }
        hasAppeared = true
        load("/communities")
    }

    func sessionChanged() {
        if guest != isGuest { relayout() }
    }

    private var isGuest: Bool {
        if case .member = Session.shared.state { return false }
        return true
    }

    private func relayout() {
        guard let page = directory else { return }
        let width = view.bounds.width, zoom = screen.zoom, now = Int(Date().timeIntervalSince1970)
        guest = isGuest
        fitting?.cancel()
        fitting = Task {
            let fresh = await Self.layout(page, guest: guest, width: width, zoom: zoom, now: now)
            guard !Task.isCancelled else { return }
            screen.show(fresh, next: page.next.flatMap { visited.contains($0) ? nil : $0 })
            canvas.requestRender()
        }
    }

    @concurrent private static func layout(_ page: CommunitiesPage, guest: Bool, width: CGFloat, zoom: Zoom, now: Int) async -> CommunitiesLayout {
        CommunitiesLayout(page, guest: guest, width: width, zoom: zoom, now: now)
    }

    override func refresh() async -> Bool {
        loading?.cancel()
        loading = nil
        isRefreshing = true
        defer { isRefreshing = false }
        let epoch = Session.shared.epoch
        let fresh: (page: CommunitiesPage, viewer: Viewer?)
        do { fresh = try await Self.parse(try await client.load("/communities")) } catch {
            if directory == nil { screen.fail() }
            askRules(error)
            return false
        }
        if let viewer = fresh.viewer { Session.shared.receive(viewer, from: epoch) }
        directory = fresh.page
        visited = ["/communities"]
        screen.loaded()
        relayout()
        return true
    }

    private func load(_ path: String) {
        guard loading == nil, !isRefreshing, !visited.contains(path) else { return }
        let epoch = Session.shared.epoch
        loading = Task {
            do {
                let data = try await client.load(path)
                let fresh = try await Self.parse(data)
                guard !Task.isCancelled else { return }
                if let viewer = fresh.viewer { Session.shared.receive(viewer, from: epoch) }
                if var directory {
                    let existing = Set(directory.communities.map(\.name))
                    directory.communities += fresh.page.communities.filter { !existing.contains($0.name) }
                    var names = Set(directory.proposals.map(\.name))
                    directory.proposals += fresh.page.proposals.filter { names.insert($0.name).inserted }
                    directory.next = fresh.page.next
                    self.directory = directory
                } else {
                    directory = fresh.page
                }
                visited.insert(path)
                screen.loaded()
                relayout()
            } catch {
                guard !Task.isCancelled else { return }
                screen.fail()
                askRules(error)
            }
            loading = nil
            canvas.requestRender()
        }
    }

    @concurrent private static func parse(_ data: Data) async throws -> (page: CommunitiesPage, viewer: Viewer?) {
        (try MZParser.communities(data), try? MZParser.viewer(data))
    }
}
