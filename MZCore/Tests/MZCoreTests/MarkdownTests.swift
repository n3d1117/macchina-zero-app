import Darwin
import Testing
@testable import MZCore

private func md(_ html: String) -> String { MZParser.markdown(fromBody: Array(html.utf8)) }

struct MarkdownTests {
    @Test(arguments: [
        ("semplice, con però accenti 😀", "semplice, con però accenti 😀"),
        ("l&#39;AI &amp; &lt;b&gt; &#34;x&#34;", "l'AI & <b> \"x\""),
        ("una\ndue\n\ntre", "una\ndue\n\ntre"),
        ("<em>a</em> <strong>b</strong> <em><strong>c</strong></em>", "*a* **b** ***c***"),
        ("<em>a <em>b</em> c</em>", "*a _b_ c*"),
        ("<strong><em>a</em> b</strong>", "**_a_ b**"),
        ("<strong>a <em>b</em></strong>", "**a _b_**"),
        ("<code>x*y</code>", "`x*y`"),
        ("<q>detto</q>risposta", "> detto\nrisposta"),
        ("<q>uno</q><q>due</q>", "> uno\n> due"),
        ("testo\n\n<ul><li>a</li><li>b</li></ul>dopo", "testo\n\n- a\n- b\ndopo"),
        ("<ol><li>a<ul><li>b</li></ul></li><li>c</li></ol>", "1. a\n   - b\n2. c"),
        ("<pre><code>if a &lt; b {\n  <span class=\"c-keyword\">return</span>\n}</code></pre>", "```\nif a < b {\n  return\n}\n```"),
        ("<pre><code><span class=\"c-keyword\">def</span> f(): <span class=\"c-comment\"># &lt;x&gt;</span></code></pre>", "```python\ndef f(): # <x>\n```"),
        ("<pre><code><span class=\"c-keyword\">SELECT</span> <span class=\"c-string\">&#39;it&#39;&#39;s&#39;</span></code></pre>", "```sql\nSELECT 'it''s'\n```"),
        ("<pre><code>return 1</code></pre>", "```\nreturn 1\n```"),
        ("<h2>T</h2>x<hr>y", "## T\nx\n---\ny"),
    ])
    func blocksAndInlines(html: String, expected: String) {
        #expect(md(html) == expected)
    }

    @Test(arguments: [
        ("<a rel=\"ugc\" href=\"https://a.it/x\">https://a.it/x</a>.", "https://a.it/x."),
        ("<a rel=\"ugc\" href=\"https://a.it/?a=1&amp;b=2\">qui</a>", "[qui](https://a.it/?a=1&b=2)"),
        ("<a href=\"https://a.it/x!\">https://a.it/x!</a>", "[https://a.it/x!](https://a.it/x!)"),
        ("<a href=\"https://a.it/(x)\">https://a.it/(x)</a>", "https://a.it/(x)"),
        ("<em><a rel=\"ugc\" href=\"https://a.it\">https://a.it</a></em>", "*[https://a.it](https://a.it)*"),
    ])
    func links(html: String, expected: String) {
        #expect(md(html) == expected)
    }

    @Test(arguments: [
        ("snake_case e 5 * 3", "snake_case e 5 * 3"),
        ("un *finto corsivo*", "un \\*finto corsivo\\*"),
        ("- non una lista", "\\- non una lista"),
        ("riga\n- non una lista", "riga\n\\- non una lista"),
        ("&gt; non una citazione", "\\> non una citazione"),
        ("un ` solo", "un \\` solo"),
        ("C:\\temp", "C:\\temp"),
    ])
    func literalPunctuationIsEscapedOnlyWhenNeeded(html: String, expected: String) {
        #expect(md(html) == expected)
    }
}

struct ScannerTests {
    @Test func searchMatchesNaiveSearch() {
        var text = [UInt8]()
        for i in 0..<400 { text.append(UInt8(ascii: i % 7 == 0 ? "<" : i % 5 == 0 ? "b" : i % 3 == 0 ? ">" : "x")) }
        let needles: [StaticString] = ["<b", "<x>", "xb", ">xx", "<xx>xb>", "zz"]
        text.withUnsafeBufferPointer { buffer in
            for needle in needles {
                let n = needle.utf8CodeUnitCount
                for from in 0..<80 {
                    for end in [from, from + 1, from + 31, from + 33, from + 70, 400] {
                        let expected = end - n < from ? nil : (from...(end - n)).first { memcmp(buffer.baseAddress! + $0, needle.utf8Start, n) == 0 }
                        let s = Scanner(base: buffer.baseAddress!, pos: from, end: end)
                        #expect(s.find(needle, from: from) == expected)
                    }
                }
            }
        }
    }

    @Test(arguments: [("19 Dec 2026, 17:49 UTC", 1_797_702_540), ("1 Jan 1970, 00:00 UTC", 0), ("29 Feb 2028", 1_835_395_200), ("10 Dec 2026", 1_796_860_800)])
    func dates(text: String, expected: Int) {
        let bytes = Array(text.utf8)
        let result = bytes.withUnsafeBufferPointer { Scanner(base: $0.baseAddress!, pos: 0, end: $0.count).date(0..<$0.count) }
        #expect(result == expected)
    }

    @Test(arguments: ["", "Original posting time", "99 Foo 2026", "31 Feb 2026", "1 Jan 2026, 25:90 UTC", "1 Jan 999999999999999999", "1 Jan 2026, 999999999999999999:00 UTC"])
    func notADate(text: String) {
        let bytes = Array(text.utf8) + [0]
        let result = bytes.withUnsafeBufferPointer { Scanner(base: $0.baseAddress!, pos: 0, end: $0.count - 1).date(0..<$0.count - 1) }
        #expect(result == nil)
    }
}

struct HighlighterTests {
    private func colored(_ code: String, _ language: String, limit: Int = 2048) -> [String] {
        let bytes = Array(code.utf8)
        return Highlighter.tokens(bytes, language: language, limit: limit).map { "\($0.kind) " + String(decoding: bytes[$0.range], as: UTF8.self) }
    }

    @Test func tokens() {
        #expect(colored("#include <a.h>\nint returnValue = 0x1f; /* è", "C") == ["keyword #include", "keyword int", "number 0x1f", "comment /* è"])
        #expect(colored("fn f<'a>(c: char) { '\\n'; 'è'; 'ab }", "rs") == ["keyword fn", "string '\\n'", "string 'è'"])
        #expect(colored("\"\"\"a\n\"b\"\"\" 'c\nif", "py") == ["string \"\"\"a\n\"b\"\"\"", "string 'c", "keyword if"])
        #expect(colored("`a\\`\nb` /*/ x", "tsx") == ["string `a\\`\nb`", "comment /*/ x"])
        #expect(colored("true null 'x' \"y", "json") == ["keyword true", "keyword null", "string \"y"])
    }

    @Test func limits() {
        #expect(colored("if if if", "go", limit: 2).count == 2)
        #expect(colored("if", "go", limit: 0).isEmpty)
        #expect(colored("if", "swift").isEmpty)
    }
}
