import Foundation

/// One open connection to a live service: JSON text messages both ways.
protocol LiveSocket: Sendable {
    func send(_ text: String) async throws
    /// The next message. `nil` when the service closed the connection cleanly.
    func receive() async throws -> String?
    func ping() async throws
    func close()
}

/// How a live connection is opened. The engine sees only this, so tests replay recorded
/// sessions with no network.
protocol LiveConnector: Sendable {
    func connect(_ request: URLRequest) async throws -> any LiveSocket
}

/// The real connection: a WebSocket from `URLSession`, with no library around it.
/// `URLSessionWebSocketTask` connects when it is resumed and reports a refused handshake as an
/// error from the first `receive()`
/// (https://developer.apple.com/documentation/foundation/urlsessionwebsockettask).
struct URLSessionLiveConnector: LiveConnector {
    static let shared = URLSessionLiveConnector()

    private let session: URLSession

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        session = URLSession(configuration: configuration)
    }

    func connect(_ request: URLRequest) async throws -> any LiveSocket {
        let task = session.webSocketTask(with: request)
        // A frame travels as one message; the default limit of 1 MiB is for receiving only,
        // but a service's answer to a bad request can quote it back.
        task.maximumMessageSize = 16 << 20
        task.resume()
        return Socket(task: task)
    }

    private struct Socket: LiveSocket {
        let task: URLSessionWebSocketTask

        func send(_ text: String) async throws {
            try await task.send(.string(text))
        }

        func receive() async throws -> String? {
            do {
                switch try await task.receive() {
                case .string(let text): return text
                case .data(let data): return String(decoding: data, as: UTF8.self)
                @unknown default: return ""
                }
            } catch {
                if task.closeCode == .normalClosure || task.closeCode == .goingAway { return nil }
                // A handshake the service refused: the status says why (401 for a bad key).
                if let response = task.response as? HTTPURLResponse, response.statusCode != 101 {
                    throw ModelError.rejected(
                        status: response.statusCode,
                        message: HTTPURLResponse.localizedString(forStatusCode: response.statusCode)
                    )
                }
                throw error
            }
        }

        func ping() async throws {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                task.sendPing { error in
                    if let error { continuation.resume(throwing: error) } else { continuation.resume() }
                }
            }
        }

        func close() {
            task.cancel(with: .normalClosure, reason: nil)
        }
    }
}
