import Foundation
import Synchronization
import Testing
@testable import MZCore

private final class EndlessPage: URLProtocol, @unchecked Sendable {
    static let stopped = Mutex(false)
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let html = #"<section class="lead"><p class="removed-story"></p></section><div data-thread="7"><h2>0 comments</h2><section class="comments">"#
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "text/html"])!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data((html + String(repeating: " ", count: 1024)).utf8))
    }
    override func stopLoading() { Self.stopped.withLock { $0 = true } }
}

private final class LogoutPage: URLProtocol, @unchecked Sendable {
    static let headers = Mutex<[String: String]>([:])
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.headers.withLock { $0 = request.allHTTPHeaderFields ?? [:] }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private final class PostPage: URLProtocol, @unchecked Sendable {
    static let answer = Mutex<(status: Int, headers: [String: String], body: String)>((201, [:], ""))
    static let sent = Mutex<(fragment: String?, url: String, body: String)>((nil, "", ""))
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var body = Data(), buffer = [UInt8](repeating: 0, count: 4096)
        if let stream = request.httpBodyStream {
            stream.open()
            while case let n = stream.read(&buffer, maxLength: buffer.count), n > 0 { body.append(contentsOf: buffer[..<n]) }
            stream.close()
        }
        Self.sent.withLock { $0 = (request.value(forHTTPHeaderField: "X-Fragment"), request.url!.absoluteString, String(decoding: body, as: UTF8.self)) }
        let answer = Self.answer.withLock { $0 }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: answer.status, httpVersion: nil, headerFields: answer.headers)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(answer.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@Suite(.serialized, .timeLimit(.minutes(1)))
struct ClientTests {
    private let client: MZClient = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [EndlessPage.self]
        return MZClient(configuration: configuration)
    }()

    private func waitForStop() async throws {
        while !EndlessPage.stopped.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(5)) }
    }

    @Test func throwingFromUpdateStopsTheDownload() async throws {
        EndlessPage.stopped.withLock { $0 = false }
        await #expect(throws: CancellationError.self) { try await client.thread(7) { _ in throw CancellationError() } }
        try await waitForStop()
    }

    @Test func cancellingTheTaskStopsTheDownload() async throws {
        EndlessPage.stopped.withLock { $0 = false }
        let (headers, arrived) = AsyncStream.makeStream(of: Void.self)
        let task = Task { try await client.thread(7) { _ in arrived.yield() } }
        for await _ in headers { break }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        try await waitForStop()
    }

    @Test func logoutSendsTheCapturedSession() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LogoutPage.self]
        try await MZClient(configuration: configuration, cookies: nil).logOut(csrf: "c", session: "s")
        let headers = LogoutPage.headers.withLock { $0 }
        #expect(headers["Cookie"] == "__Host-mz-session=s")
        #expect(headers["Origin"] == "https://macchinazero.com")
    }

    private func posting(_ status: Int, _ headers: [String: String], _ body: String = "") -> MZClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PostPage.self]
        PostPage.answer.withLock { $0 = (status, headers, body) }
        return MZClient(configuration: configuration, cookies: nil)
    }

    private func post(_ status: Int, _ headers: [String: String], _ body: String = "") async throws -> Int {
        try await posting(status, headers, body).comment("ciao", root: 7, parent: 8, anonymous: false, csrf: "c")
    }

    @Test func commentsFollowTheSitesScript() async throws {
        #expect(try await post(201, ["Location": "/item/7/titolo#c12"]) == 12)
        let sent = PostPage.sent.withLock { $0 }
        #expect(sent.fragment == "comment")
        #expect(sent.body.contains("comment_policy=1") && sent.body.contains("byline=named"))
        await #expect(throws: ClientError.wait(29)) { try await post(429, ["Retry-After": "29", "Content-Type": "text/plain"], "Wait.") }
        await #expect(throws: ClientError.refused("Too long.")) { try await post(400, ["Content-Type": "text/plain; charset=utf-8"], "Too long.\n") }
        await #expect(throws: ClientError.status(503)) { try await post(503, [:]) }
    }

    @Test(arguments: [("", "/submit"), ("ai", "/submit?sub=ai")]) func storiesNameTheirCommunityInTheAddress(community: String, path: String) async throws {
        let draft = MZClient.Submission(community: community, title: "Ciao", url: "", text: "")
        #expect(try await posting(201, ["Location": "/item/7/ciao"]).submit(draft, .post(price: 4, anonymous: false), csrf: "c") == .story(7))
        let sent = PostPage.sent.withLock { $0 }
        #expect(sent.url.hasSuffix(path) && !sent.body.contains("sub="))
    }

    @Test func callersConfigurationIsUntouched() {
        let configuration = URLSessionConfiguration.ephemeral
        _ = MZClient(configuration: configuration)
        #expect(configuration.httpShouldSetCookies)
    }

    @Test func chatting() async throws {
        let body = #"{"Now":5,"Active":1,"Cursor":"2-0","First":"1-0","Revision":"r","More":false,"Lines":null,"Avatars":{}}"#
        let page = try await posting(200, [:], body).chat(.send(text: "a+b & c", refs: "ned.0=1-0", nonce: "n"), cursor: "1-0", revision: "", csrf: "c")
        #expect(page.cursor == "2-0" && page.lines.isEmpty && page.news == nil && page.balance == nil)
        var sent = PostPage.sent.withLock { $0 }
        #expect(sent.url.hasSuffix("/chat/sync") && sent.body == "csrf=c&revision=&cursor=1-0&op=send&text=a%2Bb%20%26%20c&refs=ned.0%3D1-0&cost=3&nonce=n")
        await #expect(throws: ChatError(status: 403, notice: "Banned.", wait: 60)) { _ = try await posting(403, ["Retry-After": "60"], "Banned.\n").chat(.react("1-0", nil), cursor: "", revision: "", csrf: "c") }
        sent = PostPage.sent.withLock { $0 }
        #expect(sent.body.hasSuffix("op=react&id=1-0&kind="))
        await #expect(throws: ChatError(status: 502, notice: "Chat unavailable. Reload to reconnect.", wait: nil)) { _ = try await posting(502, [:], String(repeating: "x", count: 300)).chat(.read, cursor: "", revision: "", csrf: "c") }
        #expect(try await posting(200, ["X-Chat-Active": "1"], "[0,0,0]").isChatActive())
        #expect(try await !posting(200, [:], "[0,0,0]").isChatActive())
    }
}
