import MZCore
import UIKit
import ZeroKitCore
import ZeroKitIOS

enum Sprites {
    static var avatars: [String: Avatar] = [:]
    static var ready: (name: String, image: CGImage?)?
    static var hat: String?
    static var mascot: (name: String, size: CGFloat, scale: CGFloat, image: CGImage?)?

    static func rasterize(_ name: String, _ size: CGFloat, _ scale: CGFloat) -> CGImage? {
        if let ready, ready.name == name { return ready.image }
        if let avatar = avatars[name] { return PixelArt.avatar(avatar, size: size, scale: scale) }
        if name.hasPrefix("mascot") { return mascot.flatMap { $0.name == name && $0.size == size && $0.scale == scale ? $0.image : nil } }
        if name == "coin" { return PixelArt.coin(size: size, scale: scale) }
        if name == "deleted" { return PixelArt.deleted(size: size, scale: scale) }
        if name == "folder" { return PixelArt.folder(size: size, scale: scale) }
        if name == "computer" { return PixelArt.computer(size: size, scale: scale) }
        if name == "following" { return PixelArt.following(size: size, scale: scale) }
        if let kind = ReactionKind(rawValue: name) { return PixelArt.reaction(kind, size: size, scale: scale) }
        return PixelArt.icon(name, size: size, scale: scale)
    }
}

final class HomeScreen: CanvasPage {
    private static let pagerHeight: CGFloat = 50

    var loadNext: (String) -> Void = { _ in }
    var open: (FeedItem) -> Void = { _ in }
    var go: (URL) -> Void = { _ in }
    var tab: (String) -> Void = { _ in }
    var logIn: () -> Void = {}
    var showAccount: () -> Void = {}
    var vote: (Int, Votes.Request, @escaping () -> Void) -> Void = { _, _, _ in }
    /// The row key whose reaction panel is open.
    private var picking: Int? { didSet { if picking != oldValue { choosing = nil } } }
    /// The reaction sent from the open panel, lit until the site answers.
    private var choosing: ReactionKind?
    /// The row key and reaction whose label shows, like the site's hover tip.
    private var tip: (key: Int, n: Int)?
    private(set) var path: String
    let search: Search?
    private let community: (name: String, mark: (rects: [CGRect], width: Int))?
    var banner: Banner?
    var subscribe: () -> Void = {}
    var subscribing = false
    private var spring = Spring()
    /// How far the opening details push the page below the banner.
    private var push: CGFloat { search.map(\.push) ?? details }
    private var details: CGFloat { community == nil ? 0 : (banner?.extra ?? 0) * max(0, spring.value) }
    private let tabs: [String]
    private let selectedTab: Int?
    private let scrollView: UIScrollView
    private var message: String?
    private var pagingFailed = false
    private var inset: CGFloat = 0
    private var contentHeight: CGFloat
    private var profile: ProfileHeader?
    private var band: HomeCommunities?
    private var incomingBand: HomeCommunities?
    private var firstPageEnd = 0
    private var folded = UserDefaults.standard.bool(forKey: "home-communities-folded")
    private var foldSpring = Spring(value: 1, target: 1)
    private var revealBand = false
    private var incomingProfile: ProfileHeader?
    private var rows: [(y: CGFloat, row: FeedRow)] = []
    private var staging: [(y: CGFloat, row: FeedRow)]?
    private(set) var generation = 0
    private var incoming: ArraySlice<FeedRow> = []
    private var prepared = 0
    private var known: Set<Int> = []
    private var next: String?
    private var visited: Set<String> = []
    private var links: [String: URL] = [:]
    private var shifts: [String: [Int: CGFloat]] = [:]
    private let atlas: GlyphAtlas
    private let scale: Float
    var zoom: Zoom

    init(path: String, search: Search? = nil, atlas: GlyphAtlas, scale: CGFloat, zoom: Zoom, scrollView: UIScrollView) {
        self.path = path
        self.search = search
        self.scrollView = scrollView
        self.atlas = atlas
        self.scale = Float(scale)
        self.zoom = zoom
        foldSpring = Spring(value: folded ? 0 : 1, target: folded ? 0 : 1)
        let base = path.split(separator: "?").first.map(String.init) ?? path
        let name = base.hasPrefix("/s/") ? String(base.dropFirst(3)) : nil
        community = name.map { ($0, Wordmark.runs($0)) }
        tabs = name.map { ["/s/\($0)", "/s/\($0)?show=new", "/s/\($0)?show=comments", "/communities"] } ?? ["/", "/new", "/comments", "/communities"]
        selectedTab = tabs.firstIndex(of: path) ?? (path == "/following" ? 3 : nil)
        contentHeight = Pen.toolbarHeight(community: name != nil, tabs: !path.hasPrefix("/u/"))
        atlas.tracking[.semibold] = StoryRow.titleTracking
    }

    private var toolbarHeight: CGFloat { search?.height ?? Pen.toolbarHeight(community: community != nil, tabs: !isProfile) }
    private var isProfile: Bool { path.hasPrefix("/u/") }
    private var headerHeight: CGFloat { toolbarHeight + (profile?.height ?? 0) }
    private var show: String? { URLComponents(string: path)?.queryItems?.first { $0.name == "show" }?.value }

    @concurrent static func layout(_ items: [FeedItem], profile: Profile?, stories: [CommunityStory] = [], path: String, width: CGFloat, scale: CGFloat, zoom: Zoom) async -> (rows: [FeedRow], profile: ProfileHeader?, band: HomeCommunities?) {
        let now = Int(Date().timeIntervalSince1970)
        var thread = ThreadLayout(width: width, scale: scale, zoom: zoom, now: now)
        let rows = items.map { item in
            switch item {
            case .story(let story): FeedRow(StoryRow(story, width: width, scale: scale, zoom: zoom, now: now))
            case .comment(let comment): FeedRow(thread.comments([comment])[0])
            case .subscription: preconditionFailure("No page lists subscriptions yet")
            }
        }
        let band = path == "/" ? HomeCommunities(stories, width: width, zoom: zoom, now: now) : nil
        return (rows, profile.map { ProfileHeader($0, path: path, width: width, scale: scale, zoom: zoom) }, band)
    }

