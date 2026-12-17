import Foundation
import Synchronization
import Testing

@testable import Model

/// A live service played from a recorded session. See `Streams/README.md` for the format.
final class ScriptedLive: LiveConnector, Sendable {
    struct Step: Sendable {
        /// The type of the client message that sets this step off.
        var trigger: String
        var messages: [String] = []
        /// `drop` breaks the connection after the messages; `close` ends it cleanly.
        var ending: String?
    }

    private struct State {
        var connections: [[Step]]
        var requests: [URLRequest] = []
        var sent: [(connection: Int, text: String)] = []
    }

    private let state: Mutex<State>
    private let refusal: ModelError?

    /// - Parameter refusal: when set, every connection is refused with it.
    init(_ script: String, refusal: ModelError? = nil) {
        var connections: [[Step]] = [[]]
        for line in script.split(separator: "\n") {
            if line.hasPrefix("===") {
                connections.append([])
            } else if line.hasPrefix("> ") {
                connections[connections.count - 1].append(Step(trigger: String(line.dropFirst(2))))
            } else if line.hasPrefix("! ") {
                connections[connections.count - 1][connections[connections.count - 1].count - 1].ending = String(line.dropFirst(2))
            } else {
                connections[connections.count - 1][connections[connections.count - 1].count - 1].messages.append(String(line))
            }
        }
        state = Mutex(State(connections: connections))
        self.refusal = refusal
    }

    convenience init(session name: String) throws {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "session", subdirectory: "Streams"))
        self.init(try String(contentsOf: url, encoding: .utf8))
    }

    var requests: [URLRequest] { state.withLock { $0.requests } }

    /// Every message the client sent with this type, in order, over every connection.
    func sent(_ type: String) -> [[String: Any]] {
        state.withLock { $0.sent }.compactMap { Self.parse($0.text) }.filter { Self.type(of: $0) == type }
    }

    /// The types of everything the client sent over one connection.
    func types(connection: Int = 1) -> [String] {
        state.withLock { $0.sent }.filter { $0.connection == connection }
            .compactMap { Self.parse($0.text) }.map(Self.type(of:))
    }

    /// Waits until the client has sent `count` messages of a type. The engine works on its own
    /// task, so a test cannot know when a message has gone out.
    @discardableResult
    func waitFor(_ type: String, count: Int = 1) async throws -> [[String: Any]] {
        for _ in 0..<600 {
            let messages = sent(type)
            if messages.count >= count { return messages }
            try await Task.sleep(for: .milliseconds(5))
        }
        Issue.record("the client never sent \(count) × \(type); it sent \(types())")
        throw CancellationError()
    }

    func connect(_ request: URLRequest) async throws -> any LiveSocket {
        if let refusal { throw refusal }
        let number = state.withLock { state in
            state.requests.append(request)
            return state.requests.count
        }
        return Socket(number: number, owner: self)
    }

    private static func parse(_ text: String) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
    }

    private static func type(of message: [String: Any]) -> String {
        message["type"] as? String ?? message["event_type"] as? String ?? ""
    }

    /// Records a client message and gives what the recorded service says next.
    fileprivate func took(_ text: String, connection: Int) -> Step? {
        state.withLock { state in
            state.sent.append((connection, text))
            guard state.connections.indices.contains(connection - 1),
                  let next = state.connections[connection - 1].first,
                  next.trigger == Self.parse(text).map(Self.type(of:))
            else { return nil }
            return state.connections[connection - 1].removeFirst()
        }
    }

    private final class Socket: LiveSocket, Sendable {
        private enum Item { case message(String), closed, dropped }

        private let number: Int
        private let owner: ScriptedLive
        private let mailbox = Mutex<(items: [Item], waiter: CheckedContinuation<Item, Never>?)>(([], nil))

        init(number: Int, owner: ScriptedLive) {
            self.number = number
            self.owner = owner
        }

        private func post(_ item: Item) {
            let waiter = mailbox.withLock { box -> CheckedContinuation<Item, Never>? in
                if let waiter = box.waiter {
                    box.waiter = nil
                    return waiter
                }
                box.items.append(item)
                return nil
            }
            waiter?.resume(returning: item)
        }

        func send(_ text: String) async throws {
            guard let step = owner.took(text, connection: number) else { return }
            step.messages.forEach { post(.message($0)) }
            switch step.ending {
            case "drop": post(.dropped)
            case "close": post(.closed)
            default: break
            }
        }

        func receive() async throws -> String? {
            let item = await withCheckedContinuation { (continuation: CheckedContinuation<Item, Never>) in
                let ready = mailbox.withLock { box -> Item? in
                    if box.items.isEmpty {
                        box.waiter = continuation
                        return nil
                    }
                    return box.items.removeFirst()
                }
                if let ready { continuation.resume(returning: ready) }
            }
            switch item {
            case .message(let text): return text
            case .closed: return nil
            case .dropped: throw URLError(.networkConnectionLost)
            }
        }

        func ping() async throws {}

        func close() {
            post(.dropped)
        }
    }
}

func liveEngine(
    _ choice: ModelChoice, _ service: ScriptedLive, keys: FixedKey = FixedKey(),
    _ change: (inout ModelSettings) -> Void = { _ in }
) throws -> LiveEngine {
    try LiveEngine(settings: settings(choice, change), keys: keys, connector: service, tick: .milliseconds(10))
}

/// Reads the engine's one stream of events, a stretch at a time.
struct LiveReader {
    private var iterator: AsyncThrowingStream<LiveEvent, any Error>.AsyncIterator

    init(_ engine: LiveEngine) {
        iterator = engine.events().makeAsyncIterator()
    }

    /// Everything up to and including the next end of a reply.
    mutating func throughReply() async throws -> [LiveEvent] {
        var events: [LiveEvent] = []
        while let event = try await iterator.next() {
            events.append(event)
            if case .reply(.replyEnded) = event { break }
        }
        return events
    }

    mutating func next() async throws -> LiveEvent? {
        try await iterator.next()
    }
}

/// The command lines among some events.
func lines(_ events: [LiveEvent]) -> [String] {
    events.compactMap { if case .reply(.commandLine(let line)) = $0 { line } else { nil } }
}

/// A tenth of a second of a tone, as Hearing would hand it over: ten chunks of 10 ms.
func tone() -> [[Int16]] {
    (0..<10).map { chunk in (0..<160).map { Int16(8000 * sin(Double(chunk * 160 + $0) * 0.2)) } }
}
