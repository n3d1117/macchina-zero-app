import CoreText
import MZCore
#if os(macOS)
import AppKit
#else
import UIKit
#endif
import ZeroKitCore

struct ChatTheme {
    let paper, text, hint, stamp, slate, rule, react, live, gold, accent, active, border, ink: Color
    let names: [Color]

    static let light = ChatTheme(paper: Theme.light.paper, text: Color(0x22233c), hint: Color(0x64677f), stamp: Color(0x6b6b82), slate: Color(0xf5f4fa), rule: Color(0xdddae8), react: Color(0xeeeaf9),
                                 live: Color(0x039d6e), gold: Color(0xab5200), accent: Color(0x5846ad), active: Theme.light.active, border: Theme.light.border, ink: Theme.light.ink,
                                 names: [0x9f4257, 0x006e7c, 0x7b429e, 0x3268ae, 0x826000, 0x27773c, 0x834733, 0x5644bd, 0xa4367d].map { Color($0) })
    static let dark = ChatTheme(paper: Color(0x1b192d), text: Color(0xf0eef9), hint: Color(0xb8b4cf), stamp: Color(0xa19dbd), slate: Color(0x24223c), rule: Color(0x3b3856), react: Color(0x302e4d),
                                live: Color(0x6ce8bc), gold: Color(0xffe181), accent: Color(0xb5acf9), active: Theme.dark.active, border: Theme.dark.border, ink: Theme.dark.ink,
                                names: [0xff9ab3, 0x74e1d3, 0xdaa1ff, 0x83c4ff, 0xffda79, 0xbbdf76, 0xffaf86, 0xb6b0ff, 0xf2a0d8].map { Color($0) })

    func color(_ tone: ChatRow.Tone) -> Color {
        switch tone {
        case .text: text
        case .hint: hint
        case .stamp: stamp
        case .accent: accent
        case .gold: gold
        case .active: active
        case .border: border
        case .slate: slate
        case .react: react
        case .name(let n): names[n]
        case .tint(let n): names[n]
        }
    }

    /// The site's dialogs over the room take its paper and text.
    var dialog: Theme {
        let site: Theme = paper == Theme.light.paper ? .light : .dark
        return Theme(paper: paper, ink: text, muted: hint, line: site.line, tint: site.tint, active: active, border: border, selected: site.selected, highlight: site.highlight, voted: site.voted)
    }

    func mix(_ color: Color, _ share: Float) -> Color { paper + (color - paper) * share }
}

