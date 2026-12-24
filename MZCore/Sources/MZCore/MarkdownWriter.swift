import Darwin
import simd

/// Inverse of the server's `format.go`.
struct MarkdownWriter {
    private(set) var out: [UInt8] = []
    private var page: Scanner
    private var limit = 0

    private enum Previous { case nothing, text, block }
    private var previous = Previous.nothing
    private var emphasis: [(open: UInt8, length: Int)] = []
    private var lists: [(ordered: Bool, count: Int)] = []
    private var itemDepth = 0
    private var firstItem = false
    private var inQuote = false

    init(page: Scanner) { self.page = page }

    mutating func rebase(_ page: Scanner) { self.page = page }

    mutating func convert(_ r: Range<Int>) -> String {
        if isPlain(r) {
            return String(decoding: UnsafeBufferPointer(start: page.base + r.lowerBound, count: r.count), as: UTF8.self)
        }
        out.removeAll(keepingCapacity: true)
        previous = .nothing
        emphasis.removeAll(keepingCapacity: true)
        lists.removeAll(keepingCapacity: true)
        itemDepth = 0
        inQuote = false
        limit = r.upperBound
        write(r)
        return String(decoding: out, as: UTF8.self)
    }

    private func isPlain(_ r: Range<Int>) -> Bool {
        var i = r.lowerBound
        let raw = UnsafeRawPointer(page.base)
        while i + 16 <= r.upperBound {
            let v = raw.loadUnaligned(fromByteOffset: i, as: SIMD16<UInt8>.self)
            let a = simd_min(v ^ SIMD16(repeating: 0x3c), v ^ SIMD16(repeating: 0x26))
            let b = simd_min(v ^ SIMD16(repeating: 0x2a), v ^ SIMD16(repeating: 0x5f))
            let c = simd_min(v ^ SIMD16(repeating: 0x60), v ^ SIMD16(repeating: 0x5c))
            let miss = simd_min(simd_min(a, b), simd_min(c, v ^ SIMD16(repeating: 0x0a)))
            if simd_reduce_min(miss) == 0 { return false }
            i += 16
        }
        while i < r.upperBound {
            if Self.special[Int(page[i])] || page[i] == 0x0a { return false }
            i += 1
        }
        let first = r.isEmpty ? 0 : page[r.lowerBound]
        return first != 0x2d && first != 0x2b && first != 0x20
    }

    private static let special: [Bool] = {
        var t = [Bool](repeating: false, count: 256)
        for c in "<&*_`\\".utf8 { t[Int(c)] = true }
        return t
    }()

    private mutating func put(_ s: StaticString) {
        out.append(contentsOf: UnsafeBufferPointer(start: s.utf8Start, count: s.utf8CodeUnitCount))
    }

    private mutating func copy(_ from: Int, _ to: Int) {
        out.append(contentsOf: UnsafeBufferPointer(start: page.base + from, count: to - from))
    }

    private mutating func decoded(_ r: Range<Int>) {
        var i = r.lowerBound
        while i < r.upperBound {
            if page[i] == 0x26, let (scalar, n) = page.entity(at: i, limit: r.upperBound) {
                out.append(contentsOf: UTF8.encode(scalar)!)
                i += n
            } else {
                out.append(page[i])
                i += 1
            }
        }
    }

    private var atTop: Bool { lists.isEmpty && !inQuote }

    private mutating func beginText() {
        guard atTop else { return }
        if previous == .block { out.append(0x0a) }
        previous = .text
    }

    /// The server renders a blank line before a list or quote as an extra newline.
    private mutating func beginBlock(absorbsBlank: Bool) {
        switch previous {
        case .nothing: break
        case .block: out.append(0x0a)
        case .text: if !(absorbsBlank && out.last == 0x0a) { out.append(0x0a) }
        }
        previous = .block
    }

    private mutating func write(_ r: Range<Int>) {
        var i = r.lowerBound
        while i < r.upperBound {
            if page[i] == 0x3c { i = tag(at: i) } else { i = text(from: i) }
        }
    }

