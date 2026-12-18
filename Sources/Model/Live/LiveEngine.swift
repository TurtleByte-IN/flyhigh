import Foundation

/// What the always-listening engine is fed while it runs. Everything is in plain values, so the
/// loop hands over what Hearing, Capture and Hands produce without this module knowing them.
public enum LiveInput: Sendable, Equatable {
    /// Microphone audio as Hearing gives it: 16 kHz mono, 16-bit.
    case audio([Int16])
    /// A new picture of the screen. Send them as they come: the engine sends on only as many as
    /// the service takes, and only while something is being asked.
    case frame(EncodedFrame)
    /// The live map, the held keys or the clock changed.
    case state(liveMap: [String], heldKeys: [String], clock: TurnClock?)
    /// Commands of the last reply ran. The model is told and carries on.
    case confirmed([ConfirmedCommand])
    /// The Mac heard the user start speaking, or the talk key went down. Cancels a running
    /// reply at once and, with `LiveSettings.Streaming.whileAsking`, starts streaming.
    case speechStarted
    /// The Mac heard the user stop, or the talk key came up.
    case speechEnded
}

/// What the always-listening engine reports while it runs.
public enum LiveEvent: Sendable, Equatable {
    /// The session is set up. Sent again after every reconnect.
    case connected
    /// The connection dropped and is being opened again.
    case reconnecting
    /// The service's own detection heard speech start, or stop.
    case speechStarted
    case speechEnded
    /// What the service heard the user say, where it gives a transcript.
    case heard(String)
    /// A reply to something the user said has begun.
    case replyStarted
    /// The reply itself: the same events the turn-based engine gives.
    case reply(ModelEvent)
}

/// The always-listening engine: one open connection to a live model that hears the user and
/// sees the screen, and writes commands as it goes.
///
/// It is a `ModelEngine` like `TurnEngine`: `respond(to:)` sends a typed request, or what ran
/// since the last reply, and gives that reply's events. What the user says needs no call:
/// feed audio and frames with `send(_:)`, and replies to speech arrive on `events()` as
/// `LiveEvent.reply`. A reply goes to exactly one of the two, never both.
///
/// A line is handed out the moment its line break arrives and never twice, also across a
/// dropped connection: see `LiveCore.resume()`.
public final class LiveEngine: ModelEngine, Sendable {
    private let inbox: AsyncStream<LiveCore.Message>.Continuation
    private let stream: AsyncThrowingStream<LiveEvent, any Error>

    /// - Parameters:
    ///   - settings: which model runs and how. Read once; make a new engine after a change.
    ///   - keys: where the provider's key is read from, on every connection.
    public convenience init(
        settings: ModelSettings = .load(), keys: any ModelKeyStore = KeychainKeyStore()
    ) throws(ModelError) {
        try self.init(settings: settings, keys: keys, connector: URLSessionLiveConnector.shared)
    }

