import Darwin

struct PageParser {
    var s: Scanner
    private var writer: MarkdownWriter
    private var avatars: [String: Avatar?] = [:]
    private var ancestors: [Int] = []

    init(_ bytes: UnsafeBufferPointer<UInt8>) {
        s = Scanner(base: bytes.baseAddress!, pos: 0, end: bytes.count)
        writer = MarkdownWriter(page: s)
    }

    mutating func rebase(_ bytes: UnsafeBufferPointer<UInt8>, at pos: Int) {
        s = Scanner(base: bytes.baseAddress!, pos: pos, end: bytes.count)
        writer.rebase(s)
    }

    mutating func feed() throws(ParseError) -> FeedPage {
        let info = try communityInfo()
        try s.require("<main id=\"main\">")
        var page = try feedItems()
        page.info = info
        page.communityStories = try communityStories()
        return page
    }

    private func communityStories() throws(ParseError) -> [CommunityStory] {
        guard let start = s.find("<details id=\"from-communities\"", from: s.pos) else { return [] }
        guard let end = s.find("</details>", from: start) else { throw .missing("</details>", offset: start) }
        var list = s.slice(start, end), stories: [CommunityStory] = []
        while list.skip("<li>") {
            let range = try list.take(until: "</li>")
            var row = s.slice(range.lowerBound, range.upperBound)
            try row.require("<a class=\"community-label\" href=\"/s/")
            let name = s.text(try row.take(until: "\""))
            try row.require("<a class=\"headline\" href=\"/item/")
            let id = try row.integer()
            try row.require(">")
            let title = s.text(try row.take(until: "</a>"))
            try row.require("<time title=\"")
            guard let time = s.date(try row.take(until: "\"")) else { throw .missing("story date", offset: row.pos) }
            try row.require("<a class=\"community-count\"")
            try row.require("<span>")
            stories.append(CommunityStory(id: id, community: name, title: title, time: time, commentCount: try row.integer()))
        }
        return stories
    }

    /// The banner's `[info]` disclosure on a community page.
    private mutating func communityInfo() throws(ParseError) -> CommunityInfo? {
        guard let main = s.find("<main id=\"main\">", from: s.pos), let start = s.find("<details class=\"sub-info\">", from: s.pos, to: main) else { return nil }
        guard let banner = s.find("class=\"community-name\">", from: s.pos, to: start), let link = s.find("<a href=\"/s/", from: banner, to: start) else {
            throw .missing("community-name", offset: start)
        }
        s.pos = link + 12
        let name = s.text(try s.take(until: "\""))
        s.pos = start
        try s.require("<summary>")
        guard let label = s.find("<strong>[info]</strong>", from: s.pos) else { throw .missing("[info]", offset: s.pos) }
        var description: String?
        if let span = s.find("<span>", from: s.pos, to: label) {
            s.pos = span + 6
            description = s.text(try s.take(until: "</span>"))
        }
        try s.require("<span>Opened ")
        let opened = s.text(try s.take(until: "</span>"))
        try s.require("<ul class=\"sub-founders\">")
        guard let end = s.find("</ul>", from: s.pos) else { throw .missing("</ul>", offset: s.pos) }
        var founders: [CommunityInfo.Founder] = []
        while let item = s.find("<li>", from: s.pos, to: end) {
            let close = s.find("</li>", from: item, to: end) ?? end
            let creator = s.find("<small>[creator]</small>", from: item, to: close) != nil
            if let link = s.find("<a class=\"author\" href=\"/u/", from: item, to: close) {
                s.pos = link + 27
                let name = s.text(try s.take(until: "\""))
                founders.append(.init(name: name, avatar: try avatar(), isCreator: creator))
            } else if s.find("[deleted]", from: item, to: close) != nil {
                founders.append(.init(name: "[deleted]", avatar: nil, isCreator: creator))
            }
            s.pos = close
        }
        s.pos = end
        return CommunityInfo(name: name, description: description, opened: opened, founders: founders)
    }