    @concurrent static func banner(_ info: CommunityInfo?, width: CGFloat, zoom: Zoom) async -> Banner? { info.map { Banner($0, width: width, zoom: zoom) } }

    func stale(_ zoom: Zoom) -> (items: [FeedItem], profile: Profile?, stories: [CommunityStory]) {
        let header = incomingProfile ?? profile
        let section = incomingBand ?? (staging == nil ? band : nil)
        return ((rows.map(\.row) + (staging ?? []).map(\.row) + incoming).filter { $0.zoom != zoom }.map(\.item), header.flatMap { $0.zoom == zoom ? nil : $0.profile },
                section?.zoom == zoom ? [] : section?.stories ?? [])
    }

    func replace(_ fresh: [FeedRow], profile header: ProfileHeader?, band section: HomeCommunities? = nil) {
        shifts.removeAll()
        let fresh = Dictionary(fresh.map { ($0.key, $0) }, uniquingKeysWith: { $1 })
        let offset = scrollView.contentOffset.y, anchor = firstVisible(at: offset)
        let part = anchor < rows.count ? (offset - rowTop(anchor)) / rows[anchor].row.height : 0
        if let section {
            if incomingBand == nil { band = section } else { incomingBand = section }
        }
        if var header {
            if incomingProfile != nil {
                incomingProfile = header
            } else {
                if let name = header.avatar, let source = header.portrait?.source, Sprites.avatars[name] == nil { Sprites.avatars[name] = source }
                header.portrait = nil
                profile = header
            }
        }
        var y = headerHeight
        for i in rows.indices {
            if var row = fresh[rows[i].row.key] {
                row.portrait = nil
                rows[i].row = row
            }
            rows[i].y = y
            y += rows[i].row.height
        }
        if var staged = staging {
            var y = headerHeight
            for i in staged.indices {
                if var row = fresh[staged[i].row.key] {
                    row.portrait = nil
                    staged[i].row = row
                }
                staged[i].y = y
                y += staged[i].row.height
            }
            staging = staged
        }
        incoming = incoming.map { fresh[$0.key] ?? $0 }[...]
        prepared = 0
        if anchor < rows.count, part >= 0, offset > 0 { scrollView.contentOffset.y = rowTop(anchor) + part * rows[anchor].row.height }
    }

    var profileHeader: ProfileHeader? { incomingProfile ?? profile }

    /// A sibling tab takes the same header, so it is ready, and sized alike, before the first slide frame.
    func show(_ path: String, profile header: ProfileHeader) {
        self.path = path
        profile = header.showing(path)
        incomingProfile = profile
        rows = []
        incoming = []
        prepared = 0
        known = []
        visited = []
        next = nil
        message = nil
        pagingFailed = false
        shifts.removeAll()
        contentHeight = bottom
    }

    /// Points the page at another search. Its rows stay until the answer comes.
    func show(_ path: String) {
        self.path = path
        next = nil
        message = nil
        pagingFailed = false
    }

    func append(_ page: [FeedRow], profile header: ProfileHeader?, band section: HomeCommunities?, next: String?) {
        if let section { incomingBand = section }
        if profile == nil, incomingProfile == nil { incomingProfile = header }
        incoming += page.filter { known.insert($0.key).inserted }
        self.next = next.flatMap { visited.insert($0).inserted ? $0 : nil }
        message = rows.isEmpty && incoming.isEmpty ? emptyMessage : nil
    }

    /// A refreshed first page. The old rows stay on screen until the new ones are ready, then swap in one frame.
    func reload(_ page: [FeedRow], profile header: ProfileHeader?, band section: HomeCommunities?, next: String?) {
        generation += 1
        incomingBand = section
        picking = nil
        tip = nil
        known = []
        incoming = page.filter { known.insert($0.key).inserted }[...]
        staging = []
        prepared = 0
        if let header { incomingProfile = header }
        visited = []
        self.next = next.flatMap { visited.insert($0).inserted ? $0 : nil }
        pagingFailed = false
    }

    private var emptyMessage: String? {
        if search != nil { return nil }
        if path.hasPrefix("/u/") { return show == "stories" ? "No stories yet." : show == "comments" ? "No comments yet." : "Nothing here yet." }
        if community != nil, show == "comments" { return "No comments yet." }
        return path == "/comments" ? "Nothing here yet." : "No stories yet."
    }

    /// Rows only appear once their glyphs are in the atlas, so drawing never waits for rasterization.
    private func prepareRows() {
        let deadline = CACurrentMediaTime() + 0.0015
        if var header = incomingProfile {
            let glyphs = header.glyphs
            while prepared < glyphs.count {
                guard CACurrentMediaTime() < deadline else { return }
                let text = glyphs[prepared]
                _ = atlas.shapeLine(text: text.string, role: text.role, sizePt: text.size, scale: scale)
                prepared += 1
            }
            prepared = 0
            if let name = header.avatar {
                if Sprites.avatars[name] == nil { Sprites.avatars[name] = header.portrait?.source }
                Sprites.ready = (name, header.portrait?.image)
                _ = atlas.symbolEntry(name: name, pointSize: header.side, scale: scale, keepsColor: true)
                Sprites.ready = nil
            }
            header.portrait = nil
            profile = header
            incomingProfile = nil
        }
        while var row = incoming.first, CACurrentMediaTime() < deadline {
            switch prepared {
            case row.glyphs.indices:
                let text = row.glyphs[prepared]
                _ = atlas.shapeLine(text: text.string, role: text.role, sizePt: text.size, scale: scale)
            case row.glyphs.count:
                for symbol in row.symbols { _ = atlas.symbolEntry(name: symbol, pointSize: row.zoom.icon(16), scale: scale, keepsColor: true) }
            default:
                if let name = row.avatar {
                    if Sprites.avatars[name] == nil { Sprites.avatars[name] = row.portrait?.source }
                    Sprites.ready = (name, row.portrait?.image)
                    _ = atlas.symbolEntry(name: name, pointSize: row.zoom.icon(30), scale: scale, keepsColor: true)
                    Sprites.ready = nil
                    row.portrait = nil
                }
                incoming.removeFirst()
                if let staged = staging { staging?.append((staged.last.map { $0.y + $0.row.height } ?? headerHeight, row)) } else { rows.append((rowsBottom, row)) }
                prepared = -1
            }
            prepared += 1
        }
        if (staging != nil || incomingBand != nil), incoming.isEmpty, incomingProfile == nil {
            if let section = incomingBand {
                while prepared < section.glyphs.count {
                    guard CACurrentMediaTime() < deadline else { return }
                    let text = section.glyphs[prepared]
                    _ = atlas.shapeLine(text: text.string, role: text.role, sizePt: text.size, scale: scale)
                    prepared += 1
                }
                prepared = 0
            }
            band = incomingBand
            incomingBand = nil
            if let staging {
                rows = staging
                self.staging = nil
            }
            firstPageEnd = rows.count
            shifts.removeAll()
            message = rows.isEmpty && band == nil ? emptyMessage : nil
        }
    }