    init(
        settings: ModelSettings, keys: any ModelKeyStore, connector: any LiveConnector,
        tick: Duration = .milliseconds(100)
    ) throws(ModelError) {
        guard settings.choice.engine == .alwaysListening else { throw .unsupportedEngine(settings.choice.engine) }
        let provider = try LiveProviders.provider(named: settings.choice.provider)
        let (messages, inbox) = AsyncStream<LiveCore.Message>.makeStream()
        let (stream, events) = AsyncThrowingStream<LiveEvent, any Error>.makeStream()
        self.inbox = inbox
        self.stream = stream
        let core = LiveCore(
            settings: settings, provider: provider, keys: keys, connector: connector, inbox: inbox, events: events
        )
        // One task handles everything in the order it arrived: audio, the service's messages,
        // the clock. Nothing else touches the session.
        Task {
            for await message in messages { await core.handle(message) }
            await core.handle(.stop)
        }
        Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: tick)
                if case .terminated = inbox.yield(.tick) { break }
            }
        }
    }

    deinit {
        inbox.finish()
    }

    /// Opens the connection ahead of the first request, so the request does not wait for it.
    /// `send` and `respond` open it too.
    public func start() {
        inbox.yield(.start)
    }

    /// Hands the engine audio, a frame, new state, results, or word that speech started or ended.
    public func send(_ input: LiveInput) {
        inbox.yield(.input(input))
    }

    /// Everything that happens without being asked for: replies to speech, what the service
    /// heard, the state of the connection. One stream for the engine's life; it throws a
    /// `ModelError` when the session cannot go on.
    public func events() -> AsyncThrowingStream<LiveEvent, any Error> {
        stream
    }

    /// Sends a typed request, or a turn that only brings results and a new frame, and gives the
    /// reply to it. A reply still running is cancelled first.
    public func respond(to turn: TurnInput) -> AsyncThrowingStream<ModelEvent, any Error> {
        AsyncThrowingStream { continuation in
            inbox.yield(.turn(turn, continuation))
            continuation.onTermination = { [inbox] reason in
                if case .cancelled = reason { inbox.yield(.cancel) }
            }
        }
    }

    /// Stops the running reply at once: Stop was pressed. Its stream ends with
    /// `.replyEnded(.cancelled)`. The session stays open.
    public func cancel() {
        inbox.yield(.cancel)
    }

    /// Closes the connection and ends `events()`.
    public func stop() {
        inbox.finish()
    }
}

/// The engine a setting chooses, so the loop does not care which one it drives.
public enum Engines {
    public static func engine(
        settings: ModelSettings = .load(), keys: any ModelKeyStore = KeychainKeyStore()
    ) throws(ModelError) -> any ModelEngine {
        switch settings.choice.engine {
        case .turnBased: return try TurnEngine(settings: settings, keys: keys)
        case .alwaysListening: return try LiveEngine(settings: settings, keys: keys)
        }
    }
}

