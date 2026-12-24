import Foundation

public enum ClientError: Error, Hashable, Sendable {
    case status(Int)
    case badPath(String)
    /// The site turned the request down with this notice.
    case refused(String)
    /// Another post has to wait this many seconds.
    case wait(Int)
}

public struct MZClient: Sendable {
    public static let site = URL(string: "https://macchinazero.com")!
    public static let sessionCookie = "__Host-mz-session"
    private let session: URLSession
    private let base: URL

    public init(base: URL = MZClient.site, configuration: URLSessionConfiguration = .ephemeral, cookies: HTTPCookieStorage? = .shared) {
        let configuration = configuration.copy() as! URLSessionConfiguration
        configuration.httpCookieStorage = cookies
        configuration.httpShouldSetCookies = cookies != nil
        configuration.httpCookieAcceptPolicy = cookies == nil ? .never : .onlyFromMainDocumentDomain
        self.base = base
        session = URLSession(configuration: configuration)
    }

    public func feed(_ path: String = "/", html: @Sendable (Data) -> Void = { _ in }) async throws -> FeedPage {
        // The site explains a search it can't run on a 400 page.
        let data = try await load(path, or: path.hasPrefix("/search?") ? 400 : nil)
        html(data)
        return try MZParser.feed(data)
    }

    public func profile(_ path: String) async throws -> ProfilePage { try MZParser.profile(try await load(path)) }
    public func communities(_ path: String = "/communities") async throws -> CommunitiesPage { try MZParser.communities(try await load(path)) }

    public enum ThreadUpdate: Sendable {
        case header(ThreadHeader)
        case comments([Comment])
        case viewer(Viewer)
    }

    /// Runs in the caller's task: cancelling it, or throwing from `update`, stops the download.
    public func thread(_ id: Int, newest: Bool = false, isolation: isolated (any Actor)? = #isolation, update: (ThreadUpdate) throws -> Void) async throws {
        var parser = ThreadStream(), announced = false
        for try await chunk in chunks(try request("/item/\(id)" + (newest ? "?show=new" : ""))) {
            let comments = try parser.feed(chunk)
            if !announced, let header = parser.header {
                announced = true
                try update(.header(header))
            }
            if !comments.isEmpty { try update(.comments(comments)) }
        }
        try Task.checkCancellation()
        try parser.finish()
        if let viewer = try? parser.viewer() { try update(.viewer(viewer)) }
    }

    private func request(_ path: String) throws -> URLRequest {
        guard path.hasPrefix("/"), !path.hasPrefix("//"), let url = URL(string: path, relativeTo: base) else { throw ClientError.badPath(path) }
        var request = URLRequest(url: url)
        request.setValue("n3d1117/macchina-zero-app", forHTTPHeaderField: "User-Agent")
        return request
    }