    private var bandHeight: CGFloat {
        guard let band else { return 0 }
        let closed = band.closedHeight
        return closed + (band.height - closed) * min(1, max(0, foldSpring.value))
    }

    private func rowTop(_ i: Int) -> CGFloat { rows[i].y + (i >= firstPageEnd ? bandHeight : 0) }
    private var bandTop: CGFloat { firstPageEnd < rows.count ? rows[firstPageEnd].y : rowsBottom }
    private var bottom: CGFloat { rowsBottom + bandHeight }
    private var rowsBottom: CGFloat { rows.last.map { $0.y + $0.row.height } ?? headerHeight }

    var isEmpty: Bool { rows.isEmpty && band == nil && incoming.isEmpty && staging == nil }

    func fail(clearing: Bool = false) {
        if clearing {
            generation += 1
            (rows, incoming, staging, next, prepared, firstPageEnd) = ([], [], nil, nil, 0, 0)
            (known, visited) = ([], [])
            shifts.removeAll()
        }
        pagingFailed = true
        if rows.isEmpty { message = "Tap to retry" }
    }

    func retry() {
        guard pagingFailed else { return }
        pagingFailed = false
        message = nil
        loadNext(next ?? path)
    }

    func step(dt: Float, viewportPt: CGSize, safeArea: UIEdgeInsets, now: CFTimeInterval) -> Bool {
        inset = safeArea.top
        let wasPreparing = !incoming.isEmpty || incomingProfile != nil || incomingBand != nil || staging != nil
        prepareRows()
        let sliding = search?.step(dt, width: viewportPt.width, inset: safeArea.top, scrolled: scrollView.contentOffset.y, zoom: zoom) ?? false
        let messageRoom: CGFloat = message != nil ? 160 : showsAnswer ? search?.messageHeight(viewportPt.width) ?? 0 : 0
        foldSpring.target = folded ? 0 : 1
        let springing = spring.step(dt), folding = foldSpring.step(dt)
        contentHeight = bottom + (next == nil || rows.isEmpty ? 0 : Self.pagerHeight)
        let size = CGSize(width: viewportPt.width, height: safeArea.top + contentHeight + push + messageRoom + safeArea.bottom)
        if scrollView.contentSize != size { scrollView.contentSize = size }
        if revealBand {
            if !folding || scrollView.isTracking { revealBand = false }
            if !scrollView.isTracking {
                let target = min(bandTop, bandTop + bandHeight + safeArea.top + safeArea.bottom - viewportPt.height)
                if target > scrollView.contentOffset.y { scrollView.contentOffset.y = target }
            }
        }
        let remaining = size.height - viewportPt.height - scrollView.contentOffset.y
        if let next, !pagingFailed, incoming.isEmpty, staging == nil, incomingBand == nil, remaining < viewportPt.height * 4 { loadNext(next) }
        return stepSelection(now) || sliding || springing || folding || wasPreparing || scrollView.isTracking || scrollView.isDecelerating
    }

    // MARK: Selection

    private var selected: Int?
    private var strength: CGFloat = 0
    private var fade: (from: CGFloat, start: CFTimeInterval)?
    var transition: (() -> CGFloat)?

    func reselect() {
        transition = nil
        fade = nil
        strength = 1
    }

    func deselect() {
        transition = nil
        fade = (strength, CACurrentMediaTime())
    }

    private func stepSelection(_ now: CFTimeInterval) -> Bool {
        guard selected != nil else { return false }
        if let transition {
            strength = 1 - transition()
        } else if let fade {
            let t = min(1, max(0, now - fade.start) / 0.35)
            strength = fade.from * (1 - t)
            if t == 1 {
                selected = nil
                self.fade = nil
            }
        } else {
            return false
        }
        return true
    }

    private func index(_ id: String, _ prefix: String) -> Int? {
        guard id.hasPrefix(prefix + ".") else { return nil }
        return Int(id.dropFirst(prefix.count + 1))
    }

    func scrollCode(_ block: CodeBlock, to offset: CGFloat) { shifts[block.id, default: [:]][block.index] = offset }

    private func shifts(_ id: String, _ ink: Ink) -> [CGFloat] { ink.codes.indices.map { shifts[id]?[$0] ?? 0 } }

    func selectable(_ id: String) -> Selectable? {
        guard let i = index(id, "row"), rows.indices.contains(i), case .comment(let c) = rows[i].row.body, !c.body.codes.isEmpty else { return nil }
        let y = inset + push + rowTop(i) + rows[i].row.commentTop + c.headingHeight + CommentLayout.gap
        return Selectable(frame: CGRect(x: 0, y: y, width: scrollView.bounds.width, height: c.bodyHeight), ink: c.body, shifts: shifts(id, c.body),
                          text: { ThreadLayout.text(c.comment.markdown, story: false, x: c.contentX, width: c.right - c.contentX, zoom: c.zoom) })
    }

    func browsed(_ id: String) {
        if let i = index(id, "row"), i < rows.count, case .story(let row) = rows[i].row.body { Visited.insert(row.id) }
    }