/// The session behind `LiveEngine`. Every message is handled to its end before the next.
actor LiveCore {
    typealias Sink = AsyncThrowingStream<ModelEvent, any Error>.Continuation

    enum Message: Sendable {
        case start
        case input(LiveInput)
        case turn(TurnInput, Sink)
        case cancel
        case stop
        /// A message from the service, with the number of the connection it came over.
        case socket(Int, String)
        case closed(Int, (any Error)?)
        case tick
    }

    private struct Reply {
        var lines: [String] = []
        var assembler = LineAssembler()
        /// Who asked with `respond(to:)`; `nil` for a reply to speech.
        var sink: Sink?
        var firstToken: Double?
    }

    private let settings: ModelSettings
    private let provider: any LiveProvider
    private let keys: any ModelKeyStore
    private let connector: any LiveConnector
    private let inbox: AsyncStream<Message>.Continuation
    private let events: AsyncThrowingStream<LiveEvent, any Error>.Continuation
    private let clock = ContinuousClock()

    private var codec: any LiveCodec
    private var key: String?
    private var socket: (any LiveSocket)?
    private var connection = 0
    private var ready = false
    private var everReady = false
    private var stopped = false
    private var openedAt: ContinuousClock.Instant?
    private var lastPing: ContinuousClock.Instant
    /// Connections that failed in a row, and when the next is tried.
    private var failures = 0
    private var retryAt: ContinuousClock.Instant?
    /// What could not be sent because no session was ready.
    private var queue: [LiveAction] = []

    /// Whether audio and frames are being sent on: see `LiveSettings.Streaming`.
    private var streaming: Bool
    private var speaking = false
    private var lastActivity: ContinuousClock.Instant
    /// The newest audio from while nothing was streamed, so a request keeps its first word.
    private var preroll: [[Int16]] = []
    /// The audio of the request being made, to send again when the connection drops under it.
    private var utterance: [Int16] = []
    private var utteranceEnded = false

    private var frame: EncodedFrame?
    private var frameIsNew = false
    private var frameSentAt: ContinuousClock.Instant?
    private var liveMap: [String] = []
    private var heldKeys: [String] = []
    private var turnClock: TurnClock?
    private var stateIsNew = false
    private var stateSentAt: ContinuousClock.Instant?

    /// Callers of `respond(to:)` whose reply has not begun.
    private var waiting: [Sink] = []
    private var reply: Reply?
    /// A cancelled reply's remaining text is dropped until the service says it ended.
    private var discarding = false
    /// Replies asked for with `respond(to:)` and cancelled before they began. They are dropped
    /// when they begin.
    private var orphans = 0
    /// Why the session ended, when it ended on an error.
    private var failure: ModelError?
    /// When the request ended: the moment the model could start. For `firstTokenMilliseconds`.
    private var asked: ContinuousClock.Instant?
    /// After a reconnect: lines already handed out, which a repeated reply must not hand out again.
    private var alreadyOut: [String] = []
    /// What was written and what ran, for a service that forgets on reconnect.
    private var history: [String] = []

    /// Half a second of audio is kept from before speech was noticed.
    private static let prerollSamples = 8_000
    private static let utteranceSamples = 16_000 * 30
    private static let backoff: [Duration] = [.zero, .milliseconds(500), .seconds(1), .seconds(2), .seconds(4)]

    init(
        settings: ModelSettings, provider: any LiveProvider, keys: any ModelKeyStore, connector: any LiveConnector,
        inbox: AsyncStream<Message>.Continuation, events: AsyncThrowingStream<LiveEvent, any Error>.Continuation
    ) {
        self.settings = settings
        self.provider = provider
        self.keys = keys
        self.connector = connector
        self.inbox = inbox
        self.events = events
        codec = provider.codec(settings: settings)
        streaming = settings.live.streaming == .always
        lastActivity = clock.now
        lastPing = clock.now
    }

    func handle(_ message: Message) async {
        guard !stopped else {
            if case .turn(_, let sink) = message { sink.finish(throwing: failure ?? .interrupted) }
            return
        }
        switch message {
        case .start:
            await connectIfNeeded()
        case .input(let input):
            await connectIfNeeded()
            if !stopped { await take(input) }
        case .turn(let turn, let sink):
            await connectIfNeeded()
            guard !stopped else { return sink.finish(throwing: failure ?? .interrupted) }
            await take(turn, sink)
        case .cancel:
            await cancelReply(byService: false)
            for sink in waiting { Self.finish(sink, .cancelled) }
            orphans += waiting.count
            waiting = []
        case .stop:
            shutDown(throwing: nil)
        case .socket(let number, let text):
            guard number == connection else { return }
            for signal in codec.decode(text) { await take(signal) }
        case .closed(let number, let error):
            guard number == connection else { return }
            await connectionLost(error)
        case .tick:
            await tick()
        }
    }

    // MARK: Input

    private func take(_ input: LiveInput) async {
        switch input {
        case .audio(let samples):
            guard streaming else {
                preroll.append(samples)
                var held = preroll.reduce(0) { $0 + $1.count }
                while held > Self.prerollSamples, let first = preroll.first {
                    held -= first.count
                    preroll.removeFirst()
                }
                return
            }
            remember(samples)
            await send(.audio(samples))
        case .frame(let newFrame):
            frame = newFrame
            frameIsNew = true
            await sendFrame(force: false)
        case .state(let map, let held, let time):
            (liveMap, heldKeys, turnClock) = (map, held, time)
            stateIsNew = true
            await sendState(force: false)
        case .confirmed(let commands):
            history.append("Ran:\n" + commands.map { "\($0.line) -> \($0.result)" }.joined(separator: "\n"))
            await startStreaming()
            await sendFrame(force: true)
            stateIsNew = false
            await ask(stateText(confirmed: commands))
        case .speechStarted:
            speaking = true
            lastActivity = clock.now
            await cancelReply(byService: false)
            utterance = []
            utteranceEnded = false
            let held = preroll
            preroll = []
            await startStreaming()
            await send(.speechStarted)
            for samples in held {
                remember(samples)
                await send(.audio(samples))
            }
        case .speechEnded:
            speaking = false
            utteranceEnded = true
            lastActivity = clock.now
            asked = clock.now
            await send(.speechEnded)
        }
    }

    private func take(_ turn: TurnInput, _ sink: Sink) async {
        // A newer turn replaces the running reply, as in the turn-based engine.
        await cancelReply(byService: false)
        waiting.append(sink)
        if !turn.instruction.isEmpty { history.append("Request: \(turn.instruction)") }
        if !turn.confirmed.isEmpty {
            history.append("Ran:\n" + turn.confirmed.map { "\($0.line) -> \($0.result)" }.joined(separator: "\n"))
        }
        (liveMap, heldKeys, turnClock) = (turn.liveMap, turn.heldKeys, turn.clock ?? turnClock)
        stateIsNew = false
        await startStreaming()
        var carried: EncodedFrame?
        if let newFrame = turn.frame {
            frame = newFrame
            if provider.turnsCarryFrames {
                carried = newFrame
                frameIsNew = false
                frameSentAt = clock.now
            } else {
                frameIsNew = true
                await sendFrame(force: true)
            }
        }
        await ask(TurnText.render(turn), frame: carried)
    }

    private func ask(_ text: String, frame: EncodedFrame? = nil) async {
        lastActivity = clock.now
        asked = clock.now
        await send(.turn(text, frame))
    }

    private func remember(_ samples: [Int16]) {
        utterance += samples
        if utterance.count > Self.utteranceSamples { utterance.removeFirst(utterance.count - Self.utteranceSamples) }
    }

    private func startStreaming() async {
        lastActivity = clock.now
        guard !streaming else { return }
        streaming = true
        await sendState(force: true)
        await sendFrame(force: true)
    }

    private func sendFrame(force: Bool) async {
        guard let frame, frameIsNew, streaming || reply != nil else { return }
        let rate = min(settings.live.framesPerSecond, provider.maxFramesPerSecond)
        guard rate > 0 else { return }
        if !force, let frameSentAt, clock.now - frameSentAt < .seconds(1 / rate) { return }
        frameIsNew = false
        frameSentAt = clock.now
        await send(.frame(frame))
    }

    /// State is sent at most once a second: a busy app changes its live map far more often.
    private func sendState(force: Bool) async {
        guard stateIsNew, streaming else { return }
        if !force, let stateSentAt, clock.now - stateSentAt < .seconds(1) { return }
        stateIsNew = false
        stateSentAt = clock.now
        await send(.state(stateText(confirmed: [])))
    }

    private func stateText(confirmed: [ConfirmedCommand]) -> String {
        TurnText.render(TurnInput(
            instruction: "", frame: frame, liveMap: liveMap, confirmed: confirmed, heldKeys: heldKeys, clock: turnClock
        ))
    }

    // MARK: What the service says

    private func take(_ signal: LiveSignal) async {
        switch signal {
        case .ready:
            ready = true
            failures = 0
            openedAt = clock.now
            events.yield(.connected)
            if everReady { await resume() }
            everReady = true
            let held = queue
            queue = []
            for action in held { await send(action) }
        case .speechStarted:
            events.yield(.speechStarted)
            lastActivity = clock.now
            await cancelReply(byService: true)
        case .speechStopped:
            events.yield(.speechEnded)
            lastActivity = clock.now
            asked = clock.now
            utteranceEnded = true
        case .heard(let text):
            history.append("The person said: \(text)")
            events.yield(.heard(text))
        case .replyStarted:
            if orphans > 0 {
                orphans -= 1
                discarding = true
                await send(.cancelReply(byService: false))
                return
            }
            discarding = false
            // After a reconnect the service begins the reply anew; here it is the same reply.
            guard reply == nil else { return }
            var started = Reply()
            started.sink = waiting.isEmpty ? nil : waiting.removeFirst()
            reply = started
            utterance = []
            utteranceEnded = false
            lastActivity = clock.now
            if started.sink == nil { events.yield(.replyStarted) }
        case .text(let text):
            guard !discarding, reply != nil else { return }
            if reply?.firstToken == nil, let asked { reply?.firstToken = Self.milliseconds(clock.now - asked) }
            for line in reply?.assembler.add(text) ?? [] { emit(line) }
        case .replyEnded(let end, var usage):
            guard !discarding else {
                discarding = false
                return
            }
            guard reply != nil else { return }
            // A reply that ended on its own may lack a final line break. One that was cut off
            // or refused may hold half a command, which must not run.
            if end == .completed, let line = reply?.assembler.finish() { emit(line) }
            usage.firstTokenMilliseconds = reply?.firstToken
            finishReply(end, usage)
        case .failed(let message):
            shutDown(throwing: ModelError.failed(Wire.scrub(message, key: key)))
        case .reconnect:
            // The service closes the connection itself once it has said this; `connectionLost`
            // opens the next one.
            break
        case .sessionEnded:
            await replaceConnection()
        }
    }

    private func emit(_ line: String) {
        if let expected = alreadyOut.first {
            if expected == line {
                alreadyOut.removeFirst()
                return
            }
            alreadyOut = []
        }
        reply?.lines.append(line)
        deliver(.commandLine(line))
    }

    private func deliver(_ event: ModelEvent) {
        if let sink = reply?.sink { sink.yield(event) } else { events.yield(.reply(event)) }
    }

    private func finishReply(_ end: ReplyEnd, _ usage: Usage) {
        guard let finished = reply else { return }
        deliver(.usage(usage))
        deliver(.replyEnded(end))
        finished.sink?.finish()
        if !finished.lines.isEmpty { history.append("You wrote:\n" + finished.lines.joined(separator: "\n")) }
        if history.count > 24 { history.removeFirst(history.count - 24) }
        reply = nil
        alreadyOut = []
        asked = nil
        lastActivity = clock.now
    }

    /// Ends the running reply here and now; what the service still sends of it is dropped.
    private func cancelReply(byService: Bool) async {
        guard reply != nil else { return }
        var usage = Usage()
        usage.firstTokenMilliseconds = reply?.firstToken
        finishReply(.cancelled, usage)
        discarding = true
        await send(.cancelReply(byService: byService))
    }

    private static func finish(_ sink: Sink, _ end: ReplyEnd) {
        sink.yield(.usage(Usage()))
        sink.yield(.replyEnded(end))
        sink.finish()
    }

    // MARK: The connection

    private func connectIfNeeded() async {
        if socket == nil, retryAt == nil { await connect() }
    }

    private func connect() async {
        retryAt = nil
        connection += 1
        ready = false
        let number = connection
        do {
            key = try keys.read(provider: settings.choice.provider)
            guard let key, !key.isEmpty else { throw ModelError.missingKey(provider: settings.choice.provider) }
            let request = try provider.connection(model: settings.choice.model, key: key)
            let opened = try await connector.connect(request)
            socket = opened
            lastPing = clock.now
            Task { [inbox] in
                do {
                    while let text = try await opened.receive() { inbox.yield(.socket(number, text)) }
                    inbox.yield(.closed(number, nil))
                } catch {
                    inbox.yield(.closed(number, error))
                }
            }
            let summary = history.isEmpty ? nil : "What happened so far in this session:\n" + history.joined(separator: "\n")
            for text in codec.open(summary: summary) { try await opened.send(text) }
        } catch {
            await connectionLost(error)
        }
    }

    private func connectionLost(_ error: (any Error)?) async {
        socket?.close()
        socket = nil
        ready = false
        connection += 1
        // A refused key or a wrong model does not get better by asking again.
        if let error {
            let hopeless = switch error {
            case ModelError.rejected(let status, _): (400..<500).contains(status) && status != 429
            case ModelError.missingKey, ModelError.badSetting, is KeyStoreError: true
            default: false
            }
            if hopeless { return shutDown(throwing: error) }
        }
        guard failures < Self.backoff.count else {
            return shutDown(throwing: error ?? ModelError.interrupted)
        }
        events.yield(.reconnecting)
        retryAt = clock.now + Self.backoff[failures]
        failures += 1
        if retryAt.map({ $0 <= clock.now }) ?? false { await connect() }
    }

    /// Opens a fresh connection in place of the current one: it is getting old, or the service
    /// ended its session.
    private func replaceConnection() async {
        socket?.close()
        socket = nil
        await connect()
    }

    /// After a reconnect to a service that kept nothing: the state, the frame and whatever was
    /// under way go again. A service that kept the session needs none of this.
    private func resume() async {
        guard !codec.continuesSession else { return }
        // Only a typed turn is kept from what waited for the connection: the audio is in
        // `utterance`, and the state and the frame go again below.
        orphans = 0
        queue.removeAll { if case .turn = $0 { false } else { true } }
        stateIsNew = true
        frameIsNew = frame != nil
        await sendState(force: true)
        await sendFrame(force: true)
        if let running = reply {
            // Lines already handed out stay handed out. The model is told which, and asked to
            // carry on; should it write them again all the same, `emit` drops them.
            alreadyOut = running.lines
            reply?.assembler.reset()
            let lines = running.lines.isEmpty ? "(none)" : running.lines.joined(separator: "\n")
            await send(.turn("""
                The connection dropped while you were replying. These lines of your reply arrived \
                and have run or are running:
                \(lines)
                Carry on from there. Do not write those lines again.
                """, nil))
        } else if !utterance.isEmpty {
            let audio = utterance
            await send(.speechStarted)
            await send(.audio(audio))
            if utteranceEnded { await send(.speechEnded) }
        }
    }

    private func tick() async {
        let now = clock.now
        if let retryAt, retryAt <= now { await connect() }
        if settings.live.streaming == .whileAsking, streaming, !speaking, reply == nil, waiting.isEmpty,
           now - lastActivity > .seconds(settings.live.lingerSeconds) {
            streaming = false
            utterance = []
        }
        await sendFrame(force: false)
        await sendState(force: false)
        guard ready, let socket else { return }
        if now - lastPing > .seconds(20) {
            lastPing = now
            do { try await socket.ping() } catch { inbox.yield(.closed(connection, error)) }
        }
        if let openedAt, now - openedAt > .seconds(provider.connectionLimitSeconds),
           reply == nil, !speaking, waiting.isEmpty {
            await replaceConnection()
        }
    }

    private func send(_ action: LiveAction) async {
        guard ready, let socket else {
            queue.append(action)
            // At most half a minute of audio waits for a connection.
            let audio = queue.indices.filter { if case .audio = queue[$0] { true } else { false } }
            if audio.count > 3000, let oldest = audio.first { queue.remove(at: oldest) }
            return
        }
        do {
            for text in codec.encode(action) { try await socket.send(text) }
        } catch {
            inbox.yield(.closed(connection, error))
        }
    }

    private func shutDown(throwing error: (any Error)?) {
        guard !stopped else { return }
        stopped = true
        socket?.close()
        socket = nil
        failure = error.map { Self.scrubbed($0, key: key) }
        if let running = reply {
            if let failure { running.sink?.finish(throwing: failure) } else { finishReply(.cancelled, Usage()) }
        }
        for sink in waiting {
            if let failure { sink.finish(throwing: failure) } else { Self.finish(sink, .cancelled) }
        }
        waiting = []
        reply = nil
        events.finish(throwing: failure)
        inbox.finish()
    }

    /// Every error leaves the module as a `ModelError` whose text holds no key.
    private static func scrubbed(_ error: any Error, key: String?) -> ModelError {
        switch error {
        case ModelError.rejected(let status, let message): .rejected(status: status, message: Wire.scrub(message, key: key))
        case ModelError.failed(let message): .failed(Wire.scrub(message, key: key))
        case let error as ModelError: error
        case let error as KeyStoreError: .failed(error.description)
        default: ModelError.reaching(error, key: key) ?? .failed(Wire.scrub(error.localizedDescription, key: key))
        }
    }

    private static func milliseconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
    }
}
