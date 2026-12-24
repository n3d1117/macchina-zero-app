import CoreText
import MZCore
#if os(macOS)
import AppKit
#else
import UIKit
#endif
import ZeroKitCore

nonisolated enum ThreadBatch: @unchecked Sendable {
    case lead(StoryRow)
    case discussion(ThreadHeader)
    case body(LeadBody, count: Int)
    case comments([CommentLayout])
    case banner(Banner)
    case done
    case failed(RulesUpdate?)
}

nonisolated struct LeadBody {
    let markdown: String
    let zoom: Zoom
    let ink: Ink
    let height: CGFloat

    /// The text lines up under the title once there is room.
    static func x(_ zoom: Zoom) -> CGFloat { zoom.isWide ? zoom.icon(57) : 14 }
    static func measure(_ width: CGFloat, _ zoom: Zoom) -> CGFloat { zoom.isWide ? zoom.measure(width - x(zoom) - 25) : width - 28 }
}

nonisolated struct Ink {
    enum Fill { case tint, border, active, line, highlight, sun, paper }

    struct Box {
        var rect: CGRect
        var fill: Fill
        var round = false
    }

    /// A block wider than its box. The ranges index `texts` and `lines`.
    struct Code {
        let rect: CGRect
        let width: CGFloat
        let texts, lines: Range<Int>
    }

    var codes: [Code] = []
    var texts: [StoryRow.Text] = []
    var boxes: [Box] = []
    var links: [(rect: CGRect, url: URL, id: Int, label: String)] = []
    var lines: [CGRect] = []
    var plain = ""
}

