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

    @Test func callersConfigurationIsUntouched() {
        let configuration = URLSessionConfiguration.ephemeral
        _ = MZClient(configuration: configuration)
        #expect(configuration.httpShouldSetCookies)
    }
}
