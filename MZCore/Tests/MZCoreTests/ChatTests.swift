import Foundation
import Testing
@testable import MZCore

struct ChatTests {
    private let now = 1_798_072_000_000

    private func line(_ id: String, _ name: String, _ text: String = "hi", counts: [Int] = [0, 0, 0, 0, 0, 0], mine: String = "", refs: String = "", change: Bool = false, removed: Bool = false) -> [String: Any] {
        ["ID": id, "Name": name, "Text": text, "HTML": "<b>unused</b>", "Counts": counts, "Mine": mine, "Refs": refs, "Change": change, "Removed": removed]
    }

    private func page(_ lines: [[String: Any]]?, cursor: String = "9-0", first: String = "8-0", more: Bool = false, now: Int? = nil, news: [(Int, String, String)]? = nil, vote: [String: Any]? = nil, muted: [String]? = nil, oldest: String = "1-0", reset: Bool = false, pass: Int = 0) throws -> ChatPage {
        var json: [String: Any] = ["Now": now ?? self.now, "Active": 2, "Cursor": cursor, "First": first, "Revision": "r", "More": more, "Oldest": oldest, "Reset": reset, "PassUntil": pass, "Avatars": ["ned": "<svg class=\"avatar\"></svg>"]]
        json["Lines"] = lines ?? NSNull()
        json["News"] = news?.map { ["Time": $0.0, "Title": $0.1, "URL": $0.2] }
        json["Ballot"] = vote
        json["Muted"] = muted
        return try JSONDecoder().decode(ChatPage.self, from: JSONSerialization.data(withJSONObject: json))
    }

    private func id(_ secondsAgo: Int, _ sequence: Int = 0) -> String { "\(now - secondsAgo * 1000)-\(sequence)" }

    @Test func pagesKeepTheirCursorsApart() throws {
        var log = ChatLog()
        _ = log.apply(try page([line(id(10), "ned")], cursor: id(10), first: "100-0", more: true), for: .read, at: now - 500)
        #expect(log.cursor == "100-0" && log.older == id(10) && log.offset == 500)
        _ = log.apply(try page([line(id(20), "paolo")], cursor: id(20), more: true), for: .older, at: now)
        #expect(log.cursor == "100-0" && log.older == id(20))
        _ = log.apply(try page(nil, cursor: "101-0"), for: .read, at: now)
        #expect(log.cursor == "101-0" && log.older == id(20))
        _ = log.apply(try page([], cursor: "7-0"), for: .older, at: now)
        #expect(log.older.isEmpty && log.cursor == "101-0")
        #expect(log.rows.map(\.name) == ["paolo", "ned"])
    }

    @Test func rowsSortByTimeAndSequence() throws {
        var log = ChatLog()
        let change = log.apply(try page([line(id(5, 10), "c"), line(id(5, 9), "b"), line(id(8), "a")], news: [(now - 5000, "Story", "/item/1/x")]), for: .read, at: now)
        #expect(log.rows.map(\.name) == ["a", "", "b", "c"])
        #expect(change.added.count == 4 && change.fresh.isEmpty)
        #expect(log.index(of: id(5, 10)) == 3 && log.index(of: "/item/1/x") == 1 && log.index(of: id(5, 11)) == nil)
    }

    @Test func reactionsAndRemovals() throws {
        var log = ChatLog()
        _ = log.apply(try page([line(id(9), "ned"), line(id(5), "paolo", "@ned yes", refs: "ned.0=\(id(9))")]), for: .read, at: now)
        #expect(log[id(5)]?.refs == ["ned.0": id(9)])
        var change = log.apply(try page([line(id(9), "ned", counts: [2, 0, 0, 0, 0, 0], mine: "love", change: true), line(id(700), "old", change: true)]), for: .read, at: now)
        #expect(change.updated == [id(9)] && change.added.isEmpty)
        #expect(log[id(9)]?.mine == .love && log[id(9)]?.counts[0] == 2 && log[id(9)]?.text == "hi")
        change = log.apply(try page([line(id(9), "")]), for: .read, at: now)
        #expect(change.removed == [id(9)] && change.updated == [id(5)])
        #expect(log[id(5)]?.refs.isEmpty == true)
    }

