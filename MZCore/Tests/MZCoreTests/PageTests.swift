import Foundation
import Testing
@testable import MZCore

extension FeedPage {
    var stories: [Story] { items.compactMap { if case .story(let s) = $0 { s } else { nil } } }
    var comments: [MZCore.Comment] { items.compactMap { if case .comment(let c) = $0 { c } else { nil } } }
}

private let avatar = ##"<svg class="avatar"><path stroke="#0000d7" d=""## + (0..<16).map { "M0 \($0)h16" }.joined() + #""/></svg>"#

private func byline(_ name: String) -> String {
    switch name {
    case "deleted": #"<span class="author deleted">"# + avatar + "deleted comment</span>"
    case "anonymous": #"<span class="author">"# + avatar + " <span>anonymous-01</span></span>"
    default: #"<a class="author" href="/u/\#(name)">"# + avatar + " <span>\(name)</span></a>"
    }
}

private func comment(_ id: Int, by name: String = "remo", _ body: String, reactions: String = "", replies: String...) -> String {
    let branch = replies.isEmpty ? "" : #"<div class="branch">"# + replies.joined() + "</div>"
    return #"<article class="comment" id="c\#(id)"><div class="comment-row"><div class="score "><b>-2</b></div><div class="meta">"# + byline(name)
        + ##"<span class="comment-links"><a class="comment-time" href="#c\##(id)" title="19 Dec 2026, 17:49 UTC">1h ago</a></span></div>"##
        + #"<div class="body">\#(body)</div><div class="reactions">\#(reactions)</div><div class="actions"></div></div>\#(branch)</article>"#
}

private let love = ##"<span class="reaction-counts"><svg><use href="/static/reactions.svg?v=3#love"></use></svg>12</span>"##
private let hostile = "&lt;article class=&#34;comment&#34; id=&#34;c1&#34;&gt;&lt;div class=&#34;branch&#34;&gt;"

private let thread = #"<section class="lead"><article class="story" id="i7"><div class="score "><b>3</b></div>"#
    + #"<h1><a class="headline" href="/item/7/x">Un &lt;tag&gt; &amp; l&#39;apostrofo</a></h1><div class="meta">"# + byline("ottavia")
    + #"<a href="/item/7/x" title="19 Dec 2026, 17:49 UTC">1h ago</a></div></article><div class="body"><em>ciao</em></div></section>"#
    + #"<div id="comments" data-thread="7"><h2>6 comments</h2></div><section class="comments">"#
    + comment(1, "uno", reactions: love, replies:
        comment(2, by: "deleted", "<em>this comment was deleted</em>", replies:
            comment(3, by: "deleted", "<em>this comment was hidden by a moderator</em>", replies: comment(4, "quattro"))),
        comment(5, by: "anonymous", hostile))
    + comment(6, "sei") + "</section>"

struct ThreadTests {
    @Test func header() throws {
        let header = try MZParser.thread(Array(thread.utf8)).header
        let story = try #require(header.story)
        #expect(header.id == 7)
        #expect(story.title == "Un <tag> & l'apostrofo")
        #expect(story.author.avatar?.pixels == Array(repeating: 0xff00_00d7, count: 256))
        #expect(header.markdown == "*ciao*")
    }

    @Test func comments() throws {
        let comments = try MZParser.thread(Array(thread.utf8)).comments
        try #require(comments.map(\.id) == [1, 2, 3, 4, 5, 6])
        #expect(comments.map(\.parentID) == [nil, 1, 2, 3, 1, nil])
        #expect(comments.map(\.depth) == [0, 1, 2, 3, 1, 0])
        #expect(comments.map(\.status) == [.live, .deleted, .moderated, .live, .live, .live])
        #expect(comments[0].score == -2)
        #expect(comments[0].reactions == [.init(kind: .love, count: 12)])
        #expect(comments[1].author == nil)
        #expect(comments[1].markdown.isEmpty)
        #expect(comments[4].author?.isAnonymous == true)
        #expect(comments[4].markdown == #"<article class="comment" id="c1"><div class="branch">"#)
    }