    func handleTap(id: String, pointPt: CGPoint) {
        if let search, !search.isOpen || search.tap(id) { return }
        if Dropdown.tap(id, go: tab) { return }
        let parts = id.split(separator: ".")
        let shown = tip?.key ?? picking
        if !["react", "pick", "picker"].contains(parts.first) { picking = nil }
        tip = nil
        if let shown, parts.first == "row", let i = parts.last.flatMap({ Int($0) }), i < rows.count, rows[i].row.key == shown { return }
        switch parts.first {
        case "badge":
            guard parts.count == 3, let i = Int(parts[1]), i < rows.count, let n = Int(parts[2]) else { return }
            tip = (rows[i].row.key, n)
            return
        case "up", "down":
            guard let i = parts.last.flatMap({ Int($0) }), i < rows.count else { return }
            let up = parts[0] == "up"
            switch rows[i].row.item {
            case .story(let story): vote(story.id, .arrow(up: up, story.ballot), {})
            case .comment(let comment): vote(comment.id, .arrow(up: up, comment.ballot), {})
            case .subscription: break
            }
            return
        case "react":
            guard let i = parts.last.flatMap({ Int($0) }), i < rows.count else { return }
            picking = picking == rows[i].row.key ? nil : rows[i].row.key
            if picking != nil { Haptics.pick(scrollView) }
            return
        case "pick":
            guard parts.count == 3, let i = Int(parts[1]), i < rows.count, case .comment(let c) = rows[i].row.item,
                  let kind = ReactionKind(rawValue: String(parts[2])) else { return }
            guard choosing == nil else { return }
            choosing = kind
            let key = rows[i].row.key
            return vote(c.id, .react(kind)) { [weak self] in if self?.picking == key { self?.picking = nil } }
        case "picker": return
        default: break
        }
        switch id {
        case "login": return logIn()
        case "account": return showAccount()
        case "community": return tab(tabs[0])
        case "homeFold":
            folded.toggle()
            UserDefaults.standard.set(folded, forKey: "home-communities-folded")
            revealBand = !folded
            return
        case "info":
            spring.target = spring.target == 0 ? 1 : 0
            return
        case "subscribe": return subscribe()
        case "retry": return retry()
        case "more":
            if let next, incomingBand == nil, staging == nil { loadNext(next) }
            return
        default: break
        }
        if let n = index(id, "tab"), n < tabs.count { return tab(tabs[n]) }
        if let n = index(id, "ptab"), let profile, n < profile.tabs.count { return tab(profile.tabs[n].path) }
        if let n = index(id, "founder"), let banner, n < banner.founders.count { return go(Site.profile(banner.founders[n].founder.name)) }
        if let url = links[id] { return go(url) }
        guard let i = index(id, "row"), i < rows.count else { return }
        switch rows[i].row.body {
        case .story:
            selected = rows[i].row.key
            reselect()
        case .comment(let row):
            guard row.comment.source?.storyID != nil else { return }
        }
        open(rows[i].row.item)
    }

    /// The items a vote changed, ready for a fresh layout.
    func revised(_ id: Int, _ result: VoteResult) -> [FeedItem] {
        (rows.map(\.row) + incoming).compactMap { row in
            switch row.item {
            case .story(var story) where story.id == id:
                story.score = result.score
                story.ballot = result.ballot
                return .story(story)
            case .comment(var comment) where comment.id == id:
                comment.apply(result)
                return .comment(comment)
            default: return nil
            }
        }
    }

    func menu(for id: String) -> Menu? {
        if let url = links[id] { return Menu(items: [.opener(id, url), .copyLink(url), .share(url)]) }
        guard let i = index(id, "row"), i < rows.count else { return nil }
        switch rows[i].row.body {
        case .story(let row):
            let story = row.story, link = Site.item(story.id)
            return Menu(items: [.open] + (story.url.flatMap(URL.init(string:)).map { [.browse($0)] } ?? []) + [.copyLink(link), .share(link)])
        case .comment(let row):
            let text: [Menu.Item] = row.live ? [.copyText(row.body.plain.trimmingCharacters(in: .whitespacesAndNewlines))] : []
            let link = row.comment.source?.storyID.map { Site.comment(row.id, story: $0) }
            guard let link else { return text.isEmpty ? nil : Menu(items: text) }
            return Menu(items: [.open] + text + [.copyLink(link), .share(link)])
        }
    }

    func buildScene(ctx: RenderContext, viewportPt: CGSize, safeArea: UIEdgeInsets, scale: Float, isLightMode: Bool, activeTouchPt: CGPoint?, pressedID: String?) {
        let offset = search?.offset(scrollView.contentOffset.y) ?? scrollView.contentOffset.y
        draw(ctx, viewportPt, top: safeArea.top - offset, isLightMode: isLightMode, pressedID: pressedID)
        let past = Float(min(1, max(0, (offset - toolbarHeight) / 30)))
        Masthead.edge(ctx, safeArea: safeArea, offset: offset, tint: Theme.night + (ctx.clearColor - Theme.night) * past)
    }

