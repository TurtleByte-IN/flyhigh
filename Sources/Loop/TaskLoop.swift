import Clocks
import Commands
import CoreGraphics
import Foundation
import Hands
import Model
import Safety

/// The engine a task runs on and how it is driven.
public struct LoopModel: Sendable {
    public var engine: any ModelEngine
    public var settings: LoopSettings
    /// The same for two readings of the same model settings: an engine made ahead of a task is
    /// used for it only while this has not changed.
    public var identity: String

    public init(engine: any ModelEngine, settings: LoopSettings, identity: String = "") {
        self.engine = engine
        self.settings = settings
        self.identity = identity
    }
}

/// Everything a task is carried out with. The loop names no provider, no framework and no
/// window: it is handed these.
public struct LoopParts: Sendable {
    public var eyes: any Eyes
    public var hands: any HandsPort
    public var surroundings: any Surroundings
    public var showing: any Showing
    /// The rules, read when a task starts, so a change in Settings counts from the next task.
    public var rules: @Sendable () -> any SafetyRules
    /// The engine and how it is driven, read when a task starts. One engine per task.
    public var model: @Sendable () throws -> LoopModel
    /// The microphone and speech to text, for a task taken by voice. `nil`: typed tasks only.
    public var ears: (any Ears)?

    public init(
        eyes: any Eyes, hands: any HandsPort, surroundings: any Surroundings, showing: any Showing,
        rules: @escaping @Sendable () -> any SafetyRules, model: @escaping @Sendable () throws -> LoopModel,
        ears: (any Ears)? = nil
    ) {
        self.eyes = eyes
        self.hands = hands
        self.surroundings = surroundings
        self.showing = showing
        self.rules = rules
        self.model = model
        self.ears = ears
    }
}

/// How one task is driven. Plain values, taken from the user's settings by whoever builds the loop.
public struct LoopSettings: Sendable, Equatable {
    /// The scale the chosen model writes coordinates in (`ModelChoice.coordinateScale`).
    public var scale = CoordinateScale.framePixels
    /// The provider, for the size of picture it takes. `nil` sets no limit.
    public var provider: ProviderID?
    /// How long FlyHigh keeps off after the user's own input (`HandsSettings`).
    public var quiet = QuietPeriods(pointerMilliseconds: 250, keyboardMilliseconds: 600, clickMilliseconds: 500)
    /// Whether FlyHigh moves the Mac's own pointer for everything.
    public var takesOverPointer = false
    /// How long a turn waits for the screen to show what the last action did. A still screen
    /// sends no frame, so this is the most a turn waits when an action changed nothing.
    public var framePatience = Duration.milliseconds(250)
    /// The most turns one task may take.
    public var longestTask = 120
    /// This many replies in a row without one command that could be read end the task.
    public var unreadableReplies = 3
    /// This many replies in a row ended by a refusal of the rules end the task.
    public var refusedReplies = 3

    public init() {}
}

/// What one turn spent its time on, for the bench. All on the uptime clock.
public struct TurnTiming: Sendable, Equatable {
    public var turn: Int
    /// The turn began: the last reply was over and nothing held the task back.
    public var began: Instant
    /// A spoken request: when its last sound reached the microphone. `nil` for a typed one
    /// and for a turn that only brings results.
    public var heard: Instant?
    /// The checks before anything is seen were through: permissions, prompts, a takeover.
    public var gated: Instant
    /// The live map was read.
    public var mapRead: Instant
    /// The frame arrived from the screen, and its picture was encoded.
    public var frameCaptured: Instant
    public var frameReady: Instant
    /// The loop had the frame in hand: later than `frameReady` when it waited for a new one.
    public var frameTaken: Instant
    /// The map's lines were written and the request was handed to the engine.
    public var asked: Instant
    /// The first line of the reply arrived.
    public var firstLine: Instant?
    /// The first action was judged and handed to the hands.
    public var firstHandedOver: Instant?
    /// The hands posted the first input or sent the first action.
    public var firstAction: Instant?
    public var lastAction: Instant?
    public var replyEnded: Instant?
    public var lines = 0
}