    @Test func onlyLiveMessagesAreFresh() throws {
        var log = ChatLog()
        #expect(log.apply(try page([line(id(1), "a")], more: true), for: .read, at: now).fresh.isEmpty)
        #expect(log.apply(try page([line(id(0), "b")]), for: .read, at: now).fresh == [id(0)])
        #expect(log.apply(try page([line(id(30), "c")]), for: .read, at: now).fresh.isEmpty)
        #expect(log.apply(try page([line(id(2), "d")]), for: .older, at: now).fresh.isEmpty)
        log.pause()
        #expect(log.apply(try page([line(id(3), "e")]), for: .read, at: now).fresh.isEmpty)
        #expect(log.apply(try page([line(id(4), "f")]), for: .read, at: now).fresh == [id(4)])
    }

    @Test func historyEndsWhereTheRoomSays() throws {
        var log = ChatLog()
        _ = log.apply(try page([line(id(5), "b", "@a", refs: "a.0=\(id(9))"), line(id(9), "a")], cursor: id(9), more: true, news: [(now - 20000, "Story", "/item/1/x")], vote: ["ID": "v", "Target": "a", "Ends": now + 500, "Yes": 1, "Need": 2, "Passed": false, "Voted": true, "Late": false]), for: .read, at: now)
        #expect(log.vote?.voted == true && log.older == id(9) && log.floor == now - 9000)
        let change = log.apply(try page(nil, oldest: id(5)), for: .read, at: now)
        #expect(change.removed == [id(9)] && change.updated == [id(5)] && log.older.isEmpty && log.floor == now - 5000)
        #expect(log.rows.map(\.text) == ["Story", "@a"] && log.vote == nil)
        #expect(log.apply(try page(nil, oldest: ""), for: .read, at: now).removed == [id(5)])
        _ = log.apply(try page(nil, vote: ["ID": "v", "Target": "a", "Ends": now + 500, "Yes": 1, "Need": 2, "Passed": false, "Voted": true, "Late": false]), for: .read, at: now)
        log.expire(at: now + 1000)
        #expect(log.vote == nil)
    }

    @Test func removedMessagesKeepTheirPlace() throws {
        var log = ChatLog()
        _ = log.apply(try page([line(id(5), "b", "@a", refs: "a.0=\(id(9))"), line(id(9), "a")]), for: .read, at: now)
        let change = log.apply(try page([line(id(9), "", "", change: true, removed: true), line(id(90), "", "", change: true, removed: true)]), for: .read, at: now)
        #expect(change.removed == [id(9)] && change.updated == [id(9), id(5)] && log.rows.count == 2)
        #expect(log.rows[0].isRemoved && !log.rows[0].isNews && log.rows[0].text.isEmpty && log.rows[1].refs.isEmpty)
        #expect(log.apply(try page([line(id(9), "", "", change: true, removed: true)]), for: .read, at: now).isEmpty)
        #expect(log.apply(try page([line(id(20), "", "", removed: true)]), for: .older, at: now).added == [id(20)])
        #expect(log.speakers("", except: "ned", at: now).map(\.name) == ["b"])
    }

    @Test func silencedPeopleAreHidden() throws {
        var log = ChatLog()
        #expect(!log.apply(try page([line(id(5), "b", "@a @c", refs: "a.0=\(id(9)),c.0=\(id(8))"), line(id(8), "c"), line(id(9), "a")], muted: []), for: .read, at: now).isRearranged)
        #expect(log.apply(try page(nil, muted: ["a"]), for: .mute("a"), at: now).isRearranged && log.muted == ["a"])
        #expect(log.visible.map(\.name) == ["c", "b"] && log.visible[1].refs == ["c.0": id(8)] && log.rows.count == 3)
        #expect(log.speakers("", except: "ned", at: now).map(\.name) == ["b", "c"])
        #expect(log.apply(try page(nil), for: .read, at: now).isEmpty && log.muted == ["a"])
        _ = log.apply(try page(nil, muted: []), for: .unmute("a"), at: now)
        #expect(log.visible.count == 3)
    }

    @Test func missedMessagesAreMarked() throws {
        var log = ChatLog()
        log.me = "ned"
        #expect(!log.apply(try page([line(id(9), "a")], first: id(9)), for: .read, at: now, isAway: true).isRearranged)
        _ = log.apply(try page([line(id(8), "ned"), line(id(7), "b")], cursor: id(7), muted: ["b"]), for: .read, at: now, isAway: true)
        #expect(log.mark == nil)
        #expect(log.apply(try page([line(id(6), "c"), line(id(5), "d")], cursor: id(5)), for: .read, at: now).isRearranged && log.mark == id(6))
        log.catchUp()
        _ = log.apply(try page([line(id(4), "c")], cursor: id(4)), for: .read, at: now)
        #expect(log.mark == id(6))
        log.lookAway()
        _ = log.apply(try page([line(id(3), "c")], cursor: id(3)), for: .read, at: now)
        #expect(log.mark == id(3))
        #expect(log.apply(try page([line(id(3), "", "", change: true, removed: true)]), for: .read, at: now).isRearranged && log.mark == nil)
        _ = log.apply(try page([line(id(2), "c")], cursor: id(2)), for: .read, at: now)
        #expect(log.mark == id(2))
        _ = log.apply(try page([line(id(1), "ned")], cursor: id(1)), for: .send(text: "hi", refs: "", nonce: nil), at: now)
        #expect(log.mark == nil)
    }

