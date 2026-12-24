import MZCore
#if os(macOS)
import AppKit
#else
import UIKit
#endif
import ZeroKitCore

nonisolated struct HomeCommunities {
    struct Row {
        let story: CommunityStory
        let tag, headline: Ink
        let badge, title, comments: CGRect
        let age: String
        let ageCenter: CGPoint
        let bottom: CGFloat
    }

    var closedHeight: CGFloat { zoom.icon(44) }

    let stories: [CommunityStory]
    let zoom: Zoom
    let width, edge, icon, bar, height: CGFloat
    let heading: Ink
    let all: String
    let allRect: CGRect
    let folded: String
    let toggleWidth, metaSize, allSize: CGFloat
    let mobile: Bool
    private(set) var rows: [Row] = []
    private(set) var glyphs: [StoryRow.Text] = []

    init?(_ stories: [CommunityStory], width: CGFloat, zoom: Zoom, now: Int) {
        guard !stories.isEmpty else { return nil }
        self.stories = stories
        self.zoom = zoom
        self.width = width
        mobile = width <= 690 * max(1, zoom.text)
        let small = width <= 375
        edge = zoom.icon(mobile ? 13 : 25)
        icon = zoom.icon(small ? 18 : 22)
        let fontSize: CGFloat = mobile ? 12 : 13
        metaSize = zoom(fontSize)
        allSize = zoom.bar(mobile ? 12 : 13)
        all = width <= 340 ? "See all" : "See all →"
        folded = "[+ \(stories.count)]"
        toggleWidth = max(zoom.icon(44), Fonts.width(folded, .monoMedium, zoom.bar(14)))
        let allWidth = Fonts.width(all, .monoMedium, allSize) + zoom.icon(small ? 10 : mobile ? 16 : 20)
        let right = width - edge + zoom.icon(9) - toggleWidth
        let gap = zoom.icon(small ? 5 : mobile ? 8 : 10), x = edge + icon + gap
        let size = zoom.bar(small ? 13 : mobile ? 14 : 16) / zoom.text
        var title = Flow(zoom)
        title.line([.init(text: "From your communities")], x: x, width: max(1, right - allWidth - gap - x),
                   role: .monoBold, size: size, leading: size * 1.3)
        heading = title.ink
        bar = max(zoom.icon(44), title.y + zoom.icon(6))
        allRect = CGRect(x: right - allWidth, y: 2, width: allWidth, height: bar)
        glyphs = heading.texts
        for (string, size) in [(all, allSize), ("[−]", zoom.bar(14)), (folded, zoom.bar(14))] {
            glyphs.append(.init(string: string, x: 0, baseline: 0, role: .monoMedium, size: size, tone: .active))
        }

        let pad = zoom.icon(mobile ? 6 : 7), vertical = zoom.icon(mobile ? 3 : 4)
        let columnGap = zoom.icon(mobile ? 10 : 18)
        let tags = stories.map { Fonts.width(Site.scope($0.community), .monoMedium, zoom(fontSize)) + 2 * pad }
        let ages = stories.map { StoryRow.age(from: $0.time, to: now) }
        let ageWidth = ages.map { Fonts.width($0, .mono, zoom(13)) }.max() ?? 0
        let tagWidth = min(tags.max() ?? 0, mobile ? width * 0.4 : 23 * Fonts.width("0", .monoMedium, metaSize))
        let countWidth = max(zoom.icon(50), (stories.map { Fonts.width(String($0.commentCount), .monoMedium, zoom(13)) }.max() ?? 0) + zoom.icon(23))
        var y = bar + 3
        for (i, story) in stories.enumerated() {
            let count = String(story.commentCount), age = ages[i]
            let countW = mobile ? zoom.icon(21) + Fonts.width(count, .monoMedium, metaSize) : countWidth
            let countX = width - edge - countW, ageRole: FontRole = mobile ? .regular : .mono
            let ageW = Fonts.width(age, ageRole, metaSize)
            let stackAge = mobile && countX - edge - ageW - 2 * columnGap < min(tags[i], tagWidth)
            let tagW = min(tags[i], tagWidth, countX - edge - columnGap)
            var tag = Flow(zoom), headline = Flow(zoom)
            tag.line([.init(text: Site.scope(story.community))], x: edge + pad, width: tagW - 2 * pad + 0.1,
                     role: .monoMedium, size: fontSize, leading: fontSize * 1.2)
            let tagH = tag.y + 2 * vertical
            let left = mobile ? edge : edge + tagWidth + columnGap
            let room = mobile ? width - 2 * edge : countX - 2 * columnGap - ageWidth - left
            headline.line([.init(text: story.title)], x: left, width: room, role: .semibold, size: 15, leading: 20.25)
            let h = mobile ? max(zoom.icon(34), tagH) : max(zoom.icon(36), tagH, headline.y)
            let top = y + zoom.icon(mobile ? 4 : 7), mid = top + h / 2
            let badge = CGRect(x: edge, y: mid - tagH / 2, width: tagW, height: tagH)
            let ageHeight = stackAge ? zoom(16) : 0
            let title = CGRect(x: left, y: mobile ? top + h + ageHeight + zoom.icon(2) : mid - headline.y / 2, width: room, height: headline.y)
            let comments = CGRect(x: countX, y: top, width: countW, height: h)
            let ageX = stackAge ? edge : mobile ? badge.maxX + columnGap : countX - columnGap - ageW
            let ageCenter = CGPoint(x: ageX, y: stackAge ? top + h + ageHeight / 2 : mid)
            y = mobile ? title.maxY + zoom.icon(11) : top + h + zoom.icon(7)
            rows.append(Row(story: story, tag: tag.ink, headline: headline.ink, badge: badge, title: title,
                            comments: comments, age: age, ageCenter: ageCenter, bottom: y))
            glyphs += tag.ink.texts + headline.ink.texts
            glyphs.append(.init(string: age, x: ageX, baseline: mid, role: ageRole, size: metaSize, tone: .muted))
            glyphs.append(.init(string: count, x: countX, baseline: mid, role: .monoMedium, size: metaSize, tone: .muted))
            y += 1
        }
        height = y
    }
}