    private mutating func tag(at i: Int) -> Int {
        let s = page
        if s.has("<a ", at: i) { return link(at: i) }
        if s.has("<code>", at: i) {
            beginText()
            let stop = s.find("</code>", from: i + 6, to: limit) ?? limit
            out.append(0x60)
            decoded(i + 6..<stop)
            out.append(0x60)
            return min(stop + 7, limit)
        }
        if s.has("<pre>", at: i) { return code(at: i) }
        if s.has("<em>", at: i) {
            beginText()
            if s.has("<strong>", at: i + 4), let close = s.find("</strong>", from: i, to: limit), s.has("</em>", at: close + 9) {
                open(0x2a, 3)
                return i + 12
            }
            let outer = emphasis.last { $0.length != 2 }
            open(outer?.open == 0x2a || outer == nil && !emphasis.isEmpty ? 0x5f : 0x2a, 1)
            return i + 4
        }
        if s.has("<strong>", at: i) { beginText(); open(0x2a, 2); return i + 8 }
        if s.has("</strong>", at: i) {
            let triple = emphasis.last?.length == 3
            close()
            return i + (triple ? 14 : 9)
        }
        if s.has("</em>", at: i) { close(); return i + 5 }
        if s.has("<q>", at: i) { beginBlock(absorbsBlank: true); put("> "); inQuote = true; return i + 3 }
        if s.has("</q>", at: i) { inQuote = false; return i + 4 }
        if s.has("<ul>", at: i) { openList(ordered: false); return i + 4 }
        if s.has("<ol>", at: i) { openList(ordered: true); return i + 4 }
        if s.has("</ul>", at: i) || s.has("</ol>", at: i) { _ = lists.popLast(); return i + 5 }
        if s.has("<li>", at: i) { item(); return i + 4 }
        if s.has("</li>", at: i) { itemDepth -= 1; return i + 5 }
        if s.has("<h2>", at: i) { beginBlock(absorbsBlank: false); put("## "); inQuote = true; return i + 4 }
        if s.has("<h3>", at: i) { beginBlock(absorbsBlank: false); put("### "); inQuote = true; return i + 4 }
        if s.has("</h2>", at: i) || s.has("</h3>", at: i) { inQuote = false; return i + 5 }
        if s.has("<hr>", at: i) { beginBlock(absorbsBlank: false); put("---"); return i + 4 }
        return min((s.index(of: 0x3e, from: i) ?? limit) + 1, limit)
    }

    private mutating func open(_ byte: UInt8, _ length: Int) {
        emphasis.append((byte, length))
        for _ in 0..<length { out.append(byte) }
    }

    private mutating func close() {
        guard let e = emphasis.popLast() else { return }
        for _ in 0..<e.length { out.append(e.open) }
    }

    private mutating func openList(ordered: Bool) {
        if lists.isEmpty { beginBlock(absorbsBlank: true); firstItem = true }
        lists.append((ordered, 0))
    }

    private mutating func item() {
        itemDepth += 1
        if !firstItem { out.append(0x0a) }
        firstItem = false
        guard !lists.isEmpty else { return }
        if lists.count > 1 { put("   ") }
        lists[lists.count - 1].count += 1
        let list = lists[lists.count - 1]
        if list.ordered {
            out.append(contentsOf: String(list.count).utf8)
            put(". ")
        } else {
            put("- ")
        }
    }

    private mutating func code(at i: Int) -> Int {
        beginBlock(absorbsBlank: false)
        let start = page.has("<code>", at: i + 5) ? i + 11 : i + 5
        let stop = page.find("</pre>", from: start, to: limit) ?? limit
        let end = page.has("</code>", at: stop - 7) ? stop - 7 : stop
        let mark = out.count
        put("```\n")
        let body = out.count
        var j = start, colored: [Highlighter.Token] = [], opened: (at: Int, kind: Highlighter.Kind)?
        while j < end {
            if page[j] == 0x3c {
                if let kind = syntax(at: j) {
                    opened = (out.count - body, kind)
                } else if let open = opened {
                    colored.append(.init(range: open.at..<out.count - body, kind: open.kind))
                    opened = nil
                }
                j = (page.index(of: 0x3e, from: j) ?? end - 1) + 1
            } else {
                let next = min(page.index(of: 0x3c, from: j) ?? end, end)
                decoded(j..<next)
                j = next
            }
        }
        // Indent instead when the code itself contains a fence line.
        if closesFence(from: body) {
            let lines = Array(out[body...])
            out.removeSubrange(mark...)
            put("    ")
            for c in lines {
                out.append(c)
                if c == 0x0a { put("    ") }
            }
        } else {
            put("\n```")
            if let language = Highlighter.language(of: out[body..<out.count - 4], colored: colored) { out.insert(contentsOf: language.utf8, at: mark + 3) }
        }
        return min(stop + 6, limit)
    }