    /// Messages from before the change log began have no event of their own.
    @Test func oldHistoryIsNotNew() throws {
        var log = ChatLog()
        _ = log.apply(try page([line(id(9), "a")], first: "0-0"), for: .read, at: now)
        log.lookAway()
        _ = log.apply(try page([line(id(5), "b")], cursor: id(5)), for: .read, at: now)
        #expect(log.mark == id(5))
    }

    @Test func aResetStartsOver() throws {
        var log = ChatLog()
        _ = log.apply(try page([line(id(5), "b"), line(id(9), "a")], news: [(now - 7000, "Story", "/item/1/x")], pass: now + 5000), for: .read, at: now)
        #expect(log.passUntil == now + 5000)
        let change = log.apply(try page([line(id(1), "c"), line(id(5), "b")], first: "20-0", reset: true), for: .read, at: now, isAway: true)
        #expect(change.removed == [id(9)] && change.fresh.isEmpty && log.cursor == "20-0" && log.mark == nil && log.passUntil == 0)
        #expect(log.rows.map(\.name) == ["", "b", "c"])
    }

    @Test func newsReplacesItself() throws {
        var log = ChatLog()
        _ = log.apply(try page([], news: [(now - 100, "One", "/item/1/x"), (now - 200, "Two", "/item/2/x")]), for: .read, at: now)
        #expect(log.apply(try page([]), for: .read, at: now).isEmpty)
        let change = log.apply(try page([], news: [(now - 100, "One, again", "/item/1/x")]), for: .read, at: now)
        #expect(change.removed == ["/item/2/x"] && change.added == ["/item/1/x"])
        #expect(log.rows.map(\.text) == ["One, again"])
    }

    @Test func speakersAreRecentAndOthers() throws {
        var log = ChatLog()
        _ = log.apply(try page([line(id(700), "marco"), line(id(9), "marta99", "first"), line(id(5), "marta99", "last"), line(id(4), "ned"), line(id(3), "paolo")]), for: .read, at: now)
        #expect(log.speakers("", except: "ned", at: now).map(\.name) == ["paolo", "marta99"])
        #expect(log.speakers("mar", except: "ned", at: now).map(\.text) == ["last"])
    }

