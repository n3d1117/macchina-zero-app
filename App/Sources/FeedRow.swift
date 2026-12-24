import CoreText
import MZCore
#if os(macOS)
import AppKit
#else
import UIKit
#endif
import ZeroKitCore

nonisolated enum Site {
    static func item(_ id: Int) -> URL { MZClient.site.appending(path: "item/\(id)") }
    static func comment(_ id: Int, story: Int) -> URL { URL(string: "#c\(id)", relativeTo: item(story))!.absoluteURL }
    static func profile(_ name: String) -> URL { MZClient.site.appending(path: "u/\(name)") }
    static func community(_ name: String) -> URL { name.isEmpty ? MZClient.site : MZClient.site.appending(path: "s/\(name)") }
    static func privacy(_ section: String) -> URL { URL(string: "/privacy#" + section, relativeTo: MZClient.site)!.absoluteURL }
    static func scope(_ name: String) -> String { name.isEmpty ? "Home" : "/" + name }
}

nonisolated struct FeedRow {
    enum Body {
        case story(StoryRow)
        case comment(CommentLayout)
        case subscription(SubscriptionRow)
    }

    /// Where a reply sits in the inbox's branches.
    struct Place {
        var isFirst = false
        var isLast = true
        var parent: String?
    }

    typealias Entry = (item: FeedItem, place: Place)

    static func entries(_ items: [FeedItem]) -> [Entry] {
        func depth(_ i: Int) -> Int { if i < items.count, case .comment(let c) = items[i] { c.depth } else { 0 } }
        var names: [Int: String] = [:]
        return items.indices.map { i in
            guard case .comment(let c) = items[i] else { return (items[i], Place()) }
            names[c.id] = c.author?.name
            return (items[i], Place(isFirst: c.depth > 0 && depth(i - 1) < c.depth, isLast: depth(i + 1) == 0, parent: c.parentID.flatMap { names[$0] }))
        }
    }

    let body: Body
    let key: Int
    let zoom: Zoom
    let height: CGFloat
    let glyphs: [StoryRow.Text]
    let symbols: [String]
    let avatar: String?
    var portrait: (source: Avatar, image: CGImage?)?
    let label: String
    private(set) var source = Ink()
    private(set) var commentTop: CGFloat = 0
    private(set) var place = Place()
    private(set) var more: CGRect?

    var item: FeedItem {
        switch body {
        case .story(let row): .story(row.story)
        case .comment(let row): .comment(row.comment)
        case .subscription(let row): .subscription(row.subscription)
        }
    }

    init(_ row: SubscriptionRow) {
        body = .subscription(row)
        key = row.subscription.id
        zoom = row.zoom
        height = row.height
        avatar = nil
        label = row.subscription.title
        glyphs = row.ink.texts
        symbols = []
    }

    init(_ row: StoryRow) {
        var row = row
        portrait = row.portrait
        row.portrait = nil
        body = .story(row)
        key = row.id
        zoom = row.zoom
        height = row.height
        avatar = row.avatar
        label = row.label
        let size = row.zoom.icon(12)
        glyphs = row.texts + [row.score, row.comments].map { StoryRow.Text(string: $0, x: 0, baseline: 0, role: .monoMedium, size: size, tone: .muted) }
        symbols = []
    }

    init(_ row: CommentLayout, _ place: Place = Place()) {
        var row = row
        self.place = place
        portrait = row.portrait
        row.portrait = nil
        body = .comment(row)
        key = -row.id - 1
        zoom = row.zoom
        avatar = row.avatar
        var flow = Flow(row.zoom)
        flow.y = 15
        if let source = row.comment.source {
            flow.line([Markdown.Span(text: source.title, link: source.storyID.map(Site.item))], x: row.contentX, width: row.measure,
                      tone: .active, size: 13, leading: 19.5)
        }
        self.source = flow.ink
        commentTop = row.depth > 0 ? place.isFirst ? 8 : 14 : flow.y + 8
        var end = commentTop + row.height(collapsed: false)
        if let more = row.comment.more {
            let left = (row.zoom.isWide ? 19 : 3) + row.zoom.icon(40), size = row.zoom(13)
            self.more = CGRect(x: left, y: end + 6, width: Fonts.width(more, .medium, size), height: size * 1.5)
            end += size * 1.5 + 9
        }
        height = end + (place.isLast ? 7 : 0)
        label = [row.comment.source.map { "On \($0.title)" }, row.label, row.body.plain.trimmingCharacters(in: .whitespacesAndNewlines),
                 row.reactions.isEmpty ? nil : row.reactionsLabel]
            .compactMap(\.self).joined(separator: ". ")
        let size = row.zoom.icon(12)
        glyphs = flow.ink.texts + row.heading.texts + row.body.texts
            + ([row.score] + row.reactions.map(\.count)).map { StoryRow.Text(string: $0, x: 0, baseline: 0, role: .monoMedium, size: size, tone: .muted) }
        symbols = row.reactions.map(\.icon)
    }
}

