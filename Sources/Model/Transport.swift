import Foundation

/// How a request reaches a provider. The engine and the key check see only this, so tests run
/// against recorded streams with no network.
protocol ModelTransport: Sendable {
    /// Sends the request and calls `onLine` with the HTTP status and each line of the body as
    /// it arrives. Returns the status when the body ends. Cancelling the task stops the transfer.
    @discardableResult
    func send(_ request: URLRequest, onLine: (Int, String) throws -> Void) async throws -> Int
}

/// The real transport. One session is shared by every request, so the connection to a provider
/// stays open between turns and a turn does not pay for a new TLS handshake.
///
/// `URLSession.bytes(for:)` "delivers an asynchronous sequence of bytes" to "process the bytes
/// while the transfer is underway", and `lines` splits them as they come
/// (https://developer.apple.com/documentation/foundation/urlsession/bytes(for:delegate:)).
/// Only `data:` lines are read from it: every provider puts a whole event's JSON on one such
/// line, so the blank lines between events carry nothing the engine needs.
struct URLSessionTransport: ModelTransport {
    static let shared = URLSessionTransport()

    private let session: URLSession

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        // The longest a stream may stay silent, not the length of a whole reply.
        configuration.timeoutIntervalForRequest = 30
        session = URLSession(configuration: configuration)
    }

    func send(_ request: URLRequest, onLine: (Int, String) throws -> Void) async throws -> Int {
        let (bytes, response) = try await session.bytes(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        for try await line in bytes.lines {
            try onLine(status, line)
        }
        return status
    }
}
