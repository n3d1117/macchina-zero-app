import Foundation
import MZCore

/// The server's `format.go`, so a body renders exactly as the site does.
nonisolated enum Markdown {
    struct Style: OptionSet, Hashable {
        let rawValue: UInt8
        static let italic = Style(rawValue: 1)
        static let bold = Style(rawValue: 2)
        static let code = Style(rawValue: 4)
    }

    struct Span {
        var text: String
        var style: Style = []
        var link: URL?
        var syntax: Highlighter.Kind?
    }

    struct Item {
        var spans: [Span]
        var children: List?
        var gapBefore = 0
    }

    struct List {
        var ordered: Bool
        var items: [Item]
    }

    enum Block {
        case text([[Span]])
        case quote([Span])
        case list(List)
        /// One entry per line.
        case code([[Span]])
        case heading([Span], level: Int)
        case rule
    }

    /// Chat folds runs of empty lines into one.
    static func parse(_ text: String, story: Bool, isChat: Bool = false) -> [Block] {
        var parser = Parser(links: story ? 128 : 16, highlights: story ? 2048 : 128, story: story, isChat: isChat)
        return parser.render(text)
    }

    private struct Parser {
        var links, highlights: Int
        let story, isChat: Bool
        var blocks: [Block] = []
        var lines: [[Span]] = []

        mutating func flush(beforeListOrQuote: Bool) {
            guard !lines.isEmpty else { return }
            if !beforeListOrQuote, lines.count > 0, lines[lines.count - 1].isEmpty { lines.removeLast() }
            if !lines.isEmpty { blocks.append(.text(lines)) }
            lines = []
        }

        mutating func render(_ text: String) -> [Block] {
            var rest = (isChat ? text.replacing(/[\u{2028}\u{2029}]/, with: "\n") : text).replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false).map(String.init)[...]
            while var line = rest.first {
                if isChat, ChatText.isBlank(line) {
                    if lines.last?.isEmpty == true {
                        rest = rest.dropFirst()
                        continue
                    }
                    line = ""
                }
                let (tag, _) = listMarker(line)
                let quote = line.hasPrefix(">")
                if tag != nil || quote {
                    flush(beforeListOrQuote: true)
                } else if line.hasPrefix(Self.fence) || line.hasPrefix("    ") || isHeading(line) || (story && line == "---") {
                    flush(beforeListOrQuote: false)
                }
                if let tag {
                    blocks.append(.list(list(&rest, parent: -1, ordered: tag)))
                    continue
                }
                rest = rest.dropFirst()
                if line.count >= 6, line.hasPrefix(Self.fence), line.hasSuffix(Self.fence) {
                    blocks.append(code(String(line.dropFirst(3).dropLast(3))))
                } else if line.hasPrefix(Self.fence) {
                    let n = rest.firstIndex { $0.trimmingCharacters(in: .whitespaces) == Self.fence } ?? rest.endIndex
                    blocks.append(code(rest[..<n].joined(separator: "\n"), language: line.dropFirst(3).trimmingCharacters(in: .whitespaces)))
                    rest = n < rest.endIndex ? rest[(n + 1)...] : rest[rest.endIndex...]
                } else if line.hasPrefix("    ") {
                    var lines = [String(line.dropFirst(4))]
                    while let next = rest.first, next.hasPrefix("    ") {
                        lines.append(String(next.dropFirst(4)))
                        rest = rest.dropFirst()
                    }
                    blocks.append(code(lines.joined(separator: "\n")))
                } else if isHeading(line) {
                    let level = line.hasPrefix("### ") ? 3 : 2
                    blocks.append(.heading(inline(line.dropFirst(level + 1).trimmingCharacters(in: .whitespaces)), level: level))
                } else if story, line == "---" {
                    blocks.append(.rule)
                } else if quote {
                    blocks.append(.quote(inline(line.dropFirst().trimmingCharacters(in: .whitespaces))))
                } else {
                    lines.append(inline(line))
                }
            }
            flush(beforeListOrQuote: false)
            return blocks
        }

        mutating func code(_ text: String, language: String = "") -> Block {
            let bytes = Array(text.utf8), tokens = Highlighter.tokens(bytes, language: language, limit: highlights)
            highlights -= tokens.count
            var lines: [[Span]] = [[]], at = 0
            func add(_ range: Range<Int>, _ syntax: Highlighter.Kind?) {
                for (n, piece) in bytes[range].split(separator: 0x0a, omittingEmptySubsequences: false).enumerated() {
                    if n > 0 { lines.append([]) }
                    if !piece.isEmpty { lines[lines.count - 1].append(Span(text: String(decoding: piece, as: UTF8.self).replacingOccurrences(of: "\t", with: "    "), syntax: syntax)) }
                }
            }
            for token in tokens {
                add(at..<token.range.lowerBound, nil)
                add(token.range, token.kind)
                at = token.range.upperBound
            }
            add(at..<bytes.count, nil)
            return .code(lines)
        }

        static let fence = "```"

        func isHeading(_ line: String) -> Bool { story && (line.hasPrefix("## ") || line.hasPrefix("### ")) }

        static let bullet = try! NSRegularExpression(pattern: "^( {0,3})[-*+][ \\t]+([^ \\t].*)$")
        static let numbered = try! NSRegularExpression(pattern: "^( {0,3})[0-9]{1,9}\\.[ \\t]+([^ \\t].*)$")

        func listMarker(_ line: String) -> (ordered: Bool?, match: (indent: Int, text: String)?) {
            let ns = line as NSString, range = NSRange(location: 0, length: ns.length)
            if let first = line.utf8.first, " -*+".utf8.contains(first), let m = Self.bullet.firstMatch(in: line, range: range) {
                return (false, (m.range(at: 1).length, ns.substring(with: m.range(at: 2))))
            }
            if story, let m = Self.numbered.firstMatch(in: line, range: range) {
                return (true, (m.range(at: 1).length, ns.substring(with: m.range(at: 2))))
            }
            return (nil, nil)
        }

        func listGap(_ lines: ArraySlice<String>, ordered: Bool) -> Int {
            guard ordered else { return 0 }
            var n = 0
            while lines.startIndex + n < lines.endIndex, lines[lines.startIndex + n].trimmingCharacters(in: CharacterSet(charactersIn: " \t")).isEmpty { n += 1 }
            let at = lines.startIndex + n
            if n > 0, at < lines.endIndex, Self.numbered.firstMatch(in: lines[at], range: NSRange(location: 0, length: (lines[at] as NSString).length)) != nil { return n }
            return 0
        }

        mutating func list(_ lines: inout ArraySlice<String>, parent: Int, ordered: Bool) -> List {
            var result = List(ordered: ordered, items: [])
            while !lines.isEmpty {
                let gap = listGap(lines, ordered: ordered)
                let (kind, match) = listMarker(lines[lines.startIndex + gap])
                guard kind == ordered, let match, match.indent > parent else { break }
                lines = lines.dropFirst(gap + 1)
                var item = Item(spans: inline(match.text), gapBefore: gap)
                if parent == -1, !lines.isEmpty {
                    let (child, next) = listMarker(lines[lines.startIndex + listGap(lines, ordered: ordered)])
                    if let child, let next, next.indent > match.indent {
                        item.children = list(&lines, parent: match.indent, ordered: child)
                    }
                }
                result.items.append(item)
            }
            return result
        }

        static let urlChar = "[^\\s\\p{Z}<>\"'`()]"
        static let token = try! NSRegularExpression(pattern:
            "\\\\[\\\\*_+>`-]|" +
            "`[^`]+`|" +
            "\\[[^\\[\\]]+\\]\\(https?://(?:" + urlChar + "|\\(" + urlChar + "*\\))+\\)|" +
            "https?://[^\\s\\p{Z}<>\"'`]+|" +
            "\\*+|_+")

        static func isWord(_ c: Character?) -> Bool {
            guard let c else { return false }
            return c == "_" || c.isLetter || c.isNumber || c.unicodeScalars.first.map { $0.properties.generalCategory == .nonspacingMark || $0.properties.generalCategory == .spacingMark || $0.properties.generalCategory == .enclosingMark } == true
        }

        static func isSpace(_ c: Character?) -> Bool { c?.isWhitespace ?? false }

        mutating func inline(_ line: String) -> [Span] {
            let ns = line as NSString
            let special = line.firstIndex { "\\`[*_".contains($0) }
            var limit = -1
            if special == nil { limit = links }
            guard special != nil || line.contains("http"), limit != 0 else { return line.isEmpty ? [] : [Span(text: line)] }
            var tokens = Self.token.matches(in: line, range: NSRange(location: 0, length: ns.length)).map(\.range)
            if limit > 0, tokens.count > limit { tokens = Array(tokens[..<limit]) }

            func character(before location: Int) -> Character? {
                location > 0 ? Character(ns.substring(with: ns.rangeOfComposedCharacterSequence(at: location - 1))) : nil
            }
            func character(at location: Int) -> Character? {
                location < ns.length ? Character(ns.substring(with: ns.rangeOfComposedCharacterSequence(at: location))) : nil
            }

            var tags = [Style?](repeating: nil, count: tokens.count)
            var opens = [Style?](repeating: nil, count: tokens.count)
            var open: [String: Int] = [:]
            for (i, range) in tokens.enumerated() {
                let marker = ns.substring(with: range)
                let style: Style
                switch marker {
                case "*", "_": style = .italic
                case "**": style = .bold
                case "***": style = [.italic, .bold]
                default: continue
                }
                let before = character(before: range.location), after = character(at: NSMaxRange(range))
                if let j = open[marker], !Self.isSpace(before) || before == nil, !Self.isWord(after) {
                    opens[j] = style
                    tags[i] = style
                    open = open.filter { $0.value < j }
                } else if NSMaxRange(range) < ns.length, !Self.isWord(before), !Self.isSpace(after) {
                    open[marker] = i
                }
            }

            var spans: [Span] = []
            var depth: [UInt8: Int] = [:]
            var style: Style = []
            func shift(_ change: Style, by step: Int) {
                for one in [Style.italic, .bold] where change.contains(one) {
                    depth[one.rawValue, default: 0] += step
                    if depth[one.rawValue]! > 0 { style.insert(one) } else { style.remove(one) }
                }
            }
            func add(_ text: String, _ extra: Style = [], link: URL? = nil) {
                guard !text.isEmpty else { return }
                let s = style.union(extra)
                if link == nil, let last = spans.last, last.style == s, last.link == nil {
                    spans[spans.count - 1].text += text
                } else {
                    spans.append(Span(text: text, style: s, link: link))
                }
            }
            var last = 0
            for (i, range) in tokens.enumerated() {
                add(ns.substring(with: NSRange(location: last, length: range.location - last)))
                let token = ns.substring(with: range)
                last = NSMaxRange(range)
                switch token.first {
                case "\\":
                    add(String(token.dropFirst()))
                case "`":
                    add(String(token.dropFirst().dropLast()), .code)
                case "*", "_":
                    if let s = opens[i] { shift(s, by: 1) } else if let s = tags[i] { shift(s, by: -1) } else { add(token) }
                case "[":
                    let inner = token.dropFirst().dropLast()
                    if let cut = inner.range(of: "]("), let url = link(String(inner[cut.upperBound...]), label: String(inner[..<cut.lowerBound])) {
                        add(String(inner[..<cut.lowerBound]), link: url)
                    } else {
                        add(token)
                    }
                default:
                    let raw = Self.bareURL(token)
                    if let url = link(raw, label: raw) {
                        add(raw, link: url)
                        add(String(token.dropFirst(raw.count)))
                    } else {
                        add(token)
                    }
                }
            }
            add(ns.substring(from: last))
            return spans
        }

        static func bareURL(_ token: String) -> String {
            var depth = 0, end = 0
            for (i, c) in token.enumerated() {
                switch c {
                case "(": depth += 1
                case ")":
                    if depth == 0 { continue }
                    depth -= 1
                case ".", ",", ";", "!": continue
                default: break
                }
                end = i + 1
            }
            return String(token.prefix(end))
        }

        mutating func link(_ raw: String, label: String) -> URL? {
            guard links > 0 else { return nil }
            links -= 1
            guard !label.trimmingCharacters(in: .whitespaces).isEmpty, let url = URL(string: raw), url.host() != nil else { return nil }
            return url
        }
    }
}