    func draw(_ ctx: RenderContext, _ viewportPt: CGSize, top: CGFloat, isLightMode: Bool, pressedID: String?) {
        var pen = Pen(ctx: ctx, theme: isLightMode ? .light : .dark, pressed: pressedID)
        let width = viewportPt.width
        ctx.clearColor = pen.theme.paper
        if top > 0 { pen.fill(CGRect(x: 0, y: 0, width: width, height: top), Theme.night) }
        if let search, ctx.pagePt == nil {
            pen = search.draw(pen, viewportPt, top: top, isLightMode: isLightMode, toolbar: zoom)
        } else if ctx.pagePt == nil {
            if top + toolbarHeight + push > -pen.margin { pen.toolbar(width: width, y: top, zoom: zoom, toolbar) }
            if let profile, top + headerHeight > -pen.margin { draw(profile, pen, width, top + toolbarHeight) }
        }
        let chromeTop = top, top = top + push

        if let band, bandTop + top + bandHeight > -pen.margin, bandTop + top < viewportPt.height + pen.margin {
            band.draw(pen, y: bandTop + top, open: !folded && bandHeight >= band.bar + 3, visible: bandHeight) { id, url, rect, label, pen in
                link(id, url, rect, label: label, pen)
            }
        }
        for i in firstVisible(at: -top - pen.margin)..<rows.count {
            let y = rowTop(i), row = rows[i].row
            if y + top > viewportPt.height + pen.margin { break }
            let rect = CGRect(x: 0, y: y + top, width: width, height: row.height), id = "row.\(i)"
            switch row.body {
            case .story(let story):
                let isVisited = Visited.contains(story.id), author = story.story.author
                draw(story, pen, width, y + top, isVisited: isVisited, id: String(i))
                pen.hit(id, rect, label: row.label, value: isVisited ? "visited" : nil, radius: 0)
                if let rect = story.author { link("author.\(i)", Site.profile(author.name), rect.offsetBy(dx: 0, dy: y + top), label: author.name, pen) }
                if let rect = story.tag, let name = story.story.community { link("tag.\(i)", Site.community(name), rect.offsetBy(dx: 0, dy: y + top), label: "/" + name, pen) }
            case .comment(let comment):
                draw(comment, row, i, pen, width, y + top)
                let opens = comment.comment.source?.storyID != nil
                pen.hit(id, rect, role: opens ? .button : .staticText, label: row.label, isInteractive: opens, radius: 0)
            }
            if row.key == selected, pressedID != id { pen.highlight(rect, strength: Float(strength)) }
        }
        if let key = picking, let i = rows.firstIndex(where: { $0.row.key == key }), case .comment(let c) = rows[i].row.body {
            let y = rowTop(i) + top + rows[i].row.commentTop + c.headingHeight + CommentLayout.gap + c.bodyHeight
            pen.reactionPicker(c, reactionsTop: y, ceiling: inset + 8, id: String(i), choosing: choosing)
        }
        if let tip, let i = rows.firstIndex(where: { $0.row.key == tip.key }), case .comment(let c) = rows[i].row.body {
            pen.reactionTip(c, tip.n, reactionsTop: rowTop(i) + top + rows[i].row.commentTop + c.headingHeight + CommentLayout.gap + c.bodyHeight)
        }
        if next != nil, !rows.isEmpty {
            let label = pagingFailed ? "Tap to retry" : "More →"
            pen.text(label, x: 25, middle: contentHeight - 25 + top, .mono, zoom.bar(13), pen.theme.active)
            pen.hit(pagingFailed ? "retry" : "more", CGRect(x: 0, y: bottom + top, width: width, height: Self.pagerHeight),
                    label: pagingFailed ? "Retry loading more" : "Load more", radius: 0)
        }
        if let search, showsAnswer { search.drawMessage(pen, width: width, y: top + headerHeight) }
        if let message {
            let rect = CGRect(x: 0, y: top + contentHeight, width: width, height: 160)
            pen.hit("retry", rect, role: pagingFailed ? .button : .staticText, label: message, isInteractive: pagingFailed)
            let size = zoom.bar(15), w = atlas.measureWidth(text: message, role: .monoMedium, sizePt: size)
            pen.text(message, x: (width - w) / 2, middle: rect.midY, .monoMedium, size, pen.theme.muted)
        }
        if ctx.pagePt == nil, !isProfile, search?.isOpen != false {
            pen.dropdowns(width: width, tabs: chromeTop + 40 + (community == nil ? 0 : Banner.closed) + details, height: viewportPt.height, zoom: zoom, path: path)
        }
    }

    private var showsAnswer: Bool { search != nil && message == nil && rows.isEmpty && incoming.isEmpty && staging == nil }

    var toolbar: Toolbar { Toolbar(selected: selectedTab.map(CGFloat.init), community: community, banner: bannerState, showsTabs: !isProfile) }
    var chromeHeight: CGFloat { toolbarHeight + push }
    var chromeReach: CGFloat { max(headerHeight, toolbarHeight + 30) + push }
    var chromeBottom: CGFloat { headerHeight + push }

    private var bannerState: Pen.BannerState? {
        guard let community else { return nil }
        let subscription: Pen.Subscription = switch Session.shared.state {
        case .member(let account): account.followed.contains(community.name) ? .on : .off
        default: .guest
        }
        return Pen.BannerState(layout: banner, open: spring.value, subscription: subscription, busy: subscribing)
    }

    func sliding() {
        spring = Spring()
    }

    func chrome(_ ctx: RenderContext, _ viewportPt: CGSize, top: CGFloat, isLightMode: Bool, pressedID: String?, tab: CGFloat) {
        let pen = Pen(ctx: ctx, theme: isLightMode ? .light : .dark, pressed: pressedID), width = viewportPt.width
        if top + toolbarHeight + push > -pen.margin {
            var state = toolbar
            if selectedTab != nil { state.selected = tab }
            pen.toolbar(width: width, y: top, zoom: zoom, state)
        }
        if let profile, top + headerHeight > -pen.margin { draw(profile, pen, width, top + toolbarHeight, tab: tab) }
    }

    private func link(_ id: String, _ url: URL, _ rect: CGRect, label: String, _ pen: Pen, z: Int = 1) {
        links[id] = url
        pen.hit(id, rect, role: .link, label: label, z: z, radius: 4)
    }

    private func firstVisible(at offset: CGFloat) -> Int {
        var low = 0, high = rows.count
        while low < high {
            let middle = (low + high) / 2
            if rowTop(middle) + rows[middle].row.height <= offset { low = middle + 1 } else { high = middle }
        }
        return low
    }

    private func draw(_ header: ProfileHeader, _ pen: Pen, _ width: CGFloat, _ y: CGFloat, tab: CGFloat? = nil) {
        let theme = pen.theme, zoom = header.zoom
        pen.fill(CGRect(x: 0, y: y, width: width, height: header.height - 1), theme.tint)
        pen.fill(CGRect(x: 0, y: y + header.bar, width: width, height: 1), theme.line)
        pen.fill(CGRect(x: 0, y: y + header.height - 1, width: width, height: 1), theme.line)
        if let avatar = header.avatar { pen.image(avatar, header.side, at: CGPoint(x: 14 + header.side / 2, y: y + 17 + header.side / 2)) }
        pen.ink(header.ink, dy: y)
        if let coin = header.coin { pen.image("coin", zoom.icon(16), at: CGPoint(x: coin.x, y: y + coin.y)) }
        if let external = header.external { pen.icon(.external, zoom.icon(16), at: CGPoint(x: external.x, y: y + external.y), theme.active) }
        if let selected = tab ?? header.tabs.firstIndex(where: \.current).map(CGFloat.init) {
            pen.tabs(header.tabs.map { ($0.title, $0.line.minX, y + $0.middle) }, .semibold, zoom.bar(14), current: header.tabs.firstIndex(where: \.current), selected: selected)
            if let line = Pen.slide(header.tabs.map(\.line), to: selected) { pen.fill(line.offsetBy(dx: 0, dy: y), theme.ink) }
        }
        pen.hit("profile", CGRect(x: 0, y: y, width: width, height: header.bar), role: .heading, label: header.label, isInteractive: false)
        if let bio = header.bio, let text = header.profile.bio { pen.hit("bio", bio.offsetBy(dx: 0, dy: y), role: .staticText, label: text, isInteractive: false) }
        for link in header.ink.links { self.link("plink.\(link.id)", link.url, link.rect.offsetBy(dx: 0, dy: y), label: link.label, pen) }
        for (n, tab) in header.tabs.enumerated() {
            pen.hit("ptab.\(n)", tab.rect.offsetBy(dx: 0, dy: y), role: .tab, label: tab.title, radius: 0, isSelected: tab.current)
        }
    }

