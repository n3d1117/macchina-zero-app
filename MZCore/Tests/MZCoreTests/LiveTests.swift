import Foundation
import Testing
@testable import MZCore

/// MZ_LIVE=1 swift test --filter LiveTests
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["MZ_LIVE"] != nil), .timeLimit(.minutes(1)))
struct LiveTests {
    let client = MZClient()

    @Test(arguments: ["/", "/new"])
    func storyFeeds(path: String) async throws {
        let page = try await client.feed(path)
        #expect(page.stories.count >= 10)
        #expect(page.comments.isEmpty)
        #expect(page.next != nil)
        #expect(page.stories.allSatisfy { $0.title.isEmpty == false && $0.author.avatar != nil })
        #expect(page.stories.contains { $0.url != nil && $0.domain != nil })
        #expect(page.stories.contains { $0.commentCount > 0 })
    }

    @Test func commentsFeed() async throws {
        let comments = try await client.feed("/comments").comments
        #expect(comments.count >= 10)
        #expect(comments.allSatisfy { $0.source?.storyID != nil && $0.time != nil && $0.markdown.isEmpty == false })
    }

    @Test func threads() async throws {
        let busiest = try await client.feed("/").stories.sorted { $0.commentCount > $1.commentCount }.prefix(3)
        var all: [MZCore.Comment] = []
        for story in busiest {
            let html = try await client.load("/item/\(story.id)")
            let whole = try MZParser.thread(html)
            #expect(whole.header.id == story.id)
            #expect(whole.header.story?.title.isEmpty == false)
            #expect(whole.header.story?.domain == story.domain)
            #expect(Set(whole.comments.map(\.id)).count == whole.comments.count)
            #expect(unknownTags(in: html).isEmpty)
            all += whole.comments
        }
        let live = all.filter { $0.status == .live }
        try #require(live.count >= 20)
        #expect(live.allSatisfy { $0.author?.avatar != nil && $0.time != nil && $0.markdown.isEmpty == false })
        #expect(all.contains { $0.depth > 0 })
        #expect(live.contains { $0.reactions.isEmpty == false })
        #expect(live.contains { $0.isOriginalPoster })
        #expect(live.contains { $0.score != 0 })
    }

    @Test func streamedThread() async throws {
        let story = try #require(try await client.feed("/").stories.max { $0.commentCount < $1.commentCount })
        var header: ThreadHeader?, comments = 0
        try await client.thread(story.id) { update in
            switch update {
            case .viewer(let viewer): #expect(viewer == .guest)
            case .header(let h): header = h
            case .comments(let c): comments += c.count
            }
        }
        #expect(header?.id == story.id)
        #expect(comments > 0)
    }

    @Test func newestThread() async throws {
        let story = try #require(try await client.feed("/").stories.max { $0.commentCount < $1.commentCount })
        var comments: [MZCore.Comment] = []
        try await client.thread(story.id, newest: true) { update in
            if case .comments(let c) = update { comments += c }
        }
        try #require(comments.count > 1)
        #expect(comments.allSatisfy { $0.depth == 0 })
        #expect(comments.contains { $0.parentID != nil })
        let times = comments.compactMap(\.time)
        #expect(times == times.sorted(by: >))
    }

    @Test func profile() async throws {
        let page = try await client.profile("/u/antirez")
        #expect(page.profile.author.name == "antirez")
        #expect(page.profile.author.avatar != nil)
        #expect(page.profile.storyCount > 0 && page.profile.commentCount > 0)
        #expect(page.feed.items.isEmpty == false)
    }

    @Test func communities() async throws {
        let page = try await client.communities()
        #expect(page.communities.isEmpty == false)
        #expect(page.communities.allSatisfy { $0.postCount > 0 })
        #expect(page.votesRequired.map { $0 > 1 } == true)
        #expect(page.proposals.allSatisfy { $0.votesRequired == page.votesRequired && $0.votes > 0 })
    }

    @Test(arguments: ["/u/antirez?show=stories", "/u/antirez?show=comments"])
    func profileTabs(path: String) async throws {
        let feed = try await client.profile(path).feed
        #expect(path.hasSuffix("stories") ? feed.comments.isEmpty : feed.stories.isEmpty)
        if path.hasSuffix("comments") { #expect(feed.next == "/u/antirez?page=2&show=comments") }
    }

    @Test(arguments: ["/s/ai", "/s/ai?show=new", "/s/ai?show=comments"])
    func communityFeeds(path: String) async throws {
        let page = try await client.feed(path)
        #expect(page.items.isEmpty == false)
        #expect(path.hasSuffix("comments") ? page.stories.isEmpty : page.stories.allSatisfy { $0.community == nil || $0.community == "ai" })
    }

    @Test func search() async throws {
        let site = try await client.feed(MZClient.search("SITE:www.github.com"))
        #expect(site.stories.count >= 10 && site.stories.allSatisfy { $0.domain == "github.com" })
        let more = try await client.feed(try #require(site.next))
        #expect(more.stories.isEmpty == false && Set(more.stories.map(\.id)).isDisjoint(with: site.stories.map(\.id)))
        let author = try await client.feed(MZClient.search("author:antirez"))
        #expect(author.stories.isEmpty == false && author.stories.allSatisfy { $0.author.name == "antirez" })
        #expect(try await client.feed(MZClient.search("redis")).stories.isEmpty == false)
    }

    @Test(arguments: ["zzzzqq", "a", "site:", "site:https://x.com/a", "author:no spaces", "c'è <b>"])
    func searchAnswers(query: String) async throws {
        let page = try await client.feed(MZClient.search(query))
        #expect(page.items.isEmpty)
        #expect(page.message?.isEmpty == false)
    }

    private func unknownTags(in html: Data) -> Set<String> {
        let known: Set = ["a", "code", "pre", "span", "em", "strong", "q", "ul", "ol", "li", "h2", "h3", "hr"]
        let page = String(decoding: html, as: UTF8.self)
        return page.matches(of: #/<div class="body">(.*?)</div>/#.dotMatchesNewlines())
            .reduce(into: Set<String>()) { found, body in
                for tag in body.1.matches(of: #/<([a-z0-9]+)/#) { found.insert(String(tag.1)) }
            }
            .subtracting(known)
    }
}
