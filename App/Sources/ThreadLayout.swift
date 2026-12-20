import CoreText
import MZCore
import UIKit
import ZeroKitCore

nonisolated enum ThreadBatch: @unchecked Sendable {
    case body(Ink, CGFloat, count: Int)
    case comments([CommentLayout])
    case done
    case failed
}

nonisolated struct Ink {
    enum Fill { case tint, border, active }

    struct Box {
        var rect: CGRect
        var fill: Fill
        var round = false
    }

    var texts: [StoryRow.Text] = []
    var boxes: [Box] = []
    var links: [(rect: CGRect, url: URL)] = []
}

/// Lays out Markdown the way the site's `.body` does on a phone.
nonisolated struct Flow {
    static let size: CGFloat = 15.5, leading: CGFloat = 24
    private static let font = NSAttributedString.Key(kCTFontAttributeName as String)
    private static let kern = NSAttributedString.Key(kCTKernAttributeName as String)

    var ink = Ink()
    var y: CGFloat = 0
    private var margin: CGFloat = 0

    mutating func blocks(_ blocks: [Markdown.Block], x: CGFloat, width: CGFloat) {
        for block in blocks {
            switch block {
            case .text(let lines):
                for spans in lines { line(spans, x: x, width: width) }
            case .quote(let spans):
                let top = y
                y += 2
                line(spans, x: x + 13, width: width - 23, tone: .muted)
                y += 2
                ink.boxes.append(Ink.Box(rect: CGRect(x: x, y: top, width: width, height: y - top), fill: .tint))
                ink.boxes.append(Ink.Box(rect: CGRect(x: x, y: top, width: 3, height: y - top), fill: .border))
            case .list(let list):
                self.list(list, x: x, width: width, level: 0)
            case .code(let code):
                y += max(0, 7 - margin)
                let top = y
                y += 9
                for source in code.replacingOccurrences(of: "\t", with: "    ").split(separator: "\n", omittingEmptySubsequences: false) {
                    line(source.isEmpty ? [] : [Markdown.Span(text: String(source))], x: x + 12, width: width - 24, role: .mono, size: 14, leading: 21)
                }
                y += 9
                ink.boxes.append(Ink.Box(rect: CGRect(x: x, y: top, width: width, height: y - top), fill: .tint))
                y += 7
                margin = 7
                continue
            case .heading(let spans, let level):
                if level == 3 { y += 18 }
                line(spans, x: x, width: width, role: .bold, size: level == 2 ? 17 : 18, leading: level == 2 ? 23 : 24)
                if level == 3 { y += 18 }
            case .rule:
                y += 8
                ink.boxes.append(Ink.Box(rect: CGRect(x: x, y: y, width: width, height: 1), fill: .border))
                y += 9
            }
            margin = 0
        }
    }

    private mutating func list(_ list: Markdown.List, x: CGFloat, width: CGFloat, level: Int) {
        let indent: CGFloat = 20.925
        for (n, item) in list.items.enumerated() {
            y += CGFloat(item.gapBefore) * Self.leading
            let top = y
            line(item.spans, x: x + indent, width: width - indent)
            if list.ordered {
                let label = "\(n + 1). "
                let font = Fonts.font(.regular, Self.size)
                let baseline = top + (Self.leading - CTFontGetAscent(font) - CTFontGetDescent(font)) / 2 + CTFontGetAscent(font)
                ink.texts.append(StoryRow.Text(string: label, x: x + indent - Fonts.width(label, .regular, Self.size), baseline: baseline, role: .regular, size: Self.size, tone: .active))
            } else {
                let side: CGFloat = 5.5
                ink.boxes.append(Ink.Box(rect: CGRect(x: x + indent - 14.5 - side / 2, y: top + 13 - side / 2, width: side, height: side), fill: .active, round: level > 0))
            }
            if let children = item.children { self.list(children, x: x + indent, width: width - indent, level: level + 1) }
        }
    }

    mutating func line(_ spans: [Markdown.Span], x: CGFloat, width: CGFloat, tone: StoryRow.Tone = .ink, role: FontRole = .regular,
                       size: CGFloat = Flow.size, leading: CGFloat = Flow.leading) {
        guard !spans.isEmpty else { y += leading; return }
        struct Part { var range: NSRange; var role: FontRole; var size: CGFloat; var tone: StoryRow.Tone; var link: URL?; var code: Bool }
        let string = NSMutableAttributedString()
        var parts: [Part] = []
        for span in spans {
            let code = span.style.contains(.code)
            let r: FontRole = code ? .mono : span.style.isSuperset(of: [.bold, .italic]) ? .boldItalic : span.style.contains(.bold) ? .bold : span.style.contains(.italic) ? .italic : role
            let s: CGFloat = code ? 14 : size
            let font = Fonts.font(r, s)
            if code { string.append(NSAttributedString(string: "\u{200B}", attributes: [Self.font: font, Self.kern: 4])) }
            let start = string.length
            string.append(NSAttributedString(string: span.text, attributes: [Self.font: font]))
            if code, string.length > start {
                string.addAttribute(Self.kern, value: 4, range: string.mutableString.rangeOfComposedCharacterSequence(at: string.length - 1))
            }
            parts.append(Part(range: NSRange(location: start, length: string.length - start), role: r, size: s, tone: span.link == nil ? tone : .active, link: span.link, code: code))
        }

        let text = string.mutableString
        let typesetter = CTTypesetterCreateWithAttributedString(string)
        let base = Fonts.font(role, size), mono = Fonts.font(.mono, 14)
        let offset = (leading - CTFontGetAscent(base) - CTFontGetDescent(base)) / 2 + CTFontGetAscent(base)
        var start = 0
        while start < text.length {
            let count = max(1, CTTypesetterSuggestLineBreak(typesetter, start, Double(width)))
            let line = CTTypesetterCreateLine(typesetter, CFRange(location: start, length: count))
            let baseline = y + offset, end = start + count
            func at(_ i: Int) -> CGFloat { x + CTLineGetOffsetForStringIndex(line, i, nil) }
            for part in parts {
                let lo = max(part.range.location, start), hi = min(NSMaxRange(part.range), end)
                guard lo < hi else { continue }
                var segment = text.substring(with: NSRange(location: lo, length: hi - lo))
                if hi == end { while segment.last?.isWhitespace == true { segment.removeLast() } }
                let left = at(lo), right = at(hi)
                if part.code {
                    let from = lo == part.range.location ? at(lo - 1) : left
                    ink.boxes.append(Ink.Box(rect: CGRect(x: from, y: baseline - CTFontGetAscent(mono) - 1, width: right - from,
                                                          height: CTFontGetAscent(mono) + CTFontGetDescent(mono) + 2), fill: .tint))
                }
                if !segment.isEmpty, segment.contains(where: { !$0.isWhitespace }) {
                    ink.texts.append(StoryRow.Text(string: segment, x: left, baseline: baseline, role: part.role, size: part.size, tone: part.tone))
                }
                if let url = part.link { ink.links.append((CGRect(x: left, y: y, width: right - left, height: leading), url)) }
            }
            y += leading
            start = end
        }
    }
}

