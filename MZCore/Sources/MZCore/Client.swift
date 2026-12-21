import Foundation

public enum ClientError: Error, Hashable, Sendable {
    case status(Int)
    case badPath(String)
    /// The site turned the request down with this notice.
    case refused(String)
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

    private func send(_ path: String, _ form: [(String, String)], headers: [String: String] = [:], session token: String? = nil) async throws -> (Data, HTTPURLResponse) {
        var request = try request(path), body = URLComponents()
        body.queryItems = form.map { URLQueryItem(name: $0.0, value: $0.1) }
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        request.httpMethod = "POST"
        request.httpBody = Data((body.percentEncodedQuery ?? "").replacing("+", with: "%2B").utf8)
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue(base.absoluteString, forHTTPHeaderField: "Origin")
        if let token { request.setValue("\(Self.sessionCookie)=\(token)", forHTTPHeaderField: "Cookie") }
        let (data, response) = try await session.data(for: request)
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