/// The loop: joins seeing, the model, the hands, the rules and the overlay, one task at a time.
///
/// One turn takes a frame and the live map, asks the model, and carries out the reply line by
/// line as it streams: the first line runs while the model still writes the second. Each line
/// is parsed by `Commands`, described to `Safety` with what is true at that moment, and then
/// run or refused through the hands. What ran goes back with the next frame, until the model
/// says the task is done, the user stops it, or a rule ends it.
///
/// This is the only place that turns a parsed command into an action.
public actor TaskLoop {
    /// Where the task stands, for the command bar. The newest states are kept for a reader
    /// that falls behind.
    public nonisolated let states: AsyncStream<TaskState>
    public nonisolated let timings: AsyncStream<TurnTiming>

    private let stateEvents: AsyncStream<TaskState>.Continuation
    private let timingEvents: AsyncStream<TurnTiming>.Continuation
    private let parts: LoopParts
    private let stopControl = StopControl()

    private var running: Task<Void, Never>?
    private var settings = LoopSettings()
    private var detector = TakeoverDetector(quietPeriods: LoopSettings().quiet)

    /// Why the reply being carried out must end now.
    private enum Interrupt { case stopped, takenOver }
    private var interrupt: Interrupt?
    private var paused = false
    private var resumeWaiter: CheckedContinuation<Void, Never>?
    private var promptWait: Task<Void, Never>?

    private enum PauseEnd { case elapsed, now, declined, cancelled }
    private var pauseWaiter: CheckedContinuation<PauseEnd, Never>?
    private var pauseTimer: Task<Void, Never>?
    /// Since when FlyHigh asks the user before sending, while it does.
    private var askedToSend: Instant?

    private var pump: Task<Void, Never>?
    /// What the action in flight, or paused before, uses.
    private var inFlight: InputUse?
    /// The engine made ahead of a task by `prepare()`.
    private var prepared: LoopModel?

    /// What a task was asked with.
    private enum Request: Sendable {
        case typed(String)
        /// Hearing turned the speech into this text: for the turn-based engine.
        case spoken(String, speechEnd: Instant?)
        /// The always-listening engine heard the request and began its reply.
        case heard(SpokenReply)
    }

    /// Listening for a spoken task, and while the task it gave runs.
    private struct Voice {
        let id = UUID()
        var model: LoopModel
        var listening: (any ListeningEngine)?
        var pushToTalk: Bool
        var hearing: Task<Void, Never>?
        var relay: Task<Void, Never>?
        /// What was understood of the request being heard, before a task.
        var heard = ""
        /// Between the start and the end of speech.
        var speaking = false
        /// When the running task began, and the request it came from with its final text, so
        /// that only what the user says after it can stop the task. A request whose speech
        /// began before the task is the task's own: its words count only once it carries on.
        var taskBegan = Instant.now
        var taskRequest: Int?
        var taskText: String?
    }

    /// The screen as the always-listening engine was shown it when speech started: a reply to
    /// that speech writes its coordinates against this picture.
    private struct HeardTurn: Sendable {
        var map: SeenMap
        var frame: SeenFrame
    }

    /// A reply of the always-listening engine to something the user said.
    private struct SpokenReply: Sendable {
        var stream: AsyncThrowingStream<ModelEvent, any Error>
        var seen: Task<HeardTurn?, Never>?
        var speechEnd: Instant?
    }

    private var voice: Voice?
    /// Being made: the frame and map of the speech under way.
    private var heardTurn: Task<HeardTurn?, Never>?
    /// Where a reply to speech is fed while it streams.
    private var spokenSink: AsyncThrowingStream<ModelEvent, any Error>.Continuation?
    /// A reply to speech that began while a turn of the task was still under way.
    private var pendingSpoken: SpokenReply?
    /// The user has spoken during a task and the engine's reply to it has not begun.
    private var awaitingSpoken = false
    private var spokenWaiter: CheckedContinuation<SpokenReply?, Never>?
    private var spokenTimer: Task<Void, Never>?
    private var lastSpeechEnd: Instant?
    /// The task is being replaced by the same request carried on: its end is not shown.
    private var restarting = false
    /// How the running task ends whatever its turns say: hearing or the connection failed.
    private var abort: TaskState?

    public init(parts: LoopParts) {
        self.parts = parts
        (states, stateEvents) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(64))
        (timings, timingEvents) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(256))
    }

    // MARK: - From outside

    public var isRunning: Bool { running != nil }
    public var isListening: Bool { voice != nil }

    /// Opens the overlay and the screen and readies the engine ahead of a task, so the first
    /// turn does not wait for them: call it when the command field opens. `standDown()`
    /// undoes it.
    ///
    /// The screen is not opened while macOS's screen recording question may be due: its alert
    /// takes the keyboard, and a space typed into it opens System Settings, which then gets
    /// the rest of the task. Capture opens when the task is sent instead (FLY-57).
    public func prepare() async {
        guard running == nil, prepared == nil, let model = try? parts.model() else { return }
        prepared = model
        // Through Claude Code this starts the program; a live engine opens its connection.
        (model.engine as? TurnEngine)?.warmUp()
        (model.engine as? any ListeningEngine)?.start()
        await parts.showing.open()
        guard !parts.eyes.questionMayBeDue else { return }
        try? await parts.eyes.open(longEdge: longEdge(for: model.settings.provider))
    }

    /// Stops seeing the screen and drops the engine when no task came of `prepare()`.
    public func standDown() async {
        guard running == nil, voice == nil else { return }
        (prepared?.engine as? any ListeningEngine)?.stop()
        prepared = nil
        await parts.eyes.close()
    }

    /// Starts a task. A task still running is stopped first, and listening ends.
    public func start(_ instruction: String) async {
        await endVoice()
        await begin(.typed(instruction))
    }

    private func begin(_ request: Request) async {
        if let running {
            restarting = true
            await stop(.stopButton)
            await running.value
            restarting = false
        }
        stopControl.reset()
        interrupt = nil
        paused = false
        abort = nil
        running = Task { await self.run(request) }
    }

    /// Stops everything: the reply is dropped and every key and button is let go. While only
    /// listening, listening ends.
    public func stop(_ reason: StopReason = .stopButton) async {
        guard running != nil else {
            if voice != nil {
                await endVoice()
                emit(.stopped)
            }
            return
        }
        stopControl.stop(reason)
        interrupt = .stopped
        pump?.cancel()
        // A reply to speech streams outside the turn: the engine itself stops writing it.
        voice?.listening?.cancel()
        promptWait?.cancel()
        endPause(.cancelled)
        await parts.hands.stop()
        resumeWaiter?.resume()
        resumeWaiter = nil
        settleSpoken(nil)
    }

    /// The Pause button: the same as the user taking over.
    public func pause() async {
        await takeOver()
    }

    /// Carries on after the user took over.
    public func resume() {
        guard paused else { return }
        paused = false
        resumeWaiter?.resume()
        resumeWaiter = nil
    }

    /// Ends a safety pause now, or answers yes when FlyHigh asks before sending: the action
    /// goes ahead.
    public func confirmNow() {
        endPause(.now)
    }

    /// Answers no when FlyHigh asks before sending: nothing is sent, the draft stays where it
    /// was written, and the model is told, as for a refusal. Does nothing at any other time.
    public func declineSend() {
        guard askedToSend != nil else { return }
        endPause(.declined)
    }

    /// Takes in one input of the user's own. Escape twice within a second stops everything;
    /// input that needs what FlyHigh is using hands the task back to the user.
    public func noteUser(_ event: UserEvent) async {
        guard running != nil else { return }
        if event.kind == .escape, stopControl.escapePressed(at: event.at) {
            await stop(.escapePressedTwice)
            return
        }
        let kind: Safety.UserInput.Kind = switch event.kind {
        case .pointerMoved(let dx, let dy): .pointerMoved(dx: dx, dy: dy)
        case .click: .click
        case .scroll: .scroll
        case .key, .escape: .key
        }
        let taken = detector.record(Safety.UserInput(kind, at: event.at))
        if let inFlight, taken.contains(inFlight) { await takeOver() }
    }

    // MARK: - A task

    private func emit(_ state: TaskState) {
        stateEvents.yield(state)
    }

    private func longEdge(for provider: ProviderID?) -> @Sendable (Int, Int, Int) -> Int {
        { width, height, wanted in FrameLimits.longEdge(for: provider, nativeWidth: width, nativeHeight: height, wanted: wanted) }
    }

    private func run(_ request: Request) async {
        emit(.working(status: ""))
        let end = await carryOut(request)
        // Whatever ended the task, nothing stays held.
        await parts.hands.stop()
        await parts.showing.pointer(.hidden)
        await parts.eyes.close()
        running = nil
        if restarting { return }
        // A spoken task takes the microphone for as long as it runs, and no longer.
        await endVoice(closingEyes: false)
        emit(abort ?? end)
        abort = nil
    }

    private static func missing(_ permissions: [Permission]) -> TaskFailure {
        let names = permissions.map { $0 == .screenRecording ? "Screen Recording" : "Accessibility" }
        return TaskFailure(
            .permissionLost,
            "FlyHigh is no longer allowed \(names.joined(separator: " and ")). Allow it in System Settings, "
                + "under Privacy & Security, then try again."
        )
    }

    /// Holds the task while the user has it, and ends it when it was stopped. Returns the state
    /// the task ends in, or `nil` to go on, and what the model is told about the wait.
    private func gate(_ notes: inout [ConfirmedCommand]) async -> TaskState? {
        while true {
            if stopControl.stopped != nil { return .stopped }
            guard paused else { return nil }
            emit(.takenOver)
            await parts.showing.pointer(.paused)
            if paused { await withCheckedContinuation { resumeWaiter = $0 } }
            interrupt = interrupt == .takenOver ? nil : interrupt
            notes.append(ConfirmedCommand(
                line: "note", result: "The user took over for a while and has handed back. Use the new frame."
            ))
            emit(.working(status: ""))
        }
    }

    /// What is checked before a frame goes to the model: the permissions, and the permission
    /// prompts on screen. Reading the window list costs about 3 ms, so the checks run while the
    /// frame is being taken, not before it.
    private struct Checks: Sendable {
        var missing: [Permission]
        var prompts: PromptsShowing
    }

    private enum Checked { case goOn, again, end(TaskState) }

    /// Ends the task when a permission is gone. While macOS asks for a permission, tells the
    /// user and waits until they have answered it, however long that is: the turn then starts
    /// again with a new frame.
    private func settle(_ checks: Checks, _ notes: inout [ConfirmedCommand]) async -> Checked {
        if !checks.missing.isEmpty { return .end(.failed(Self.missing(checks.missing))) }
        guard checks.prompts != .none else { return .goOn }
        // Never answered by FlyHigh, and never waited out: only the user ends this.
        emit(.waitingForPrompt(
            reason: PermissionPrompts.reason(for: checks.prompts) ?? Self.promptReason,
            words: parts.surroundings.promptWords()
        ))
        await parts.showing.pointer(.waiting)
        let surroundings = parts.surroundings
        let wait = Task { _ = try? await surroundings.whenPromptsClear() }
        promptWait = wait
        await wait.value
        promptWait = nil
        if stopControl.stopped != nil { return .end(.stopped) }
        notes.append(ConfirmedCommand(
            line: "note",
            result: "macOS asked the user for a permission and the user answered it. Use the new frame."
        ))
        emit(.working(status: ""))
        return .again
    }

    private static let promptReason = "macOS is asking for a permission. Answer it yourself; FlyHigh waits."

    private static func seconds(_ instant: Instant) -> Double {
        Double(instant.nanoseconds) / 1e9
    }

    private func carryOut(_ request: Request) async -> TaskState {
        let rules = parts.rules()
        let engine: any ModelEngine
        do {
            var model = try voice?.model ?? parts.model()
            if voice != nil {
                // Listening opened the engine that hears the user: one engine per task.
            } else if let prepared, prepared.identity == model.identity {
                model = prepared
            } else if prepared != nil {
                // The settings changed since the command field opened: the screen was opened
                // for another model's picture size.
                await parts.eyes.close()
            }
            prepared = nil
            engine = model.engine
            settings = model.settings
        } catch {
            prepared = nil
            return .failed(TaskFailure(error))
        }
        detector = TakeoverDetector(quietPeriods: settings.quiet)

        // The overlay first: the screen stream leaves out only windows that exist when it starts.
        await parts.showing.open()
        do {
            try await parts.eyes.open(longEdge: longEdge(for: settings.provider))
        } catch {
            return .failed(Self.failure(error))
        }

        var task = Progress()
        var spoken: SpokenReply?
        var heard: Instant?
        switch request {
        case .typed(let text): task.request = text
        case .spoken(let text, let speechEnd):
            task.request = text
            heard = speechEnd
        case .heard(let reply):
            spoken = reply
            heard = reply.speechEnd
        }
        for turn in 1...settings.longestTask {
            let began = Instant.now
            if let end = await gate(&task.confirmed) { return end }
            let gated = Instant.now
            let surroundings = parts.surroundings
            let checking = Task.detached {
                Checks(missing: surroundings.missingPermissions(), prompts: surroundings.prompts())
            }

            // A reply to speech is written against the screen the engine was shown as the user
            // began to speak. Any other turn takes the screen as it is now.
            if spoken == nil { spoken = await nextSpoken() }
            let shown = await spoken?.seen?.value
            let map = if let shown { shown.map } else { await parts.hands.map() }
            let mapRead = Instant.now
            await parts.showing.secure(map.secureFrames)
            do {
                try await parts.eyes.follow(map.app)
            } catch {
                return .failed(Self.failure(error))
            }
            let frame: SeenFrame
            do {
                frame = if let shown { shown.frame } else {
                    try await frameWithoutOwnWindows(after: task.lastAction, masking: map.secureFrames)
                }
            } catch let failure as TaskFailure {
                return .failed(failure)
            } catch {
                return .failed(TaskFailure(.screen, "FlyHigh could not see the screen."))
            }
            switch await settle(checking.value, &task.confirmed) {
            case .end(let state): return state
            case .again:
                // The model is sent the screen as it is now that the prompt is gone: the newest
                // frame may still show it.
                task.lastAction = .now
                // What the engine was replying to is no longer on the screen.
                if spoken != nil { (engine as? any ListeningEngine)?.cancel() }
                spoken = nil
                continue
            case .goOn: break
            }
            let frameTaken = Instant.now

            // One mapping for everything of this frame, in the numbers the model writes.
            let space = settings.scale.space(pixelWidth: frame.pixelWidth, pixelHeight: frame.pixelHeight)
            let mapping = FrameMapping(
                pixelWidth: space.width, pixelHeight: space.height, displayFrame: frame.screenRect,
                capturedAt: frame.captured
            )
            let lines = await parts.hands.lines(of: map, in: mapping)
            await parts.hands.beginReply(mapping: mapping, shown: map)
            let input = TurnInput(
                instruction: task.request ?? "",
                frame: EncodedFrame(
                    data: frame.data, mediaType: frame.mediaType, pixelWidth: frame.pixelWidth,
                    pixelHeight: frame.pixelHeight, capturedAt: Self.seconds(frame.captured)
                ),
                liveMap: lines, confirmed: task.confirmed, heldKeys: task.held,
                clock: TurnClock(now: Date(), monotonicSeconds: Self.seconds(.now), roundTripMilliseconds: task.roundTrip)
            )
            // Stop or Pause may have come while the frame was taken: there is no running reply
            // for them to drop yet, so a reply asked for now would be waited on for good.
            if interrupt != nil {
                _ = await parts.hands.finishReply()
                if interrupt == .stopped || stopControl.stopped != nil { return .stopped }
                continue
            }
            let replies: AsyncThrowingStream<ModelEvent, any Error>
            if let reply = spoken, let listening = engine as? any ListeningEngine {
                // The engine is already replying; it learns what ran since its last reply.
                if !task.confirmed.isEmpty { listening.send(.confirmed(task.confirmed)) }
                replies = reply.stream
            } else {
                replies = engine.respond(to: input)
            }
            spoken = nil
            task.request = nil
            task.confirmed = []

            var timing = TurnTiming(
                turn: turn, began: began, gated: gated, mapRead: mapRead, frameCaptured: frame.captured, frameReady: frame.ready,
                frameTaken: frameTaken, asked: .now
            )
            timing.heard = heard
            heard = nil
            var reply = Reply()
            let mapped = map.app
            for await item in pumped(replies) {
                switch item {
                case .event(.commandLine(let line)):
                    // A line already on its way when the user took over or stopped is dropped
                    // with the rest of the reply.
                    guard interrupt == nil else { break }
                    if timing.firstLine == nil {
                        timing.firstLine = .now
                        task.roundTrip = Instant.now.milliseconds(since: timing.asked)
                    }
                    timing.lines += 1
                    await handle(line, mapping: mapping, rules: rules, task: &task, reply: &reply, timing: &timing)
                    if reply.isOver || interrupt != nil { pump?.cancel() }
                case .event(.replyEnded(let end)):
                    reply.end = end
                case .event(.usage):
                    break
                case .failed(let error):
                    reply.error = error
                }
                if reply.isOver || interrupt != nil { break }
            }
            pump?.cancel()
            pump = nil
            timing.replyEnded = .now
            timingEvents.yield(timing)
            let released = await parts.hands.finishReply()
            if reply.failed {
                task.held = []
                if !released.isEmpty, let last = task.confirmed.indices.last {
                    task.confirmed[last].result += " Released: \(released.joined(separator: ", "))."
                }
            }
            task.lastAction = timing.lastAction ?? task.lastAction

            if interrupt == .stopped || stopControl.stopped != nil { return .stopped }
            // A completion summary such as "Done" must not replace the answer to a question.
            if let done = reply.done { return .finished(summary: task.said ?? done ?? "") }
            if interrupt == .takenOver { continue }
            if let error = reply.error { return .failed(TaskFailure(error)) }
            if case .blocked(let reason) = reply.end {
                return .failed(TaskFailure(.provider, reason.isEmpty ? "The model declined this task." : "The model declined this task: \(reason)"))
            }
            if reply.handsFailed, let mapped, !parts.surroundings.isRunning(mapped) {
                return .failed(TaskFailure(.appQuit, "\(mapped.name ?? "The app") quit while FlyHigh was working in it."))
            }

            if reply.refusal == nil, task.status {
                task.status = false
                emit(.working(status: ""))
            }
            // A reply cut short because the user began to speak was not the model's fault.
            if reply.end != .cancelled {
                task.unreadable = reply.read == 0 ? task.unreadable + 1 : 0
            }
            if task.unreadable >= settings.unreadableReplies {
                return .failed(TaskFailure(
                    .notCommands, "The model did not answer in commands FlyHigh understands. Try again, or choose another model in Settings."
                ))
            }
            task.refused = reply.refusal != nil ? task.refused + 1 : 0
            if task.refused >= settings.refusedReplies, let reason = reply.refusal {
                return .failed(TaskFailure(.refused, reason))
            }
        }
        return .failed(TaskFailure(.tooLong, "The task took more steps than FlyHigh allows for one task. Ask again for what is left."))
    }

    private static func failure(_ error: EyesError) -> TaskFailure {
        switch error {
        case .notPermitted: missing([.screenRecording])
        case .sharedAppNotRunning(let name):
            TaskFailure(.screen, "\(name) is the app you chose to share, and it is not running. Open it, or change the choice in Settings, under Privacy.")
        case .failed(let message): TaskFailure(.screen, "FlyHigh could not see the screen: \(message)")
        }
    }

    /// A frame for the model. None is given out while FlyHigh's own windows could be in it:
    /// the screen stream starts leaving them out about half a second after the first appears.
    private func frameWithoutOwnWindows(after: Instant?, masking: [CGRect]) async throws -> SeenFrame {
        var after = after
        let began = Instant.now
        while true {
            let frame: SeenFrame
            do {
                frame = try await parts.eyes.frame(after: after, patience: settings.framePatience, masking: masking)
            } catch {
                throw Self.failure(error)
            }
            if parts.eyes.ownWindowsHidden { return frame }
            guard Instant.now.milliseconds(since: began) < 3000 else {
                throw TaskFailure(.ownWindowsVisible, "FlyHigh could not keep its own windows out of the picture, so it sent nothing.")
            }
            try? await Task.sleep(for: .milliseconds(50))
            after = .now
        }
    }

    // MARK: - A reply

    private struct Progress {
        var request: String?
        var confirmed: [ConfirmedCommand] = []
        var held: [String] = []
        var said: String?
        var lastAction: Instant?
        var roundTrip: Double?
        var unreadable = 0
        var refused = 0
        /// The command bar shows why a rule refused.
        var status = false
        /// Where FlyHigh's own pointer is, once it has been somewhere.
        var pointer: CGPoint?
        /// A `confirm` line of the model, waiting for its click.
        var modelPause: (target: Target, milliseconds: Int)?
    }

    private struct Reply {
        var ran = 0
        /// Lines the grammar could read, run or not.
        var read = 0
        var failed = false
        /// The hands could not do a line: the app may be gone.
        var handsFailed = false
        var refusal: String?
        var prompted = false
        /// Set by `done`; the inner value is its summary.
        var done: String??
        var end: ReplyEnd?
        var error: (any Error)?

        var isOver: Bool { failed || done != nil }
    }

    private enum Pumped: Sendable {
        case event(ModelEvent)
        case failed(any Error)
    }

    /// The reply's events, through a stream that ends the moment the reply is dropped.
    private func pumped(_ reply: AsyncThrowingStream<ModelEvent, any Error>) -> AsyncStream<Pumped> {
        let (stream, continuation) = AsyncStream<Pumped>.makeStream()
        pump = Task {
            do {
                for try await event in reply {
                    if Task.isCancelled { break }
                    continuation.yield(.event(event))
                }
            } catch {
                if !Task.isCancelled { continuation.yield(.failed(error)) }
            }
            continuation.finish()
        }
        return stream
    }

    static let drawingVerbs: Set<String> = ["line", "box", "circle", "arc", "polyline", "label", "platter", "clear"]

    private static func result(_ result: ActionResult) -> String {
        if let failure = result.failure { return "failed (\(failure.kind.rawValue)): \(failure.message)" }
        return result.isUnconfirmed ? "sent, not confirmed by the app" : "ok"
    }

    /// Carries out one line of the reply and records what came of it.
    private func handle(
        _ line: String, mapping: FrameMapping, rules: any SafetyRules, task: inout Progress, reply: inout Reply,
        timing: inout TurnTiming
    ) async {
        func record(_ result: String) {
            task.confirmed.append(ConfirmedCommand(line: line, result: result))
        }
        func refuse(_ reason: String) async {
            await parts.hands.refuse(line: line, reason: reason)
            reply.failed = true
            record("failed (refused): \(reason)")
        }
        func hand(_ command: Command?) async -> ActionResult {
            if timing.firstHandedOver == nil { timing.firstHandedOver = .now }
            let result = await parts.hands.run(line: line, command: command)
            if timing.firstAction == nil { timing.firstAction = result.started ?? result.finished }
            timing.lastAction = result.finished
            if result.failure != nil {
                reply.failed = true
                reply.handsFailed = command != nil
            } else {
                reply.ran += 1
            }
            record(Self.result(result))
            return result
        }

        if let verb = CommandParser.verb(of: line), Self.drawingVerbs.contains(verb) {
            reply.read += 1
            do {
                try await parts.showing.draw(line: line, mapping: mapping, elements: (await parts.hands.map()).elements)
                reply.ran += 1
                record("ok")
            } catch {
                await refuse((error as? DrawingRefusal)?.message ?? "This drawing line could not be read.")
            }
            return
        }

        let command: Command
        switch CommandParser.parse(line) {
        case .blank: return
        case .rejected:
            _ = await hand(nil)
            return
        case .command(let parsed): command = parsed
        }
        reply.read += 1

        guard case .acts(let use) = Proposal.need(of: command, takesOverPointer: settings.takesOverPointer) else {
            switch command {
            case .confirm(let milliseconds, let target):
                // The loop owns every pause, so the line is kept for its click and the rules
                // decide how long the pause is.
                task.modelPause = (target, Int(milliseconds))
                reply.ran += 1
                record("ok")
            case .confirmCancel:
                task.modelPause = nil
                reply.ran += 1
                record("ok")
            default:
                if case .say(let text) = command { task.said = text }
                let result = await hand(command)
                if result.failure == nil {
                    if case .done(let summary) = command { reply.done = .some(summary) }
                    if command == .release || command.kind == .done { task.held = [] }
                }
            }
            return
        }

        if stopControl.stopped != nil { return }
        if detector.userHolds(use, at: .now) {
            await takeOver()
            reply.failed = true
            record("failed (interrupted): The user is using the Mac. Nothing was done.")
            return
        }

        let map = await parts.hands.map()
        // Safety judges an `open` by where it leads: a `.command` file opens in Terminal.
        var opens: SeenApp?
        if case .open(let target) = command { opens = await parts.surroundings.appOpening(target) }
        guard let proposal = Proposal(
            command, mapping: mapping, map: map, held: task.held, pointer: task.pointer, opens: opens,
            surroundings: parts.surroundings
        ) else { return }
        // The user may have taken over, or stopped everything, while the line was read and
        // judged: nothing runs after that.
        if interrupt != nil {
            reply.failed = true
            record("failed (interrupted): The user took over before this step. Nothing was done.")
            return
        }

        // A permission prompt stops the task where it is. The gate tells the user and waits.
        if proposal.action.prompts != .none {
            reply.prompted = true
            await refuse(
                "macOS is asking the user for a permission, and FlyHigh never answers that. "
                    + "Nothing was done. You are sent a new frame once the user has answered."
            )
            return
        }

        var modelPause: Int?
        if case .click(let target, _, _) = command, let pending = task.modelPause {
            if pending.target == target { modelPause = pending.milliseconds }
            task.modelPause = nil
        }
        let verdict = rules.verdict(for: proposal.action, modelPauseMilliseconds: modelPause)
        switch verdict {
        case .allow:
            break
        case .refuse(let reason):
            reply.refusal = reason
            task.status = true
            emit(.working(status: reason))
            await refuse(reason)
            return
        case .confirm, .askToSend:
            // The feather goes to where the click will land and waits there.
            if case .click(let target, _, _) = command {
                let move = Command.move(to: target, speed: nil)
                let moved = await parts.hands.run(line: move.line, command: move)
                if let failure = moved.failure {
                    reply.failed = true
                    reply.handsFailed = true
                    record(Self.result(ActionResult(failure: failure)))
                    return
                }
            }
            inFlight = use
            let end: PauseEnd
            if case .confirm(let reason, let milliseconds) = verdict {
                // A stop or a takeover while the pointer moved found no countdown to end, so
                // none starts: the user has the Mac.
                if interrupt == nil {
                    let until = Instant(nanoseconds: Instant.now.nanoseconds + UInt64(max(milliseconds, 0)) * 1_000_000)
                    emit(.pausing(reason: reason, until: until))
                    await parts.showing.pointer(.waiting)
                    end = interrupt == nil ? await pause(until: until) : .cancelled
                } else {
                    end = .cancelled
                }
            } else {
                // Sending waits for the user's yes, with no deadline. What was written stays
                // where it is meanwhile, for the user to read there. Nothing awaits between the
                // question showing and the wait, so a yes given at once is not lost.
                await parts.showing.pointer(.waiting)
                askedToSend = .now
                emit(.askingToSend)
                // A stop or a takeover while the pointer moved found no wait to end.
                end = interrupt == nil ? await pause(until: nil) : .cancelled
                askedToSend = nil
            }
            inFlight = nil
            if end == .declined, interrupt == nil {
                let reason = Self.declinedReason
                reply.refusal = reason
                task.status = true
                emit(.working(status: reason))
                await refuse(reason)
                return
            }
            guard end != .cancelled, end != .declined, interrupt == nil else {
                reply.failed = true
                record("failed (interrupted): The pause before this step was cancelled. Nothing was done.")
                return
            }
            // The screen had the length of the pause to change.
            if parts.surroundings.prompts() != .none {
                reply.prompted = true
                await refuse("macOS is asking the user for a permission, and FlyHigh never answers that. Nothing was done.")
                return
            }
            emit(.working(status: ""))
        }

        inFlight = use
        let result = await hand(command)
        inFlight = nil
        if result.failure == nil {
            switch command {
            case .holdKey(let key): task.held.append(key.name)
            case .holdMouse(let button): task.held.append("mouse \(button.rawValue)")
            case .move, .click: task.pointer = proposal.point ?? task.pointer
            default: break
            }
        }
    }

    // MARK: - Waiting

    static let declinedReason = "The user said no, so the message was not sent. It stays where it was written."

    /// Waits until the deadline, or until the user ends the wait; with no deadline, only the
    /// user ends it.
    private func pause(until deadline: Instant?) async -> PauseEnd {
        await withCheckedContinuation { continuation in
            pauseWaiter = continuation
            guard let deadline else { return }
            let now = Instant.now
            let nanoseconds = deadline > now ? deadline.nanoseconds - now.nanoseconds : 0
            pauseTimer = Task {
                guard (try? await Task.sleep(nanoseconds: nanoseconds)) != nil else { return }
                self.endPause(.elapsed)
            }
        }
    }

    private func endPause(_ end: PauseEnd) {
        pauseTimer?.cancel()
        pauseTimer = nil
        pauseWaiter?.resume(returning: end)
        pauseWaiter = nil
    }

    /// Hands the task back to the user: what is running is dropped, everything held is let go,
    /// and nothing more happens until `resume()`.
    private func takeOver() async {
        guard running != nil, !paused, interrupt != .stopped else { return }
        paused = true
        interrupt = .takenOver
        pump?.cancel()
        voice?.listening?.cancel()
        endPause(.cancelled)
        await parts.hands.stop()
    }

    // MARK: - Voice

    /// How long a turn waits, after the user stopped speaking during a task, for the
    /// always-listening engine to begin its reply, before it goes on without one.
    static let spokenPatience = Duration.seconds(10)

    /// Starts listening for a spoken task: the microphone goes on and what is understood shows
    /// as `.listening`. With push to talk the request runs until `endTalking()`; otherwise it
    /// ends on a pause. The task it gives keeps the microphone until the task ends, so "stop"
    /// is heard; then the microphone goes off.
    ///
    /// On the turn-based engine the request's text starts the task. The always-listening engine
    /// is fed the sound and the moments speech starts and ends, and its reply to the speech is
    /// carried out as the task's first turn, through the same checks as any other.
    public func listen() async {
        guard running == nil, voice == nil else { return }
        guard let ears = parts.ears else {
            emit(.failed(TaskFailure(hearing: .microphoneMissing)))
            return
        }
        let model: LoopModel
        do {
            let chosen = try parts.model()
            if let prepared, prepared.identity == chosen.identity {
                model = prepared
            } else {
                (prepared?.engine as? any ListeningEngine)?.stop()
                model = chosen
            }
        } catch {
            emit(.failed(TaskFailure(error)))
            return
        }
        prepared = nil
        settings = model.settings
        let listening = model.engine as? any ListeningEngine
        (model.engine as? TurnEngine)?.warmUp()
        listening?.start()
        let session = Voice(model: model, listening: listening, pushToTalk: await ears.pushToTalk)
        voice = session
        emit(.listening(heard: ""))

        // As `prepare()` does for a typed task: the overlay, then the screen, so the first turn
        // does not wait for them. The engine that hears is also shown the screen as the user
        // begins to speak. Not while macOS's screen recording question may be due: its alert
        // would take the keyboard while the user speaks (FLY-57); the first turn opens it then.
        await parts.showing.open()
        if !parts.eyes.questionMayBeDue {
            do {
                try await parts.eyes.open(longEdge: longEdge(for: settings.provider))
            } catch {
                await voiceFailed(Self.failure(error), session: session.id)
                return
            }
        }
        guard voice?.id == session.id else { return }
        let heard = ears.hear(audio: listening != nil)
        voice?.hearing = Task { [weak self] in
            do {
                for try await item in heard { await self?.hear(item, session: session.id) }
            } catch {
                await self?.voiceFailed(TaskFailure(error), session: session.id)
            }
        }
        if let listening {
            let events = listening.events()
            voice?.relay = Task { [weak self] in
                do {
                    for try await event in events { await self?.live(event, session: session.id) }
                } catch {
                    await self?.voiceFailed(TaskFailure(error), session: session.id)
                }
            }
        }
        if session.pushToTalk { await ears.beginTalking() }
    }

    /// The request is over: the talk key came up, or the user pressed Run while listening.
    public func endTalking() async {
        guard running == nil, let voice else { return }
        if voice.pushToTalk {
            await parts.ears?.endTalking()
        } else if let listening = voice.listening {
            listening.send(.speechEnded)
        } else if !voice.heard.isEmpty {
            await startSpoken(voice.heard, request: nil, speechEnd: nil)
        }
    }

    /// Ends listening: the microphone goes off and the engine that heard is closed.
    private func endVoice(closingEyes: Bool = true) async {
        guard let session = voice else { return }
        voice = nil
        session.hearing?.cancel()
        session.relay?.cancel()
        session.listening?.stop()
        heardTurn?.cancel()
        heardTurn = nil
        spokenSink?.finish()
        spokenSink = nil
        settleSpoken(nil)
        if closingEyes, running == nil { await parts.eyes.close() }
    }

    /// Hearing failed, or the always-listening connection could not be kept: a task running
    /// ends with the reason, because "stop" could no longer be heard or the model no longer
    /// answers.
    private func voiceFailed(_ failure: TaskFailure, session: UUID) async {
        guard voice?.id == session else { return }
        if running != nil {
            abort = .failed(failure)
            await stop(.stopButton)
        } else {
            await endVoice()
            emit(.failed(failure))
        }
    }

    private func hear(_ heard: Heard, session: UUID) async {
        guard let current = voice, current.id == session else { return }
        switch heard {
        case .audio(let samples):
            current.listening?.send(.audio(samples))
        case .speechStarted:
            voice?.speaking = true
            guard let listening = current.listening else { return }
            // First the moment, so the engine starts streaming, then the screen it is to see.
            listening.send(.speechStarted)
            if running != nil { awaitingSpoken = true }
            heardTurn?.cancel()
            heardTurn = Task { await self.screen(for: listening) }
        case .speechEnded(let at):
            voice?.speaking = false
            lastSpeechEnd = at
            current.listening?.send(.speechEnded)
            if spokenWaiter != nil { startSpokenTimer() }
        case .phrase(let text, let isFinal, let request, let speechStart, let speechEnd):
            await phrase(text, isFinal: isFinal, request: request, speechStart: speechStart, speechEnd: speechEnd)
        }
    }

    private func phrase(_ text: String, isFinal: Bool, request: Int, speechStart: Instant?, speechEnd: Instant?) async {
        guard var session = voice else { return }
        guard running != nil else {
            if isFinal, SpokenStop.isOnly(text) {
                await stop(.spoken)
                return
            }
            session.heard = text
            voice = session
            emit(.listening(heard: text))
            if isFinal, session.listening == nil, !text.isEmpty {
                await startSpoken(text, request: request, speechEnd: speechEnd)
            }
            return
        }
        // While a task runs, "stop" stops it at once, whatever else is said. Only the words
        // said after the task began count: a request that began before it is the task's own,
        // and only what it carries on with after its pause counts.
        var counted = text
        if let start = speechStart, start <= session.taskBegan {
            if session.taskRequest != request {
                session.taskRequest = request
                session.taskText = nil
            }
            if let earlier = session.taskText {
                counted = SpokenStop.added(to: earlier, in: text)
            } else {
                counted = ""
                if isFinal { session.taskText = text }
            }
            voice = session
        }
        if SpokenStop.matches(counted) {
            await stop(.spoken)
            return
        }
        // While FlyHigh asks before sending, a yes said aloud sends and a no leaves the draft
        // unsent. Only a whole phrase begun after the question counts: words said before it,
        // the request's own among them, never answer it.
        if let asked = askedToSend, isFinal, let start = speechStart, start >= asked,
            let answer = SpokenAnswer.answer(in: text)
        {
            switch answer {
            case .yes: confirmNow()
            case .no: declineSend()
            }
            return
        }
        // The task's own request, carried on after its pause: said again in full, it replaces
        // the task. The always-listening engine hears the carrying on itself.
        if session.listening == nil, isFinal, request == session.taskRequest, let earlier = session.taskText,
            text != earlier, text.hasPrefix(earlier)
        {
            await startSpoken(text, request: request, speechEnd: speechEnd)
        }
    }

    private func startSpoken(_ text: String, request: Int?, speechEnd: Instant?) async {
        guard var session = voice else { return }
        session.taskBegan = .now
        session.taskRequest = request
        session.taskText = text
        voice = session
        // Push to talk or not, "stop" must be heard while the task runs.
        if session.pushToTalk { await parts.ears?.listenOpenly() }
        await begin(.spoken(text, speechEnd: speechEnd))
    }

    /// What the always-listening engine says of its own accord.
    private func live(_ event: LiveEvent, session: UUID) async {
        guard voice?.id == session else { return }
        switch event {
        case .replyStarted:
            spokenSink?.finish()
            let (stream, sink) = AsyncThrowingStream<ModelEvent, any Error>.makeStream()
            spokenSink = sink
            let reply = SpokenReply(stream: stream, seen: heardTurn, speechEnd: lastSpeechEnd)
            heardTurn = nil
            guard running == nil else {
                settleSpoken(reply)
                return
            }
            voice?.taskBegan = .now
            voice?.taskRequest = nil
            voice?.taskText = nil
            if voice?.pushToTalk == true { await parts.ears?.listenOpenly() }
            await begin(.heard(reply))
        case .reply(let event):
            spokenSink?.yield(event)
            if case .replyEnded = event {
                spokenSink?.finish()
                spokenSink = nil
            }
        case .connected, .reconnecting, .speechStarted, .speechEnded, .heard:
            break
        }
    }

    /// The screen and the live map as the user begins to speak, sent to the engine that hears.
    private func screen(for listening: any ListeningEngine) async -> HeardTurn? {
        let map = await parts.hands.map()
        guard !parts.eyes.questionMayBeDue, (try? await parts.eyes.follow(map.app)) != nil else { return nil }
        guard let frame = try? await frameWithoutOwnWindows(after: nil, masking: map.secureFrames),
            !Task.isCancelled, voice != nil
        else { return nil }
        let space = settings.scale.space(pixelWidth: frame.pixelWidth, pixelHeight: frame.pixelHeight)
        let mapping = FrameMapping(
            pixelWidth: space.width, pixelHeight: space.height, displayFrame: frame.screenRect, capturedAt: frame.captured
        )
        let lines = await parts.hands.lines(of: map, in: mapping)
        listening.send(.state(
            liveMap: lines, heldKeys: [],
            clock: TurnClock(now: Date(), monotonicSeconds: Self.seconds(.now), roundTripMilliseconds: nil)
        ))
        listening.send(.frame(EncodedFrame(
            data: frame.data, mediaType: frame.mediaType, pixelWidth: frame.pixelWidth, pixelHeight: frame.pixelHeight,
            capturedAt: Self.seconds(frame.captured)
        )))
        return HeardTurn(map: map, frame: frame)
    }

    /// The next reply to speech for a turn of a running task: one that began already, or, when
    /// the user has spoken and the engine has not replied yet, the one that is coming.
    private func nextSpoken() async -> SpokenReply? {
        if let pending = pendingSpoken {
            pendingSpoken = nil
            return pending
        }
        guard voice?.listening != nil, awaitingSpoken else { return nil }
        return await withCheckedContinuation { continuation in
            spokenWaiter = continuation
            if voice?.speaking != true { startSpokenTimer() }
        }
    }

    private func startSpokenTimer() {
        spokenTimer?.cancel()
        spokenTimer = Task {
            guard (try? await Task.sleep(for: Self.spokenPatience)) != nil else { return }
            self.settleSpoken(nil)
        }
    }

    /// A reply to speech began, or none is to be waited for any more.
    private func settleSpoken(_ reply: SpokenReply?) {
        spokenTimer?.cancel()
        spokenTimer = nil
        awaitingSpoken = false
        if let waiter = spokenWaiter {
            spokenWaiter = nil
            waiter.resume(returning: reply)
        } else {
            pendingSpoken = reply
        }
    }
}
