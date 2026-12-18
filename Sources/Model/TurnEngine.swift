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
    /// The provider asked over HTTPS. `nil` when the choice runs through Claude Code.
    private let provider: (any Provider)?
    /// The user's Claude Code, when the choice runs through it; otherwise `nil`.
    private let claudeCode: ClaudeCodeRoute?
    private let keys: any ModelKeyStore
    private let transport: any ModelTransport
    /// Where the access token comes from when OpenAI runs on a ChatGPT plan; otherwise `nil`.
    private let plan: ChatGPTPlan?
    /// Where each reply's time to its first command is kept, for `RouteSpeed`. `nil` keeps none.
    private nonisolated(unsafe) let speedLog: UserDefaults?
    private let state = Mutex(State())

    /// - Parameters:
    ///   - settings: which model runs and how. Read once; make a new engine after a change.
    ///   - keys: where the provider's key is read from, on every request.
    ///   - plan: the ChatGPT sign-in, used when the settings put OpenAI on a ChatGPT plan.
    public convenience init(
        settings: ModelSettings = .load(), keys: any ModelKeyStore = KeychainKeyStore(), plan: ChatGPTPlan = .shared
    ) throws(ModelError) {
        try self.init(
            settings: settings, keys: keys, transport: URLSessionTransport.shared, plan: plan, speedLog: .standard
        )
    }

    init(
        settings: ModelSettings, keys: any ModelKeyStore, transport: any ModelTransport, plan: ChatGPTPlan? = nil,
        launcher: any ProgramLauncher = SystemLauncher(), speedLog: UserDefaults? = nil
    ) throws(ModelError) {
        guard settings.choice.engine == .turnBased else { throw .unsupportedEngine(settings.choice.engine) }
        var settings = settings
        let throughClaudeCode = settings.choice.providerID == .claudeCode
        let provider = throughClaudeCode ? nil : try Providers.provider(named: settings.choice.provider)
        let onPlan = provider?.id == .openAI && settings.openAIAuthentication == .chatGPTPlan
        // A plan stores no responses, so there is nothing to continue from: every request
        // carries the conversation, as it does for the other providers.
        if onPlan { settings.continuesFromStoredResponse = false }
        self.settings = settings
        self.provider = provider
        self.claudeCode = throughClaudeCode ? ClaudeCodeRoute(settings: settings, launcher: launcher) : nil
        self.keys = keys
        self.transport = transport
        self.plan = onPlan ? plan ?? ChatGPTPlan(keys: keys, transport: transport) : nil
        self.speedLog = speedLog
    }

    deinit { claudeCode?.shutDown() }

    /// Does now what the first turn would otherwise wait for. Through Claude Code that is
    /// starting the program, which takes a few hundred milliseconds; for a provider reached
    /// over HTTPS it does nothing. Call it when a task is likely, such as when the command
    /// field opens.
    public func warmUp() {
        claudeCode?.warmUp()
    }

    /// Sends a turn. A reply still running is cancelled first: the user spoke again.
    public func respond(to turn: TurnInput) -> AsyncThrowingStream<ModelEvent, any Error> {
        AsyncThrowingStream { continuation in
            let task = state.withLock { state in
                state.running?.cancel()
                let index = state.conversation.begin(turn, framesKept: settings.framesKept)
                let chainID = settings.continuesFromStoredResponse ? state.conversation.chainID : nil
                let messages = state.conversation.messages(continuingChain: chainID != nil)
                let newest = state.conversation.newest()
                let number = state.task
                let task = Task {
                    await self.run(
                        messages: messages, newest: newest, chainID: chainID, index: index, task: number,
                        to: continuation
                    )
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
        claudeCode?.forget()
    }

    private func run(
        messages: [Message], newest: Message, chainID: String?, index: Int, task: Int,
        to continuation: AsyncThrowingStream<ModelEvent, any Error>.Continuation
    ) async {
        var emitted = 0
        var key: String?
        var firstCommand: Double?
        let began = ContinuousClock.now
        /// Hands a line out and writes it into the conversation at once: a turn that replaces
        /// this one before it ends must still tell the model what it had written.
        func emit(_ line: String) {
            state.withLock { state in
                if state.task == task { state.conversation.add(line: line, at: index) }
            }
            if emitted == 0 { firstCommand = Self.milliseconds(since: began) }
            emitted += 1
            continuation.yield(.commandLine(line))
        }
        func record(chainID: String?) {
            state.withLock { state in
                if state.task == task { state.conversation.end(at: index, chainID: chainID) }
            }
        }
        /// Keeps the time to the first command of a reply that finished, for `RouteSpeed`.
        func recordSpeed() {
            if let firstCommand, let speedLog { RouteSpeed.record(firstCommand, for: settings.choice, in: speedLog) }
        }
        do {
            if let claudeCode {
                // No key and no request to write: the turn goes to the user's own program.
                let turn = ProviderRequest(
                    model: settings.choice.model, key: nil, settings: settings, messages: messages, chainID: nil,
                    newest: newest, task: task, turn: index
                )
                var assembler = LineAssembler()
                var attempt = 0
                while true {
                    attempt += 1
                    var firstToken: Double?
                    let asked = ContinuousClock.now
                    do {
                        let reply = try await claudeCode.exchange(turn) { text in
                            if firstToken == nil { firstToken = Self.milliseconds(since: asked) }
                            assembler.add(text).forEach(emit)
                        }
                        if reply.end == .completed, let line = assembler.finish() { emit(line) }
                        var usage = reply.usage
                        usage.firstTokenMilliseconds = firstToken
                        // The user's plan pays, not a price per token: there is no estimate.
                        record(chainID: nil)
                        recordSpeed()
                        continuation.yield(.usage(usage))
                        continuation.yield(.replyEnded(reply.end))
                        continuation.finish()
                        return
                    } catch {
                        guard !Task.isCancelled, emitted == 0, attempt < 2, Self.isWorthSendingAgain(error) else {
                            throw error
                        }
                        assembler.reset()
                    }
                }
            }
            guard let provider else { throw ModelError.unknownProvider(settings.choice.provider) }
            /// On a plan: the access token was refused once, so the next request gets a new one.
            var refused = false
            func makeRequest() async throws -> URLRequest {
                if let plan {
                    key = try await plan.accessToken(forceRefresh: refused)
                } else {
                    key = try keys.read(provider: settings.choice.provider)
                    if provider.needsKey, key?.isEmpty ?? true {
                        throw ModelError.missingKey(provider: settings.choice.provider)
                    }
                }
                return try provider.request(ProviderRequest(
                    model: settings.choice.model, key: key, settings: settings, messages: messages, chainID: chainID,
                    onChatGPTPlan: plan != nil
                ))
            }
            var request = try await makeRequest()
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
                            case .failed(let message, let code):
                                if plan != nil, let error = ModelError.onPlan(code: code, message: message) { throw error }
                                throw ModelError.failed(message)
                            }
                        }
                    }
                    guard (200..<300).contains(status) else {
                        // On a plan a refusal can be `{"detail": "…"}` instead of an `error` object.
                        let message = Wire.errorMessage(in: errorBody)
                            ?? (plan != nil ? PlanAuth.failure(in: errorBody).message : nil) ?? errorBody
                        if plan != nil,
                           let error = ModelError.onPlan(code: PlanAuth.failure(in: errorBody).code, message: message),
                           error != .planSignInNeeded || refused
                        {
                            throw error
                        }
                        throw ModelError.rejected(status: status, message: message)
                    }
                    guard let end else { throw ModelError.interrupted }
                    // A reply that ended on its own may lack a final line break. One that was cut
                    // off or refused may hold half a command, which must not run.
                    if end == .completed, let line = assembler.finish() { emit(line) }
                    var usage = decoder.usage
                    usage.firstTokenMilliseconds = firstToken
                    // A reply on a plan is not billed by the token.
                    usage.estimatedCostUSD = plan == nil
                        ? Pricing.estimate(usage, provider: provider.id, model: settings.choice.model) : nil
                    record(chainID: settings.continuesFromStoredResponse ? decoder.responseID : nil)
                    recordSpeed()
                    continuation.yield(.usage(usage))
                    continuation.yield(.replyEnded(end))
                    continuation.finish()
                    return
                } catch {
                    // Sending again is safe only while nothing of the reply has been acted on.
                    guard !Task.isCancelled, emitted == 0, attempt < 2 else { throw error }
                    if plan != nil, !refused, case ModelError.rejected(status: 401, _) = error {
                        // The token was refused before its time: get a new one and ask once more.
                        refused = true
                        request = try await makeRequest()
                    } else if !Self.isWorthSendingAgain(error) {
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
        case ModelError.planUnavailable(let message):
            .planUnavailable(Wire.scrub(message, key: key))
        case let error as ModelError:
            error
        case let error as KeyStoreError:
            .failed(error.description)
        default:
            ModelError.reaching(error, key: key) ?? .failed(Wire.scrub(error.localizedDescription, key: key))
        }
    }

    private static func milliseconds(since start: ContinuousClock.Instant) -> Double {
        let elapsed = start.duration(to: .now).components
        return Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15
    }
}