/// One message of Home chat, or a story that reached Home, laid out like a line of IRC.
nonisolated struct ChatRow {
    enum Tone: Hashable {
        case text, hint, stamp, accent, gold, active, border, slate, react
        case name(Int)
        /// A name's colour, as a wash behind it.
        case tint(Int)
    }

    struct Text {
        var string: String
        var x, baseline: CGFloat
        var role: FontRole
        var size: CGFloat
        var tone: Tone
        var opacity: Float = 1
    }

    struct Box {
        var rect: CGRect
        var tone: Tone
        /// A ring, for a nested list's bullets.
        var isRing = false
        var isRound = false
    }

    struct Chip {
        let kind: ReactionKind
        let count: String
        let isMine: Bool
        var rect: CGRect
    }

    struct Mention {
        let name: String
        let source: String?
        var rect: CGRect
        var isLinked: Bool { source != nil }
    }

    struct Link {
        let rect: CGRect
        let url: URL
        let id: Int
        let label: String
    }

    struct Key: Hashable {
        let row: ChatLog.Row
        let style: Style
        let isOpen: Bool
    }

    struct Style: Hashable {
        let width: CGFloat
        let text: CGFloat
        let me: String
        let zone: TimeZone
        var zoom: Zoom { Zoom(text: text) }
    }

    let key: Key
    var row: ChatLog.Row { key.row }
    var id: String { key.row.id }
    var zoom: Zoom { key.style.zoom }
    private(set) var texts: [Text] = []
    private(set) var boxes: [Box] = []
    private(set) var arrows: [(center: CGPoint, tone: Tone)] = []
    private(set) var links: [Link] = []
    private(set) var mentions: [Mention] = []
    /// What follows the message, below the fold when it has one.
    private(set) var tail: [Text] = []
    private(set) var chips: [Chip] = []
    private(set) var nick = CGRect.zero
    private(set) var add = CGPoint.zero
    private(set) var fold: CGRect?
    /// Where a folded message is cut.
    private(set) var cut: CGFloat?
    private(set) var isAddressed = false
    private(set) var height: CGFloat = 0
    private(set) var time = ""
    /// The start of the message in one line, for excerpts.
    private(set) var plain = ""
    let left: CGFloat

    /// The line above the first message the member has missed.
    static func mark(_ style: Style) -> ChatRow { ChatRow(Key(row: .mark, style: style, isOpen: false)) }
    var isMark: Bool { id == ChatLog.Row.mark.id }

    var line: CGFloat { zoom(20) }
    var tint: Int { ChatText.color(row.name) }
    var avatarCenter: CGPoint { CGPoint(x: left - 6 - zoom.icon(10), y: 2 + line / 2 + 0.9) }
    var label: String {
        isMark ? row.text : row.isNews ? "From Home, \(row.text), \(time)" : row.isRemoved ? "Message removed, \(time)" : ([row.name + ":", row.text, time] + chips.map { "\($0.kind.title) \($0.count)" + ($0.isMine ? ", including yours" : "") }).joined(separator: " ")
    }

    @concurrent static func make(_ keys: [Key]) async -> [ChatRow] { keys.map(ChatRow.init) }

    static func clock(_ time: Int, zone: TimeZone, seconds: Bool = false) -> String {
        let s = (time / 1000 + zone.secondsFromGMT(for: Date(timeIntervalSince1970: Double(time) / 1000))) % 86400
        func two(_ n: Int) -> String { n < 10 ? "0\(n)" : String(n) }
        return two(s / 3600) + ":" + two(s / 60 % 60) + (seconds ? ":" + two(s % 60) : "")
    }

    private init(_ key: Key) {
        self.key = key
        let zoom = key.style.zoom, pad: CGFloat = key.style.width <= 360 ? 7 : 10
        left = pad + zoom.icon(20) + 6
        time = Self.clock(key.row.time, zone: key.style.zone)
        height = 2
        defer { plain = String(plain.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(160)) }
        if isMark {
            height = 21 + zoom.bar(14)
        } else if key.row.isNews {
            news(right: key.style.width - pad)
        } else if key.row.isRemoved {
            flow([.text("Message removed", .italic, .hint, link: nil), timeAtom], x: left, right: key.style.width - pad)
            height += 2
        } else { 
            message(right: key.style.width - pad - 33)
        }
    }

    // MARK: Inline

    private enum Atom {
        case nick, mention(String, name: String, source: String?), chips([ReactionKind]), time, home, external
    }

    private enum Piece {
        case text(String, FontRole, Tone, link: (url: URL, id: Int)?)
        case code(String)
        case atom(Atom, CGFloat)
    }

    private static let font = NSAttributedString.Key(kCTFontAttributeName as String)
    private static let kern = NSAttributedString.Key(kCTKernAttributeName as String)
    private static let delegate = NSAttributedString.Key(kCTRunDelegateAttributeName as String)

    /// Keeps room in a line for something that is not text.
    private static func room(_ width: CGFloat) -> CTRunDelegate? {
        let stored = UnsafeMutablePointer<CGFloat>.allocate(capacity: 1)
        stored.initialize(to: width)
        var callbacks = CTRunDelegateCallbacks(version: kCTRunDelegateVersion1, dealloc: { $0.deallocate() }, getAscent: { _ in 0 }, getDescent: { _ in 0 }, getWidth: { $0.load(as: CGFloat.self) })
        return CTRunDelegateCreate(&callbacks, stored)
    }

    /// The baseline of a line this tall.
    private static func baseline(_ role: FontRole, _ size: CGFloat, _ leading: CGFloat) -> CGFloat {
        let font = Fonts.font(role, size), ascent = CTFontGetAscent(font)
        return (leading - ascent - CTFontGetDescent(font)) / 2 + ascent
    }

    private var chipWidth: (ReactionKind) -> CGFloat {
        let zoom = zoom, counts = row.counts
        return { kind in 10 + zoom.icon(16) + 4 + Fonts.width(String(counts[ReactionKind.allCases.firstIndex(of: kind)!]), .monoMedium, zoom(12)) }
    }

    /// Lays out pieces from `height` down, and moves past them.
    private mutating func flow(_ pieces: [Piece], x: CGFloat, right: CGFloat, size: CGFloat = 15, leading: CGFloat = 20) {
        let size = zoom(size), leading = zoom(leading), codeSize = size * 0.9
        guard !pieces.isEmpty else { return height += leading }
        let string = NSMutableAttributedString(), base = Self.baseline(.regular, size, leading)
        var ranges: [NSRange] = []
        for piece in pieces {
            let start = string.length
            switch piece {
            case .text(let text, let role, _, _): string.append(NSAttributedString(string: text, attributes: [Self.font: Fonts.font(role, size)]))
            case .code(let text):
                let font = Fonts.font(.mono, codeSize)
                string.append(NSAttributedString(string: "\u{200B}", attributes: [Self.font: font, Self.kern: 4]))
                string.append(NSAttributedString(string: text, attributes: [Self.font: font]))
                string.addAttribute(Self.kern, value: 4, range: string.mutableString.rangeOfComposedCharacterSequence(at: string.length - 1))
            case .atom(_, let width):
                string.append(NSAttributedString(string: "\u{FFFC}", attributes: [Self.font: Fonts.font(.regular, size), Self.delegate: Self.room(width) as Any]))
            }
            ranges.append(NSRange(location: start, length: string.length - start))
        }
        let text = string.mutableString, typesetter = CTTypesetterCreateWithAttributedString(string)
        var start = 0
        while start < text.length {
            let count = max(1, CTTypesetterSuggestLineBreak(typesetter, start, Double(right - x))), end = start + count
            let line = CTTypesetterCreateLine(typesetter, CFRange(location: start, length: count)), baseline = height + base
            func at(_ i: Int) -> CGFloat { x + CTLineGetOffsetForStringIndex(line, i, nil) }
            for (piece, range) in zip(pieces, ranges) {
                let lo = max(range.location, start), hi = min(NSMaxRange(range), end)
                guard lo < hi else { continue }
                if case .atom(let atom, let width) = piece {
                    place(atom, at: at(lo), width: width, leading: leading, isText: size == zoom(15))
                    continue
                }
                var segment = text.substring(with: NSRange(location: lo, length: hi - lo)), a = at(lo), b = at(hi)
                if hi == end { while segment.last?.isWhitespace == true { segment.removeLast() } }
                if segment.unicodeScalars.contains(where: { 0x590...0x8FF ~= $0.value }) {
                    let edges = (lo...lo + segment.utf16.count).map(at)
                    (a, b) = (edges.min() ?? a, edges.max() ?? b)
                    segment = "\u{200E}" + segment
                }
                switch piece {
                case .code:
                    let font = Fonts.font(.mono, codeSize), ascent = CTFontGetAscent(font)
                    boxes.append(Box(rect: CGRect(x: a, y: baseline - ascent - 2, width: b - a, height: ascent + CTFontGetDescent(font) + 4), tone: .react))
                    let glyphs = segment.replacing("\u{200B}", with: "")
                    if glyphs.contains(where: { !$0.isWhitespace }) { texts.append(Text(string: glyphs, x: lo == range.location ? at(lo + 1) : a, baseline: baseline, role: .mono, size: codeSize, tone: .accent)) }
                case .text(_, let role, let tone, let link):
                    guard segment.contains(where: { !$0.isWhitespace }) else { continue }
                    texts.append(Text(string: segment, x: a, baseline: baseline, role: role, size: size, tone: tone))
                    if let link {
                        let edge = min(b, x + CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil) - CTLineGetTrailingWhitespaceWidth(line)))
                        if !row.isNews { boxes.append(Box(rect: CGRect(x: a, y: baseline + 3, width: edge - a, height: 1), tone: .accent)) }
                        links.append(Link(rect: CGRect(x: a, y: height, width: edge - a, height: leading), url: link.url, id: link.id, label: text.substring(with: range)))
                    }
                case .atom: break
                }
            }
            height += leading
            start = end
        }
    }

    private mutating func place(_ atom: Atom, at x: CGFloat, width: CGFloat, leading: CGFloat, isText: Bool) {
        let top = height
        switch atom {
        case .nick:
            let size = zoom(13), baseline = top + Self.baseline(.regular, zoom(15), leading), bracket = Fonts.width("<", .monoBold, size), name = Tone.name(tint)
            texts.append(Text(string: "<", x: x, baseline: baseline, role: .monoBold, size: size, tone: name, opacity: 0.75))
            texts.append(Text(string: row.name, x: x + bracket, baseline: baseline, role: .monoBold, size: size, tone: name))
            texts.append(Text(string: ">", x: x + width - 6 - bracket, baseline: baseline, role: .monoBold, size: size, tone: name, opacity: 0.75))
            nick = CGRect(x: x, y: top, width: width - 6, height: leading)
        case .mention(let text, let name, let source):
            let size = zoom(15) * 0.94, tone = Tone.name(ChatText.color(name)), rect = CGRect(x: x, y: top, width: width, height: leading)
            if name == key.style.me { boxes.append(Box(rect: rect, tone: .tint(ChatText.color(name)))) }
            if source != nil { arrows.append((CGPoint(x: x + size / 2, y: rect.midY), tone)) }
            texts.append(Text(string: text, x: source == nil ? x : x + size + 2, baseline: top + Self.baseline(.monoMedium, size, leading), role: .monoMedium, size: size, tone: tone))
            mentions.append(Mention(name: name, source: source, rect: rect))
        case .chips(let kinds):
            var x = x + width - kinds.map(chipWidth).reduce(CGFloat(kinds.count - 1) * 4, +)
            for kind in kinds {
                let chip = CGRect(x: x, y: top + leading / 2 - (zoom(16) + 2) / 2, width: chipWidth(kind), height: zoom(16) + 2), n = ReactionKind.allCases.firstIndex(of: kind)!
                chips.append(Chip(kind: kind, count: String(row.counts[n]), isMine: row.mine == kind, rect: chip))
                x += chip.width + 4
            }
        case .time:
            let size = zoom(11)
            tail.append(Text(string: time, x: x + 7, baseline: top + Self.baseline(.mono, size, zoom(20)), role: .mono, size: size, tone: .stamp))
            add = CGPoint(x: x + width + 5 + zoom.icon(14), y: top + zoom(20) / 2)
        case .home:
            var x = x
            for letter in "FROM HOME" {
                texts.append(Text(string: String(letter), x: x, baseline: top + Self.baseline(.regular, zoom(14), leading), role: .monoBold, size: zoom(12), tone: .gold))
                x += Fonts.width(String(letter), .monoBold, zoom(12)) + 0.42
            }
        case .external:
            texts.append(Text(string: "↗\u{FE0E}", x: x + 7, baseline: top + Self.baseline(.regular, zoom(14), leading), role: .mono, size: zoom(16), tone: .accent))
        }
    }

    private var timeAtom: Piece { .atom(.time, 7 + Fonts.width(time, .mono, zoom(11))) }

    // MARK: Rows

    private mutating func news(right: CGFloat) {
        guard let url = URL(string: row.id, relativeTo: MZClient.site)?.absoluteURL else { return }
        let home = "FROM HOME".reduce(CGFloat(0)) { $0 + Fonts.width(String($1), .monoBold, zoom(12)) + 0.42 } + 6
        flow([.atom(.home, home), .text(row.text, .medium, .accent, link: (url, 0)), .atom(.external, 7 + Fonts.width("↗\u{FE0E}", .mono, zoom(16))), timeAtom], x: left, right: right, size: 14)
        height += 2
    }

    private mutating func message(right: CGFloat) {
        let me = key.style.me, isMine = row.name == me
        if !isMine, row.text.lowercased().hasPrefix(me + ":") { isAddressed = true }
        var ordinals: [String: Int] = [:], linkCount = 0, isCodeLast = false
        let hasMentions = row.text.utf8.contains(0x40)
        var excerpt = ""
        defer { plain = excerpt }

        func pieces(_ spans: [Markdown.Span], tone: Tone = .text, italic: Bool = false, isCode: Bool = false) -> [Piece] {
            var result: [Piece] = []
            for span in spans { excerpt += span.text }
            excerpt += " "
            for span in spans {
                let isLiteral = isCode || span.link != nil || span.style.contains(.code)
                if span.link != nil || !span.style.isEmpty { isCodeLast = false }
                let isItalic = italic || span.style.contains(.italic), isBold = span.style.contains(.bold)
                let role: FontRole = isBold ? isItalic ? .boldItalic : .bold : isItalic ? .italic : .regular
                func add(_ text: String) {
                    guard !text.isEmpty else { return }
                    if span.style.contains(.code) { return result.append(.code(text)) }
                    var link: (URL, Int)?
                    if let url = span.link {
                        link = (url, linkCount)
                        linkCount += 1
                    }
                    result.append(.text(text, role, span.link == nil ? tone : .accent, link: link))
                }
                guard hasMentions, case let found = ChatText.mentions(in: span.text), !found.isEmpty else {
                    add(span.text)
                    continue
                }
                let ns = span.text as NSString
                var last = 0
                for mention in found {
                    let n = ordinals[mention.name, default: 0]
                    ordinals[mention.name] = n + 1
                    if isLiteral || mention.isPlain { continue }
                    add(ns.substring(with: NSRange(location: last, length: mention.range.location - last)))
                    let text = ns.substring(with: mention.range), source = row.refs["\(mention.name).\(n)"], size = zoom(15) * 0.94
                    if mention.name == me, !isMine { isAddressed = true }
                    isCodeLast = false
                    result.append(.atom(.mention(text, name: mention.name, source: source), Fonts.width(text, .monoMedium, size) + (source == nil ? 0 : size + 2)))
                    last = NSMaxRange(mention.range)
                }
                add(ns.substring(from: last))
            }
            return result
        }

        let side = zoom(6), edge = zoom(12)
        func bullets(_ list: Markdown.List, _ row: inout ChatRow, x: CGFloat, right: CGFloat, level: Int) {
            row.height += side
            let top = row.height, slot = row.boxes.count, inset = zoom(22)
            row.boxes.append(Box(rect: .zero, tone: .slate))
            row.height += side
            for item in list.items {
                let middle = row.height + zoom(21.75) / 2 + 0.6, dot = zoom(5.5)
                row.boxes.append(Box(rect: CGRect(x: x + inset - zoom(14.5) - dot / 2, y: middle - dot / 2, width: dot, height: dot), tone: .text, isRing: level > 0, isRound: true))
                row.flow(pieces(item.spans), x: x + inset, right: right - edge, leading: 21.75)
                if let children = item.children { bullets(children, &row, x: x + inset, right: right - edge, level: level + 1) }
            }
            row.height += side
            row.boxes[slot].rect = CGRect(x: x, y: top, width: right - x, height: row.height - top)
            row.height += 4
        }

        let name = Piece.atom(.nick, Fonts.width("<\(row.name)>", .monoBold, zoom(13)) + 6)
        var open: [Piece]? = [name], this = self
        func close() {
            if let line = open { this.flow(line, x: left, right: right) }
            open = nil
        }
        for block in Markdown.parse(row.text, story: false, isChat: true) {
            switch block {
            case .text(let lines):
                for (n, spans) in lines.enumerated() {
                    if n > 0 { close() }
                    open = (open ?? []) + pieces(spans)
                }
            case .quote(let spans), .heading(let spans, _):
                close()
                isCodeLast = false
                this.height += side
                let top = this.height, slot = this.boxes.count
                this.boxes += [Box(rect: .zero, tone: .slate), Box(rect: .zero, tone: .border)]
                this.height += side
                this.flow(pieces(spans, italic: true), x: left + 3 + edge, right: right - edge, leading: 21.75)
                this.height += side
                this.boxes[slot].rect = CGRect(x: left, y: top, width: right - left, height: this.height - top)
                this.boxes[slot + 1].rect = CGRect(x: left, y: top, width: 3, height: this.height - top)
                this.height += 4
            case .list(let items):
                close()
                isCodeLast = false
                bullets(items, &this, x: left, right: right, level: 0)
            case .code(let lines):
                close()
                this.height += 5
                let top = this.height, slot = this.boxes.count
                this.boxes += [Box(rect: .zero, tone: .slate), Box(rect: .zero, tone: .active)]
                this.height += side
                for spans in lines {
                    _ = pieces(spans, isCode: true)
                    this.code(spans, x: left + 3 + zoom(8), right: right - zoom(8))
                }
                this.height += side
                this.boxes[slot].rect = CGRect(x: left, y: top, width: right - left, height: this.height - top)
                this.boxes[slot + 1].rect = CGRect(x: left, y: top, width: 3, height: this.height - top)
                this.height += 5
                isCodeLast = true
            case .rule: break
            }
        }

        let kinds = ReactionKind.allCases.enumerated().filter { $0.offset < row.counts.count && row.counts[$0.offset] > 0 }.map(\.element), gap: CGFloat = isCodeLast ? 0 : 6
        var tail: [Piece] = []
        if !kinds.isEmpty {
            let widths = kinds.map(chipWidth), whole = widths.reduce(CGFloat(kinds.count - 1) * 4, +)
            if whole <= right - left - 10 {
                tail.append(.atom(.chips(kinds), gap + whole))
            } else {
                for (n, kind) in kinds.enumerated() { tail.append(.atom(.chips([kind]), (n == 0 ? gap : 4) + widths[n])) }
            }
        }
        tail.append(timeAtom)

        var whole = this
        if let open { whole.flow(open, x: left, right: right) }
        let limit = zoom(120)
        guard whole.height - 2 > limit else {
            this.flow((open ?? []) + tail, x: left, right: right)
            this.height += 2
            this.isAddressed = isAddressed
            self = this
            return
        }
        let title = key.isOpen ? "− Show less" : "+ Show more", size = zoom(13), wide = Fonts.width(title, .monoMedium, size), tall = zoom(24) + 2
        if !key.isOpen {
            whole.height = 2 + limit
            whole.cut = whole.height
        }
        let top = whole.height
        whole.fold = CGRect(x: left, y: top, width: wide, height: tall)
        let isTight = wide + 7 + Fonts.width(time, .mono, zoom(11)) > right - left
        if isTight { whole.height = top + tall }
        whole.flow(tail, x: isTight ? left : left + wide, right: right)
        whole.add.y += 2.5
        whole.tail.append(Text(string: title, x: left, baseline: top + 1 + Self.baseline(.monoMedium, size, zoom(24)), role: .monoMedium, size: size, tone: .accent))
        whole.height = max(whole.height, top + tall) + 2
        whole.isAddressed = isAddressed
        self = whole
    }

    /// A line of a code block, which wraps on phones.
    private mutating func code(_ spans: [Markdown.Span], x: CGFloat, right: CGFloat) {
        let size = zoom(12), leading = zoom(18)
        guard !spans.isEmpty else { return height += leading }
        let string = NSMutableAttributedString()
        var parts: [(range: NSRange, role: FontRole, tone: Tone)] = []
        for span in spans {
            let (role, tone): (FontRole, Tone) = switch span.syntax {
            case .keyword: (.monoBold, .name(2))
            case .number: (.mono, .name(0))
            case .string: (.mono, .name(5))
            case .comment: (.monoItalic, .hint)
            case nil: (.mono, .text)
            }
            let start = string.length
            string.append(NSAttributedString(string: span.text, attributes: [Self.font: Fonts.font(role, size)]))
            parts.append((NSRange(location: start, length: string.length - start), role, tone))
        }
        let text = string.mutableString, typesetter = CTTypesetterCreateWithAttributedString(string), base = Self.baseline(.mono, size, leading)
        var start = 0
        while start < text.length {
            let count = max(1, CTTypesetterSuggestLineBreak(typesetter, start, Double(right - x))), line = CTTypesetterCreateLine(typesetter, CFRange(location: start, length: count))
            for part in parts {
                let shown = NSIntersectionRange(part.range, NSRange(location: start, length: count))
                guard shown.length > 0, case let string = text.substring(with: shown), string.contains(where: { !$0.isWhitespace }) else { continue }
                texts.append(Text(string: string, x: x + CTLineGetOffsetForStringIndex(line, shown.location, nil), baseline: height + base, role: part.role, size: size, tone: part.tone))
            }
            height += leading
            start += count
        }
    }
}
