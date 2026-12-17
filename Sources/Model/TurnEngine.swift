import Foundation
import Synchronization

/// The turn-based engine: one request per turn to the model the settings choose, with the
/// reply's command lines handed out as they stream.
///
/// One engine is one task's conversation. Each `respond(to:)` adds a turn; the model is sent
/// what it has not seen, where the provider allows that, and otherwise the conversation so far
/// with only the newest frames. Call `reset()` when a new task starts.
///
/// A line is emitted the moment its line break arrives and never twice: a repeated stream event
/// is dropped by its sequence number, and a request is sent again only while no line of its
/// reply has been emitted.
public final class TurnEngine: ModelEngine, Sendable {
    private struct State {
        var conversation = Conversation()
        var running: Task<Void, Never>?
        /// Counts `reset()` calls, so a reply that ends after one is not written into the new task.
        var task = 0
    }

    private let settings: ModelSettings
    private let provider: any Provider
    private let keys: any ModelKeyStore
    private let transport: any ModelTransport
    private let state = Mutex(State())

    /// - Parameters:
    ///   - settings: which model runs and how. Read once; make a new engine after a change.
    ///   - keys: where the provider's key is read from, on every request.
    public convenience init(
        settings: ModelSettings = .load(), keys: any ModelKeyStore = KeychainKeyStore()
    ) throws(ModelError) {
        try self.init(settings: settings, keys: keys, transport: URLSessionTransport.shared)
    }

    init(settings: ModelSettings, keys: any ModelKeyStore, transport: any ModelTransport) throws(ModelError) {
        guard settings.choice.engine == .turnBased else { throw .unsupportedEngine(settings.choice.engine) }
        self.settings = settings
        self.provider = try Providers.provider(named: settings.choice.provider)
        self.keys = keys
        self.transport = transport
    }

    /// Sends a turn. A reply still running is cancelled first: the user spoke again.
    public func respond(to turn: TurnInput) -> AsyncThrowingStream<ModelEvent, any Error> {
        AsyncThrowingStream { continuation in
            let task = state.withLock { state in
                state.running?.cancel()
                let index = state.conversation.begin(turn, framesKept: settings.framesKept)
                let chainID = settings.continuesFromStoredResponse ? state.conversation.chainID : nil
                let messages = state.conversation.messages(continuingChain: chainID != nil)
                let number = state.task
                let task = Task {
                    await self.run(messages: messages, chainID: chainID, index: index, task: number, to: continuation)
                }
                state.running = task
                return task
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Stops the running reply at once. Its stream ends with `.replyEnded(.cancelled)`.
    public func cancel() {
        state.withLock { $0.running?.cancel() }
    }

    /// Forgets the conversation, for a new task. A running reply is cancelled.
    public func reset() {
        state.withLock { state in
            state.running?.cancel()
            state.running = nil
            state.conversation = Conversation()
            state.task += 1
        }
    }

    private func run(
        messages: [Message], chainID: String?, index: Int, task: Int,
        to continuation: AsyncThrowingStream<ModelEvent, any Error>.Continuation
    ) async {
        var emitted = 0
        var key: String?
        /// Hands a line out and writes it into the conversation at once: a turn that replaces
        /// this one before it ends must still tell the model what it had written.
        func emit(_ line: String) {
            state.withLock { state in
                if state.task == task { state.conversation.add(line: line, at: index) }
            }
            emitted += 1
            continuation.yield(.commandLine(line))
        }
        func record(chainID: String?) {
            state.withLock { state in
                if state.task == task { state.conversation.end(at: index, chainID: chainID) }
            }
        }
        do {
            key = try keys.read(provider: settings.choice.provider)
            if provider.needsKey, key?.isEmpty ?? true {
                throw ModelError.missingKey(provider: settings.choice.provider)
            }
            let request = try provider.request(ProviderRequest(
                model: settings.choice.model, key: key, settings: settings, messages: messages, chainID: chainID
            ))
            var assembler = LineAssembler()
            var attempt = 0
            while true {
                attempt += 1
                var decoder = provider.decoder()
                var end: ReplyEnd?
                var firstToken: Double?
                var errorBody = ""
                let asked = ContinuousClock.now
                do {
                    let status = try await transport.send(request) { status, line in
                        guard (200..<300).contains(status) else {
                            if errorBody.utf8.count < 8192 { errorBody += line + "\n" }
                            return
                        }
                        // Server-sent events: only `data:` lines carry anything here. Every
                        // provider puts the event's type inside the JSON as well.
                        guard line.utf8.starts(with: "data:".utf8) else { return }
                        var payload = line.dropFirst(5)
                        if payload.first == " " { payload = payload.dropFirst() }
                        for signal in decoder.decode(String(payload)) {
                            switch signal {
                            case .text(let text):
                                if firstToken == nil { firstToken = Self.milliseconds(since: asked) }
                                assembler.add(text).forEach(emit)
                            case .ended(let reason):
                                end = reason
                            case .failed(let message):
                                throw ModelError.failed(message)
                            }
                        }
                    }
                    guard (200..<300).contains(status) else {
                        throw ModelError.rejected(status: status, message: Wire.errorMessage(in: errorBody) ?? errorBody)
                    }
                    guard let end else { throw ModelError.interrupted }
                    // A reply that ended on its own may lack a final line break. One that was cut
                    // off or refused may hold half a command, which must not run.
                    if end == .completed, let line = assembler.finish() { emit(line) }
                    var usage = decoder.usage
                    usage.firstTokenMilliseconds = firstToken
                    usage.estimatedCostUSD = Pricing.estimate(usage, provider: provider.id, model: settings.choice.model)
                    record(chainID: settings.continuesFromStoredResponse ? decoder.responseID : nil)
                    continuation.yield(.usage(usage))
                    continuation.yield(.replyEnded(end))
                    continuation.finish()
                    return
                } catch {
                    // Sending again is safe only while nothing of the reply has been acted on.
                    guard !Task.isCancelled, emitted == 0, attempt < 2, Self.isWorthSendingAgain(error) else {
                        throw error
                    }
                    assembler.reset()
                }
            }
        } catch {
            record(chainID: nil)
            if Task.isCancelled {
                continuation.yield(.replyEnded(.cancelled))
                continuation.finish()
            } else {
                continuation.finish(throwing: Self.scrubbed(error, key: key))
            }
        }
    }

    /// A dropped connection, a provider that is overloaded, or a stream that stopped early.
    private static func isWorthSendingAgain(_ error: any Error) -> Bool {
        switch error {
        case ModelError.rejected(let status, _): [500, 502, 503, 504, 529].contains(status)
        case ModelError.interrupted, ModelError.failed: true
        case is URLError: true
        default: false
        }
    }

    /// Every error leaves the module as a `ModelError` whose text holds no key.
    private static func scrubbed(_ error: any Error, key: String?) -> ModelError {
        switch error {
        case ModelError.rejected(let status, let message):
            .rejected(status: status, message: Wire.scrub(message, key: key))
        case ModelError.failed(let message):
            .failed(Wire.scrub(message, key: key))
        case let error as ModelError:
            error
        case let error as KeyStoreError:
            .failed(error.description)
        default:
            .failed(Wire.scrub(error.localizedDescription, key: key))
        }
    }

    private static func milliseconds(since start: ContinuousClock.Instant) -> Double {
        let elapsed = start.duration(to: .now).components
        return Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15
    }
}