    private func draw(_ c: CommentLayout, _ row: FeedRow, _ i: Int, _ pen: Pen, _ width: CGFloat, _ y: CGFloat) {
        pen.fill(CGRect(x: 0, y: y + row.height - 1, width: width, height: 1), pen.theme.line)
        pen.ink(row.source, dy: y)
        for source in row.source.links { link("source.\(i)", source.url, source.rect.offsetBy(dx: 0, dy: y), label: source.label, pen) }
        let top = y + row.commentTop
        pen.commentHead(c, top: top, id: String(i))
        if let rect = c.author, let name = c.comment.author?.name { link("author.\(i)", Site.profile(name), rect.offsetBy(dx: 0, dy: top), label: name, pen) }
        let bodyTop = top + c.headingHeight + CommentLayout.gap
        pen.ink(c.body, dy: bodyTop, shifts: shifts("row.\(i)", c.body))
        for body in c.body.links { link("link.\(i).\(body.id)", body.url, body.rect.offsetBy(dx: 0, dy: bodyTop), label: body.label, pen, z: 2) }
        if c.live { pen.commentFooter(c, top: bodyTop + c.bodyHeight, share: false, picking: picking == row.key, id: String(i)) }
    }

    private func draw(_ row: StoryRow, _ pen: Pen, _ width: CGFloat, _ y: CGFloat, isVisited: Bool, id: String) {
        let theme = pen.theme, zoom = row.zoom, left = row.left
        if row.isPinned {
            let badge = CGRect(origin: CGPoint(x: left, y: y + 12.1), size: row.badgeSize)
            pen.fill(CGRect(x: 0, y: y, width: width, height: row.height - 1), theme.tint)
            pen.fill(CGRect(x: 0, y: y, width: 3, height: row.height - 1), theme.active)
            pen.fill(badge, Theme.sun)
            pen.icon(.pin, zoom(13), at: CGPoint(x: left + zoom(10.5), y: badge.midY), Theme.night)
            pen.text("Pinned", x: left + zoom(20), middle: badge.midY, .monoBold, zoom(12), Theme.night)
        }
        pen.fill(CGRect(x: 0, y: y + row.height - 1, width: width, height: 1), theme.line)

        pen.votes(row.score, row.story.ballot, zoom, x: zoom.icon(21), top: y + zoom.icon(22), step: 24, id: id)

        if let badge = row.moderator { pen.fill(badge.offsetBy(dx: 0, dy: y), theme.active) }
        for text in row.texts {
            let color = switch text.tone {
            case .ink: isVisited ? theme.muted : theme.ink
            case .muted: theme.muted
            case .active: theme.active
            case .paper: theme.paper
            }
            pen.text(text.string, x: text.x, baseline: y + text.baseline, text.role, text.size, color)
        }
        if let avatar = row.avatar { pen.image(avatar, zoom.icon(30), at: CGPoint(x: row.avatarCenter.x, y: y + row.avatarCenter.y)) }

        if let footer = row.footer {
            pen.icon(.bubble, zoom.icon(16), at: CGPoint(x: left + zoom.icon(8), y: y + footer), theme.muted)
            pen.text(row.comments, x: left + zoom.icon(22), middle: y + footer, .monoMedium, zoom.icon(12), theme.muted)
            pen.icon(.save, zoom.icon(16), at: CGPoint(x: left + zoom.icon(70), y: y + footer), theme.muted, opacity: 0.78)
            return
        }
        let middle = y + (row.height - 1) / 2
        pen.icon(.bubble, zoom.icon(16), at: CGPoint(x: width - zoom.icon(63.5), y: middle - zoom.icon(7)), theme.muted)
        pen.centered(row.comments, x: width - zoom.icon(63.5), middle: middle + zoom.icon(9), zoom.icon(12), theme.muted)
        pen.icon(.save, zoom.icon(16), at: CGPoint(x: width - zoom.icon(19), y: middle - zoom.icon(7)), theme.muted, opacity: 0.78)
    }
}

struct Pen {
    let ctx: RenderContext
    let theme: Theme
    var pressed: String?
    var alpha: Float = 1
    var clip: CGRect?
    var layer = RenderLayer.baseChrome
    let margin: CGFloat

    init(ctx: RenderContext, theme: Theme, pressed: String?) {
        self.ctx = ctx
        self.theme = theme
        self.pressed = pressed
        margin = UIAccessibility.isVoiceOverRunning ? ctx.viewportPt.height : 0
    }

    func hit(_ id: String, _ rect: CGRect, role: AXRole = .button, label: String = "", value: String? = nil, z: Int = 0,
             isInteractive: Bool = true, highlights: Bool = true, radius: Float = 6, tint: Color? = nil, isSelected: Bool = false) {
        ctx.registerHit(HitRegion(id: id, rectPt: rect, clipRectPt: clip, zOrder: z, role: role, label: label, value: value,
                                  isSelected: isSelected, isEnabled: alpha > 0.5, isInteractive: isInteractive))
        if isInteractive, highlights, pressed == id { highlight(rect, radius: radius, tint: tint) }
    }

    func highlight(_ rect: CGRect, radius: Float = 0, tint: Color? = nil, strength: Float = 1) {
        ctx.addRect(rect, radiusPt: radius, fill: tint ?? theme.active, opacity: 0.16 * alpha * strength, clipPt: clip)
    }

