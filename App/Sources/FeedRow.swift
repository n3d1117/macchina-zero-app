import CoreText
import MZCore
import UIKit
import ZeroKitCore

nonisolated enum Site {
    static func item(_ id: Int) -> URL { MZClient.site.appending(path: "item/\(id)") }
    static func comment(_ id: Int, story: Int) -> URL { URL(string: "#c\(id)", relativeTo: item(story))!.absoluteURL }
    static func profile(_ name: String) -> URL { MZClient.site.appending(path: "u/\(name)") }
    static func community(_ name: String) -> URL { name.isEmpty ? MZClient.site : MZClient.site.appending(path: "s/\(name)") }
    static func scope(_ name: String) -> String { name.isEmpty ? "Home" : "/" + name }
}

nonisolated struct FeedRow {
    enum Body {
        case story(StoryRow)
        case comment(CommentLayout)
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

    var item: FeedItem {
        switch body {
        case .story(let row): .story(row.story)
        case .comment(let row): .comment(row.comment)
        }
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

    init(_ row: CommentLayout) {
        var row = row
        portrait = row.portrait
        row.portrait = nil
        body = .comment(row)
        key = -row.id - 1
        zoom = row.zoom
        avatar = row.avatar
        var flow = Flow(row.zoom)
        flow.y = 15
        if let source = row.comment.source {
            flow.line([Markdown.Span(text: source.title, link: source.storyID.map(Site.item))], x: row.contentX, width: row.right - row.contentX,
                      tone: .active, size: 13, leading: 19.5)
        }
        self.source = flow.ink
        commentTop = flow.y + 8
        height = commentTop + row.height(collapsed: false) + 7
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

    let profile: Profile
    let zoom: Zoom
    let avatar: String?
    var portrait: (source: Avatar, image: CGImage?)?
    private(set) var ink = Ink()
    private(set) var coin: CGPoint?
    private(set) var external: CGPoint?
    private(set) var bar: CGFloat = 0
    private(set) var bio: CGRect?
    private(set) var tabs: [Tab] = []
    private(set) var height: CGFloat = 0
    let label: String

    var side: CGFloat { zoom.icon(48) }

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

        var x = 14 + side + 12, room = width - 14 - x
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
        cursor = 14
        for (title, target) in [("Show all", base), ("Stories", base + "?show=stories"), ("Comments", base + "?show=comments")] {
            let bold = Fonts.width(title, .semibold, size), w = max(bold, Fonts.width(title, .regular, size))
            if cursor + w > width - 8 {
                cursor = 14
                tabsTop += 34 + line
            }
            let middle = tabsTop + 17 + line / 2
            tabs.append(Tab(title: title, path: target, rect: CGRect(x: cursor - 6, y: tabsTop, width: w + 12, height: 34 + line),
                            line: CGRect(x: cursor, y: middle + zoom.bar(5) + 4, width: bold, height: 1), middle: middle, current: target == path))
            cursor += w + 12
        }
        ink = flow.ink
        height = tabsTop + 34 + line + 1
    }

    var glyphs: [StoryRow.Text] {
        ink.texts + tabs.flatMap { tab in [FontRole.regular, .semibold].map { StoryRow.Text(string: tab.title, x: 0, baseline: 0, role: $0, size: zoom.bar(14), tone: .ink) } }
    }

    func showing(_ path: String) -> Self {
        var header = self
        for i in header.tabs.indices { header.tabs[i].current = header.tabs[i].path == path }
        return header
    }
}