    @Test(arguments: [1, 7, 64, 1000, 100_000])
    func streamMatchesWholePage(size: Int) throws {
        let bytes = Array(thread.utf8)
        let whole = try MZParser.thread(bytes)
        var stream = ThreadStream(), comments: [MZCore.Comment] = []
        for start in Swift.stride(from: 0, to: bytes.count, by: size) {
            comments += try stream.feed(bytes[start..<min(start + size, bytes.count)])
        }
        try stream.finish()
        let header = stream.header
        #expect(header == whole.header)
        #expect(comments == whole.comments)
    }

    @Test func newestRepliesKeepTheirParent() throws {
        let reply = comment(9, "nove").replacing(#"id="c9">"#, with: #"id="c9"><a class="source" href="/item/7/x#c6">↳ remo · sei</a>"#)
        let html = thread.replacing(#"</section>"#, with: reply + "</section>").replacing(#"<section class="comments">"#, with: #"<section class="comments">"#)
        let comments = try MZParser.thread(Array(html.utf8)).comments
        let flat = try #require(comments.last)
        #expect(flat.id == 9 && flat.depth == 0 && flat.parentID == 6)
        #expect(comments.first { $0.id == 6 }?.parentID == nil)
    }

    @Test func truncatedPageThrows() throws {
        let cut = Array(thread.utf8.dropLast(40))
        #expect(throws: ParseError.self) { try MZParser.thread(cut) }
        #expect(throws: ParseError.self) {
            var stream = ThreadStream()
            _ = try stream.feed(cut)
            try stream.finish()
        }
    }

    @Test(arguments: ["comment-row", "meta", "author", "comment-links", "body"])
    func renamedMarkupThrows(name: String) {
        let html = thread.replacing("class=\"\(name)\"", with: "class=\"renamed\"")
        #expect(throws: ParseError.self) { try MZParser.thread(Array(html.utf8)) }
    }

    @Test func commentsOutsideTheSectionAreIgnored() throws {
        let bytes = Array((thread + comment(9, "fuori") + "</section>").utf8)
        var stream = ThreadStream()
        let streamed = try stream.feed(bytes)
        #expect(streamed.map(\.id) == [1, 2, 3, 4, 5, 6])
        #expect(try MZParser.thread(bytes).comments == streamed)
    }

    @Test(arguments: ["999999999999999999", "-5"])
    func absurdCommentCount(count: String) throws {
        let html = thread.replacing("6 comments", with: "\(count) comments")
        #expect(try MZParser.thread(Array(html.utf8)).comments.count == 6)
    }

    @Test func oversizedNumberThrows() {
        let html = thread.replacing("id=\"c1\"", with: "id=\"c1234567890123456789\"")
        #expect(throws: ParseError.self) { try MZParser.thread(Array(html.utf8)) }
    }
}

private func story(_ id: Int, badge: String = "") -> String {
    #"<article class="story" id="i\#(id)"><b>1</b><a class="headline" href="https://a.it">t</a><div class="meta">"#
        + byline("remo").replacing("</a>", with: badge + "</a>") + #"<a title="19 Dec 2026, 17:49 UTC">1h</a></div></article>"#
}

private let profile = #"<div class="bar profile">"# + avatar + #"<h1><span>remo</span></h1><time title="10 Dec 2026"></time>"#
    + #"<span class="profile-stats"><strong>1</strong><strong>2</strong><strong>42+</strong></span><div aria-label="Profile posts">"#
    + story(1, badge: #"<span class="mod-badge">MOD</span>"#) + story(2) + "</div>"
private let communities = #"<form class="community-search"></form><ol class="directory"><li><a href="/s/ai">ai</a><small>3 posts</small></li></ol>"#
    + "<p>Opening a community takes <strong>5 votes within 7 days</strong>.</p>"
    + #"<div class="proposal"><a href="/s/go">go</a><a href="/u/remo">remo</a><small>2/5</small><span title="10 Dec 2026"></span></div>"#

private func tools(_ login: String) -> [UInt8] { Array((#"<div class="tools">"# + login + "</div>").utf8) }

struct CommunityInfoTests {
    @Test func foundersAndOpening() throws {
        let html = #"<div class="community-banner"><h1 class="community-name"><a href="/s/ai"><span>/ai</span></a></h1><details class="sub-info"><summary><span>Tutto su &amp; AI</span> <strong>[info]</strong></summary><div class="sub-details"><div class="sub-info-row"><strong>Founders</strong>"#
            + #"<span>Opened 11 Dec 2026, 09:46 UTC</span></div><ul class="sub-founders"><li><a class="author" href="/u/remo">"# + avatar
            + #" <span>remo</span></a><small>[creator]</small></li><li>[deleted]</li></ul></div></details><main id="main">"# + story(1)
        let page = try MZParser.feed(Array(html.utf8))
        let info = try #require(page.info)
        #expect(info.opened == "11 Dec 2026, 09:46 UTC")
        #expect(info.description == "Tutto su & AI")
        #expect(info.name == "ai")
        #expect(info.founders.map(\.name) == ["remo", "[deleted]"])
        #expect(info.founders.map(\.isCreator) == [true, false])
        #expect(info.founders[0].avatar != nil)
        #expect(page.items.count == 1)
        #expect(try MZParser.feed(Array((#"<main id="main">"# + story(1)).utf8)).info == nil)
        let lead = html.replacing(story(1), with: thread)
        #expect(try MZParser.thread(Array(lead.utf8)).header.info?.founders.count == 2)
        #expect(try MZParser.thread(Array(thread.utf8)).header.info == nil)
    }
}

struct MemberTests {
    @Test func viewer() throws {
        #expect(try MZParser.viewer(tools(#"<a class="login" href="/login">Log in</a>"#)) == .guest)
        let html = tools(#"<a id="inbox" href="/replies" data-csrf="t0-k_n" class="unread" title="3 unread replies"></a><a class="login" href="/account">"# + avatar
            + #" <span>remo</span> <b class="balance"><span data-balance>42</span></b></a></div><form hidden id="visit" data-limit="100" data-held="8">"#)
        guard case .member(let account) = try MZParser.viewer(html) else { Issue.record("not a member"); return }
        #expect((account.name, account.balance, account.held, account.csrf) == ("remo", 42, 8, "t0-k_n"))
        #expect(account.avatar != nil)
        #expect(account.unread == 3)
        #expect(account.followed.isEmpty)
        let menu = #"<details class="community-menu"><summary>Communities</summary><div class="destinations"><a href="/">x</a><div class="subscriptions" role="group">"#
            + #"<a href="/s/ai" aria-current="true">/ai</a><a href="/s/music">/music</a></div><a href="/communities">all</a></div></details>"#
        guard case .member(let following) = try MZParser.viewer(Array(menu.utf8) + html) else { Issue.record("not a member"); return }
        #expect(following.followed == ["ai", "music"])
    }

    @Test func reactionPickerIsNotCounted() throws {
        let picker = ##"<form><button><svg><use href="/static/reactions.svg?v=3#fun"></use></svg><span>Fun</span></button></form>"##
        let html = thread.replacing(love, with: love + picker)
        #expect(try MZParser.thread(Array(html.utf8)).comments[0].reactions == [.init(kind: .love, count: 12)])
    }

    @Test func storyKeepsItsLinkWhenHeadlinesOpenTheDiscussion() throws {
        let html = "<main id=\"main\">" + story(1).replacing(#"href="https://a.it">t</a>"#, with: #"href="/item/1/t">t</a><a class="domain" href="https://a.it">a.it</a>"#)
        let story = try #require(try MZParser.feed(Array(html.utf8)).stories.first)
        #expect(story.url == "https://a.it")
        #expect(story.domain == "a.it")
    }

    @Test func threadsKeepTheDomainOfTheirAddress() throws {
        let source = #"<a class="story-source" href="https://www.a.it/b?c"><span dir="ltr">https://www.a.it/b?c</span><b>Open ↗</b></a>"#
        for link in ["https://www.a.it/b?c", "https://me:x@www.a.it:8443/b", "https://[2001:db8::1]:8443/b", "/item/1/t"] {
            let html = "<main id=\"main\">" + story(1).replacing(#"href="https://a.it">t</a>"#, with: #"href="\#(link)">t</a>"# + source)
            let story = try #require(try MZParser.feed(Array(html.utf8)).stories.first)
            #expect(story.url == (link.hasPrefix("/") ? "https://www.a.it/b?c" : link))
            #expect(story.domain == (link.contains("[") ? "[2001:db8::1]" : "a.it"))
        }
    }
}

struct PageTests {
    @Test func homeCommunities() throws {
        let home = """
        <main id="main">\(story(1))
        <div class="pager"><a href="/?page=2">More →</a></div>
        """
        let section = """
        <details id="from-communities" open><summary>From your communities</summary>
        <a class="from-all" href="/following">See all<span>&nbsp;→</span></a>
        <ul><li><a class="community-label" href="/s/ai">/ai</a>
        <a class="headline" href="/item/42/a_b">A &amp; B</a>
        <time title="19 Dec 2026, 17:49 UTC">1h ago</time>
        <a class="community-count" aria-label="12 comments" href="/item/42/a_b#comments"><svg></svg><span>12</span></a></li>
        <li><a class="community-label" href="/s/ios">/ios</a>
        <a class="headline" href="/item/7">Swift</a>
        <time title="19 Dec 2026, 17:49 UTC">1h ago</time>
        <a class="community-count" href="/item/7#comments"><span>0</span></a></li></ul></details>
        """
        let page = try MZParser.feed((home + section).utf8)
        #expect(page.next == "/?page=2")
        #expect(page.stories.map(\.id) == [1])
        #expect(page.communityStories == [
            CommunityStory(id: 42, community: "ai", title: "A & B", time: 1797702540, commentCount: 12),
            CommunityStory(id: 7, community: "ios", title: "Swift", time: 1797702540, commentCount: 0)
        ])
        #expect(try MZParser.feed(home.utf8).communityStories.isEmpty)
    }

    @Test func moderatorBadgeBelongsToEachPost() throws {
        let page = try MZParser.profile(Array(profile.utf8))
        #expect(page.profile.spentIsMinimum)
        #expect(!page.profile.isOwn)
        let own = profile.replacingOccurrences(of: "<div aria-label=", with: #"<a href="/account">Edit profile</a><div aria-label="#)
        #expect(try MZParser.profile(Array(own.utf8)).profile.isOwn)
        #expect(page.feed.stories.map(\.author.isModerator) == [true, false])
        #expect(page.feed.stories.allSatisfy { $0.author.avatar != nil })
    }

    @Test func cutOffDirectoryThrows() throws {
        let page = try MZParser.communities(Array(communities.utf8))
        #expect(page.communities == [Community(name: "ai", postCount: 3)])
        #expect(page.proposals.map(\.votesRequired) == [5])
        #expect(page.votesRequired == 5)
        let cut = communities.prefix(upTo: try #require(communities.range(of: "</ol>")).lowerBound)
        #expect(throws: ParseError.self) { try MZParser.communities(Array(cut.utf8)) }
    }

    @Test func foundingRulesWithoutProposals() throws {
        let html = #"<form class="community-search"></form><p>Opening a community takes <strong>10 votes within 7 days</strong>.</p>"#
        let page = try MZParser.communities(Array(html.utf8))
        #expect(page.votesRequired == 10)
        #expect(page.communities.isEmpty && page.proposals.isEmpty)
        #expect(try MZParser.communities(Array(#"<form class="community-search"></form>"#.utf8)).votesRequired == nil)
    }

    @Test func searchResultsKeepTheirPager() throws {
        let html = #"<form class="community-search"></form><ol class="directory"><li><a href="/s/ai">ai</a><small>3 posts</small></li></ol>"#
            + #"<div class="pager"><a href="/communities?q=a&amp;page=2">More →</a></div><a href="/communities">← Back</a>"#
        #expect(try MZParser.communities(Array(html.utf8)).next == "/communities?q=a&page=2")
    }

    @Test(arguments: [thread, #"<main id="main">"# + story(1) + comment(2, "x"), profile, communities])
    func damagedPagesNeverCrash(page: String) {
        func parse(_ bytes: [UInt8]) {
            let exact = Array(unsafeUninitializedCapacity: bytes.count) { out, n in n = out.initialize(fromContentsOf: bytes) }
            _ = try? MZParser.thread(exact)
            _ = try? MZParser.feed(exact)
            _ = try? MZParser.profile(exact)
            _ = try? MZParser.communities(exact)
        }
        let bytes = Array(page.utf8)
        for end in bytes.indices { parse(Array(bytes[..<end])) }
        for _ in 0..<1000 {
            var copy = bytes
            for _ in 0..<8 { copy[Int.random(in: 0..<copy.count)] = UInt8.random(in: 0...255) }
            parse(copy)
        }
    }
}

private let up = #"<svg class="icon" aria-hidden="true" viewBox="0 0 16 16"><path d=""/></svg>"#

struct VoteTests {
    private func ballot(_ score: String) throws -> Ballot {
        let html = #"<main id="main"><article class="story" id="i9">"# + score + #"<b>4</b></div><h1><a class="headline" href="/item/9/x">T</a></h1><div class="meta">"#
            + byline("ottavia") + #"<a href="/item/9/x" title="19 Dec 2026, 17:49 UTC">1h ago</a></div></article></main>"#
        let story = try #require(try MZParser.feed(Array(html.utf8)).stories.first)
        #expect(story.score == 4)
        return story.ballot
    }

    @Test func ballots() throws {
        #expect(try ballot(#"<div class="score "><form method="post" action="/vote" data-inline><button name="action" value="up" aria-label="Upvote for 2 streetcred">"# + up
            + #"</button><button name="action" class="down-arrow" value="down" data-cost="3" aria-label="Downvote for 3 streetcred">"# + up + "</button></form>")
            == Ballot(state: .open, cost: 3))
        #expect(try ballot(#"<div class="score up"><form><button name="action" value="undo" aria-label="Undo vote for a refund of 2 streetcred" data-tip="Undo · refund 2 streetcred">"#
            + up + #"</button></form><button type="button" disabled class="down-arrow" aria-label="Downvote">"# + up + "</button>")
            == Ballot(mark: .up, state: .undo, cost: 2))
        #expect(try ballot(#"<div class="score down"><span>"# + up + #"</span><button type="button" disabled aria-label="Upvote">"# + up + "</button>")
            == Ballot(mark: .down, state: .locked))
        #expect(try ballot(#"<div class="score "><span title="Voting is closed">"# + up + "</span>") == Ballot(state: .locked))
        #expect(try ballot(#"<div class="score "><button type="button" disabled aria-label="Upvote">"# + up + #"</button><button type="button" disabled class="down-arrow" aria-label="Downvote">"# + up + "</button>")
            == Ballot(state: .disabled))
        #expect(try ballot(#"<div class="score "><a href="/login?next=%2F" title="Log in to upvote">"# + up + "</a>") == Ballot(state: .guest))
    }

    @Test func fragment() throws {
        let html = #"<div data-result="love" data-balance="41" data-paid="0"><div class="score "><form><button name="action" value="up">"# + up + "</button></form><b>-1</b></div>"
            + #"<div class="reactions"><span class="reaction-counts" role="group" aria-label="Reactions"><span role="img" data-tip="Fun" aria-label="Fun, 3">"#
            + ##"<svg class="reaction-icon"><use href="/static/reactions.svg?v=3#fun"></use></svg>3</span><span role="img" class="mine" data-tip="Love · yours">"##
            + ##"<svg class="reaction-icon"><use href="/static/reactions.svg?v=3#love"></use></svg>1</span></span><form method="post" action="/vote" data-inline>"##
            + #"<details class="reaction-picker" name="reactions"><summary aria-label="React · You chose Love">"# + up + "</summary></details></form></div><div class=\"actions\"></div></div>"
        let vote = try MZParser.vote(Array(html.utf8))
        #expect(vote.result == "love")
        #expect(vote.balance == 41)
        #expect(vote.score == -1)
        #expect(vote.ballot.state == .open)
        #expect(vote.reactions == [.init(kind: .fun, count: 3), .init(kind: .love, count: 1)])
        #expect(vote.mine == .love)
        #expect(vote.canReact)
    }

    @Test func reports() throws {
        func result(_ report: String) throws -> Report? {
            let html = #"<div data-result="reported" data-balance="4" data-paid="0"><div class="score "><b>1</b></div><div class="actions"><button class="bookmark"></button>\#(report)</div></div>"#
            return try MZParser.vote(Array(html.utf8)).report
        }
        #expect(try result(#"<button name="action" value="report" data-version="3" aria-haspopup="dialog">Report</button>"#) == .open(version: 3))
        #expect(try result(#"<span class="report-status">Reported</span>"#) == .sent)
        #expect(try result("") == nil)
    }

    @Test func notice() {
        let html = #"<p class="notice"><span data-vote-help><strong>Not enough streetcred.</strong> This vote costs 3.\#n      Keep reading to earn streetcred automatically.\#n      <a href="/about#mining">How it works</a></span></p>"#
        #expect(MZParser.notice(Array(html.utf8)) == "Not enough streetcred. This vote costs 3. Keep reading to earn streetcred automatically.")
    }
}

struct SearchTests {
    private func page(_ content: String) -> [UInt8] { Array(#"<main id="main"><form class="bar title-search"></form>\#(content)"#.utf8) }

    @Test func feedback() throws {
        let none = try MZParser.feed(page(#"<div class="empty search-feedback" role="status">No stories match “&lt;b&gt; &amp; c&#39;è”.</div>"#))
        #expect(none.items.isEmpty)
        #expect(none.message == "No stories match “<b> & c'è”.")
        #expect(try MZParser.feed(page(#"<div class="empty search-tips">Enter a word</div>"#)).message == nil)
    }

    @Test(arguments: [("redis", "redis"), ("site:github.com", "site%3Agithub.com"), ("c++ & più", "c%2B%2B%20%26%20pi%C3%B9"), ("a=b#c?d", "a%3Db%23c%3Fd")])
    func path(query: String, encoded: String) { #expect(MZClient.search(query) == "/search?q=" + encoded) }
}

struct PostingTests {
    private let own = #"<article class="comment" id="c1" data-own><a class="source" href="/item/7/x">T</a><div class="comment-row"><div class="score "><b>1</b></div><div class="meta">"#
        + byline("uno") + ##"<span class="comment-links"><a class="comment-time" href="#c1" title="19 Dec 2026, 17:49 UTC">1h ago</a><a href="/edit?id=1">Edit</a><a href="/delete?id=1">Delete</a></span></div>"##
        + #"<div class="body">a</div></div><div class="comment-controls"><div class="reactions"></div><div class="actions"><button class="bookmark marked" name="action" value="save"></button></div>"#
        + #"<details class="composer"><form><input type="hidden" name="root" value="7"><input type="hidden" name="parent" value="1"></form></details></div>"#

    private func inbox(_ body: String) throws -> FeedPage { try MZParser.feed(Array((#"<main id="main">"# + body).utf8)) }

    @Test func inboxKeepsBranches() throws {
        let unread = comment(2, "b").replacing(#"class="body""#, with: #"class="body" data-unread="2""#)
        let page = try inbox(own + #"<div class="branch">"# + unread + comment(3, "c") + ##"<a class="more-replies" href="/item/7#c1">View all 5 replies in context →</a></div></article>"## + comment(4, "d"))
        #expect(page.comments.map(\.id) == [1, 2, 3, 4])
        #expect(page.comments.map(\.depth) == [0, 1, 1, 0])
        #expect(page.comments.map(\.parentID) == [nil, 1, 1, nil])
        #expect(page.comments.map(\.isUnread) == [false, true, false, false])
        #expect(page.comments.map(\.more) == [nil, nil, "View all 5 replies in context →", nil])
        let mine = page.comments[0]
        #expect(mine.isOwn && mine.isSaved && mine.canEdit && mine.canDelete && mine.canReply)
        #expect(mine.root == 7)
        #expect(page.comments.map(\.storyID) == [7, 7, 7, nil])
        #expect(!page.comments[1].isOwn && !page.comments[1].isSaved && !page.comments[1].canReply)
    }

    @Test func subscriptions() throws {
        func row(_ id: Int, _ title: String) -> String { #"<form class="subscription-row"><input type="hidden" name="id" value="\#(id)">\#(title)<button>Unsubscribe</button></form>"# }
        let page = try inbox(row(1, #"<a href="/item/1/x">A &amp; B</a>"#) + row(2, #"<span>Story #2 was merged. <a href="/item/9">Open the new discussion</a> to follow it.</span>"#) + row(3, "<span>Unavailable story #3</span>"))
        let list = page.items.compactMap { if case .subscription(let s) = $0 { s } else { nil } }
        #expect(list.map(\.id) == [1, 2, 3])
        #expect(list.map(\.target) == [1, 9, nil])
        #expect(list[0].title == "A & B")
    }

    @Test func subscribedThread() throws {
        func header(_ form: String) throws -> ThreadHeader { try MZParser.thread(Array(thread.replacing(#"<section class="comments">"#, with: form + #"<section class="comments">"#).utf8)).header }
        #expect(try header("").isSubscribed == nil)
        #expect(try header(#"<form action="/story/subscribe"><button value="subscribe">"#).isSubscribed == false)
        #expect(try header(#"<form action="/story/subscribe"><button value="unsubscribe">"#).isSubscribed == true)
    }

    @Test func duplicateDraft() throws {
        let aside = #"<aside class="notice duplicate"><p>Consider upvoting</p><form><input name="reviewed" value="7:0"><input name="separate" value="tok"><input name="title" value="A &#34;b&#34;">"#
            + #"<input name="url" type="url" value="https://a.b/?c=1&amp;d"><textarea name="text">x &lt; y</textarea><button data-separate-price="12" value="anonymous"></button></form></aside>"#
        let found = try #require(try MZParser.thread(Array((aside + thread).utf8)).header.duplicate)
        #expect(found == Duplicate(suggestsUpvote: true, title: "A \"b\"", url: "https://a.b/?c=1&d", text: "x < y", isAnonymous: true, price: 12, confirmation: "tok", reviewed: "7:0"))
        #expect(try MZParser.thread(Array(thread.utf8)).header.duplicate == nil)
    }

    @Test func editForms() throws {
        let story = #"<main id="main"><form class="stack story-form"><input name="title" value="T &amp; t"><input name="id" value="7"><input name="version" value="3"><input name="url" disabled value="">"#
            + "<textarea name=\"text\">\n\nuno</textarea><div data-paid=\"6\"></div></form>"
        #expect(try MZParser.editForm(Array(story.utf8)) == EditForm(id: 7, version: 3, isStory: true, title: "T & t", url: nil, text: "\nuno", paid: 6, isPinned: false))
        let reply = #"<main id="main"><form class="stack"><input name="id" value="8"><input name="version" value="0"><textarea name="text">**a**</textarea></form>"#
        #expect(try MZParser.editForm(Array(reply.utf8)) == EditForm(id: 8, version: 0, isStory: false, title: "", url: nil, text: "**a**", paid: 0, isPinned: false))
        #expect(MZParser.notice(Array(#"<p class="notice" role="alert">Too late.</p>"#.utf8)) == "Too late.")
    }

    @Test func updatedRules() throws {
        let page = #"<main id="main"><section class="panel"><h1>Updated rules</h1><form method="post" action="/account/comments"><input type="hidden" name="csrf" value="c"><input name="next" value="/">"#
            + #"<p>Accept <strong>all, you’ve</strong>.</p><p><a href="/privacy#comments">Read it</a></p><button name="accept" value="v2">Accept and continue</button></form><p>Or <a href="/activity">review</a>.</p><details><p>No</p></details></main>"#
        let rules = RulesUpdate(title: "Updated rules", paragraphs: [
            [.init(text: "Accept "), .init(text: "all, you’ve", isBold: true), .init(text: ".")],
            [.init(text: "Read it", link: "/privacy#comments")],
            [.init(text: "Or "), .init(text: "review", link: "/activity"), .init(text: ".")]
        ], button: "Accept and continue", csrf: "c", version: "v2")
        #expect(throws: ParseError.rules(rules)) { try MZParser.feed(Array(page.utf8)) }
        #expect(throws: ParseError.rules(rules)) { try MZParser.profile(Array(page.utf8)) }
        #expect(throws: ParseError.rules(rules)) { try MZParser.editForm(Array(page.utf8)) }
        #expect(throws: ParseError.rules(rules)) {
            var stream = ThreadStream()
            _ = try stream.feed(Array(page.utf8))
            try stream.finish()
        }
    }
}

private func accountPage(editor: Bool = true, form: Bool = true, balance: Int = 42) -> String {
    let art = "c" + String(repeating: "2", count: 256)
    return #"<div class="tools"><button data-csrf="token"></button><a class="login" href="/account">"# + avatar + #"<span>remo</span><b data-balance>\#(balance)</b></a></div>"#
        + #"<section class="panel account"><div class="panel-heading"><div class="panel-links"><a href="/saved">Saved</a></div></div><div class="account-overview">"# + byline("remo")
        + #"<div class="panel-links"><a href="/founders?sub=retro">Your nomination for /retro</a></div></div>"#
        + (editor ? #"<form id="avatar-editor" data-original-art="\#(art)"><input name="previous" value="">"# : "")
        + #"<section class="account-moderation"><div class="panel-links"><a href="/review">Review reports (2)</a><a href="/admins">Admins</a></div></section>"#
        + #"<div class="account-settings"><h2 id="public-profile">Public profile</h2>"#
        + (form ? #"<form class="stack" id="profile-form"><input name="version" value="3"><textarea name="bio" rows="2">a &lt;b&gt;</textarea><input name="website" type="url" value="https://a.org/?a=1&amp;b"></form>"# : "")
        + #"<h2>Recent streetcred</h2><p>Earned today <strong>12 / 100</strong> · Daily limit reached. Resets</p><table class="ledger"><tbody>"#
        + #"<tr><td title="19 Dec 2026, 17:49 UTC">1h ago</td><td>Posted <a href="/item/7/x">comment</a></td><td><b class="spent">-1</b></td><td>42</td></tr>"#
        + #"<tr><td title="UTC date only">18 Dec 2026</td><td>Mined by reading </td><td><b class="gain">+5</b></td><td>43</td></tr>"#
        + #"<tr><td title="18 Dec 2026, 00:00 UTC">1d ago</td><td>Nothing </td><td>0</td><td>38</td></tr></tbody></table>"#
        + #"<h2 id="story-links">Story links</h2>"#
        + #"<section class="account-security"><form action="/telegram/link"></form></section></div>"#
}

struct AccountTests {
    @Test func account() throws {
        let page = try MZParser.account(Array(accountPage().utf8))
        #expect(page.name == "remo")
        #expect(page.csrf == "token")
        #expect(page.balance == 42)
        #expect(page.avatar != nil)
        #expect(page.notices == [.init(title: "Your nomination for /retro", path: "/founders?sub=retro")])
        #expect(page.moderation.map(\.path) == ["/review", "/admins"])
        #expect(page.drawing?.stored == "")
        #expect(page.drawing?.original.cells == Array(repeating: 2, count: 256))
        #expect(page.profile == .init(version: "3", bio: "a <b>", website: "https://a.org/?a=1&b"))
        #expect(page.telegram == .available)
        #expect(page.ledger.earned == 12)
        #expect(page.ledger.limit == 100)
        #expect(page.ledger.isLimited)
        try #require(page.ledger.entries.count == 3)
        #expect(page.ledger.entries.map(\.amount) == [-1, 5, 0])
        #expect(page.ledger.entries.map(\.balance) == [42, 43, 38])
        #expect(page.ledger.entries.map(\.isDayOnly) == [false, true, false])
        #expect(page.ledger.entries[0].link == .init(title: "comment", path: "/item/7/x"))
        #expect(page.ledger.entries[1].reason == "Mined by reading")
        #expect(page.ledger.entries[1].time == 1_797_552_000)
    }

    @Test func held() throws {
        let page = accountPage()
        let account = page.replacing(#"<h2 id="story-links">"#, with: #"<p>Another 250 streetcred is held for <a href="/communities">community proposals</a>.</p><h2 id="story-links">"#)
        #expect(try MZParser.account(Array(account.utf8)).held == 250)
        #expect(try MZParser.account(Array(page.utf8)).held == 0)
        let history = page.replacing("<p>Earned today", with: #"<p>Available <strong>42 <img class="coin"></strong> · 250 held</p><p>Earned today"#)
        #expect(try MZParser.ledger(Array(history.utf8)).held == 250)
        #expect(try MZParser.ledger(Array(page.utf8)).held == 0)
    }

    @Test func lockedAccount() throws {
        let page = try MZParser.account(Array(accountPage(editor: false, form: false).utf8))
        #expect(page.drawing == nil)
        #expect(page.profile == nil)
        #expect(page.ledger.entries.count == 3)
    }
}