/// Lays out Markdown the way the site's `.body` does on a phone.
nonisolated struct Flow {
    private static let font = NSAttributedString.Key(kCTFontAttributeName as String)
    private static let kern = NSAttributedString.Key(kCTKernAttributeName as String)

    let zoom: Zoom
    var ink = Ink()
    var y: CGFloat = 0
    private var margin: CGFloat = 0
    private var links = 0
    private var length = 0
    private let records: Bool
    private(set) var lines: [BodyText.Line] = []

    init(_ zoom: Zoom, records: Bool = false) {
        self.zoom = zoom
        self.records = records
    }

    private static func role(_ syntax: Highlighter.Kind) -> FontRole {
        switch syntax {
        case .keyword: .monoBold
        case .comment: .monoItalic
        case .number, .string: .mono
        }
    }

    private static func tone(_ syntax: Highlighter.Kind) -> StoryRow.Tone {
        switch syntax {
        case .keyword: .active
        case .comment: .muted
        case .number: .voted
        case .string: .string
        }
    }

    private mutating func write(_ text: String) {
        ink.plain += text
        length += text.utf16.count
    }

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
            case .code(let sources):
                y += max(0, 7 - margin)
                let top = y, texts = ink.texts.count, spans = ink.lines.count, recorded = lines.count
                y += 9
                for source in sources {
                    line(source, x: x + 12, width: .greatestFiniteMagnitude, role: .mono, size: 14, leading: 21)
                }
                y += 9
                let rect = CGRect(x: x, y: top, width: width, height: y - top), reach = (ink.lines[spans...].map(\.maxX).max() ?? x) + 12 - x
                if reach > width {
                    for n in recorded..<lines.count { lines[n].code = (ink.codes.count, rect) }
                    ink.codes.append(Ink.Code(rect: rect, width: reach, texts: texts..<ink.texts.count, lines: spans..<ink.lines.count))
                }
                ink.boxes.append(Ink.Box(rect: rect, fill: .tint))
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
        let indent = zoom(15.5) * 1.35
        for (n, item) in list.items.enumerated() {
            y += CGFloat(item.gapBefore) * zoom(24)
            let top = y
            write(String(repeating: "  ", count: level) + (list.ordered ? "\(n + 1). " : "• "))
            line(item.spans, x: x + indent, width: width - indent)
            if list.ordered {
                let label = "\(n + 1). "
                let size = zoom(15.5), font = Fonts.font(.regular, size)
                let baseline = top + (zoom(24) - CTFontGetAscent(font) - CTFontGetDescent(font)) / 2 + CTFontGetAscent(font)
                ink.texts.append(StoryRow.Text(string: label, x: x + indent - Fonts.width(label, .regular, size), baseline: baseline, role: .regular, size: size, tone: .active))
            } else {
                let side = zoom(5.5)
                ink.boxes.append(Ink.Box(rect: CGRect(x: x + indent - zoom(14.5) - side / 2, y: top + zoom(13) - side / 2, width: side, height: side), fill: .active, round: level > 0))
            }
            if let children = item.children { self.list(children, x: x + indent, width: width - indent, level: level + 1) }
        }
    }

    mutating func line(_ spans: [Markdown.Span], x: CGFloat, width: CGFloat, tone: StoryRow.Tone = .ink, role: FontRole = .regular,
                       size: CGFloat = 15.5, leading: CGFloat = 24) {
        let size = zoom(size), leading = zoom(leading), mono = zoom(14)
        defer { write("\n") }
        guard !spans.isEmpty else { y += leading; return }
        struct Part { var range: NSRange; var role: FontRole; var size: CGFloat; var tone: StoryRow.Tone; var link: URL?; var id: Int; var code: Bool; var plain: Int }
        let string = NSMutableAttributedString()
        var parts: [Part] = []
        for span in spans {
            let code = span.style.contains(.code)
            let r: FontRole = span.syntax.map(Self.role) ?? (code ? .mono : span.style.isSuperset(of: [.bold, .italic]) ? .boldItalic : span.style.contains(.bold) ? .bold : span.style.contains(.italic) ? .italic : role)
            let s = code ? mono : size
            let font = Fonts.font(r, s)
            if code { string.append(NSAttributedString(string: "\u{200B}", attributes: [Self.font: font, Self.kern: 4])) }
            let start = string.length
            string.append(NSAttributedString(string: span.text, attributes: [Self.font: font]))
            if code, string.length > start {
                string.addAttribute(Self.kern, value: 4, range: string.mutableString.rangeOfComposedCharacterSequence(at: string.length - 1))
            }
            parts.append(Part(range: NSRange(location: start, length: string.length - start), role: r, size: s, tone: span.link != nil ? .active : span.syntax.map(Self.tone) ?? tone, link: span.link, id: links, code: code, plain: length))
            write(span.text)
            if span.link != nil { links += 1 }
        }

        let text = string.mutableString
        let typesetter = CTTypesetterCreateWithAttributedString(string)
        let base = Fonts.font(role, size), codeFont = Fonts.font(.mono, mono)
        let offset = (leading - CTFontGetAscent(base) - CTFontGetDescent(base)) / 2 + CTFontGetAscent(base)
        var start = 0
        while start < text.length {
            let count = max(1, CTTypesetterSuggestLineBreak(typesetter, start, Double(width)))
            let line = CTTypesetterCreateLine(typesetter, CFRange(location: start, length: count))
            let baseline = y + offset, end = start + count
            func at(_ i: Int) -> CGFloat { x + CTLineGetOffsetForStringIndex(line, i, nil) }
            var pieces: [BodyText.Line.Piece] = []
            for part in parts {
                let lo = max(part.range.location, start), hi = min(NSMaxRange(part.range), end)
                guard lo < hi else { continue }
                if records { pieces.append(.init(source: NSRange(location: lo, length: hi - lo), start: part.plain + lo - part.range.location)) }
                var segment = text.substring(with: NSRange(location: lo, length: hi - lo))
                if hi == end { while segment.last?.isWhitespace == true { segment.removeLast() } }
                var left = at(lo), right = at(hi)
                if segment.unicodeScalars.contains(where: { 0x590...0x8FF ~= $0.value }) {
                    // Right-to-left text starts at its right edge, and the mark keeps its order when drawn alone.
                    let edges = (lo...lo + segment.utf16.count).map(at)
                    (left, right) = (edges.min() ?? left, edges.max() ?? right)
                    segment = "\u{200E}" + segment
                }
                if part.code {
                    let from = lo == part.range.location ? at(lo - 1) : left
                    ink.boxes.append(Ink.Box(rect: CGRect(x: from, y: baseline - CTFontGetAscent(codeFont) - 1, width: right - from,
                                                          height: CTFontGetAscent(codeFont) + CTFontGetDescent(codeFont) + 2), fill: .tint))
                }
                if !segment.isEmpty, segment.contains(where: { !$0.isWhitespace }) {
                    ink.texts.append(StoryRow.Text(string: segment, x: left, baseline: baseline, role: part.role, size: part.size, tone: part.tone))
                }
                if let url = part.link { ink.links.append((CGRect(x: left, y: y, width: right - left, height: leading), url, part.id, text.substring(with: part.range))) }
            }
            let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
            ink.lines.append(CGRect(x: x, y: y, width: width - CGFloat(CTLineGetTrailingWhitespaceWidth(line)), height: leading))
            if let first = pieces.first, let last = pieces.last {
                let range = NSRange(location: first.start, length: last.start + last.source.length - first.start)
                lines.append(BodyText.Line(line: line, rect: CGRect(x: x, y: y, width: width, height: leading), range: range, pieces: pieces))
            }
            y += leading
            start = end
        }
    }
}