    private mutating func feedItems() throws(ParseError) -> FeedPage {
        var page = FeedPage(items: [])
        page.items.reserveCapacity(64)
        var depth = 0, storyID: Int?
        while let start = s.find("<article class=\"", from: s.pos) {
            guard let end = s.find("</article>", from: start) else { throw .missing("</article>", offset: start) }
            if s.has("story", at: start + 16) {
                page.items.append(.story(try story(start, end)))
                s.pos = end + 10
            } else if s.has("comment\"", at: start + 16) {
                // The inbox nests replies under the comment they answer.
                let next = s.find("<article class=\"", from: start + 16), stop = min(next ?? end, end)
                var comment = try comment(start, stop, depth: depth)
                if depth == 0 { storyID = comment.source?.storyID }
                comment.storyID = storyID
                let after = s.pos
                if let link = s.find("<a class=\"more-replies\" href=\"", from: after, to: next) {
                    s.pos = link
                    try s.require("\">")
                    comment.more = s.text(try s.take(until: "</a>"))
                }
                page.items.append(.comment(comment))
                depth = next.map { nextDepth(after: after, $0, depth) } ?? 0
                s.pos = next ?? max(end + 10, s.pos)
            } else {
                s.pos = end + 10
            }
        }
        while s.skip("class=\"subscription-row\">") {
            guard let end = s.find("</form>", from: s.pos) else { throw .missing("</form>", offset: s.pos) }
            var row = s.slice(s.pos, end)
            try row.require("name=\"id\" value=\"")
            let id = try row.integer()
            var subscription = Subscription(id: id, title: "Unavailable story #\(id)")
            if row.skip("<a href=\"/item/") {
                let target = try row.integer()
                try row.require(">")
                let title = s.text(try row.take(until: "</a>"))
                subscription.target = target
                subscription.title = target == id ? title : "Story #\(id) was merged. Open the new discussion"
            }
            page.items.append(.subscription(subscription))
            s.pos = end
        }
        if page.items.isEmpty, s.find("class=\"empty", from: s.pos) == nil { throw .missing("feed items", offset: s.pos) }
        let feedback: StaticString = "<div class=\"empty search-feedback\" role=\"status\">"
        if page.items.isEmpty, let start = s.find(feedback, from: s.pos) {
            var p = s
            p.pos = start
            try p.require(feedback)
            page.message = p.text(try p.take(until: "</div>"))
        }
        (page.previous, page.next) = try pager()
        return page
    }

    mutating func thread() throws(ParseError) -> ThreadPage {
        let header = try threadHeader()
        var page = ThreadPage(header: header, comments: [])
        page.comments.reserveCapacity(min(max(header.commentCount, 0), 1024))
        var depth = 0
        var pending: Int?, from = s.pos
        while true {
            let edge = nextEdge(from: from)
            guard let end = edge.comment ?? edge.close else { throw .missing("</section>", offset: from) }
            if let pending { page.comments.append(try comment(pending, end, depth: depth)) }
            guard let next = edge.comment else { return page }
            if pending != nil { depth = nextDepth(after: s.pos, next, depth) }
            pending = next
            from = next + Self.commentStart.utf8CodeUnitCount
        }
    }

    static let commentStart: StaticString = "<article class=\"comment\""

    func nextEdge(from: Int) -> (comment: Int?, close: Int?) {
        let comment = s.find(Self.commentStart, from: from)
        if let close = s.find("</section>", from: from, to: comment) { return (nil, close) }
        return (comment, nil)
    }

    func nextDepth(after from: Int, _ next: Int, _ depth: Int) -> Int {
        if s.find("<div class=\"branch\">", from: from, to: next) != nil { return depth + 1 }
        var closed = 0, i = from
        while let j = s.find("</article>", from: i, to: next) { closed += 1; i = j + 10 }
        return max(0, depth + 1 - closed)
    }

    mutating func threadHeader() throws(ParseError) -> ThreadHeader {
        let info = try communityInfo()
        guard let lead = s.find("<section class=\"lead\">", from: s.pos) else { throw .missing("lead", offset: s.pos) }
        let duplicate = try duplicate(before: lead)
        s.pos = lead
        guard let end = s.find("</section>", from: s.pos) else { throw .missing("</section>", offset: s.pos) }
        var header = ThreadHeader(id: 0, story: nil, markdown: "", commentCount: 0, isClosed: false, info: info)
        if let start = s.find("<article class=\"story", from: s.pos, to: end) {
            guard let close = s.find("</article>", from: start, to: end) else { throw .missing("</article>", offset: start) }
            header.story = try story(start, close)
            s.pos = close
        } else if s.find("removed-story", from: s.pos, to: end) == nil {
            throw .missing("story", offset: s.pos)
        }
        if let body = s.find("<div class=\"body\">", from: s.pos, to: end) {
            guard let close = s.find("</div>", from: body, to: end) else { throw .missing("</div>", offset: body) }
            header.markdown = writer.convert(body + 18..<close)
        }
        s.pos = end
        try s.require("data-thread=\"")
        header.id = try s.integer()
        try s.require("<h2>")
        header.commentCount = try s.integer()
        header.story?.commentCount = header.commentCount
        guard let list = s.find("<section class=\"comments\"", from: s.pos) else { throw .missing("comments", offset: s.pos) }
        header.isClosed = s.find("This discussion is closed.", from: s.pos, to: list) != nil
        if s.find("action=\"/story/subscribe\"", from: s.pos, to: list) != nil {
            header.isSubscribed = s.find("value=\"unsubscribe\"", from: s.pos, to: list) != nil
        }
        header.isLimited = s.find("You can earn more after midnight UTC.", from: s.pos, to: list) != nil
        header.duplicate = duplicate
        s.pos = list
        return header
    }

