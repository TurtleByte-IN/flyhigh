import Foundation
import Network
import Synchronization

/// The listener the browser returns to when sign-in ends: `http://127.0.0.1:<port>/auth/callback`.
///
/// "Use an HTTP loopback callback on `127.0.0.1`… Start the listener before opening the browser.
/// Later sign-ins may use another available port… only the port may vary. Keep the scheme, host,
/// and path unchanged… Do not substitute with `localhost`" (https://developers.openai.com/siwc,
/// "Registration and sign-in", step 2, read 17 December 2026). Port 1455 is the one OpenAI's
/// example uses; when it is taken, the system picks a free one.
///
/// It accepts connections from this Mac only, answers one small page and reads nothing but the
/// request line.
final class LoopbackCallback: Sendable {
    static let path = "/auth/callback"
    static let preferredPort: UInt16 = 1455

    /// What the browser is shown.
    enum Page: Sendable {
        case signedIn
        case notCompleted

        var text: String {
            switch self {
            case .signedIn: "You are signed in. You can close this tab and return to FlyHigh."
            case .notCompleted: "Sign-in was not completed. You can close this tab and return to FlyHigh."
            }
        }
    }

    let port: UInt16
    var redirectURI: String { "http://127.0.0.1:\(port)\(Self.path)" }
    /// The query of each callback that `accept` took.
    let callbacks: AsyncStream<[String: String]>

    private let listener: NWListener
    private static let queue = DispatchQueue(label: "in.turtlebyte.flyhigh.model.sign-in-callback")

    private init(listener: NWListener, port: UInt16, callbacks: AsyncStream<[String: String]>) {
        self.listener = listener
        self.port = port
        self.callbacks = callbacks
    }

    /// Starts listening. `accept` sees the query of each request to the callback path and
    /// answers with the page to show, or `nil` for a request that is not this attempt's (a wrong
    /// `state`), which is refused and waited past: another page on this Mac must not be able to
    /// end a sign-in by calling the port.
    static func start(
        preferredPort: UInt16 = preferredPort, accept: @escaping @Sendable ([String: String]) -> Page?
    ) async -> LoopbackCallback? {
        for port in [preferredPort, 0] {
            if let callback = await start(on: port, accept: accept) { return callback }
        }
        return nil
    }

    private static func start(
        on port: UInt16, accept: @escaping @Sendable ([String: String]) -> Page?
    ) async -> LoopbackCallback? {
        let parameters = NWParameters.tcp
        parameters.acceptLocalOnly = true
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port) ?? .any)
        guard let listener = try? NWListener(using: parameters) else { return nil }

        let (callbacks, continuation) = AsyncStream.makeStream(of: [String: String].self)
        listener.newConnectionHandler = { connection in
            connection.start(queue: queue)
            read(connection, buffer: Data()) { query in
                guard let query else { return respond(connection, status: "404 Not Found", text: "Not found.") }
                guard let page = accept(query) else {
                    return respond(connection, status: "400 Bad Request", text: "This is not the sign-in FlyHigh is waiting for.")
                }
                respond(connection, status: "200 OK", text: page.text)
                continuation.yield(query)
            }
        }

        let resumed = Mutex(false)
        let ready: Bool = await withCheckedContinuation { waiting in
            listener.stateUpdateHandler = { state in
                let answer: Bool? = switch state {
                case .ready: true
                case .failed, .waiting, .cancelled: false
                default: nil
                }
                guard let answer else { return }
                let first = resumed.withLock { done in
                    defer { done = true }
                    return !done
                }
                if first { waiting.resume(returning: answer) }
            }
            listener.start(queue: queue)
        }
        guard ready, let bound = listener.port?.rawValue, bound != 0 else {
            listener.cancel()
            continuation.finish()
            return nil
        }
        return LoopbackCallback(listener: listener, port: bound, callbacks: callbacks)
    }

    func stop() {
        listener.cancel()
    }

    deinit {
        listener.cancel()
    }

    /// Reads up to the end of the request's headers and hands over the callback's query, or
    /// `nil` when the request is for anything else (a browser also asks for `/favicon.ico`).
    private static func read(
        _ connection: NWConnection, buffer: Data, then: @escaping @Sendable ([String: String]?) -> Void
    ) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { data, _, isComplete, error in
            var buffer = buffer
            if let data { buffer.append(data) }
            let ended = buffer.range(of: Data("\r\n\r\n".utf8)) != nil
            if !ended, !isComplete, error == nil, buffer.count < 65536 {
                return read(connection, buffer: buffer, then: then)
            }
            then(query(ofRequest: buffer))
        }
    }

    /// The query of `GET /auth/callback?… HTTP/1.1`.
    static func query(ofRequest request: Data) -> [String: String]? {
        guard let line = String(decoding: request, as: UTF8.self).split(separator: "\r\n").first else { return nil }
        let words = line.split(separator: " ")
        guard words.count == 3, words[0] == "GET",
              let components = URLComponents(string: String(words[1])), components.path == path
        else { return nil }
        var query: [String: String] = [:]
        for item in components.queryItems ?? [] { query[item.name] = item.value ?? "" }
        return query
    }

    private static func respond(_ connection: NWConnection, status: String, text: String) {
        let body = Data("""
            <!doctype html><html lang="en"><meta charset="utf-8"><title>FlyHigh</title><p>\(text)</p></html>
            """.utf8)
        let head = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.count)\r\n"
            + "Cache-Control: no-store\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
    }
}