nonisolated extension ReactionKind {
    var title: String {
        switch self {
        case .love: "Love"
        case .fun: "Fun"
        case .insightful: "Insightful"
        case .thanks: "Thank you"
        case .wtf: "WTF"
        case .sad: "Sad"
        }
    }
}

nonisolated struct CommentLayout {
    static let gap: CGFloat = 6

    struct Badge {
        let icon, count: String
        let x, middle: CGFloat
        var mine = false
    }

    let comment: Comment
    let zoom: Zoom
    let id: Int
    let depth: Int
    let live: Bool
    let label: String
    let score: String
    let avatar: String?
    var portrait: (source: Avatar, image: CGImage?)?
    let rowX, contentX, right: CGFloat
    var measure: CGFloat { zoom.measure(right - contentX) }
    var heading = Ink()
    var headingHeight: CGFloat = 0
    var parent: (rect: CGRect, id: Int)?
    var author: CGRect?
    var context, edit, anonymize, delete: CGRect?
    var body = Ink()
    var bodyHeight: CGFloat = 0
    var reactions: [Badge] = []
    var reactionsHeight: CGFloat = 0
    /// The React button, when the viewer can react. Relative to the reactions row.
    var react: CGRect?

    var reactionsLabel: String {
        "Reactions: " + comment.reactions.map { "\($0.kind.title), \($0.count)\($0.kind == comment.mine ? ", including yours" : "")" }.joined(separator: ", ")
    }

    var avatarCenter: CGPoint { CGPoint(x: contentX + zoom.icon(15), y: max(zoom.icon(30), zoom(16.2)) / 2) }

    func height(collapsed: Bool) -> CGFloat {
        let heading = headingHeight + Self.gap
        return collapsed ? heading : heading + bodyHeight + reactionsHeight + (live ? zoom.icon(33) : 0)
    }
}