    mutating func profile() throws(ParseError) -> ProfilePage {
        try s.require("<div class=\"bar profile\">")
        let picture = try avatar()
        try s.require("<h1><span>")
        let name = s.text(try s.take(until: "</span>"))
        guard let h1 = s.find("</h1>", from: s.pos) else { throw .missing("</h1>", offset: s.pos) }
        let author = Author(name: name, isAnonymous: false, isModerator: s.find("mod-badge", from: s.pos, to: h1) != nil, avatar: picture)
        try s.require("<time title=\"")
        guard let joined = s.date(try s.take(until: "\"")) else { throw .missing("joined date", offset: s.pos) }
        try s.require("<span class=\"profile-stats\">")
        try s.require("<strong>")
        let stories = try s.integer()
        try s.require("<strong>")
        let comments = try s.integer()
        try s.require("<strong>")
        let spent = try s.integer()
        var profile = Profile(author: author, joined: joined, storyCount: stories, commentCount: comments, spent: spent,
                              spentIsMinimum: s.pos < s.end && s[s.pos] == UInt8(ascii: "+"), moderates: [])
        guard let end = s.find("aria-label=\"Profile posts\"", from: s.pos) else { throw .missing("Profile posts", offset: s.pos) }
        profile.isOwn = s.find("<a href=\"/account\">Edit profile", from: s.pos, to: end) != nil
        if let bio = s.find("<div class=\"bio\">", from: s.pos, to: end), let close = s.find("</div>", from: bio, to: end) {
            var b = s.slice(bio, close)
            if b.skip("<p dir=\"auto\">") { profile.bio = s.text(try b.take(until: "</p>")) }
            if b.skip("<a href=\"") { profile.website = s.text(try b.take(until: "\"")) }
        }
        if let roles = s.find("<div class=\"profile-roles\">", from: s.pos, to: end), let close = s.find("</div>", from: roles, to: end) {
            var r = s.slice(roles, close)
            while r.skip("<a href=\"/") {
                let path = s.text(try r.take(until: "\""))
                profile.moderates.append(path.hasPrefix("s/") ? String(path.dropFirst(2)) : "")
            }
        }
        s.pos = end
        return ProfilePage(profile: profile, feed: try feedItems())
    }

    mutating func viewer() throws(ParseError) -> Viewer {
        let followed = try subscriptions()
        try s.require("<div class=\"tools\">")
        let tools = s.pos
        guard let login = s.find("<a class=\"login\" href=\"/", from: s.pos) else { throw .missing("login", offset: s.pos) }
        if s.has("<a class=\"login\" href=\"/login", at: login) { return .guest }
        try s.require("data-csrf=\"")
        let csrf = s.text(try s.take(until: "\""))
        var inbox = s.slice(tools, login)
        let unread = inbox.skip("id=\"inbox\"") && inbox.skip("title=\"") ? (try? inbox.integer()) ?? 0 : 0
        s.pos = login
        let picture = try avatar()
        try s.require("<span>")
        let name = s.text(try s.take(until: "</span>"))
        try s.require("data-balance>")
        let balance = try s.integer()
        let held = s.skip("<form hidden id=\"visit\"") && s.skip("data-held=\"") ? try s.integer() : 0
        return .member(Account(name: name, avatar: picture, balance: balance, held: held, csrf: csrf, followed: followed, unread: unread))
    }

    /// The header's Communities menu, which the site renders only for members who follow something.
    private mutating func subscriptions() throws(ParseError) -> [String] {
        guard let menu = s.find("<details class=\"community-menu\">", from: s.pos),
              let group = s.find("<div class=\"subscriptions\"", from: menu), let close = s.find("</div>", from: group) else { return [] }
        let start = s.pos
        defer { s.pos = start }
        var names: [String] = []
        s.pos = group
        while let link = s.find("<a href=\"/s/", from: s.pos, to: close) {
            s.pos = link + 12
            names.append(s.text(try s.take(until: "\"")))
        }
        return names
    }

    // MARK: Account

