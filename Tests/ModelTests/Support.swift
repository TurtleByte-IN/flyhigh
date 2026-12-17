import Foundation
import Synchronization
import Testing

@testable import Model

/// A transport that replays scripted answers, one per request, and keeps the requests it saw.
final class ScriptedTransport: ModelTransport, Sendable {
    enum Step: Sendable {
        /// Answers with a status and a body, line by line, then closes.
        case answer(status: Int = 200, body: String)
        /// Sends the body, then drops the connection.
        case dropped(after: String)
        /// Sends the body, then stays open until the request is cancelled.
        case open(after: String)
    }

    private let state: Mutex<(steps: [Step], requests: [URLRequest])>

    init(_ steps: Step...) {
        state = Mutex((steps, []))
    }

    var requests: [URLRequest] { state.withLock { $0.requests } }

    /// Replaces the next answer, for one that can only be written once the request is known.
    func replaceFirst(with step: Step) {
        state.withLock { $0.steps[0] = step }
    }

    /// The JSON body of a request this transport saw.
    func body(_ index: Int) throws -> [String: Any] {
        let data = try #require(requests[index].httpBody)
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func send(_ request: URLRequest, onLine: (Int, String) throws -> Void) async throws -> Int {
        let step = try state.withLock { state in
            state.requests.append(request)
            guard !state.steps.isEmpty else { throw URLError(.badServerResponse) }
            return state.steps.removeFirst()
        }
        // `URLSession`'s line sequence hands out no empty lines; neither does this.
        func play(_ status: Int, _ body: String) throws {
            for line in body.split(separator: "\n") { try onLine(status, String(line)) }
        }
        switch step {
        case .answer(let status, let body):
            try play(status, body)
            return status
        case .dropped(let body):
            try play(200, body)
            throw URLError(.networkConnectionLost)
        case .open(let body):
            try play(200, body)
            try await Task.sleep(for: .seconds(60))
            return 200
        }
    }
}

/// A key store that holds one key for every provider, or none.
struct FixedKey: ModelKeyStore {
    var key: String? = "test-key-0123456789"
    func read(provider: String) throws -> String? { key }
    func save(_ key: String, provider: String) throws {}
    func delete(provider: String) throws {}
}

/// A stream written from the vendor's documented event shapes. See `Streams/README.md`.
func stream(_ name: String, type: String = "sse") throws -> String {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: type, subdirectory: "Streams"))
    return try String(contentsOf: url, encoding: .utf8)
}

func settings(_ choice: ModelChoice, _ change: (inout ModelSettings) -> Void = { _ in }) -> ModelSettings {
    var settings = ModelSettings()
    settings.choice = choice
    change(&settings)
    return settings
}

func engine(
    _ choice: ModelChoice, _ transport: ScriptedTransport, keys: FixedKey = FixedKey(),
    _ change: (inout ModelSettings) -> Void = { _ in }
) throws -> TurnEngine {
    try TurnEngine(settings: settings(choice, change), keys: keys, transport: transport)
}

struct Reply: Equatable {
    var lines: [String] = []
    var usage: Usage?
    var end: ReplyEnd?
}

func collect(_ events: AsyncThrowingStream<ModelEvent, any Error>) async throws -> Reply {
    var reply = Reply()
    for try await event in events {
        switch event {
        case .commandLine(let line): reply.lines.append(line)
        case .usage(let usage): reply.usage = usage
        case .replyEnded(let end): reply.end = end
        }
    }
    return reply
}

func frame(_ bytes: [UInt8] = [0xFF, 0xD8, 0xFF, 0xD9], at seconds: Double = 100) -> EncodedFrame {
    EncodedFrame(data: Data(bytes), mediaType: "image/jpeg", pixelWidth: 1280, pixelHeight: 800, capturedAt: seconds)
}
