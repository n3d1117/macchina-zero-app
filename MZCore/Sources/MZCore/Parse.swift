import Foundation

public enum MZParser {
    public static func feed(_ html: some Collection<UInt8>) throws(ParseError) -> FeedPage { try gated(html) { p throws(ParseError) in try p.feed() } }
    public static func thread(_ html: some Collection<UInt8>) throws(ParseError) -> ThreadPage { try run(html) { p throws(ParseError) in try p.thread() } }
    public static func profile(_ html: some Collection<UInt8>) throws(ParseError) -> ProfilePage { try gated(html) { p throws(ParseError) in try p.profile() } }
    public static func communities(_ html: some Collection<UInt8>) throws(ParseError) -> CommunitiesPage { try gated(html) { p throws(ParseError) in try p.communities() } }
    public static func viewer(_ html: some Collection<UInt8>) throws(ParseError) -> Viewer { try run(html) { p throws(ParseError) in try p.viewer() } }

    public static func vote(_ html: some Collection<UInt8>) throws(ParseError) -> VoteResult { try run(html) { p throws(ParseError) in try p.vote() } }

    public static func editForm(_ html: some Collection<UInt8>) throws(ParseError) -> EditForm { try gated(html) { p throws(ParseError) in try p.editForm() } }
    public static func version(_ html: some Collection<UInt8>) throws(ParseError) -> Int { try run(html) { p throws(ParseError) in try p.version() } }

    public static func account(_ html: some Collection<UInt8>) throws(ParseError) -> AccountPage { try gated(html) { p throws(ParseError) in try p.account() } }
    public static func ledger(_ html: some Collection<UInt8>) throws(ParseError) -> LedgerPage { try gated(html) { p throws(ParseError) in try p.ledgerPage() } }
    static func keyOffer(_ html: some Collection<UInt8>) throws(ParseError) -> KeyOffer { try run(html) { p throws(ParseError) in try p.keyOffer() } }
    static func telegramLink(_ html: some Collection<UInt8>) throws(ParseError) -> TelegramLink { try run(html) { p throws(ParseError) in try p.telegramLink() } }

    static func avatar(_ html: some Collection<UInt8>) -> Avatar? { (try? run(html) { p throws(ParseError) in try p.avatar() }) ?? nil }
    static func chatTerms(_ html: some Collection<UInt8>) throws(ParseError) -> ChatTerms { try gated(html) { p throws(ParseError) in try p.chatTerms() } }

    private static func gated<T>(_ html: some Collection<UInt8>, _ body: (inout PageParser) throws(ParseError) -> T) throws(ParseError) -> T {
        do throws(ParseError) { return try run(html, body) } catch { throw rules(html).map(ParseError.rules) ?? error }
    }

    static func rules(_ html: some Collection<UInt8>) -> RulesUpdate? {
        let page = String(decoding: Array(html), as: UTF8.self)
        guard let form = page.firstRange(of: #"action="/account/comments""#), let main = page[..<form.lowerBound].ranges(of: "<main").last,
              let title = page[main.upperBound...].firstMatch(of: /<h1>(.*?)<\/h1>/),
              let csrf = page[form.upperBound...].firstMatch(of: /name="csrf" value="([^"]*)"/),
              let button = page[form.upperBound...].firstMatch(of: /<button name="accept" value="([^"]*)">(.*?)<\/button>/) else { return nil }
        let rest = page[form.upperBound...], end = rest.firstRange(of: "<details")?.lowerBound ?? rest.firstRange(of: "</main>")?.lowerBound ?? rest.endIndex
        let paragraphs = rest[..<end].matches(of: /(?s)<p>(.*?)<\/p>/).map { paragraph in
            var runs: [RulesUpdate.Run] = [], isBold = false, link: String?
            for part in paragraph.1.matches(of: /<[^>]*>|[^<]+/) {
                if part.0 == "<strong>" { isBold = true }
                else if part.0 == "</strong>" { isBold = false }
                else if part.0 == "</a>" { link = nil }
                else if let href = part.0.firstMatch(of: /^<a [^>]*href="([^"]*)"/) { link = plain(href.1) }
                else if !part.0.hasPrefix("<") { runs.append(.init(text: plain(part.0), isBold: isBold, link: link)) }
            }
            return runs
        }
        return RulesUpdate(title: plain(title.1), paragraphs: paragraphs, button: plain(button.2), csrf: String(csrf.1), version: String(button.1))
    }

    private static func plain(_ html: Substring) -> String {
        var text = html.replacing(/\s+/, with: " ")
        for (entity, char) in entities { text = text.replacing(entity, with: char) }
        return String(text)
    }

    private static let entities = [("&rsquo;", "’"), ("&#39;", "'"), ("&#34;", "\""), ("&quot;", "\""), ("&lt;", "<"), ("&gt;", ">"), ("&amp;", "&")]

    /// The text of a page's notice, as the site's toasts show it.
    public static func notice(_ html: some Collection<UInt8>) -> String? {
        let page = String(decoding: Array(html), as: UTF8.self)
        guard let start = page.firstRange(of: /<p class="notice"[^>]*>|<span role="status">(?=[^<])/), let end = page[start.upperBound...].firstRange(of: /<\/(p|span)>/) else { return nil }
        var text = String(page[start.upperBound..<end.lowerBound])
        if let link = text.range(of: "<a ") { text = String(text[..<link.lowerBound]) }
        text = text.replacing(/<[^>]*>/, with: "").replacing(/\s+/, with: " ")
        for (entity, char) in entities { text = text.replacing(entity, with: char) }
        text = text.trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? nil : text
    }

    public static func markdown(fromBody html: some Collection<UInt8>) -> String {
        let result = try? run(html) { p throws(ParseError) in
            var w = MarkdownWriter(page: p.s)
            return w.convert(0..<p.s.end)
        }
        return result ?? ""
    }

    private static func run<T>(_ html: some Collection<UInt8>, _ body: (inout PageParser) throws(ParseError) -> T) throws(ParseError) -> T {
        func go(_ bytes: UnsafeBufferPointer<UInt8>) -> Result<T, ParseError> {
            guard !bytes.isEmpty else { return .failure(.missing("content", offset: 0)) }
            var p = PageParser(bytes)
            do throws(ParseError) { return .success(try body(&p)) } catch { return .failure(error) }
        }
        let result = html.withContiguousStorageIfAvailable(go) ?? Array(html).withUnsafeBufferPointer(go)
        return try result.get()
    }
}