    mutating func account() throws(ParseError) -> AccountPage {
        guard case .member(let viewer) = try viewer() else { throw .missing("account", offset: s.pos) }
        try s.require("<section class=\"panel account\">")
        try s.require("<div class=\"account-overview\">")
        guard let settings = s.find("<div class=\"account-settings\">", from: s.pos) else { throw .missing("account-settings", offset: s.pos) }
        let overview = s.pos, picture = try avatar()
        var notices: [AccountPage.Link] = [], drawing: AccountPage.Drawing?
        let moderation = s.find("<section class=\"account-moderation\">", from: overview, to: settings)
        let editor = s.find("<form id=\"avatar-editor\"", from: overview, to: settings)
        if let links = s.find("<div class=\"panel-links\">", from: s.pos, to: editor ?? moderation ?? settings) { notices = try self.links(links) }
        if let editor {
            s.pos = editor
            try s.require("data-original-art=\"")
            let art = s.text(try s.take(until: "\""))
            try s.require("name=\"previous\" value=\"")
            let stored = s.text(try s.take(until: "\""))
            guard let original = Artwork(art), stored.isEmpty || Artwork(stored) != nil else { throw .missing("avatar", offset: editor) }
            drawing = .init(stored: stored, original: original)
        }
        let powers = try moderation.map { m throws(ParseError) in try links(m) } ?? []
        s.pos = settings
        var profile: AccountPage.ProfileForm?
        try s.require("id=\"public-profile\"")
        let recent = s.find("<h2>Recent streetcred</h2>", from: s.pos)
        guard let recent else { throw .missing("Recent streetcred", offset: s.pos) }
        if s.find("<form class=\"stack\" id=\"profile-form\"", from: s.pos, to: recent) != nil {
            try s.require("name=\"version\" value=\"")
            let version = s.text(try s.take(until: "\""))
            try s.require("<textarea name=\"bio\"")
            try s.require(">")
            let bio = s.text(try s.take(until: "</textarea>"))
            try s.require("name=\"website\" type=\"url\" value=\"")
            profile = .init(version: version, bio: bio, website: s.text(try s.take(until: "\"")))
        }
        s.pos = recent
        let ledger = try ledger()
        guard let stories = s.find("id=\"story-links\"", from: s.pos) else { throw .missing("story-links", offset: s.pos) }
        let gift = s.find("one-time welcome gift", from: s.pos, to: stories) != nil, founder = s.find("action=\"/send\"", from: s.pos, to: stories) != nil
        var held = 0
        if let note = s.find("<p>Another ", from: s.pos, to: stories) {
            s.pos = note + 11
            held = try s.integer()
        }
        s.pos = stories
        try s.require("account-security")
        let telegram: AccountPage.Telegram = s.find("action=\"/telegram/unlink\"", from: s.pos) != nil ? .linked : s.find("action=\"/telegram/link\"", from: s.pos) != nil ? .available : .unavailable
        return AccountPage(name: viewer.name, avatar: picture, balance: viewer.balance, csrf: viewer.csrf, notices: notices, moderation: powers, drawing: drawing, profile: profile,
                           ledger: ledger, held: held, hasWelcomeGift: gift, isFounder: founder, telegram: telegram)
    }

    mutating func ledgerPage() throws(ParseError) -> LedgerPage {
        guard case .member(let viewer) = try viewer() else { throw .missing("account", offset: s.pos) }
        var held = 0
        if let top = s.find("Available <strong>", from: s.pos), let end = s.find("</p>", from: top), let note = s.find("</strong> · ", from: top, to: end) {
            s.pos = note + "</strong> · ".utf8.count
            held = try s.integer()
        }
        let ledger = try ledger(), pages = try pager()
        return LedgerPage(ledger: ledger, balance: viewer.balance, held: held, previous: pages.previous, next: pages.next)
    }

    /// The links of a `panel-links` row.
    private func links(_ from: Int) throws(ParseError) -> [AccountPage.Link] {
        guard let close = s.find("</div>", from: from) else { throw .missing("</div>", offset: from) }
        var row = s.slice(from, close), links: [AccountPage.Link] = []
        while row.skip("<a href=\"") {
            let path = s.text(try row.take(until: "\""))
            try row.require(">")
            links.append(.init(title: s.text(try row.take(until: "</a>")), path: path))
        }
        return links
    }

    private mutating func ledger() throws(ParseError) -> Ledger {
        try s.require("Earned today <strong>")
        let earned = try s.integer()
        try s.require(" / ")
        let limit = try s.integer(), line = try s.take(until: "</p>")
        var ledger = Ledger(earned: earned, limit: limit, isLimited: s.find("Daily limit reached", from: line.lowerBound, to: line.upperBound) != nil, entries: [])
        guard s.skip("<table class=\"ledger\"") else { return ledger }
        let body = try s.take(until: "</table>")
        var rows = s.slice(body.lowerBound, body.upperBound)
        while rows.skip("<td title=\"") {
            let title = try rows.take(until: "\">"), shown = try rows.take(until: "</td>"), timed = s.date(title)
            guard let time = timed ?? s.date(shown) else { throw .missing("transaction date", offset: title.lowerBound) }
            try rows.require("<td>")
            let activity = try rows.take(until: "</td>")
            var link: AccountPage.Link?, words = activity
            if let anchor = s.find("<a href=\"", from: activity.lowerBound, to: activity.upperBound) {
                words = activity.lowerBound..<anchor
                var a = s.slice(anchor + 9, activity.upperBound)
                let path = s.text(try a.take(until: "\""))
                try a.require(">")
                link = .init(title: s.text(try a.take(until: "</a>")), path: path)
            }
            try rows.require("<td>")
            let change = try rows.take(until: "</td>")
            var amount = s.slice(change.lowerBound, change.upperBound)
            _ = amount.skip("\">")
            if amount.has("+", at: amount.pos) { amount.pos += 1 }
            try rows.require("<td>")
            var reason = Substring(s.text(words))
            while reason.last?.isWhitespace == true { reason.removeLast() }
            ledger.entries.append(.init(time: time, isDayOnly: timed == nil, reason: String(reason), link: link, amount: try amount.integer(), balance: try rows.integer()))
        }
        return ledger
    }