extension HomeCommunities {
    func draw(_ pen: Pen, y: CGFloat, open: Bool, visible: CGFloat, link: (String, URL, CGRect, String, Pen) -> Void) {
        let theme = pen.theme, light = theme.paper == Theme.light.paper
        let mid = y + (open ? 2 + bar / 2 : closedHeight / 2), right = width - edge + zoom.icon(9)
        let toggle = open ? "[−]" : folded
        let label = "From your communities, \(stories.count) \(stories.count == 1 ? "story" : "stories")"
        var body = pen
        body.clip = CGRect(x: 0, y: y, width: width, height: visible)
        if visible > bar + 3 {
            for row in rows where min(row.title.minY, row.badge.minY) < visible {
                let story = row.story, url = Site.item(story.id)
                let badge = row.badge.offsetBy(dx: 0, dy: y), comments = row.comments.offsetBy(dx: 0, dy: y)
                let title = row.title.offsetBy(dx: 0, dy: y)
                body.fill(badge, Color(light ? 0xdff4e9 : 0x203d40))
                for t in row.tag.texts {
                    body.text(t.string, x: t.x, baseline: badge.minY + zoom.icon(mobile ? 3 : 4) + t.baseline, t.role, t.size, Color(light ? 0x235b52 : 0x9ceacb))
                }
                let ink = Visited.contains(story.id) ? theme.muted : theme.ink
                for t in row.headline.texts {
                    body.text(t.string, x: t.x, baseline: title.minY + t.baseline, t.role, t.size, ink)
                }
                body.text(row.age, x: row.ageCenter.x, middle: y + row.ageCenter.y, mobile ? .regular : .mono, metaSize, theme.muted)
                body.icon(.bubble, zoom.icon(17), at: CGPoint(x: comments.minX + zoom.icon(8.5), y: comments.midY), theme.muted)
                body.text(String(story.commentCount), x: comments.minX + zoom.icon(mobile ? 21 : 23), middle: comments.midY, .monoMedium, metaSize, theme.muted)
                if row.story == rows.last?.story {
                    body.fill(CGRect(x: 0, y: y + row.bottom - 1, width: width, height: 2), Color(light ? 0x8ad6be : 0x528a85))
                } else {
                    body.fill(CGRect(x: 0, y: y + row.bottom, width: width, height: 1), theme.line)
                }
                if open {
                    link("scope.\(story.id)", Site.community(story.community), badge.insetBy(dx: -4, dy: -4), Site.scope(story.community), body)
                    link("discussion.\(story.id)", url, title, story.title + ", " + row.age, body)
                    let count = "\(story.commentCount) \(story.commentCount == 1 ? "comment" : "comments")"
                    link("count.\(story.id)", URL(string: "#comments", relativeTo: url)!.absoluteURL, comments.insetBy(dx: -4, dy: 0), count, body)
                }
            }
        }
        let start = open ? 0 : right - toggleWidth - zoom.icon(5) - icon - zoom.icon(12)
        let rect = CGRect(x: start, y: y, width: width - start, height: open ? bar + 3 : closedHeight)
        if open {
            pen.fill(rect, theme.tint)
            pen.fill(CGRect(x: 0, y: y, width: width, height: 2), Color(light ? 0x8ad6be : 0x528a85))
            pen.fill(CGRect(x: 0, y: rect.maxY - 1, width: width, height: 1), theme.line)
            pen.ink(heading, dy: mid - (heading.lines.last?.maxY ?? 0) / 2)
        }
        pen.image("following", icon, at: CGPoint(x: (open ? edge : start + zoom.icon(12)) + icon / 2, y: mid))
        pen.centered(toggle, x: right - toggleWidth / 2, middle: mid, zoom.bar(14), theme.active)
        pen.hit("homeFold", rect, label: label, value: open ? "expanded" : "collapsed", radius: 0)
        if open {
            pen.centered(all, x: allRect.midX, middle: mid, allSize, theme.active)
            link("fromAll", MZClient.site.appending(path: "following"), allRect.offsetBy(dx: 0, dy: y), "See all", pen)
        }
    }
}