nonisolated struct ProfileHeader {
    struct Tab {
        let title, path: String
        let rect, line: CGRect
        let middle: CGFloat
        var current: Bool
    }

    let profile: Profile?
    let zoom: Zoom
    let avatar: String?
    var portrait: (source: Avatar, image: CGImage?)?
    private(set) var ink = Ink()
    private(set) var coin: CGPoint?
    private(set) var external: CGPoint?
    private(set) var bar: CGFloat = 0
    private(set) var bio: CGRect?
    private(set) var edit: CGRect?
    private(set) var tabs: [Tab] = []
    private(set) var trailing: Tab?
    private(set) var height: CGFloat = 0
    let label: String

    var side: CGFloat { zoom.icon(48) }

    /// The title bar of the member's own lists.
    init?(path: String, width: CGFloat, zoom: Zoom) {
        let base = path.split(separator: "?").first.map(String.init) ?? path, title: String
        switch base {
        case "/saved": title = "Saved"
        case "/activity": title = "Your posts"
        case "/replies": title = "Replies"
        default: return nil
        }
        (profile, avatar, label, self.zoom) = (nil, nil, title, zoom)
        let size = zoom(17), line = zoom(22.1), small = zoom.bar(13), row = zoom.bar(19.5), font = Fonts.font(.bold, size)
        ink.texts.append(StoryRow.Text(string: title, x: zoom.edge, baseline: 17 + line / 2 + (CTFontGetAscent(font) - CTFontGetDescent(font)) / 2, role: .bold, size: size, tone: .ink))
        var y = 17 + line
        if base == "/replies" {
            let managing = path.hasSuffix("&manage=1"), current = managing ? "/replies?show=subscribed" : path
            if current == "/replies?show=subscribed" {
                let (name, target) = managing ? ("Back to replies", current) : ("Manage subscriptions", current + "&manage=1"), w = Fonts.width(name, .regular, small)
                trailing = Tab(title: name, path: target, rect: CGRect(x: width - zoom.edge - 6 - w, y: 17 + line / 2 - 17, width: w + 12, height: 34),
                               line: CGRect(x: width - zoom.edge - w, y: 0, width: w, height: 0), middle: 17 + line / 2, current: false)
            }
            y += 12
            var x = zoom.edge
            for (name, show) in [("Unread", "unread"), ("My comments", "comments"), ("Subscribed", "subscribed"), ("All replies", "all")] {
                let bold = Fonts.width(name, .semibold, small), w = max(bold, Fonts.width(name, .regular, small))
                if x + w > width - 8 {
                    x = zoom.edge
                    y += row + 12
                }
                let target = "/replies?show=" + show, middle = y + row / 2
                tabs.append(Tab(title: name, path: target, rect: CGRect(x: x - 5, y: middle - 18, width: w + 10, height: 36),
                                line: CGRect(x: x, y: middle + zoom.bar(5) + 4, width: bold, height: 1), middle: middle, current: target == current))
                x += w + 10
            }
            y += row
        }
        height = y + 18
        tabSize = small
    }

    private(set) var tabSize: CGFloat = 0

    init(_ profile: Profile, path: String, width: CGFloat, scale: CGFloat, zoom: Zoom) {
        self.profile = profile
        self.zoom = zoom
        let author = profile.author
        avatar = author.avatar.map { "avatar\($0.hashValue)" }
        portrait = author.avatar.map { ($0, PixelArt.avatar($0, size: zoom.icon(48), scale: scale)) }
        let joined = StoryRow.day(profile.joined), spent = "\(profile.spent)\(profile.spentIsMinimum ? "+" : "")"
        func plural(_ n: Int, _ one: String, _ many: String) -> String { "\(n) \(n == 1 ? one : many)" }
        label = [author.name as String?, author.isModerator ? "moderator" : nil, "joined \(joined)", plural(profile.storyCount, "story", "stories"),
                 plural(profile.commentCount, "comment", "comments"), "\(profile.spentIsMinimum ? "at least " : "")\(profile.spent) streetcred spent",
                 profile.moderates.isEmpty ? nil : "Moderates " + profile.moderates.map(Site.scope).joined(separator: ", ")]
            .compactMap(\.self).joined(separator: ", ")

        var x = zoom.edge + side + 12, room = zoom.measure(width - zoom.edge - x)
        var flow = Flow(zoom)
        func text(_ s: String, _ x: CGFloat, middle: CGFloat, _ role: FontRole, _ size: CGFloat, _ tone: StoryRow.Tone) {
            let font = Fonts.font(role, size)
            flow.ink.texts.append(StoryRow.Text(string: s, x: x, baseline: middle + (CTFontGetAscent(font) - CTFontGetDescent(font)) / 2, role: role, size: size, tone: tone))
        }

        var y: CGFloat = 17
        let title = zoom(22.1), nameSize = zoom(17), badge = zoom(27.8)
        let name = Fonts.fit(author.name, .bold, nameSize, in: room - (author.isModerator ? badge + 8 : 0))
        text(name, x, middle: y + title / 2, .bold, nameSize, .ink)
        if author.isModerator {
            let left = x + Fonts.width(name, .bold, nameSize) + 8
            flow.ink.boxes.append(Ink.Box(rect: CGRect(x: left, y: y + title / 2 - zoom(7.5), width: badge, height: zoom(15)), fill: .active))
            flow.ink.texts.append(StoryRow.Text(string: "MOD", x: left + zoom(4.4), baseline: y + title / 2 + zoom(3.6), role: .monoBold, size: zoom(10), tone: .paper))
        }
        y += title + 7
        if zoom.isStacked {
            y = max(y, 17 + side + 7)
            x = 14
            room = width - 28
        }

        enum Piece { case text(String, FontRole), coin }
        let size = zoom.bar(14), line = zoom.bar(21), coinSide = zoom.icon(16)
        func measure(_ piece: Piece) -> CGFloat {
            switch piece {
            case .text(let s, let role): Fonts.width(s, role, size)
            case .coin: coinSide
            }
        }
        let units: [(pieces: [Piece], gap: CGFloat)] = [
            ([.text("Joined \(joined)", .regular)], 0),
            ([.text("\(profile.storyCount)", .bold), .text(profile.storyCount == 1 ? " story" : " stories", .regular)], 16),
            ([.text("\(profile.commentCount)", .bold), .text(profile.commentCount == 1 ? " comment" : " comments", .regular)], 12),
            ([.text(spent + " ", .bold), .coin, .text(" spent", .regular)], 12),
        ]
        var cursor = x
        for (n, unit) in units.enumerated() {
            let w = unit.pieces.reduce(0) { $0 + measure($1) }
            if n > 0, cursor + unit.gap + w > x + room {
                cursor = x
                y += line
            } else if n > 0 {
                cursor += unit.gap
            }
            for piece in unit.pieces {
                switch piece {
                case .text(let s, let role): text(s, cursor, middle: y + line / 2, role, size, .muted)
                case .coin: coin = CGPoint(x: cursor + coinSide / 2, y: y + line / 2)
                }
                cursor += measure(piece)
            }
        }
        if profile.isOwn {
            let title = "Edit profile", w = Fonts.width(title, .regular, size)
            cursor += 16
            if cursor + w > x + room {
                cursor = x
                y += line + 7
            }
            text(title, cursor, middle: y + line / 2, .regular, size, .active)
            edit = CGRect(x: cursor - 8, y: y - 6, width: w + 16, height: line + 12)
        }
        y += line

        let top = y
        if let bio = profile.bio {
            flow.y = y + 7
            flow.line([Markdown.Span(text: bio)], x: x, width: room, size: 16, leading: 24)
            y = flow.y + 3
            self.bio = CGRect(x: x, y: top, width: room, height: y - top)
        }
        if let website = profile.website, let url = URL(string: website), let host = url.host() {
            if profile.bio == nil { y += 7 }
            var path = url.path(percentEncoded: true)
            if path.count > 35 { path = String(path.prefix(34)) + "…" }
            external = CGPoint(x: x + coinSide / 2, y: y + zoom(21) / 2)
            flow.y = y
            flow.line([Markdown.Span(text: host + path, link: url)], x: x + coinSide + 5, width: room - coinSide - 5, size: 14, leading: 21)
            if !flow.ink.links.isEmpty {
                flow.ink.links[0].rect.origin.x -= coinSide + 5
                flow.ink.links[0].rect.size.width += coinSide + 5
            }
            y = flow.y
        }
        if !profile.moderates.isEmpty {
            flow.y = y + 7
            var spans = [Markdown.Span(text: "Moderates")]
            for name in profile.moderates { spans += [Markdown.Span(text: " "), Markdown.Span(text: Site.scope(name), link: Site.community(name))] }
            flow.line(spans, x: x, width: room, tone: .muted, size: 14, leading: 21)
            y = flow.y
        }
        bar = max(y, 17 + side) + 17

        let base = path.split(separator: "?").first.map(String.init) ?? path
        var tabsTop = bar + 1
        cursor = zoom.edge
        for (title, target) in [("Show all", base), ("Stories", base + "?show=stories"), ("Comments", base + "?show=comments")] {
            let bold = Fonts.width(title, .semibold, size), w = max(bold, Fonts.width(title, .regular, size))
            if cursor + w > width - 8 {
                cursor = zoom.edge
                tabsTop += 34 + line
            }
            let middle = tabsTop + 17 + line / 2
            tabs.append(Tab(title: title, path: target, rect: CGRect(x: cursor - 6, y: tabsTop, width: w + 12, height: 34 + line),
                            line: CGRect(x: cursor, y: middle + zoom.bar(5) + 4, width: bold, height: 1), middle: middle, current: target == path))
            cursor += w + 12
        }
        ink = flow.ink
        height = tabsTop + 34 + line + 1
        tabSize = size
    }

    var glyphs: [StoryRow.Text] {
        ink.texts + tabs.flatMap { tab in [FontRole.regular, .semibold].map { StoryRow.Text(string: tab.title, x: 0, baseline: 0, role: $0, size: tabSize, tone: .ink) } }
    }

    func showing(_ path: String) -> Self {
        var header = self
        for i in header.tabs.indices { header.tabs[i].current = header.tabs[i].path == path }
        return header
    }
}