    mutating func keyOffer() throws(ParseError) -> KeyOffer {
        try s.require("<textarea id=\"secret\"")
        try s.require(">")
        let key = s.text(try s.take(until: "</textarea>"))
        try s.require("name=\"confirmation\" value=\"")
        return KeyOffer(key: key, confirmation: s.text(try s.take(until: "\"")))
    }

    mutating func telegramLink() throws(ParseError) -> TelegramLink {
        try s.require("<a href=\"https://t.me/")
        let bot = s.text(try s.take(until: "?start="))
        return TelegramLink(bot: bot, secret: s.text(try s.take(until: "\"")))
    }

    mutating func communities() throws(ParseError) -> CommunitiesPage {
        try s.require("<form class=\"community-search\"")
        var page = CommunitiesPage(communities: [], proposals: [])
        if let list = s.find("<ol class=\"directory\">", from: s.pos) {
            guard let end = s.find("</ol>", from: list) else { throw .missing("</ol>", offset: list) }
            var d = s.slice(list, end)
            while d.skip("<li><a href=\"/s/") {
                let name = s.text(try d.take(until: "\""))
                try d.require("<small>")
                page.communities.append(Community(name: name, postCount: try d.integer()))
            }
            s.pos = end
        }
        page.next = try pager().next
        var rules = s
        if rules.skip("Opening a community takes <strong>") {
            page.votesRequired = try rules.integer()
        }
        while s.skip("<div class=\"proposal\">") {
            try s.require("<a href=\"/s/")
            let name = s.text(try s.take(until: "\""))
            try s.require("<a href=\"/u/")
            let creator = s.text(try s.take(until: "\""))
            try s.require("<small>")
            let votes = try s.integer()
            s.pos += 1
            let required = try s.integer()
            try s.require("<span title=\"")
            guard let expires = s.date(try s.take(until: "\"")) else { throw .missing("expiry", offset: s.pos) }
            page.proposals.append(Proposal(name: name, creator: creator, votes: votes, votesRequired: required, expires: expires))
        }
        return page
    }

    private func pager() throws(ParseError) -> (previous: String?, next: String?) {
        guard let i = s.find("<div class=\"pager\">", from: s.pos), let end = s.find("</div>", from: i) else { return (nil, nil) }
        var p = s.slice(i, end), previous: String?, next: String?
        while p.skip("<a href=\"") {
            let path = s.text(try p.take(until: "\">"))
            if s.has("More", at: p.pos) { next = path } else { previous = path }
        }
        return (previous, next)
    }

    private mutating func story(_ start: Int, _ end: Int) throws(ParseError) -> Story {
        var a = s.slice(start, end)
        try a.require("id=\"i")
        let id = try a.integer()
        let ballot = try self.ballot(&a)
        let score = try a.integer()
        guard let headline = a.find("<a class=\"headline\"", from: a.pos) else { throw .missing("headline", offset: a.pos) }
        let pinned = a.find("class=\"pin-badge\"", from: a.pos, to: headline) != nil
        a.pos = headline
        try a.require("href=\"")
        let target = try a.take(until: "\"")
        try a.require(">")
        let title = s.text(try a.take(until: "</a>"))
        guard let meta = a.find("<div class=\"meta\">", from: a.pos) else { throw .missing("meta", offset: a.pos) }
        var url: String?, domain: String?
        if s[target.lowerBound] != UInt8(ascii: "/") {
            url = s.text(target)
        } else {
            // Members can choose to have headlines open the discussion.
            var links = s.slice(a.pos, meta)
            if links.skip("<a class=\"domain\" href=\"") || links.skip("<a class=\"story-source\" href=\"") { url = s.text(try links.take(until: "\"")) }
        }
        if let d = a.find("class=\"domain\"", from: a.pos, to: meta), let open = a.index(of: 0x3e, from: d), let close = a.find("<", from: open, to: meta) {
            domain = s.text(open + 1..<close)
        } else if let host = url?.split(whereSeparator: { "/?#".contains($0) }).dropFirst().first?.split(separator: "@").last {
            // Threads give the whole address instead.
            let host = host.prefix { $0 != (host.hasPrefix("[") ? "]" : ":") } + (host.hasPrefix("[") ? "]" : "")
            domain = host.hasPrefix("www.") ? String(host.dropFirst(4)) : String(host)
        }
        a.pos = meta + 18
        guard let by = try author(&a) else { throw .missing("author", offset: a.pos) }
        try a.require("title=\"")
        guard let time = s.date(try a.take(until: "\"")) else { throw .missing("date", offset: a.pos) }
        var story = Story(id: id, title: title, url: url, domain: domain, score: score, author: by, time: time, commentCount: 0, isPinned: pinned, isEdited: false, ballot: ballot)
        let links = a.find("<div class=\"save-share\">", from: a.pos) ?? a.end
        if let tag = a.find("<a class=\"tag\" href=\"/s/", from: a.pos, to: links), let q = a.index(of: 0x22, from: tag + 24) {
            story.community = s.text(tag + 24..<q)
        }
        story.isEdited = a.find("<span>edited</span>", from: a.pos, to: links) != nil
        if let d = a.find("<a class=\"discussion\"", from: a.pos, to: links) {
            a.pos = d
            try a.require("aria-label=\"")
            story.commentCount = try a.integer()
        }
        story.canEdit = s.find("href=\"/edit?id=", from: meta, to: links) != nil
        story.canDelete = s.find("href=\"/delete?id=", from: meta, to: links) != nil
        story.canAnonymize = s.find("href=\"/anonymize?id=", from: meta, to: links) != nil
        story.report = report(from: meta, to: links)
        story.isSaved = s.find("class=\"bookmark marked\"", from: links, to: end) != nil
        return story
    }