    private func syntax(at i: Int) -> Highlighter.Kind? {
        guard page.has("<span class=\"c-", at: i) else { return nil }
        if page.has("keyword", at: i + 15) { return .keyword }
        if page.has("comment", at: i + 15) { return .comment }
        if page.has("number", at: i + 15) { return .number }
        return page.has("string", at: i + 15) ? .string : nil
    }

    private func closesFence(from: Int) -> Bool {
        out[from...].split(separator: 0x0a, omittingEmptySubsequences: false).contains { line in
            let t = String(decoding: line, as: UTF8.self).drop(while: \.isWhitespace)
            return t.hasPrefix("```") && t.dropFirst(3).allSatisfy(\.isWhitespace)
        }
    }

    private mutating func link(at i: Int) -> Int {
        beginText()
        guard let h = page.find("href=\"", from: i, to: limit), let q = page.index(of: 0x22, from: h + 6),
              let gt = page.index(of: 0x3e, from: q), let close = page.find("</a>", from: gt, to: limit) else { return limit }
        let url = h + 6..<q, label = gt + 1..<close, after = close + 4
        // Emphasis cannot close right before a letter.
        let afterEmphasis = page.has("</em>", at: i - 5) || page.has("</strong>", at: i - 9)
        if !afterEmphasis, staysWhole(url), url.count == label.count, memcmp(page.base + url.lowerBound, page.base + label.lowerBound, url.count) == 0, bareLinkEnds(at: after) {
            decoded(url)
            var j = after
            while j < limit, [0x2e, 0x2c, 0x3b, 0x21, 0x29].contains(page[j]) { j += 1 }
            if j < limit, page[j] == 0x60 {
                while j < limit, page[j] == 0x60 { j += 1 }
                copy(after, j)
                return j
            }
        } else {
            out.append(0x5b)
            decoded(label)
            put("](")
            decoded(url)
            out.append(0x29)
        }
        return after
    }

    private func staysWhole(_ url: Range<Int>) -> Bool {
        guard let last = url.last else { return false }
        switch page[last] {
        case 0x2e, 0x2c, 0x21: return false
        case 0x3b: return page.has("&amp;", at: last - 4)
        case 0x29:
            var depth = 0
            for i in url.dropLast() {
                if page[i] == 0x28 { depth += 1 } else if page[i] == 0x29, depth > 0 { depth -= 1 }
            }
            return depth > 0
        default: return true
        }
    }

    private func bareLinkEnds(at i: Int) -> Bool {
        var j = i
        while j < limit {
            switch page[j] {
            case 0x2e, 0x2c, 0x3b, 0x21, 0x29: j += 1
            case 0x20, 0x0a, 0x09, 0x0d, 0x60: return true
            case 0x3c: return page.has("</li>", at: j) || page.has("</q>", at: j) || page.has("<ul>", at: j) || page.has("<ol>", at: j)
                || page.has("<q>", at: j) || page.has("<pre>", at: j) || page.has("</h", at: j) || page.has("<h", at: j)
            case 0x26: return page.has("&#34;", at: j) || page.has("&#39;", at: j) || page.has("&lt;", at: j) || page.has("&gt;", at: j)
            default: return false
            }
        }
        return true
    }

