import Foundation

public enum MZParser {
    public static func feed(_ html: some Collection<UInt8>) throws(ParseError) -> FeedPage { try run(html) { p throws(ParseError) in try p.feed() } }
    public static func thread(_ html: some Collection<UInt8>) throws(ParseError) -> ThreadPage { try run(html) { p throws(ParseError) in try p.thread() } }
    public static func profile(_ html: some Collection<UInt8>) throws(ParseError) -> ProfilePage { try run(html) { p throws(ParseError) in try p.profile() } }
    public static func communities(_ html: some Collection<UInt8>) throws(ParseError) -> CommunitiesPage { try run(html) { p throws(ParseError) in try p.communities() } }
    public static func viewer(_ html: some Collection<UInt8>) throws(ParseError) -> Viewer { try run(html) { p throws(ParseError) in try p.viewer() } }

    public static func vote(_ html: some Collection<UInt8>) throws(ParseError) -> VoteResult { try run(html) { p throws(ParseError) in try p.vote() } }

    public static func editForm(_ html: some Collection<UInt8>) throws(ParseError) -> EditForm { try run(html) { p throws(ParseError) in try p.editForm() } }
    public static func version(_ html: some Collection<UInt8>) throws(ParseError) -> Int { try run(html) { p throws(ParseError) in try p.version() } }

    /// The text of a page's notice, as the site's toasts show it.
    public static func notice(_ html: some Collection<UInt8>) -> String? {
        let page = String(decoding: Array(html), as: UTF8.self)
        guard let start = page.firstRange(of: /<p class="notice"[^>]*>|<span role="status">(?=[^<])/), let end = page[start.upperBound...].firstRange(of: /<\/(p|span)>/) else { return nil }
        var text = String(page[start.upperBound..<end.lowerBound])
        if let link = text.range(of: "<a ") { text = String(text[..<link.lowerBound]) }
        text = text.replacing(/<[^>]*>/, with: "").replacing(/\s+/, with: " ")
        for (entity, char) in [("&rsquo;", "’"), ("&#39;", "'"), ("&#34;", "\""), ("&quot;", "\""), ("&lt;", "<"), ("&gt;", ">"), ("&amp;", "&")] { text = text.replacing(entity, with: char) }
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
