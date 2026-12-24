/// The server's `highlight.go`: the same tokens, scanned by hand instead of with regular expressions.
public enum Highlighter {
    public enum Kind: Sendable, Hashable { case keyword, comment, number, string }

    public struct Token: Sendable, Hashable {
        /// In the UTF-8 of the code.
        public var range: Range<Int>
        public var kind: Kind
    }

    public static func tokens(_ code: [UInt8], language name: String, limit: Int) -> [Token] {
        guard limit > 0, let language = byName[name.lowercased()] else { return [] }
        var tokens: [Token] = []
        language.scan(code) {
            tokens.append($0)
            return tokens.count < limit
        }
        return tokens
    }

    /// The page drops the language of a block, so this finds one that colors it the same.
    static func language(of code: ArraySlice<UInt8>, colored tokens: [Token]) -> String? {
        guard !tokens.isEmpty else { return nil }
        let code = Array(code)
        var partial: String?
        for language in languages {
            var n = 0, matches = true
            language.scan(code) { token in
                matches = n < tokens.count && token == tokens[n]
                n += 1
                return matches
            }
            if matches, n == tokens.count { return language.name }
            // The site stops coloring a long body partway.
            if partial == nil, n > tokens.count { partial = language.name }
        }
        return partial
    }

    private struct Language: Sendable {
        enum Quotes { case double, both, rust, python, sql }
        enum Ticks { case none, raw, escaped }

        let name: String
        var line: [UInt8] = []
        var hasBlocks = false
        var hasDirectives = false
        var quotes = Quotes.both
        var ticks = Ticks.none
        let words: Set<String>
        private let longest: Int

        init(_ name: String, line: StaticString, blocks: Bool = false, directives: Bool = false, quotes: Quotes = .both, ticks: Ticks = .none, _ words: String) {
            self.name = name
            self.line = line.withUTF8Buffer(Array.init)
            (hasBlocks, hasDirectives, self.quotes, self.ticks) = (blocks, directives, quotes, ticks)
            self.words = Set(words.split(separator: " ").map(String.init))
            longest = self.words.map(\.utf8.count).max() ?? 0
        }

        func scan(_ s: [UInt8], _ visit: (Token) -> Bool) {
            var i = 0
            while i < s.count {
                guard let (end, kind) = token(s, i) else {
                    i += 1
                    continue
                }
                if let kind, !visit(Token(range: i..<end, kind: kind)) { return }
                i = end
            }
        }

        private func token(_ s: [UInt8], _ i: Int) -> (Int, Kind?)? {
            let c = s[i]
            if !line.isEmpty, s[i...].starts(with: line) { return (s[i...].firstIndex(of: 0x0a) ?? s.count, .comment) }
            switch c {
            case UInt8(ascii: "/") where hasBlocks && i + 1 < s.count && s[i + 1] == UInt8(ascii: "*"):
                return (Self.close("*/", s, i + 2), .comment)
            case UInt8(ascii: "#") where hasDirectives:
                var j = i + 1
                while j < s.count, s[j] == 0x20 || s[j] == 0x09 { j += 1 }
                let start = j
                while j < s.count, Self.isLetter(s[j]) { j += 1 }
                return j > start ? (j, .keyword) : nil
            case UInt8(ascii: "\""), UInt8(ascii: "'"): return string(s, i).map { ($0, .string) }
            case UInt8(ascii: "`"):
                guard ticks != .none else { return nil }
                return (Self.quoted(s, i, escapes: ticks == .escaped, lines: true), .string)
            case _ where Self.isLetter(c):
                let end = Self.word(s, i)
                guard end - i <= longest else { return (end, nil) }
                let text = String(decoding: s[i..<end], as: UTF8.self)
                return (end, words.contains(quotes == .sql ? text.lowercased() : text) ? .keyword : nil)
            case 0x30...0x39:
                var j = i + 1
                while j < s.count, Self.isWord(s[j]) || s[j] == UInt8(ascii: ".") { j += 1 }
                return (j, .number)
            default: return nil
            }
        }

        private func string(_ s: [UInt8], _ i: Int) -> Int? {
            let c = s[i], isSingle = c == UInt8(ascii: "'")
            switch quotes {
            case .double where isSingle: return nil
            case .python where i + 2 < s.count && s[i + 1] == c && s[i + 2] == c:
                return Self.close(isSingle ? "'''" : "\"\"\"", s, i + 3)
            case .sql:
                var j = i + 1
                while j < s.count {
                    if s[j] != c { j += 1 } else if j + 1 < s.count, s[j + 1] == c { j += 2 } else { return j + 1 }
                }
                return j
            case .rust where isSingle:
                // One character, or else it is a lifetime.
                var j = i + 1
                guard j < s.count, s[j] != c, s[j] != 0x0a else { return nil }
                if s[j] == UInt8(ascii: "\\") { j += 1 }
                guard j < s.count, s[j] != 0x0a else { return nil }
                j += 1
                while j < s.count, s[j] & 0xc0 == 0x80 { j += 1 }
                return j < s.count && s[j] == c ? j + 1 : nil
            default: return Self.quoted(s, i, escapes: true, lines: false)
            }
        }