    mutating func comment(_ start: Int, _ end: Int, depth: Int) throws(ParseError) -> Comment {
        var a = s.slice(start, end)
        try a.require("id=\"c")
        let id = try a.integer()
        guard let row = a.find("<div class=\"comment-row\">", from: a.pos) else { throw .missing("comment-row", offset: a.pos) }
        var source: Comment.Source?, replyTo: Int?
        if let link = a.find("<a class=\"source\" href=\"", from: a.pos, to: row) {
            a.pos = link + 24
            let href = try a.take(until: "\"")
            var h = s.slice(href.lowerBound, href.upperBound)
            let story = h.skip("/item/") ? try? h.integer() : nil
            if h.skip("#c") { replyTo = try? h.integer() }
            try a.require(">")
            source = .init(storyID: story, title: s.text(try a.take(until: "</a>")))
        }
        a.pos = row
        let ballot = try self.ballot(&a)
        let score = try a.integer()
        try a.require("<div class=\"meta\">")
        let by = try author(&a)
        guard let links = a.find("<span class=\"comment-links\">", from: a.pos) else { throw .missing("comment-links", offset: a.pos) }
        let original = a.find("<span class=\"tag\">OP<", from: a.pos, to: links) != nil
        a.pos = links
        try a.require("title=\"")
        let time = s.date(try a.take(until: "\""))
        guard let body = a.find("<div class=\"body", from: a.pos) else { throw .missing("body", offset: a.pos) }
        let edited = a.find("<span>edited</span>", from: a.pos, to: body) != nil
        let canEdit = a.find("href=\"/edit?id=", from: a.pos, to: body) != nil, canDelete = a.find("href=\"/delete?id=", from: a.pos, to: body) != nil
        let canAnonymize = a.find("href=\"/anonymize?id=", from: a.pos, to: body) != nil
        a.pos = body
        let unread = a.index(of: 0x3e, from: body).map { a.find("data-unread", from: body, to: $0) != nil } ?? false
        try a.require(">")
        let text = try a.take(until: "</div>")
        s.pos = a.pos
        ancestors.removeSubrange(min(depth, ancestors.count)...)
        let parent = ancestors.last ?? replyTo
        ancestors.append(id)
        var comment = Comment(id: id, parentID: parent, depth: depth, status: .live, author: by, isOriginalPoster: original, isEdited: edited,
                              score: score, time: time, markdown: "", reactions: [], source: source, ballot: ballot)
        guard by != nil else {
            if s.find("was deleted", from: text.lowerBound, to: text.upperBound) != nil { comment.status = .deleted }
            else if s.find("by a moderator", from: text.lowerBound, to: text.upperBound) != nil { comment.status = .moderated }
            else { comment.status = .unavailable }
            return comment
        }
        comment.markdown = writer.convert(text)
        (comment.reactions, comment.mine, comment.canReact) = try reactions(&a)
        (comment.canEdit, comment.canDelete, comment.canAnonymize, comment.isUnread) = (canEdit, canDelete, canAnonymize, unread)
        comment.report = report(from: a.pos, to: a.end)
        comment.isOwn = s.find("data-own", from: start, to: row) != nil
        comment.isSaved = a.find("class=\"bookmark marked\"", from: a.pos) != nil
        comment.canReply = a.find("<details class=\"composer\"", from: a.pos) != nil
        if a.skip("name=\"root\" value=\"") { comment.root = try a.integer() }
        return comment
    }