    func fill(_ rect: CGRect, _ color: Color, layer: RenderLayer? = nil) {
        ctx.addRect(rect, fill: color, opacity: alpha, clipPt: clip, layer: layer ?? self.layer)
    }

    func text(_ string: String, x: CGFloat, baseline: CGFloat, _ role: FontRole, _ size: CGFloat, _ color: Color) {
        let ascent = CTFontGetAscent(ctx.atlas.font(role: role, sizePt: size))
        ctx.drawText(string, xPt: Float(x), yPt: Float(baseline - ascent), role: role, sizePt: size, color: color, opacity: alpha, clipPt: clip, layer: layer)
    }

    func text(_ string: String, x: CGFloat, middle: CGFloat, _ role: FontRole, _ size: CGFloat, _ color: Color) {
        let cap = CTFontGetCapHeight(ctx.atlas.font(role: role, sizePt: size))
        text(string, x: x, baseline: middle + cap / 2, role, size, color)
    }

    func centered(_ string: String, x: CGFloat, middle: CGFloat, _ size: CGFloat, _ color: Color) {
        let width = ctx.atlas.measureWidth(text: string, role: .monoMedium, sizePt: size)
        text(string, x: x - width / 2, middle: middle, .monoMedium, size, color)
    }

    /// The site's arrows: the voted one lit, the other dimmed, both dimmed on the viewer's own post, only the up arrow once voting closes.
    func votes(_ score: String, _ ballot: Ballot, _ zoom: Zoom, x: CGFloat, top: CGFloat, step: CGFloat, id: String? = nil) {
        let lit = ballot.mark == .up ? theme.voted : ballot.mark == .down ? theme.active : theme.muted
        let up = CGPoint(x: x, y: top), down = CGPoint(x: x, y: top + zoom.icon(step * 2))
        let dim: (up: Bool, down: Bool) = ballot.state == .disabled ? (true, true) : (ballot.mark == .down, ballot.mark == .up)
        icon(.up, zoom.icon(18), at: up, ballot.mark == .up ? lit : theme.muted, opacity: dim.up ? 0.5 : 1)
        centered(score, x: x, middle: top + zoom.icon(step), zoom.icon(12), lit)
        if ballot.state != .locked || ballot.mark != nil {
            icon(.down, zoom.icon(18), at: down, ballot.mark == .down ? lit : theme.muted, opacity: dim.down ? 0.5 : 1)
        }
        guard let id else { return }
        let size = CGSize(width: zoom.icon(36), height: zoom.icon(step))
        func rect(_ p: CGPoint) -> CGRect { CGRect(x: p.x - size.width / 2, y: p.y - size.height / 2, width: size.width, height: size.height) }
        switch ballot.state {
        case .guest:
            hit("up.\(id)", rect(up), label: "Log in to upvote", z: 3, radius: 4)
            hit("down.\(id)", rect(down), label: "Log in to downvote", z: 3, radius: 4)
        case .open:
            hit("up.\(id)", rect(up), label: "Upvote for 2 streetcred", z: 3, radius: 4)
            hit("down.\(id)", rect(down), label: "Downvote for \(ballot.cost) streetcred", z: 3, radius: 4)
        case .undo:
            let undo = ballot.mark == .down ? "down" : "up"
            hit("\(undo).\(id)", rect(ballot.mark == .down ? down : up), label: "Undo vote for a refund of \(ballot.cost) streetcred", z: 3, radius: 4)
        case .locked, .disabled: break
        }
    }

    func icon(_ icon: Icon, _ size: CGFloat, at center: CGPoint, _ color: Color, opacity: Float = 1) {
        ctx.drawSymbol(icon.rawValue, centerXPt: Float(center.x), centerYPt: Float(center.y), pointSize: size, color: color, opacity: opacity * alpha, clipPt: clip, layer: layer)
    }

    func image(_ name: String, _ size: CGFloat, at center: CGPoint) {
        ctx.drawSymbol(name, centerXPt: Float(center.x), centerYPt: Float(center.y), pointSize: size, color: Color(0xffffff), opacity: alpha, clipPt: clip, layer: layer, keepsColor: true)
    }
}

/// What a page's toolbar shows. Pushed pages keep only the top row.
struct Toolbar {
    var selected: CGFloat?
    var community: (name: String, mark: (rects: [CGRect], width: Int))?
    var banner: Pen.BannerState?
    var showsTabs = true
}

extension Pen {
    private func account(_ account: Account, width: CGFloat, y: CGFloat) {
        let balance = String(account.balance), middle = y + 19.5
        image("coin", 16, at: CGPoint(x: width - 21, y: middle))
        var x = width - 33 - ctx.atlas.measureWidth(text: balance, role: .monoMedium, sizePt: 13)
        text(balance, x: x, middle: middle, .monoMedium, 13, Theme.mint)
        let room = Int((x - 7 - 190) / ctx.atlas.measureWidth(text: "0", role: .monoMedium, sizePt: 13))
        let name = account.name.count > room ? account.name.prefix(max(0, room - 1)) + "…" : account.name
        x -= 7 + ctx.atlas.measureWidth(text: name, role: .monoMedium, sizePt: 13)
        text(name, x: x, middle: middle, .monoMedium, 13, Theme.nightText)
        if let avatar = account.avatar {
            let key = "avatar\(avatar.hashValue)"
            if Sprites.avatars[key] == nil { Sprites.avatars[key] = avatar }
            x -= 35
            image(key, 28, at: CGPoint(x: x + 14, y: middle))
        }
        hit("account", CGRect(x: x - 6, y: y, width: width - x + 6, height: 39), label: account.name, value: "\(balance) streetcred", radius: 0, tint: Theme.nightText)
    }

    static func toolbarHeight(community: Bool, tabs: Bool = true) -> CGFloat { (tabs ? 79 : 40) + (community ? Banner.closed : 0) }

    /// The rect a selection underline covers at a fractional tab position.
    static func slide(_ rects: [CGRect], to position: CGFloat?) -> CGRect? {
        guard let position, !rects.isEmpty else { return nil }
        let p = min(max(0, position), CGFloat(rects.count - 1)), low = Int(p), t = p - CGFloat(low), a = rects[low], b = rects[min(low + 1, rects.count - 1)]
        return CGRect(x: a.minX + (b.minX - a.minX) * t, y: a.minY + (b.minY - a.minY) * t, width: a.width + (b.width - a.width) * t, height: a.height + (b.height - a.height) * t)
    }