        private static func quoted(_ s: [UInt8], _ i: Int, escapes: Bool, lines: Bool) -> Int {
            var j = i + 1
            while j < s.count, s[j] != s[i], lines || s[j] != 0x0a {
                guard escapes, s[j] == UInt8(ascii: "\\") else {
                    j += 1
                    continue
                }
                guard j + 1 < s.count, lines || s[j + 1] != 0x0a else { return j }
                j += 2
            }
            return j < s.count && s[j] == s[i] ? j + 1 : j
        }

        private static func close(_ mark: String, _ s: [UInt8], _ from: Int) -> Int {
            var j = from
            while j + mark.utf8.count <= s.count {
                if s[j...].starts(with: mark.utf8) { return j + mark.utf8.count }
                j += 1
            }
            return s.count
        }

        private static func word(_ s: [UInt8], _ i: Int) -> Int {
            var j = i + 1
            while j < s.count, isWord(s[j]) { j += 1 }
            return j
        }

        private static func isLetter(_ c: UInt8) -> Bool { (c | 0x20) &- 0x61 < 26 || c == 0x5f }
        private static func isWord(_ c: UInt8) -> Bool { isLetter(c) || c &- 0x30 < 10 }
    }

    private static let c = "auto break case char const continue default do double else enum extern float for goto if inline int long " +
        "register restrict return short signed sizeof static struct switch typedef union unsigned void volatile while _Bool bool true false NULL"
    private static let js = "async await break case catch class const continue debugger default delete do else export extends false finally for from " +
        "function if import in instanceof let new null of return static super switch this throw true try typeof undefined var void while with yield"

    private static let languages = [
        Language("c", line: "//", blocks: true, directives: true, c),
        Language("cpp", line: "//", blocks: true, directives: true, c +
            " alignas alignof constexpr class decltype delete explicit friend namespace new noexcept nullptr operator override private protected public template this throw try catch typename using virtual"),
        Language("go", line: "//", blocks: true, ticks: .raw,
            "break case chan const continue default defer else fallthrough for func go goto if import interface map package range return select struct switch type var " +
            "bool byte complex64 complex128 error float32 float64 int int8 int16 int32 int64 rune string uint uint8 uint16 uint32 uint64 uintptr true false nil any"),
        Language("js", line: "//", blocks: true, ticks: .escaped, js),
        Language("ts", line: "//", blocks: true, ticks: .escaped, js +
            " abstract any as boolean declare enum implements infer interface is keyof never number private protected public readonly satisfies string type unknown"),
        Language("python", line: "#", quotes: .python,
            "False None True and as assert async await break case class continue def del elif else except finally for from global if import in is lambda match nonlocal not or pass raise return try while with yield"),
        Language("java", line: "//", blocks: true,
            "abstract boolean break byte case catch char class const continue default do double else enum extends false final finally float for if implements import instanceof int interface long " +
            "native new null package private protected public record return short static super switch synchronized this throw throws true try var void volatile while"),
        Language("rust", line: "//", blocks: true, quotes: .rust,
            "as async await break const continue crate dyn else enum extern false fn for if impl in let loop match mod move mut pub ref return self Self static struct super trait true type unsafe use where while"),
        Language("sh", line: "#",
            "if then else elif fi for in do done case esac while until function select time echo exit export local read return set source unset"),
        Language("sql", line: "--", blocks: true, quotes: .sql,
            "all alter and as asc begin between by case commit constraint create cross default delete desc distinct drop else end exists false foreign from full group having in index inner insert into is " +
            "join key left like limit not null offset on or order outer primary references returning right rollback select set table then true union unique update values view when where with"),
        Language("json", line: "", quotes: .double, "true false null"),
    ]

    private static let byName: [String: Language] = {
        let aliases = ["c": "h", "cpp": "c++ cxx hpp", "go": "golang", "js": "javascript jsx", "ts": "typescript tsx", "python": "py python3", "rust": "rs", "sh": "bash shell zsh"]
        var names: [String: Language] = [:]
        for language in languages { for name in [language.name] + (aliases[language.name] ?? "").split(separator: " ").map(String.init) { names[name] = language } }
        return names
    }()
}