    private mutating func text(from start: Int) -> Int {
        if !lists.isEmpty, itemDepth < lists.count {
            var i = start
            while i < limit, page[i] != 0x3c { out.append(page[i]); i += 1 }
            return i
        }
        beginText()
        var i = start
        while i < limit {
            let c = page[i]
            if lineStart, atTop, let j = literalBullet(at: i) {
                copy(i, j)
                out.append(0x5c)
                out.append(page[j])
                i = j + 1
                continue
            }
            switch c {
            case 0x3c: return i
            case 0x26:
                guard let (scalar, n) = page.entity(at: i, limit: limit) else { out.append(c); i += 1; continue }
                if scalar == ">", lineStart, atTop { out.append(0x5c) }
                out.append(contentsOf: UTF8.encode(scalar)!)
                i += n
            case 0x60: out.append(0x5c); out.append(c); i += 1
            case 0x5c: i = backslash(at: i)
            case 0x2a, 0x5f: i = marker(at: i)
            case 0x68 where page.has("http://", at: i) || page.has("https://", at: i): i = rawURL(at: i)
            default:
                var j = i + 1
                if c != 0x0a { while j < limit, !Self.stops[Int(page[j])] { j += 1 } }
                copy(i, j)
                i = j
            }
        }
        return i
    }

    private static let stops: [Bool] = {
        var t = [Bool](repeating: false, count: 256)
        for c in "<&*_`\\h\n".utf8 { t[Int(c)] = true }
        return t
    }()

    private var lineStart: Bool { out.isEmpty || out.last == 0x0a }

    private func literalBullet(at start: Int) -> Int? {
        var i = start
        while i < limit, i < start + 3, page[i] == 0x20 { i += 1 }
        guard i + 2 < limit, [0x2d, 0x2b, 0x2a].contains(page[i]), [0x20, 0x09].contains(page[i + 1]) else { return nil }
        return i
    }

    private mutating func backslash(at i: Int) -> Int {
        let next = i + 1 < limit ? page[i + 1] : 0x0a
        let matters = [0x5c, 0x2a, 0x5f, 0x2b, 0x2d, 0x60, 0x3c].contains(next) || page.has("&gt;", at: i + 1)
        if matters { out.append(0x5c) }
        out.append(0x5c)
        return i + 1
    }

    private mutating func rawURL(at i: Int) -> Int {
        var j = i
        while j < limit, page[j] != 0x20, page[j] != 0x0a, page[j] != 0x09, page[j] != 0x3c, page[j] != 0x60 {
            if page[j] == 0x26, !page.has("&amp;", at: j) { break }
            j += 1
        }
        decoded(i..<j)
        // A backslash here would join the URL, so these stay bare.
        while j < limit, page[j] == 0x60 { out.append(0x60); j += 1 }
        return j
    }

    private mutating func marker(at i: Int) -> Int {
        let c = page[i]
        var j = i
        while j < limit, page[j] == c { j += 1 }
        let before = lineStart ? nil : lastScalar()
        let after = j < limit && page[j] != 0x0a ? scalar(at: j) : nil
        let touchesTag = j < limit && page[j] == 0x3c || i > 0 && page[i - 1] == 0x3e
        let opens = !isWord(before) && after != nil && !isSpace(after)
        // An underscore that follows may get a backslash, which is no letter.
        let closes = before != nil && !isSpace(before) && (!isWord(after) || after == "_")
        if opens || closes || touchesTag {
            for _ in i..<j { out.append(0x5c); out.append(c) }
        } else {
            copy(i, j)
        }
        return j
    }

    private func scalar(at i: Int) -> Unicode.Scalar? {
        if page[i] == 0x26, let (s, _) = page.entity(at: i, limit: limit) { return s }
        var decoder = UTF8()
        var bytes = UnsafeBufferPointer(start: page.base + i, count: min(4, limit - i)).makeIterator()
        if case .scalarValue(let s) = decoder.decode(&bytes) { return s }
        return nil
    }

    private func lastScalar() -> Unicode.Scalar? {
        var i = out.count - 1
        while i > 0, out[i] & 0xc0 == 0x80 { i -= 1 }
        var decoder = UTF8()
        var bytes = out[i...].makeIterator()
        if case .scalarValue(let s) = decoder.decode(&bytes) { return s }
        return nil
    }

    private func isSpace(_ s: Unicode.Scalar?) -> Bool { s?.properties.isWhitespace ?? false }

    private func isWord(_ s: Unicode.Scalar?) -> Bool {
        guard let s else { return false }
        if s == "_" { return true }
        switch s.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
             .decimalNumber, .letterNumber, .otherNumber, .nonspacingMark, .spacingMark, .enclosingMark: return true
        default: return false
        }
    }
}