    struct BannerState {
        var layout: Banner?
        var open: CGFloat
        var subscription: Subscription
        var busy: Bool
    }

    /// While search is open, `searching` fades the page's own parts out: the banner folds away and Cancel takes over from search and Submit.
    func toolbar(width: CGFloat, y: CGFloat, zoom: Zoom, _ state: Toolbar, searching: CGFloat? = nil, highlights: Bool = true) {
        let pen = self, atlas = ctx.atlas, rest = 1 - (searching ?? 0)
        let banner = state.community == nil ? 0 : Banner.closed + (state.banner?.layout?.extra ?? 0) * max(0, state.banner?.open ?? 0)
        pen.fill(CGRect(x: 0, y: y, width: width, height: Pen.toolbarHeight(community: false, tabs: state.showsTabs) + banner * rest), Theme.night)
        pen.fill(CGRect(x: 0, y: y + 39, width: width, height: 1), Theme.nightLine)

        var idle = pen, cancel = pen
        idle.alpha *= Float(max(0, 2 * rest - 1))
        cancel.alpha *= Float(max(0, 1 - 2 * rest))
        if searching != nil {
            cancel.icon(.close, 16, at: CGPoint(x: 27, y: y + 19.5), Theme.sun)
            cancel.text("Cancel", x: 43, middle: y + 19.5, .monoMedium, 13, Theme.sun)
            pen.hit("search", CGRect(x: 6, y: y, width: 98, height: 39), label: "Cancel search", highlights: highlights, radius: 0, tint: Theme.nightText)
        } else {
            pen.hit("search", CGRect(x: 6, y: y, width: 42, height: 39), label: "Search stories", radius: 0, tint: Theme.nightText)
        }
        idle.icon(.search, 18, at: CGPoint(x: 27, y: y + 19.5), Theme.nightText)
        idle.fill(CGRect(x: 58, y: y + 9, width: 84.2, height: 25), Theme.sunShadow)
        idle.fill(CGRect(x: 56, y: y + 7, width: 84.2, height: 25), Theme.sun)
        idle.icon(.plus, 16, at: CGPoint(x: 69, y: y + 19.5), Theme.night)
        idle.text("Submit", x: 84, middle: y + 19.5, .monoMedium, 13, Theme.night)
        switch Session.shared.state {
        case .guest:
            let login = atlas.measureWidth(text: "Log in", role: .monoMedium, sizePt: 13)
            pen.text("Log in", x: width - 13 - login, middle: y + 19.5, .monoMedium, 13, Theme.nightText)
            pen.hit("login", CGRect(x: width - 26 - login, y: y, width: 26 + login, height: 39), label: "Log in", radius: 0, tint: Theme.nightText)
        case .pending: break
        case .member(let account): pen.account(account, width: width, y: y)
        }

        var tabs = y + 40
        if let community = state.community {
            let shown = banner * rest
            var pen = pen
            if searching != nil { pen.clip = CGRect(x: 0, y: tabs, width: width, height: shown) }
            if shown > 0 {
                _ = pen.banner(community, state.banner?.layout, open: state.banner?.open ?? 0, subscription: state.banner?.subscription ?? .guest, busy: state.banner?.busy ?? false,
                               width: width, y: tabs + shown - banner)
            }
            tabs += shown
        }
        guard state.showsTabs else { return }

        let menu = !Dropdown.followed.isEmpty, row = Pen.tabRow(width: width, zoom: zoom, atlas: atlas, menu: menu), size = row.size, gap = row.gap
        var lines: [CGRect] = []
        for (i, tab) in Pen.tabTitles.enumerated() {
            let x = row.x[i], w = row.width[i], lit = Float(max(0, 1 - abs((state.selected ?? -9) - CGFloat(i))) * rest)
            let isOpen = menu && i == 3 && Dropdown.open == .communities
            if state.community != nil, rest > 0, i == 3 { pen.fill(CGRect(x: x - gap / 2, y: tabs + 12.5, width: 1, height: 14), Theme.night + (Theme.tabDivider - Theme.night) * Float(rest)) }
            pen.text(tab, x: x, middle: tabs + 19.5, .monoMedium, size, isOpen ? Color(0xffffff) : Theme.nightText + (Theme.sun - Theme.nightText) * lit)
            let rect = CGRect(x: x - gap / 2, y: tabs, width: w + gap, height: 39), isSelected = searching == nil && state.selected.map { Int($0.rounded()) } == i
            if menu, i == 3 {
                let chevron = 16 * size / 13
                pen.icon(isOpen ? .chevronUp : .chevron, chevron, at: CGPoint(x: x + w - chevron / 2 + 3 * size / 13, y: tabs + 19.5), Dropdown.chevron)
                pen.hit("dropdown.communities", rect, role: .popUpButton, label: tab, value: isOpen ? "expanded" : "collapsed", radius: 0, tint: Theme.nightText, isSelected: isSelected)
            } else {
                pen.hit("tab.\(i)", rect, role: .tab, label: tab, radius: 0, tint: Theme.nightText, isSelected: isSelected)
            }
            lines.append(CGRect(x: x, y: tabs + 36, width: w, height: 3))
        }
        if let line = Pen.slide(lines, to: state.selected), rest > 0 {
            var pen = pen
            pen.alpha *= Float(rest)
            pen.fill(line, Theme.sun)
        }

        let mode = Appearance.current, isOpen = Dropdown.open == .theme, light = theme.paper == Theme.light.paper
        pen.icon(light ? .sun : .moon, 18, at: CGPoint(x: width - 22, y: tabs + 19.5), isOpen ? Theme.sun : Theme.nightText)
        pen.hit("dropdown.theme", CGRect(x: width - 42, y: tabs, width: 40, height: 39), role: .popUpButton,
                label: "Theme: " + mode.title + (mode == .system ? light ? " (light)" : " (dark)" : ""), value: isOpen ? "expanded" : "collapsed", radius: 0, tint: Theme.nightText)
    }
}