nonisolated struct ThreadLayout {
    let width: CGFloat
    let scale: CGFloat
    let zoom: Zoom
    let now: Int
    var names: [Int: String] = [:]
    /// Whether every comment links back to its thread, as in the inbox.
    var inbox = false
    /// The linked comment, which wears a badge when it is the member's own.
    var target: Int?

    init(width: CGFloat, scale: CGFloat, zoom: Zoom, now: Int) {
        self.zoom = zoom
        self.width = width
        self.scale = scale
        self.now = now
    }

    func body(_ markdown: String) -> LeadBody {
        var flow = Flow(zoom)
        flow.blocks(Markdown.parse(markdown, story: true), x: LeadBody.x(zoom), width: LeadBody.measure(width, zoom))
        return LeadBody(markdown: markdown, zoom: zoom, ink: flow.ink, height: flow.y)
    }

    private static func replyName(_ source: Comment.Source) -> String? {
        guard source.title.hasPrefix("↳ "), let end = source.title.range(of: " · ") else { return nil }
        return String(source.title[source.title.index(source.title.startIndex, offsetBy: 2)..<end.lowerBound])
    }

    mutating func comments(_ comments: [Comment]) -> [CommentLayout] {
        let indent: CGFloat = zoom.isWide ? 32 : 20, edge: CGFloat = zoom.isWide ? 19 : 3, margin: CGFloat = zoom.isWide ? 22 : 8
        let deepest = max(0, Int((width - edge - margin - zoom.icon(40) - zoom(zoom.isWide ? 448 : 200)) / indent))
        return comments.map { c in
            let live = c.status == .live
            if live, let name = c.author?.name { names[c.id] = name }
            let rowX = edge + indent * CGFloat(min(c.depth, deepest))
            var row = CommentLayout(
                comment: c, zoom: zoom,
                id: c.id, depth: c.depth, live: live, label: label(c), score: String(c.score),
                avatar: live ? c.author?.avatar.map { "avatar\($0.hashValue)" } : "deleted",
                portrait: live ? c.author?.avatar.map { ($0, PixelArt.avatar($0, size: zoom.icon(30), scale: scale)) } : nil,
                rowX: rowX, contentX: rowX + zoom.icon(40), right: width - margin)
            heading(c, into: &row)
            var flow = Flow(zoom)
            if live {
                flow.blocks(Markdown.parse(c.markdown, story: false), x: row.contentX, width: row.measure)
            } else {
                let text = switch c.status {
                case .moderated: "this comment was hidden by a moderator"
                case .deleted: "this comment was deleted"
                default: "this comment is unavailable"
                }
                flow.line([Markdown.Span(text: text)], x: row.contentX, width: row.measure, tone: .muted, role: .italic)
            }
            row.body = flow.ink
            row.bodyHeight = flow.y
            if live { reactions(c, into: &row) }
            return row
        }
    }

    private func reactions(_ c: Comment, into row: inout CommentLayout) {
        guard !c.reactions.isEmpty || c.canReact else { return }
        let line = zoom.icon(26)
        var x = row.contentX, top: CGFloat = 4
        func place(_ width: CGFloat) {
            if x > row.contentX, x + width > row.right {
                x = row.contentX
                top += line
            }
        }
        for reaction in c.reactions {
            let count = String(reaction.count), width = zoom.icon(19) + Fonts.width(count, .monoMedium, zoom.icon(12))
            place(width)
            row.reactions.append(.init(icon: reaction.kind.rawValue, count: count, x: x, middle: top + line / 2, mine: reaction.kind == c.mine))
            x += width + 10
        }
        if c.canReact {
            let width = c.reactions.isEmpty ? zoom.icon(21) + Fonts.width("React", .regular, zoom.icon(13)) : zoom.icon(28)
            place(width)
            row.react = CGRect(x: x, y: top, width: width, height: line)
        }
        row.reactionsHeight = top + line
    }

    private func label(_ c: Comment) -> String {
        guard c.status == .live, let author = c.author else { return "Unavailable comment" }
        return [author.name, author.isModerator ? "moderator" : nil, c.isOriginalPoster ? "original poster" : nil,
                c.parentID.flatMap { names[$0] }.map { "reply to \($0)" }, c.time.map { StoryRow.age(from: $0, to: now) },
                c.isEdited ? "edited" : nil, "\(c.score) points"].compactMap(\.self).joined(separator: ", ")
    }

    static func text(_ markdown: String, story: Bool, x: CGFloat, width: CGFloat, zoom: Zoom) -> BodyText {
        var flow = Flow(zoom, records: true)
        flow.blocks(Markdown.parse(markdown, story: story), x: x, width: width)
        var plain = flow.ink.plain
        while plain.last == "\n" { plain.removeLast() }
        return BodyText(string: plain as NSString, lines: flow.lines)
    }

    private struct Piece {
        enum Kind { case text(String, FontRole, StoryRow.Tone, CGFloat), avatar, badge, own }
        var kind: Kind
        var width: CGFloat
    }

    private func heading(_ c: Comment, into row: inout CommentLayout) {
        let size = zoom(12), side = zoom.icon(30), badge = zoom(27.8), room = row.right - row.contentX - zoom.icon(67)
        func text(_ s: String, _ role: FontRole, _ tone: StoryRow.Tone, beside used: CGFloat = 0, size: CGFloat = zoom(12)) -> Piece {
            let s = Fonts.fit(s, role, size, in: room - used)
            return Piece(kind: .text(s, role, tone, size), width: Fonts.width(s, role, size))
        }
        var groups: [(pieces: [Piece], gap: CGFloat, tag: Int)] = []
        if c.status == .live, let author = c.author {
            var pieces = [Piece(kind: .avatar, width: side), text(author.name, .bold, .ink, beside: side + 6 + (author.isModerator ? badge + 6 : 0))]
            if author.isModerator { pieces.append(Piece(kind: .badge, width: badge)) }
            groups.append((pieces, 6, author.isAnonymous ? 0 : 3))
            if c.isOriginalPoster { groups.append(([text("OP", .mono, .active)], 0, 0)) }
        } else {
            let label = switch c.status {
            case .moderated: "moderated comment"
            case .deleted: "deleted comment"
            default: "unavailable comment"
            }
            groups.append(([Piece(kind: .avatar, width: side), text(label, .bold, .muted, beside: side + 6)], 6, 0))
        }
        if !inbox, let parent = c.parentID, let name = names[parent] ?? c.source.flatMap(Self.replyName) {
            groups.append(([text("↩\u{FE0E}", .medium, .active), text(name, .medium, .active, beside: zoom(16) + 3)], 3, 1))
        }
        if c.isUnread { groups.append(([text("NEW", .monoMedium, .voted, size: zoom(11))], 0, 0)) }
        if c.isOwn, c.id == target { groups.append(([Piece(kind: .own, width: Fonts.width("YOUR COMMENT", .monoBold, zoom(11)) + 10)], 0, 0)) }
        let links = groups.count
        if let time = c.time { groups.append(([text(StoryRow.age(from: time, to: now), .regular, .muted)], 0, 2)) }
        if c.isEdited, c.status == .live { groups.append(([text("edited", .regular, .muted)], 0, 2)) }
        if c.source != nil || inbox { groups.append(([text("context", .regular, .muted)], 0, 4)) }
        if c.canEdit { groups.append(([text("Edit", .regular, .muted)], 0, 5)) }
        if c.canAnonymize { groups.append(([text("Remove my name", .regular, .muted)], 0, 7)) }
        if c.canDelete { groups.append(([text("Delete", .regular, .muted)], 0, 6)) }
        func width(_ group: (pieces: [Piece], gap: CGFloat, tag: Int)) -> CGFloat { group.pieces.reduce(0) { $0 + $1.width } + group.gap * CGFloat(group.pieces.count - 1) }

        var lines: [[Int]] = [[]], x: CGFloat = 0
        for (i, group) in groups.enumerated() {
            let w = width(group)
            // The links move to the next line together when they fit there.
            let together = i == links && !zoom.isStacked ? groups[links...].reduce(-7) { $0 + 7 + width($1) } : w
            if !lines[lines.count - 1].isEmpty, x + 7 + (together > room ? w : together) > room {
                lines.append([])
                x = 0
            }
            x += (lines[lines.count - 1].isEmpty ? 0 : 7) + w
            lines[lines.count - 1].append(i)
        }

        var ink = Ink(), top: CGFloat = 0
        let font = Fonts.font(.regular, size), lineHeight = zoom(16.2), reach = max(15, lineHeight / 2)
        let textOffset = (CTFontGetAscent(font) - CTFontGetDescent(font)) / 2
        for line in lines {
            let height: CGFloat = line.contains { groups[$0].pieces.contains { if case .avatar = $0.kind { true } else { false } } } ? max(side, lineHeight) : lineHeight
            let middle = top + height / 2
            var x = row.contentX
            for (n, g) in line.enumerated() {
                if n > 0 { x += 7 }
                let start = x
                for (k, piece) in groups[g].pieces.enumerated() {
                    if k > 0 { x += groups[g].gap }
                    switch piece.kind {
                    case .text(let s, let role, let tone, let size):
                        ink.texts.append(StoryRow.Text(string: s, x: x, baseline: middle + textOffset, role: role, size: size, tone: tone))
                    case .badge:
                        ink.boxes.append(Ink.Box(rect: CGRect(x: x, y: middle - zoom(7.5), width: badge, height: zoom(15)), fill: .active))
                        ink.texts.append(StoryRow.Text(string: "MOD", x: x + zoom(4.4), baseline: middle + zoom(3.6), role: .monoBold, size: zoom(10), tone: .paper))
                    case .own:
                        ink.boxes.append(Ink.Box(rect: CGRect(x: x, y: middle - zoom(8.5), width: piece.width, height: zoom(17)), fill: .sun))
                        ink.texts.append(StoryRow.Text(string: "YOUR COMMENT", x: x + 5, baseline: middle + zoom(4), role: .monoBold, size: zoom(11), tone: .night))
                    case .avatar:
                        break
                    }
                    x += piece.width
                }
                if groups[g].tag == 1, let parent = c.parentID { row.parent = (CGRect(x: start - 4, y: middle - reach, width: x - start + 8, height: reach * 2), parent) }
                let link = CGRect(x: start - 4, y: middle - reach, width: x - start + 8, height: reach * 2)
                switch groups[g].tag {
                case 4: row.context = link
                case 5: row.edit = link
                case 6: row.delete = link
                case 7: row.anonymize = link
                default: break
                }
                if groups[g].tag == 3 { row.author = CGRect(x: start - 4, y: top, width: x - start + 8, height: height) }
            }
            top += height + 2
        }
        row.heading = ink
        row.headingHeight = max(side, top - 2)
    }
}