    /// Reads a `.score` up to its `<b>`, leaving the scanner on the number.
    func ballot(_ a: inout Scanner) throws(ParseError) -> Ballot {
        guard let b = a.find("<b>", from: a.pos) else { throw .missing("<b>", offset: a.pos) }
        guard let start = a.find("<div class=\"score", from: a.pos, to: b) else {
            a.pos = b + 3
            return Ballot()
        }
        a.pos = start + 18
        let mark = a.has("up\"", at: a.pos) ? Ballot.Mark.up : a.has("down\"", at: a.pos) ? .down : nil
        try a.require("<b>")
        let range = start..<a.pos
        func has(_ needle: StaticString) -> Int? { s.find(needle, from: range.lowerBound, to: range.upperBound) }
        func number(after needle: StaticString) -> Int {
            guard let i = has(needle) else { return 0 }
            var n = s.slice(i + needle.utf8CodeUnitCount, range.upperBound)
            return (try? n.integer()) ?? 0
        }
        if has("value=\"undo\"") != nil { return Ballot(mark: mark, state: .undo, cost: number(after: "refund of ")) }
        if has("value=\"up\"") != nil { return Ballot(mark: mark, state: .open, cost: number(after: "data-cost=\"")) }
        if has("href=\"/login") != nil { return Ballot(mark: mark, state: .guest) }
        if has("<span") == nil, has("disabled") != nil { return Ballot(mark: mark, state: .disabled) }
        return Ballot(mark: mark, state: .locked)
    }

    /// Reads a `.reactions` block, if the scanner is on one.
    func reactions(_ a: inout Scanner) throws(ParseError) -> ([Reaction], ReactionKind?, Bool) {
        guard a.skip("<div class=\"reactions\">"), let stop = a.find("<div class=\"actions\">", from: a.pos) else { return ([], nil, false) }
        var list: [Reaction] = [], mine: ReactionKind?
        let picker = a.find("<details class=\"reaction-picker\"", from: a.pos, to: stop)
        if s.has("<span class=\"reaction-counts\"", at: a.pos) {
            var r = s.slice(a.pos, a.find("<form", from: a.pos, to: stop) ?? stop)
            while let i = r.find("reactions.svg", from: r.pos) {
                let isMine = s.find("class=\"mine\"", from: r.pos, to: i) != nil
                r.pos = i + 13
                try r.require("#")
                let name = s.text(try r.take(until: "\""))
                try r.require("</svg>")
                let count = try r.integer()
                guard let kind = ReactionKind(rawValue: name) else { continue }
                list.append(Reaction(kind: kind, count: count))
                if isMine { mine = kind }
            }
        }
        a.pos = stop
        return (list, mine, picker != nil)
    }

    private func report(from: Int, to: Int) -> Report? {
        if let i = s.find("value=\"report\" data-version=\"", from: from, to: to) {
            var a = s.slice(i + 29, to)
            return (try? a.integer()).map { .open(version: $0) }
        }
        return s.find("class=\"report-status\"", from: from, to: to) == nil ? nil : .sent
    }

    mutating func vote() throws(ParseError) -> VoteResult {
        try s.require("data-result=\"")
        let result = s.text(try s.take(until: "\""))
        try s.require("data-balance=\"")
        let balance = try s.integer()
        try s.require("data-paid=\"")
        let paid = try s.integer()
        let ballot = try self.ballot(&s)
        var vote = VoteResult(result: result, balance: balance, paid: paid, score: try s.integer(), ballot: ballot)
        if let block = s.find("<div class=\"reactions\">", from: s.pos) {
            s.pos = block
            let (list, mine, canReact) = try reactions(&s)
            vote.reactions = list
            vote.mine = mine
            vote.canReact = canReact
        }
        vote.isSaved = s.find("class=\"bookmark", from: 0).map { s.has(" marked", at: $0 + 15) }
        vote.report = report(from: s.pos, to: s.end)
        return vote
    }

    private func duplicate(before lead: Int) throws(ParseError) -> Duplicate? {
        guard let start = s.find("<aside class=\"notice duplicate\">", from: s.pos, to: lead) else { return nil }
        var a = s.slice(start, s.find("</aside>", from: start, to: lead) ?? lead)
        var found = Duplicate(suggestsUpvote: a.find("Consider upvoting", from: start) != nil, title: "", url: "", text: "", isAnonymous: false, price: 0, confirmation: nil, reviewed: "")
        guard a.skip("name=\"reviewed\" value=\"") else {
            if a.skip("<textarea"), a.skip(">") { found.text = s.text(try a.take(until: "</textarea>")) }
            return found
        }
        found.reviewed = s.text(try a.take(until: "\""))
        try a.require("name=\"separate\" value=\"")
        found.confirmation = s.text(try a.take(until: "\""))
        try a.require("name=\"title\" value=\"")
        found.title = s.text(try a.take(until: "\""))
        try a.require("type=\"url\" value=\"")
        found.url = s.text(try a.take(until: "\""))
        try a.require("<textarea")
        try a.require(">")
        found.text = s.text(try a.take(until: "</textarea>"))
        try a.require("data-separate-price=\"")
        found.price = try a.integer()
        found.isAnonymous = a.find("value=\"anonymous\"", from: a.pos) != nil
        return found
    }