nonisolated struct CommentLayout {
    static let gap: CGFloat = 6, controls: CGFloat = 33

    let id: Int
    let depth: Int
    let live: Bool
    let score: String
    let avatar: String?
    var portrait: (source: Avatar, image: CGImage?)?
    let rowX, contentX, right: CGFloat
    /// Without and with the "next ↓" link, which appears once a later branch exists.
    var heading: [Ink] = []
    var headingHeight: [CGFloat] = []
    var next: CGRect?
    var parent: (rect: CGRect, id: Int)?
    var body = Ink()
    var bodyHeight: CGFloat = 0

    var avatarCenter: CGPoint { CGPoint(x: contentX + 15, y: 15) }

    func height(next: Bool, collapsed: Bool) -> CGFloat {
        let heading = headingHeight[next ? 1 : 0] + Self.gap
        return collapsed ? heading : heading + bodyHeight + (live ? Self.controls : 0)
    }
}

nonisolated struct ThreadLayout {
    let width: CGFloat
    let scale: CGFloat
    let now: Int
    private var names: [Int: String] = [:]

    init(width: CGFloat, scale: CGFloat, now: Int) {
        self.width = width
        self.scale = scale
        self.now = now
    }

    func body(_ markdown: String) -> (ink: Ink, height: CGFloat) {
        var flow = Flow()
        flow.blocks(Markdown.parse(markdown, story: true), x: 14, width: width - 28)
        return (flow.ink, flow.y)
    }

    mutating func comments(_ comments: [Comment]) -> [CommentLayout] {
        let deepest = max(0, Int((width - 251) / 20))
        return comments.map { c in
            let live = c.status == .live
            if live, let name = c.author?.name { names[c.id] = name }
            let rowX = 3 + 20 * CGFloat(min(c.depth, deepest))
            var row = CommentLayout(
                id: c.id, depth: c.depth, live: live, score: String(c.score),
                avatar: live ? c.author?.avatar.map { "avatar\($0.hashValue)" } : "deleted",
                portrait: live ? c.author?.avatar.map { ($0, PixelArt.avatar($0, size: 30, scale: scale)) } : nil,
                rowX: rowX, contentX: rowX + 40, right: width - 8)
            for next in [false, true] { heading(c, next: next, into: &row) }
            var flow = Flow()
            if live {
                flow.blocks(Markdown.parse(c.markdown, story: false), x: row.contentX, width: row.right - row.contentX)
            } else {
                let text = switch c.status {
                case .moderated: "this comment was hidden by a moderator"
                case .deleted: "this comment was deleted"
                default: "this comment is unavailable"
                }
                flow.line([Markdown.Span(text: text)], x: row.contentX, width: row.right - row.contentX, tone: .muted, role: .italic)
            }
            row.body = flow.ink
            row.bodyHeight = flow.y
            return row
        }
    }

    private struct Piece {
        enum Kind { case text(String, FontRole, StoryRow.Tone), avatar, badge }
        var kind: Kind
        var width: CGFloat
    }

    private func heading(_ c: Comment, next: Bool, into row: inout CommentLayout) {
        func text(_ s: String, _ role: FontRole, _ tone: StoryRow.Tone) -> Piece { Piece(kind: .text(s, role, tone), width: Fonts.width(s, role, 12)) }
        var groups: [(pieces: [Piece], gap: CGFloat, tag: Int)] = []
        if c.status == .live, let author = c.author {
            var pieces = [Piece(kind: .avatar, width: 30), text(author.name, .bold, .ink)]
            if author.isModerator { pieces.append(Piece(kind: .badge, width: 27.8)) }
            groups.append((pieces, 6, 0))
            if c.isOriginalPoster { groups.append(([text("OP", .mono, .active)], 0, 0)) }
        } else {
            let label = switch c.status {
            case .moderated: "moderated comment"
            case .deleted: "deleted comment"
            default: "unavailable comment"
            }
            groups.append(([Piece(kind: .avatar, width: 30), text(label, .bold, .muted)], 6, 0))
        }
        if let parent = c.parentID, let name = names[parent] {
            groups.append(([text("↩\u{FE0E}", .medium, .active), text(name, .medium, .active)], 3, 1))
        }
        var links: [Piece] = []
        if let time = c.time { links.append(text(StoryRow.age(from: time, to: now), .regular, .muted)) }
        if next { links.append(text("next ↓", .regular, .muted)) }
        if c.isEdited, c.status == .live { links.append(text("edited", .regular, .muted)) }
        if !links.isEmpty { groups.append((links, 7, 2)) }

        let room = row.right - row.contentX - 46
        var lines: [[Int]] = [[]], x: CGFloat = 0
        for (i, group) in groups.enumerated() {
            let w = group.pieces.reduce(0) { $0 + $1.width } + group.gap * CGFloat(group.pieces.count - 1)
            if !lines[lines.count - 1].isEmpty, x + 7 + w > room {
                lines.append([])
                x = 0
            }
            x += (lines[lines.count - 1].isEmpty ? 0 : 7) + w
            lines[lines.count - 1].append(i)
        }

        var ink = Ink(), top: CGFloat = 0
        let font = Fonts.font(.regular, 12)
        let textOffset = (16.2 - CTFontGetAscent(font) - CTFontGetDescent(font)) / 2 + CTFontGetAscent(font) - 8.1
        for line in lines {
            let height: CGFloat = line.contains { groups[$0].pieces.contains { if case .avatar = $0.kind { true } else { false } } } ? 30 : 16.2
            let middle = top + height / 2
            var x = row.contentX
            for (n, g) in line.enumerated() {
                if n > 0 { x += 7 }
                let start = x
                for (k, piece) in groups[g].pieces.enumerated() {
                    if k > 0 { x += groups[g].gap }
                    switch piece.kind {
                    case .text(let s, let role, let tone):
                        ink.texts.append(StoryRow.Text(string: s, x: x, baseline: middle + textOffset, role: role, size: 12, tone: tone))
                        if s == "next ↓" { row.next = CGRect(x: x - 4, y: middle - 15, width: piece.width + 8, height: 30) }
                    case .badge:
                        ink.boxes.append(Ink.Box(rect: CGRect(x: x, y: middle - 7.5, width: 27.8, height: 15), fill: .active))
                        ink.texts.append(StoryRow.Text(string: "MOD", x: x + 4.4, baseline: middle + 3.6, role: .monoBold, size: 10, tone: .paper))
                    case .avatar:
                        break
                    }
                    x += piece.width
                }
                if groups[g].tag == 1, let parent = c.parentID { row.parent = (CGRect(x: start - 4, y: middle - 15, width: x - start + 8, height: 30), parent) }
            }
            top += height + 2
        }
        row.heading.append(ink)
        row.headingHeight.append(max(30, top - 2))
    }
}
