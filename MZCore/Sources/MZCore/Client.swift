import Foundation

public enum ClientError: Error, Hashable, Sendable {
    case status(Int)
    case badPath(String)
}

public struct MZClient: Sendable {
    public static let site = URL(string: "https://macchinazero.com")!
    private let session: URLSession
    private let base: URL

    public init(base: URL = MZClient.site, configuration: URLSessionConfiguration = .ephemeral) {
        let configuration = configuration.copy() as! URLSessionConfiguration
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        self.base = base
        session = URLSession(configuration: configuration)
    }

    public func feed(_ path: String = "/", html: @Sendable (Data) -> Void = { _ in }) async throws -> FeedPage {
        let data = try await load(path)
        html(data)
        return try MZParser.feed(data)
    }

    public func profile(_ path: String) async throws -> ProfilePage { try MZParser.profile(try await load(path)) }
    public func communities() async throws -> CommunitiesPage { try MZParser.communities(try await load("/communities")) }

    public enum ThreadUpdate: Sendable {
        case header(ThreadHeader)
        case comments([Comment])
    }

    /// Runs in the caller's task: cancelling it, or throwing from `update`, stops the download.
    public func thread(_ id: Int, isolation: isolated (any Actor)? = #isolation, update: (ThreadUpdate) throws -> Void) async throws {
        var parser = ThreadStream(), announced = false
        for try await chunk in chunks(try request("/item/\(id)")) {
            let comments = try parser.feed(chunk)
            if !announced, let header = parser.header {
                announced = true
                try update(.header(header))
            }
            if !comments.isEmpty { try update(.comments(comments)) }
        }
        try Task.checkCancellation()
        try parser.finish()
    }

    private func request(_ path: String) throws -> URLRequest {
        guard path.hasPrefix("/"), !path.hasPrefix("//"), let url = URL(string: path, relativeTo: base) else { throw ClientError.badPath(path) }
        var request = URLRequest(url: url)
        request.setValue("n3d1117/macchina-zero-app", forHTTPHeaderField: "User-Agent")
        return request
    }

    public func load(_ path: String) async throws -> Data {
        let (data, response) = try await session.data(for: try request(path))
        if let status = (response as? HTTPURLResponse)?.statusCode, status != 200 { throw ClientError.status(status) }
        return data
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