    /// The path of a search for a title word, `site:domain` or `author:name`.
    public static func search(_ query: String) -> String {
        "/search?q=" + (query.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "a"..."z").union(CharacterSet(charactersIn: "A"..."Z")).union(CharacterSet(charactersIn: "0123456789-_.~"))) ?? "")
    }

    public func load(_ path: String, or other: Int? = nil) async throws -> Data {
        let (data, response) = try await session.data(for: try request(path))
        if let status = (response as? HTTPURLResponse)?.statusCode, status != 200, status != other { throw ClientError.status(status) }
        return data
    }

    private func post(_ path: String, _ form: KeyValuePairs<String, String>, session token: String? = nil) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await send(path, form.map { ($0.key, $0.value) }, session: token)
        guard 200..<300 ~= response.statusCode else { throw ClientError.status(response.statusCode) }
        return (data, response)
    }

    private func send(_ path: String, _ form: [(String, String)], headers: [String: String] = [:], session token: String? = nil, timeout: TimeInterval? = nil, delegate: (any URLSessionTaskDelegate)? = nil) async throws -> (Data, HTTPURLResponse) {
        var request = try request(path), body = URLComponents()
        if let timeout { request.timeoutInterval = timeout }
        body.queryItems = form.map { URLQueryItem(name: $0.0, value: $0.1) }
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        request.httpMethod = "POST"
        request.httpBody = Data((body.percentEncodedQuery ?? "").replacing("+", with: "%2B").utf8)
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue(base.absoluteString, forHTTPHeaderField: "Origin")
        if let token { request.setValue("\(Self.sessionCookie)=\(token)", forHTTPHeaderField: "Cookie") }
        let (data, response) = try await session.data(for: request, delegate: delegate)
        guard let response = response as? HTTPURLResponse else { throw ClientError.status(0) }
        return (data, response)
    }

    /// Votes, undoes or toggles a reaction like the site's inline forms. Nil when there was no vote to undo.
    public func vote(_ id: Int, _ action: VoteAction, csrf: String) async throws -> VoteResult? {
        var form = [("csrf", csrf), ("id", String(id)), ("next", "/item/\(id)")]
        switch action {
        case .up: form.append(("action", "up"))
        case .down(let cost): form += [("action", "down"), ("cost", String(cost))]
        case .undo: form.append(("action", "undo"))
        case .react(let kind): form.append(("action", kind.rawValue))
        case .save: form.append(("action", "save"))
        case .report(let reason, let version): form += [("action", "report"), ("confirm", "report"), ("cost", "1"), ("reason", reason.rawValue), ("version", String(version))]
        }
        let (data, response) = try await send("/vote", form, headers: ["X-Fragment": "vote"])
        switch response.statusCode {
        case 204: return nil
        case 200: return try MZParser.vote(data)
        default:
            if let notice = MZParser.notice(data) { throw ClientError.refused(notice) }
            throw ClientError.status(response.statusCode)
        }
    }

    /// Follows or leaves a community like the banner's form. Answers with the community page the site redirects to.
    public func subscribe(_ sub: String, _ follow: Bool, csrf: String) async throws -> Data {
        let (data, response) = try await send("/subscribe", [("csrf", csrf), ("sub", sub), ("action", follow ? "subscribe" : "unsubscribe")])
        guard response.statusCode == 200 else {
            if let notice = MZParser.notice(data) { throw ClientError.refused(notice) }
            throw ClientError.status(response.statusCode)
        }
        return data
    }

    // MARK: Posting

    /// Posts a comment and returns its id.
    public func comment(_ text: String, root: Int, parent: Int, anonymous: Bool, csrf: String) async throws -> Int {
        let form = [("csrf", csrf), ("root", String(root)), ("parent", String(parent)), ("text", text), ("comment_policy", "1"), ("byline", anonymous ? "anonymous" : "named")]
        let (location, _) = try await publish("/comment", form, "comment")
        guard let anchor = location.range(of: "#c"), let id = Int(location[anchor.upperBound...]) else { throw ParseError.missing("comment id", offset: 0) }
        return id
    }

    public func editForm(_ id: Int) async throws -> EditForm {
        let (data, response) = try await session.data(for: try request("/edit?id=\(id)"))
        try Self.check(data, response)
        return try MZParser.editForm(data)
    }

    /// The version a deletion must name, from the site's confirmation page.
    public func deleteVersion(_ id: Int) async throws -> Int { try await version("/delete", id) }
    /// The same for removing the author's name.
    public func anonymizeVersion(_ id: Int) async throws -> Int { try await version("/anonymize", id) }

    private func version(_ path: String, _ id: Int) async throws -> Int {
        let (data, response) = try await session.data(for: try request("\(path)?id=\(id)"))
        try Self.check(data, response)
        return try MZParser.version(data)
    }

    /// Saves a comment and returns its new version.
    public func edit(_ id: Int, version: Int, text: String, csrf: String) async throws -> Int {
        let landing = try await write("/edit", [("csrf", csrf), ("id", String(id)), ("version", String(version)), ("text", text)])
        let saved = URLComponents(url: landing, resolvingAgainstBaseURL: true)?.queryItems?.first { $0.name == "saved" }?.value
        return saved.flatMap { Int($0) } ?? version + 1
    }

    public func editStory(_ id: Int, version: Int, title: String, text: String, price: Int, csrf: String) async throws {
        _ = try await story("/edit", [("csrf", csrf), ("id", String(id)), ("version", String(version)), ("title", title), ("text", text), ("price", String(price))])
    }

    public func delete(_ id: Int, version: Int, csrf: String) async throws {
        _ = try await write("/delete", [("csrf", csrf), ("id", String(id)), ("version", String(version)), ("confirm", "yes")])
    }

    public func anonymize(_ id: Int, version: Int, csrf: String) async throws {
        _ = try await write("/anonymize", [("csrf", csrf), ("id", String(id)), ("version", String(version)), ("confirm", "anonymize")])
    }

    public struct Submission: Sendable, Hashable {
        public var community: String
        public var title: String
        public var url: String
        public var text: String
        public init(community: String, title: String, url: String, text: String) {
            (self.community, self.title, self.url, self.text) = (community, title, url, text)
        }
    }

    public enum Publishing: Sendable, Hashable {
        case post(price: Int, anonymous: Bool)
        /// Only looks for a discussion of the link, for free.
        case find
        /// Publishes next to an existing discussion the member has read.
        case separate(price: Int, anonymous: Bool, confirmation: String, reviewed: String)
    }

    public enum Published: Sendable, Hashable { case story(Int), existing(Int) }

    public func submit(_ draft: Submission, _ publishing: Publishing, csrf: String) async throws -> Published {
        var form = [("csrf", csrf), ("title", draft.title), ("url", draft.url), ("text", draft.text)]
        switch publishing {
        case .post(let price, let anonymous): form += [("price", String(price)), ("byline", anonymous ? "anonymous" : "named")]
        case .find: form.append(("lookup", "find"))
        case .separate(let price, let anonymous, let confirmation, let reviewed):
            form += [("price", String(price)), ("byline", anonymous ? "anonymous" : "named"), ("separate", confirmation), ("reviewed", reviewed), ("confirm", "separate")]
        }
        let (id, status) = try await story(draft.community.isEmpty ? "/submit" : "/submit?sub=" + draft.community, form)
        return status == 200 ? .existing(id) : .story(id)
    }

    private func story(_ path: String, _ form: [(String, String)]) async throws -> (id: Int, status: Int) {
        let (location, status) = try await publish(path, form, "story"), parts = location.split(separator: "/")
        guard parts.count > 1, parts[0] == "item", let id = Int(parts[1].prefix { $0 != "#" && $0 != "?" }) else { throw ParseError.missing("Location", offset: 0) }
        return (id, status)
    }

    /// The site's script gets a status and a Location instead of a redirect, and errors in plain text.
    private func publish(_ path: String, _ form: [(String, String)], _ fragment: String) async throws -> (location: String, status: Int) {
        let (data, response) = try await send(path, form, headers: ["X-Fragment": fragment])
        guard 200..<300 ~= response.statusCode else {
            if response.statusCode == 429, let seconds = response.value(forHTTPHeaderField: "Retry-After").flatMap({ Int($0) }), seconds > 0 { throw ClientError.wait(seconds) }
            if 400..<500 ~= response.statusCode, response.mimeType == "text/plain" { throw ClientError.refused(String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) }
            try Self.check(data, response)
            throw ClientError.status(response.statusCode)
        }
        guard let location = response.value(forHTTPHeaderField: "Location") else { throw ParseError.missing("Location", offset: 0) }
        return (location, response.statusCode)
    }

    /// Acknowledges replies and returns how many are left. With no ids it only asks.
    public func markRead(_ ids: [Int], csrf: String) async throws -> Int {
        let (data, response) = try await send("/replies/read", [("csrf", csrf)] + ids.prefix(100).map { ("id", String($0)) })
        guard response.statusCode == 200, let count = Int(String(decoding: data, as: UTF8.self)), count >= 0 else { throw ClientError.status(response.statusCode) }
        return count
    }

    public func subscribe(story id: Int, _ follow: Bool, csrf: String) async throws {
        _ = try await write("/story/subscribe", [("csrf", csrf), ("id", String(id)), ("action", follow ? "subscribe" : "unsubscribe"), ("next", "/item/\(id)")])
    }

    public func accept(_ rules: RulesUpdate) async throws {
        _ = try await write("/account/comments", [("csrf", rules.csrf), ("next", "/"), ("accept", rules.version)])
    }

    // MARK: Chat

    public func chat(_ action: ChatAction, cursor: String, revision: String, csrf: String) async throws -> ChatPage {
        try JSONDecoder().decode(ChatPage.self, from: await sync([("csrf", csrf), ("revision", revision), ("cursor", cursor)] + action.form))
    }

    public func chatProfile(_ name: String, csrf: String) async throws -> ChatProfile {
        try JSONDecoder().decode(ChatProfile.self, from: await sync([("csrf", csrf), ("op", "profile"), ("target", name)]))
    }

    private func sync(_ form: [(String, String)]) async throws -> Data {
        let (data, response) = try await send("/chat/sync", form, timeout: 10)
        guard response.statusCode == 200 else {
            let notice = data.count < 1000 ? String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) : ""
            throw ChatError(status: response.statusCode, notice: notice.isEmpty || notice.count >= 240 ? "Chat unavailable. Reload to reconnect." : notice,
                            wait: response.value(forHTTPHeaderField: "Retry-After").flatMap { Int($0) })
        }
        return data
    }

    /// Whether anyone is talking on Home, which the site's header asks along with the mines.
    public func isChatActive() async throws -> Bool {
        let (_, response) = try await session.data(for: try request("/miniere/queues"))
        return (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "X-Chat-Active") == "1"
    }

    public func chatTerms() async throws -> ChatTerms { try MZParser.chatTerms(try await load("/chat")) }

    // MARK: Account

    public func account() async throws -> AccountPage { try MZParser.account(try await load("/account")) }
    public func ledger(_ path: String) async throws -> LedgerPage { try MZParser.ledger(try await load(path)) }

    /// Replaces the avatar the member saw when the drawing started.
    public func saveAvatar(_ art: Artwork, replacing stored: String, csrf: String) async throws {
        _ = try await answer("/account/avatar", [("csrf", csrf), ("action", "save"), ("previous", stored), ("art", art.code)], status: 204)
    }

    public func saveProfile(bio: String, website: String, version: String, csrf: String) async throws {
        _ = try await write("/account/profile", [("csrf", csrf), ("version", version), ("action", "save"), ("bio", bio), ("website", website)])
    }

    /// The member's data as JSON.
    public func export(key: String, csrf: String) async throws -> Data { try await answer("/account/export", [("csrf", csrf), ("key", key)], type: "application/json") }

    public func newKey(replacing key: String, csrf: String) async throws -> KeyOffer {
        try MZParser.keyOffer(try await answer("/rotate", [("csrf", csrf), ("key", key)]))
    }

    /// Signs out every other session. The answer carries this one's new cookie.
    public func confirm(_ offer: KeyOffer, csrf: String) async throws {
        _ = try await write("/rotate/confirm", [("csrf", csrf), ("confirmation", offer.confirmation), ("saved", "yes")])
    }

    public func logOutEverywhere(key: String, csrf: String) async throws { _ = try await write("/logout", [("csrf", csrf), ("scope", "all"), ("key", key)]) }

    public func linkTelegram(csrf: String) async throws -> TelegramLink { try MZParser.telegramLink(try await answer("/telegram/link", [("csrf", csrf)])) }
    public func confirmTelegram(code: String, key: String, csrf: String) async throws { _ = try await write("/telegram/confirm", [("csrf", csrf), ("code", code), ("key", key)]) }
    public func unlinkTelegram(key: String, csrf: String) async throws { _ = try await write("/telegram/unlink", [("csrf", csrf), ("key", key)]) }

    /// A form that answers with what it made, or an error page.
    private func answer(_ path: String, _ form: [(String, String)], status: Int = 200, type: String? = nil) async throws -> Data {
        let (data, response) = try await send(path, form, delegate: Landing())
        guard response.statusCode == status, type == nil || response.mimeType == type else {
            if let notice = MZParser.notice(data) { throw ClientError.refused(notice) }
            throw ClientError.status(response.statusCode)
        }
        return data
    }

    private static func check(_ data: Data, _ response: URLResponse) throws {
        guard let status = (response as? HTTPURLResponse)?.statusCode, status != 200 else { return }
        if let notice = MZParser.notice(data) { throw ClientError.refused(notice) }
        throw ClientError.status(status)
    }

    /// A form whose answer is a redirect. Stops there, as the landing page is not needed.
    private func write(_ path: String, _ form: [(String, String)]) async throws -> URL {
        let (data, response) = try await send(path, form, delegate: Landing())
        guard 300..<400 ~= response.statusCode, let location = response.value(forHTTPHeaderField: "Location"), let url = URL(string: location, relativeTo: base) else {
            // The site also answers 200 when a form needs another look.
            if let notice = MZParser.notice(data) { throw ClientError.refused(notice) }
            throw ClientError.status(response.statusCode)
        }
        return url.absoluteURL
    }

    private final class Landing: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? { nil }
    }

    /// Takes the cookie itself, so the app can forget it before the server answers.
    public func logOut(csrf: String, session token: String) async throws { _ = try await post("/logout", ["csrf": csrf], session: token) }

    /// Reports active reading. The server answers with a puzzle once ten minutes have added up.
    public func reading(csrf: String) async throws -> Challenge? {
        let (data, response) = try await post("/reading", ["csrf": csrf])
        return response.statusCode == 200 ? try JSONDecoder().decode(Challenge.self, from: data) : nil
    }

    public func claim(_ challenge: Challenge, proof: String, csrf: String) async throws -> (balance: Int, earned: Int) {
        let (data, response) = try await post("/visit", ["csrf": csrf, "ticket": challenge.ticket, "proof": proof])
        guard let balance = Int(String(decoding: data, as: UTF8.self)) else { throw ParseError.missing("balance", offset: 0) }
        return (balance, response.value(forHTTPHeaderField: "X-Streetcred-Earned").flatMap { Int($0) } ?? 0)
    }

    private func chunks(_ request: URLRequest) -> AsyncThrowingStream<Data, any Error> {
        AsyncThrowingStream { continuation in
            let task = session.dataTask(with: request)
            task.delegate = Receiver(continuation)
            continuation.onTermination = { _ in task.cancel() }
            task.resume()
        }
    }

    private final class Receiver: NSObject, URLSessionDataDelegate {
        private let continuation: AsyncThrowingStream<Data, any Error>.Continuation
        init(_ continuation: AsyncThrowingStream<Data, any Error>.Continuation) { self.continuation = continuation }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse) async -> URLSession.ResponseDisposition {
            if let status = (response as? HTTPURLResponse)?.statusCode, status != 200 {
                continuation.finish(throwing: ClientError.status(status))
                return .cancel
            }
            return .allow
        }
        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) { continuation.yield(data) }
        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) { continuation.finish(throwing: error) }
    }
}