nonisolated struct SubscriptionRow {
    let subscription: Subscription
    let zoom: Zoom
    private(set) var ink = Ink()
    let title, unsubscribe: CGRect
    let height: CGFloat

    init(_ subscription: Subscription, width: CGFloat, zoom: Zoom) {
        (self.subscription, self.zoom) = (subscription, zoom)
        let button = Fonts.width("Unsubscribe", .regular, zoom(14))
        var flow = Flow(zoom)
        flow.y = 14
        flow.line([Markdown.Span(text: subscription.title)], x: zoom.edge, width: width - 2 * zoom.edge - 16 - button, tone: subscription.target == nil ? .ink : .active,
                  role: subscription.target == nil ? .regular : .semibold, size: 14, leading: 21)
        ink = flow.ink
        height = flow.y + 15
        title = CGRect(x: zoom.edge, y: 14, width: width - 2 * zoom.edge - 16 - button, height: flow.y - 14)
        unsubscribe = CGRect(x: width - zoom.edge - button, y: 0, width: button, height: flow.y + 14)
    }
}

nonisolated extension Ink {
    /// Centers each line in a row of this width.
    mutating func center(in width: CGFloat) {
        for line in lines {
            let shift = (width - line.width) / 2 - line.minX
            for i in texts.indices where texts[i].baseline > line.minY && texts[i].baseline < line.maxY { texts[i].x += shift }
            for i in links.indices where links[i].rect.midY > line.minY && links[i].rect.midY < line.maxY { links[i].rect.origin.x += shift }
        }
    }
}