    @Test(arguments: [
        (String(repeating: "a", count: 480), false), (String(repeating: "a", count: 481), true), (String(repeating: "👍", count: 480), false),
        ("a\nb\nc", false), ("a\nb\nc\nd", true), ("a\r\nb\r\nc\r\nd", true), ("  \n a\n\n\n\nb \n\u{2800}\nc\n\n", false), ("a\u{2028}b\u{2029}c\u{2028}d", true),
        (String(repeating: "a", count: 239) + "\n\n\n\n" + String(repeating: "b", count: 239), false), (String(repeating: "a", count: 240) + "\n\n" + String(repeating: "b", count: 239), true), ("", false),
    ]) func longMessagesCost(_ text: String, _ isLong: Bool) { #expect(ChatText.isLong(text) == isLong) }

    @Test func mentions() {
        func names(_ text: String) -> [String] { ChatText.mentions(in: text).map { ($0.isPlain ? "-" : "") + $0.name } }
        #expect(names("@Ned, hi (@marta99) a@bob.com /@path @ab @abcdefghijklmnopq é@tom") == ["ned", "marta99", "-bob", "-path", "-tom"])
        #expect(names("@nedé @ned_") == ["ned_"])
        #expect(ChatText.color("ned") == 5 && ChatText.color("paolo") == 2 && ChatText.color("marta99") == 0 && ChatText.color("operator") == 7)
    }

    @Test func draftsFollowTheirMentions() {
        var draft = ChatDraft()
        draft.edit("hey @ma")
        #expect(draft.mention("marta99", "1-0", replacing: NSRange(location: 4, length: 3)) == 13)
        #expect(draft.text == "hey @marta99 " && draft.refs == "marta99.0=1-0")
        draft.edit("@marta99 👍 hey @marta99 ")
        draft.edit("@marta99 👍 hey @marta99 ok")
        #expect(draft.refs == "marta99.1=1-0")
        draft.edit("@marta99 👍 hey @marta9 ok")
        #expect(draft.refs.isEmpty)
        draft.edit("@marta99 👍 hey @marta99 ok")
        #expect(draft.refs.isEmpty)
        draft.edit("ciao")
        #expect(draft.mention("paolo", "2-0", replacing: NSRange(location: 4, length: 0)) == 12)
        #expect(draft.text == "ciao @paolo ")
        draft.edit("ciao @paoloé")
        #expect(draft.refs.isEmpty)
        draft.edit(String(repeating: "a", count: 1596))
        #expect(draft.mention("paolo", "2-0", replacing: NSRange(location: 1596, length: 0)) == nil)
    }

    @Test(arguments: [("@", 0, ""), ("hi @Ma", 3, "ma"), ("(@pa", 1, "pa")]) func names(_ text: String, _ start: Int, _ name: String) throws {
        let prefix = try #require(ChatDraft.prefix(in: text, at: text.utf16.count))
        #expect(prefix.start == start && prefix.name == name)
    }

    @Test(arguments: ["hi", "a@b", "`@x", "https://x.com/(@a", "@a b"]) func noNames(_ text: String) { #expect(ChatDraft.prefix(in: text, at: text.utf16.count) == nil) }

    @Test func aMentionBeforeASimilarOneKeepsBoth() {
        var draft = ChatDraft()
        #expect(draft.mention("alex", "1-0", replacing: NSRange(location: 0, length: 0)) == 6)
        #expect(draft.mention("alice", "2-0", replacing: NSRange(location: 0, length: 0)) == 7)
        #expect(draft.text == "@alice @alex " && draft.refs == "alice.0=2-0,alex.0=1-0")
    }

    @Test func aLostPaidMessageKeepsItsNonce() {
        var draft = ChatDraft()
        draft.edit("a\nb\nc\nd")
        guard case .send(_, _, let first?) = draft.action(), case .send(_, _, let second?) = draft.action() else { Issue.record("no nonce"); return }
        #expect(first == second && first.count == 32 && first.allSatisfy { $0.isHexDigit && !$0.isUppercase })
        draft.edit("a\nb\nc\ne")
        guard case .send(_, _, let third?) = draft.action() else { Issue.record("no nonce"); return }
        #expect(third != first)
        draft.confirm("a\nb\nc\ne")
        guard case .send(_, _, let fourth?) = draft.action() else { Issue.record("no nonce"); return }
        #expect(fourth != third)
        draft.edit("short")
        #expect(draft.action() == .send(text: "short", refs: "", nonce: nil))
    }

    @Test func transcript() throws {
        var transcript = ChatTranscript()
        transcript.add(try page([line(id(1), "b", "two\nlines\tx"), line(id(0), "c", "three"), line(id(2), "d", "removed"), line(id(1, 1), "e", "silenced")], news: [(now - 3000, "Story", "/item/1/x"), (now - 9000, "Old", "/item/2/x")], muted: ["e"]), news: true)
        transcript.add(try page([line(id(4), "a", "one"), line(id(3700), "z", "gone"), line(id(2), "", ""), line(id(1), "b", "", change: true)], oldest: id(4)), news: true)
        #expect(transcript.text(in: .gmt) == """
        [00:26:36] <a> one
        [00:26:37] *** Home: Story · https://macchinazero.com/item/1/x
        [00:26:39] <b> two
        [00:26:39] <b> lines x
        [00:26:40] <c> three

        """)
        #expect(ChatTranscript.name(Date(timeIntervalSince1970: 1_798_072_000)) == "macchinazero-home-2026-12-24T0026.txt")
    }

    @Test func avatarsAndTerms() throws {
        let rows = (0..<16).map { "M0 \($0)h16" }.joined()
        #expect(MZParser.avatar("<svg class=\"avatar\"><path stroke=\"#ff0000\" d=\"\(rows)\"/></svg>".utf8)?.pixels.count == 256)
        #expect(MZParser.avatar("".utf8) == nil)
        var terms = try MZParser.chatTerms(#"<section id="chat" data-csrf="x" data-moderator><textarea data-included-chars="300"></textarea><button id="join-yes" value="2">"#.utf8)
        #expect(terms.moderates && terms.included == 300 && terms.cost == 2)
        terms = try MZParser.chatTerms(#"<section id="chat" data-csrf="x"><p data-moderator>"#.utf8)
        #expect(terms == ChatTerms())
    }
}