    mutating func version() throws(ParseError) -> Int {
        try s.require("<main id=\"main\">")
        try s.require("name=\"version\" value=\"")
        return try s.integer()
    }

    mutating func editForm() throws(ParseError) -> EditForm {
        try s.require("<main id=\"main\">")
        let isStory = s.find("class=\"stack story-form\"", from: s.pos) != nil
        var form = EditForm(id: 0, version: 0, isStory: isStory, title: "", url: nil, text: "", paid: 0, isPinned: s.find("This story will stay pinned", from: s.pos) != nil)
        if isStory {
            try s.require("name=\"title\"")
            try s.require("value=\"")
            form.title = s.text(try s.take(until: "\""))
        }
        try s.require("name=\"id\" value=\"")
        form.id = try s.integer()
        try s.require("name=\"version\" value=\"")
        form.version = try s.integer()
        if isStory {
            try s.require("name=\"url\"")
            try s.require("value=\"")
            form.url = s.text(try s.take(until: "\""))
            if form.url?.isEmpty == true { form.url = nil }
        }
        try s.require("<textarea")
        try s.require(">")
        form.text = s.text(try s.take(until: "</textarea>"))
        if form.text.hasPrefix("\n") { form.text.removeFirst() }
        if isStory {
            try s.require("data-paid=\"")
            form.paid = try s.integer()
        }
        return form
    }

    private mutating func author(_ a: inout Scanner) throws(ParseError) -> Author? {
        while a.pos < a.end, s[a.pos] <= 0x20 { a.pos += 1 }
        var known: String?
        if a.has("<a class=\"author\" href=\"/u/", at: a.pos) {
            a.pos += 27
            known = s.text(try a.take(until: "\""))
        } else if a.has("<span class=\"author deleted\">", at: a.pos) {
            return nil
        } else if !a.has("<span class=\"author\">", at: a.pos) {
            throw .missing("author", offset: a.pos)
        }
        let picture: Avatar?
        if let known, let hit = avatars[known] {
            picture = hit
            try a.require("</svg>")
        } else {
            picture = try avatar(&a)
            if let known { avatars[known] = .some(picture) }
        }
        try a.require("<span>")
        let byline = s.text(try a.take(until: "</span>"))
        let badge = known != nil && s.has("<span class=\"mod-badge\"", at: a.pos)
        if known != nil { try a.require("</a>") }
        return Author(name: known ?? byline, isAnonymous: known == nil, isModerator: badge, avatar: picture)
    }

    mutating func chatTerms() throws(ParseError) -> ChatTerms {
        var terms = ChatTerms()
        try s.require("<section id=\"chat\"")
        guard let end = s.find(">", from: s.pos) else { throw .missing("chat", offset: s.pos) }
        terms.moderates = s.find("data-moderator", from: s.pos, to: end) != nil
        if s.skip("data-included-chars=\"") { terms.included = try s.integer() }
        if s.skip("id=\"join-yes\" value=\"") { terms.cost = try s.integer() }
        return terms
    }

    mutating func avatar() throws(ParseError) -> Avatar? { try avatar(&s) }

    private func avatar(_ a: inout Scanner) throws(ParseError) -> Avatar? {
        try a.require("<svg class=\"avatar\"")
        let drawing = try a.take(until: "</svg>")
        var d = s.slice(drawing.lowerBound, drawing.upperBound)
        var pixels = [UInt32](repeating: 0, count: 256)
        var painted = 0
        while d.skip("<path stroke=\"#") {
            var color: UInt32 = 0
            while d.pos < d.end, s[d.pos] != 0x22 {
                let c = s[d.pos]
                color = color << 4 | UInt32(c <= 0x39 ? c &- 0x30 : (c | 0x20) &- 87)
                d.pos += 1
            }
            guard d.skip("d=\"") else { return nil }
            while d.pos < d.end, s[d.pos] == UInt8(ascii: "M") {
                d.pos += 1
                let x = try d.integer(); d.pos += 1
                let y = try d.integer(); d.pos += 1
                let n = try d.integer()
                guard x >= 0, y >= 0, y < 16, n > 0, x + n <= 16 else { return nil }
                for i in y * 16 + x..<y * 16 + x + n { pixels[i] = 0xff00_0000 | color }
                painted += n
            }
        }
        return painted == 256 ? Avatar(pixels: pixels) : nil
    }
}
