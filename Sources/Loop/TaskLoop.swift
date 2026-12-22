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
    /// What the loop reads the time from and waits on: the uptime clock, unless a test holds it.
    public var clock: any LoopClock

    public init(
        eyes: any Eyes, hands: any HandsPort, surroundings: any Surroundings, showing: any Showing,
        rules: @escaping @Sendable () -> any SafetyRules, model: @escaping @Sendable () throws -> LoopModel,
        ears: (any Ears)? = nil, clock: any LoopClock = UptimeClock()
    ) {
        self.eyes = eyes
        self.hands = hands
        self.surroundings = surroundings
        self.showing = showing
        self.rules = rules
        self.model = model
        self.ears = ears
        self.clock = clock
    }
}

/// How one task is driven. Plain values, taken from the user's settings by whoever builds the loop.
public struct LoopSettings: Sendable, Equatable {
    /// The scale the chosen model writes coordinates in (`ModelChoice.coordinateScale`).
    public var scale = CoordinateScale.framePixels
    /// The model chosen, for the size of picture it takes (`FrameLimits`). `nil` sets no limit.
    public var choice: ModelChoice?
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
    /// Listening ends after this long with no task and no speech, once a command has run
    /// (Tilak, 18 December 2026: 15 seconds of quiet after the last command).
    public var listeningQuiet = Duration.seconds(15)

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
    /// The commands of the listening under way, each time one is said, starts or ends: the
    /// running one, those waiting for it in the order said, and those over. Empty once
    /// listening ends.
    public nonisolated let commands: AsyncStream<[SpokenCommand]>

    private let stateEvents: AsyncStream<TaskState>.Continuation
    private let timingEvents: AsyncStream<TurnTiming>.Continuation
    private let commandEvents: AsyncStream<[SpokenCommand]>.Continuation
    private let parts: LoopParts
    private let stopControl = StopControl()

    private var running: Task<Void, Never>?
    private var settings = LoopSettings()
    private var detector = TakeoverDetector(quietPeriods: LoopSettings().quiet)

    /// Why the reply being carried out must end now. `steered`: the user corrected the task,
    /// and the next turn carries the correction.
    private enum Interrupt { case stopped, takenOver, steered }
    private var interrupt: Interrupt?
    /// What the user said to correct the running task, for its next turn: the turn-based
    /// engine. The always-listening engine heard it itself and replies to it.
    private var steering: (text: String, request: Int, speechEnd: Instant?)?
    private var paused = false
    private var resumeWaiter: CheckedContinuation<Void, Never>?
    private var promptWait: Task<Void, Never>?

    /// `declined`: the user said no to the step or the send, aloud or with the bar's No.
    private enum PauseEnd { case elapsed, now, declined, cancelled }
    /// Ends listening after `listeningQuiet` with nothing to do.
    private var quietTimer: Task<Void, Never>?
    /// Since when FlyHigh waits for the user's answer, a safety pause or the send question:
    /// only speech begun after it answers.
    private var waitingSince: Instant?
    private var pauseWaiter: CheckedContinuation<PauseEnd, Never>?
    private var pauseTimer: Task<Void, Never>?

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

    /// Listening for spoken commands, and while the tasks they gave run.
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
        /// When the running command's speech ended, as Hearing's endpointer placed it.
        var taskSpeechEnd: Instant?
        /// This listening's commands, in the order said.
        var commands: [SpokenCommand] = []
        /// Commands waiting for the running one, oldest first.
        var queue: [Queued] = []
        /// The command the running task carries out.
        var current: Int?
        /// The always-listening engine: commands said during the running task, which the
        /// engine heard and takes into it, in the order said; by the instant their speech ended.
        var joined: [(id: Int, request: Int, speechEnd: Instant?)] = []
        /// The ends of the speech whose replies the running task carried out.
        var answered: Set<Instant> = []
        /// Commands said during a task that ended before the engine replied to them: the reply,
        /// when it comes, starts each as a task of its own.
        var awaiting: [(id: Int, request: Int, speechEnd: Instant)] = []
        /// The always-listening engine: the last request heard with no task running, whose
        /// reply starts a task; matched to the reply by the instant its speech ended.
        var lastHeard: (text: String, request: Int, speechEnd: Instant)?
        /// The always-listening engine: speech that ended before this was dealt with, by a task
        /// that took it in or by "stop". A reply to it starts nothing, unless it is awaited.
        var settledUntil: Instant?
        /// The always-listening engine: the ends of speech that answered a pause with yes or
        /// no. The engine's reply to it is no turn.
        var dismissed: Set<Instant> = []
        /// The always-listening engine: the speech under way began while FlyHigh waited for an
        /// answer, and is held from the engine, sound and all, so an answer neither drops the
        /// reply under way nor becomes a turn. The loop alone hears it.
        var heldSpeech = false
        /// When each such held speech began: what it says is the loop's to queue or answer.
        var unheard: Set<Instant> = []
    }

    /// A command waiting for its turn.
    private struct Queued: Sendable {
        var id: Int
        var text: String
        var request: Int
        var speechEnd: Instant?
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
    /// A reply to speech that began before Hearing said that speech ended: it is taken up at
    /// that end, with it.
    private var earlyReply: SpokenReply?
    /// The user has spoken during a task and the engine's reply to it has not begun.
    private var awaitingSpoken = false
    private var spokenWaiter: CheckedContinuation<SpokenReply?, Never>?
    private var spokenTimer: Task<Void, Never>?
    private var lastSpeechEnd: Instant?
    /// The turn-based engine: the user speaks during a task, and the lines of the running
    /// reply wait until the words are known.
    private var linesHeld = false
    private var linesWaiters: [CheckedContinuation<Void, Never>] = []
    private var linesTimer: Task<Void, Never>?
    /// The task is being replaced by a new one started while it ran: its end is not shown.
    private var restarting = false
    /// How the running task ends whatever its turns say: hearing or the connection failed.
    private var abort: TaskState?

    public init(parts: LoopParts) {
        self.parts = parts
        (states, stateEvents) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(64))
        (timings, timingEvents) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(256))
        (commands, commandEvents) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(16))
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
        try? await parts.eyes.open(longEdge: longEdge(for: model.settings.choice))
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
        launch(request)
    }

    /// Starts a task when none runs.
    private func launch(_ request: Request) {
        stopControl.reset()
        interrupt = nil
        steering = nil
        paused = false
        abort = nil
        // A reply to speech is waited for only by the task whose turn heard the speech.
        awaitingSpoken = false
        releaseLines()
        quietTimer?.cancel()
        quietTimer = nil
        running = Task { await self.run(request) }
    }

    /// Stops everything: the reply is dropped and every key and button is let go, and the
    /// commands waiting for it are dropped. While only listening, listening ends. Said aloud,
    /// it leaves listening on for the next command; any other way of stopping ends it too.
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
        dropQueue()
        pump?.cancel()
        // A reply to speech streams outside the turn: the engine itself stops writing it.
        voice?.listening?.cancel()
        promptWait?.cancel()
        endPause(.cancelled)
        await parts.hands.stop()
        resumeWaiter?.resume()
        resumeWaiter = nil
        settleSpoken(nil)
        releaseLines()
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

    /// Answers no to what FlyHigh waits for: a safety pause ends without its step, and the send
    /// question leaves the draft unsent where it was written. The task goes on and the model is
    /// told. A spoken no reaches the same place. Does nothing when FlyHigh waits for nothing.
    public func declineNow() {
        endPause(.declined)
    }

    /// Takes in one input of the user's own. Escape twice within a second stops everything;
    /// input that needs what FlyHigh is using hands the task back to the user.
    public func noteUser(_ event: UserEvent) async {
        guard running != nil else {
            // Listening between commands ends the same way.
            if voice != nil, event.kind == .escape, stopControl.escapePressed(at: event.at) {
                await stop(.escapePressedTwice)
            }
            return
        }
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

    private func longEdge(for choice: ModelChoice?) -> @Sendable (Int, Int, Int) -> Int {
        { width, height, wanted in FrameLimits.longEdge(for: choice, nativeWidth: width, nativeHeight: height, wanted: wanted) }
    }

    /// Opens the screen. When macOS's screen capture does not answer, it is started afresh
    /// once before the task fails (FLY-88): a stall costs the person its 5 seconds, not their
    /// task. Two in a row end it, as one did before.
    private func openEyes(for choice: ModelChoice?) async throws(EyesError) {
        do {
            try await parts.eyes.open(longEdge: longEdge(for: choice))
        } catch {
            guard error == .notAnswering, stopControl.stopped == nil else { throw error }
            // Front-app sharing keeps what it was asked for until closed: close it, so the
            // second open starts from nothing.
            await parts.eyes.close()
            try await parts.eyes.open(longEdge: longEdge(for: choice))
        }
    }

    /// Moves the screen to the app the task works in, starting capture afresh once when it
    /// does not answer, as `openEyes` does.
    private func followEyes(_ app: SeenApp?) async throws(EyesError) {
        do {
            try await parts.eyes.follow(app)
        } catch {
            guard error == .notAnswering, stopControl.stopped == nil else { throw error }
            // The eyes let go of a stream that did not answer: this starts a new one.
            try await parts.eyes.follow(app)
        }
    }

    private func run(_ request: Request) async {
        emit(.working(status: ""))
        let end = await carryOut(request)
        // Whatever ended the task, nothing stays held.
        await parts.hands.stop()
        await parts.showing.pointer(.hidden)
        running = nil
        if restarting {
            await parts.eyes.close()
            return
        }
        let final = abort ?? end
        abort = nil
        if carriesOnListening(after: final) { return }
        await parts.eyes.close()
        // Listening ends with the task: the microphone is on no longer than it is needed.
        await endVoice(closingEyes: false)
        emit(final)
    }

    /// After a task, while listening: records how its command ended, starts the next command
    /// waiting, and listens on. `false` when listening ends with the task: it failed, or the
    /// user stopped it other than by saying "stop". The screen stays open between commands.
    private func carriesOnListening(after final: TaskState) -> Bool {
        guard voice != nil else { return false }
        let done = if case .finished = final { true } else { false }
        let status: SpokenCommand.Status = done ? .done : final == .stopped ? .stopped : .failed
        mark(voice?.current) { $0.status = status }
        // Commands the always-listening engine took into the task end with it. Those it had not
        // replied to yet wait for a while: its reply, when it comes, starts each as a task of its
        // own. A real model mostly took them into the task in its own turns, and sends none.
        var awaited: [Int] = []
        for joined in voice?.joined ?? [] {
            if done, let end = joined.speechEnd, voice?.answered.contains(end) != true {
                mark(joined.id) { $0.status = .queued }
                voice?.awaiting.append((joined.id, joined.request, end))
                awaited.append(joined.id)
            } else {
                mark(joined.id) { $0.status = status }
            }
        }
        if !awaited.isEmpty {
            let session = voice?.id
            let clock = parts.clock
            Task {
                guard (try? await clock.sleep(for: Self.spokenPatience)) != nil else { return }
                self.stopAwaiting(awaited, session: session)
            }
        }
        voice?.current = nil
        voice?.joined = []
        voice?.answered = []
        voice?.settledUntil = parts.clock.now
        // The engine's reply to speech that the task did not get to.
        let late = pendingSpoken
        pendingSpoken = nil
        let correction = steering
        steering = nil
        guard done || (final == .stopped && stopControl.stopped == .spoken) else {
            dropQueue()
            if let late { drop(late) }
            return false
        }
        emit(final)
        guard done else {
            if let late { drop(late) }
            startQuiet()
            return true
        }
        // A correction that came as the task finished is a command of its own, said first.
        if let correction {
            let id = newCommand(correction.text, .queued)
            voice?.queue.insert(Queued(id: id, text: correction.text, request: correction.request, speechEnd: correction.speechEnd), at: 0)
        }
        if let next = voice?.queue.first {
            voice?.queue.removeFirst()
            if let late { drop(late) }
            startCommand(next)
        } else if let late {
            startFromReply(late)
        }
        if running == nil { startQuiet() }
        return true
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

    /// Told to the model with a correction, as Skydive tells its model after an interruption
    /// (docs/research/skydive-study.md, 1.9).
    static let correctedNote = "The user spoke while you worked: the Request is what they said now, and it changes "
        + "the task. Earlier actions may already have taken effect: check them in the new frame before repeating one."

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
            try await openEyes(for: settings.choice)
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
            if let correction = steering {
                steering = nil
                if interrupt == .steered { interrupt = nil }
                task.request = correction.text
                heard = correction.speechEnd
                task.confirmed.append(ConfirmedCommand(line: "note", result: Self.correctedNote))
            }
            let surroundings = parts.surroundings
            let checking = Task.detached {
                Checks(missing: surroundings.missingPermissions(), prompts: surroundings.prompts())
            }

            // A reply to speech is written against the screen the engine was shown as the user
            // began to speak. Any other turn takes the screen as it is now.
            if spoken == nil {
                spoken = await nextSpoken()
                // A command said during the task, which the always-listening engine took into
                // it: its first turn is timed from its own end of speech.
                if let spoken {
                    heard = spoken.speechEnd
                    if let end = spoken.speechEnd { voice?.answered.insert(end) }
                }
            }
            let shown = await spoken?.seen?.value
            let map = if let shown { shown.map } else { await parts.hands.map() }
            let mapRead = Instant.now
            await parts.showing.secure(map.secureFrames)
            do {
                try await followEyes(map.app)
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
                    if linesHeld { await linesReleased() }
                    // A correction, a stop or a takeover came while the line waited.
                    guard interrupt == nil else {
                        pump?.cancel()
                        break
                    }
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
            // A correction outranks the reply it cut short, `done` included.
            if interrupt == .steered { continue }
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
        // Capture that does not answer is given up on instead of waited for (FLY-84).
        case .notAnswering: TaskFailure(.screen, "FlyHigh could not see the screen.")
        }
    }

    /// A frame for the model. None is given out while FlyHigh's own windows could be in it:
    /// the screen stream starts leaving them out about half a second after the first appears.
    private func frameWithoutOwnWindows(after: Instant?, masking: [CGRect]) async throws -> SeenFrame {
        var after = after
        let clock = parts.clock
        let began = clock.now
        while true {
            let frame: SeenFrame
            do {
                frame = try await parts.eyes.frame(after: after, patience: settings.framePatience, masking: masking)
            } catch {
                throw Self.failure(error)
            }
            if parts.eyes.ownWindowsHidden { return frame }
            guard clock.now.milliseconds(since: began) < 3000 else {
                throw TaskFailure(.ownWindowsVisible, "FlyHigh could not keep its own windows out of the picture, so it sent nothing.")
            }
            try await clock.sleep(for: .milliseconds(50))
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
        if detector.userHolds(use, at: parts.clock.now) {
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
                    let until = Instant(nanoseconds: parts.clock.now.nanoseconds + UInt64(max(milliseconds, 0)) * 1_000_000)
                    // Nothing awaits between the pause showing and the wait, so a yes said at
                    // once is not lost.
                    await parts.showing.pointer(.waiting)
                    waitingSince = parts.clock.now
                    emit(.pausing(reason: reason, until: until))
                    end = interrupt == nil ? await pause(until: until) : .cancelled
                } else {
                    end = .cancelled
                }
            } else {
                // Sending waits for the user's yes, with no deadline. What was written stays
                // where it is meanwhile, for the user to read there. Nothing awaits between the
                // question showing and the wait, so a yes given at once is not lost.
                await parts.showing.pointer(.waiting)
                waitingSince = parts.clock.now
                emit(.askingToSend)
                // A stop or a takeover while the pointer moved found no wait to end.
                end = interrupt == nil ? await pause(until: nil) : .cancelled
            }
            waitingSince = nil
            inFlight = nil
            if end == .declined, interrupt == nil, case .askToSend = verdict {
                let reason = Self.declinedReason
                reply.refusal = reason
                task.status = true
                emit(.working(status: reason))
                await refuse(reason)
                return
            }
            guard end == .elapsed || end == .now, interrupt == nil else {
                reply.failed = true
                record(end == .declined
                    ? "failed (declined): The user said no to this step. Nothing was done; do not try it again unless they ask."
                    : "failed (interrupted): The pause before this step was cancelled. Nothing was done.")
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
            let clock = parts.clock
            let now = clock.now
            let nanoseconds = deadline > now ? deadline.nanoseconds - now.nanoseconds : 0
            pauseTimer = Task {
                guard (try? await clock.sleep(for: .nanoseconds(nanoseconds))) != nil else { return }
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
        releaseLines()
        await parts.hands.stop()
    }

    // MARK: - Voice

    /// How long a turn waits, after the user stopped speaking during a task, for the
    /// always-listening engine to begin its reply, before it goes on without one.
    static let spokenPatience = Duration.seconds(10)

    /// Starts listening for spoken commands: the microphone goes on and what is understood
    /// shows as `.listening`. With push to talk the first request runs until `endTalking()`;
    /// otherwise it ends on a pause, and the command starts at once, with no click.
    ///
    /// Listening goes on while the commands run, so the user keeps talking: each further
    /// command waits for the one before it and runs in the order said (`commands`), a
    /// correction ("No, …", or the running command carried on after its pause) changes the
    /// running task, and "stop" stops it and drops those waiting. Listening ends when the user
    /// stops it other than by saying "stop", when "stop" is said with nothing running, or
    /// when a command fails.
    ///
    /// On the turn-based engine the request's text starts the task. The always-listening engine
    /// is fed the sound and the moments speech starts and ends, and its reply to the speech is
    /// carried out as the task's first turn, through the same checks as any other; a command
    /// waiting its turn goes to it as text.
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
        commandEvents.yield([])

        // As `prepare()` does for a typed task: the overlay, then the screen, so the first turn
        // does not wait for them. The engine that hears is also shown the screen as the user
        // begins to speak. Not while macOS's screen recording question may be due: its alert
        // would take the keyboard while the user speaks (FLY-57); the first turn opens it then.
        await parts.showing.open()
        if !parts.eyes.questionMayBeDue {
            do {
                try await openEyes(for: settings.choice)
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
            startCommand(voice.heard, request: nil, speechEnd: nil)
        }
    }

    /// Ends listening: the microphone goes off and the engine that heard is closed.
    private func endVoice(closingEyes: Bool = true) async {
        guard let session = voice else { return }
        voice = nil
        commandEvents.yield([])
        session.hearing?.cancel()
        session.relay?.cancel()
        session.listening?.stop()
        heardTurn?.cancel()
        heardTurn = nil
        earlyReply?.seen?.cancel()
        earlyReply = nil
        spokenSink?.finish()
        spokenSink = nil
        settleSpoken(nil)
        releaseLines()
        quietTimer?.cancel()
        quietTimer = nil
        if closingEyes, running == nil { await parts.eyes.close() }
    }

    /// Listening goes on for the next command, for `listeningQuiet` of quiet, then ends: the
    /// microphone goes off and the bar goes, as after Cancel. Speech starts the wait again.
    private func startQuiet() {
        quietTimer?.cancel()
        // Before the first command, listening waits as long as the person takes to start.
        guard let session = voice?.id, running == nil, voice?.commands.isEmpty == false else { return }
        let quiet = settings.listeningQuiet
        let clock = parts.clock
        quietTimer = Task {
            guard (try? await clock.sleep(for: quiet)) != nil else { return }
            await self.quietEnded(session)
        }
    }

    private func quietEnded(_ session: UUID) async {
        guard let current = voice, current.id == session, running == nil, !current.speaking, current.awaiting.isEmpty
        else { return }
        await endVoice()
        emit(.stopped)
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
            if waitingSince == nil, !current.heldSpeech { current.listening?.send(.audio(samples)) }
        case .speechStarted(let at):
            voice?.speaking = true
            quietTimer?.cancel()
            guard let listening = current.listening else {
                // The turn-based engine: the person goes on with the running command after its
                // pause. Its reply acts no further until the words are known, so the first half
                // of a sentence cut at a pause is not acted on alone.
                if running != nil, let ears = parts.ears, ears.transcribes, let end = current.taskSpeechEnd,
                    at.milliseconds(since: end) <= ears.carryOnSeconds * 1000
                {
                    holdLines()
                }
                return
            }
            if waitingSince != nil {
                voice?.heldSpeech = true
                voice?.unheard.insert(at)
                return
            }
            // First the moment, so the engine starts streaming, then the screen it is to see.
            listening.send(.speechStarted)
            if running != nil { awaitingSpoken = true }
            heardTurn?.cancel()
            heardTurn = Task { await self.screen(for: listening) }
        case .speechEnded(let at):
            voice?.speaking = false
            if current.heldSpeech {
                voice?.heldSpeech = false
            } else {
                lastSpeechEnd = at
                current.listening?.send(.speechEnded)
                // The engine's own detection ended this speech first, and its reply waited
                // for the end Hearing gives it.
                if var early = earlyReply {
                    earlyReply = nil
                    early.speechEnd = at
                    takeUp(early)
                }
            }
            if spokenWaiter != nil { startSpokenTimer() }
            if running == nil { startQuiet() }
            if linesHeld {
                // Speech with no words, a noise, gives no final phrase: the reply goes on.
                linesTimer?.cancel()
                let clock = parts.clock
                linesTimer = Task {
                    guard (try? await clock.sleep(for: Self.wordsPatience)) != nil else { return }
                    self.releaseLines()
                }
            }
        case .phrase(let text, let isFinal, let request, let speechStart, let speechEnd):
            await phrase(text, isFinal: isFinal, request: request, speechStart: speechStart, speechEnd: speechEnd)
            // Its words are known and acted on: a correction cut the reply, a command queued.
            if isFinal { releaseLines() }
        }
    }

    private func phrase(_ text: String, isFinal: Bool, request: Int, speechStart: Instant?, speechEnd: Instant?) async {
        guard var session = voice else { return }
        // A bare yes, or a bare no with no task, said while FlyHigh waits for nothing is no
        // command. A bare no during a task still corrects it.
        if isFinal, waitingSince == nil, request != session.taskRequest, let answer = SpokenAnswer(text),
            answer == .yes || running == nil
        {
            dismissReply(to: speechEnd)
            return
        }
        guard running != nil else {
            if isFinal, SpokenStop.isOnly(text) {
                await stop(.spoken)
                return
            }
            // The command just done, heard again as it was: nothing new.
            if request == session.taskRequest, let earlier = session.taskText, !text.hasPrefix(earlier) || text == earlier {
                return
            }
            session.heard = text
            voice = session
            emit(.listening(heard: text))
            guard isFinal, !text.isEmpty else { return }
            if session.listening == nil {
                startCommand(text, request: request, speechEnd: speechEnd)
            } else if let speechEnd {
                // The always-listening engine starts the task from the sound itself.
                voice?.lastHeard = (text, request, speechEnd)
            }
            return
        }
        // While a task runs, "stop" stops it at once, whatever else is said. Only the words
        // said after the task began count: a request that began before it is the task's own,
        // and only what it carries on with after its pause counts.
        var added = text
        var own = false
        if request == session.taskRequest {
            own = true
            added = session.taskText.map { SpokenStop.added(to: $0, in: text) } ?? ""
        } else if session.taskRequest == nil, session.taskText == nil,
            speechEnd.map({ $0 == session.taskSpeechEnd }) ?? speechStart.map({ $0 <= session.taskBegan }) ?? false
        {
            // The always-listening engine began the task from the sound: these are its words.
            session.taskRequest = request
            own = true
            added = ""
        } else if let waiting = session.queue.first(where: { $0.request == request }) {
            added = SpokenStop.added(to: waiting.text, in: text)
        }
        if own, session.taskText == nil {
            if isFinal { session.taskText = text }
            voice = session
            if isFinal { mark(session.current) { $0.text = text } }
            return
        }
        voice = session
        if SpokenStop.matches(added) {
            await stop(.spoken)
            return
        }
        guard isFinal, added.contains(where: \.isLetter) else { return }
        // While FlyHigh waits for an answer (a safety pause, or the question before sending),
        // a yes said aloud goes ahead, as Now and Send do, and a no declines, as the bar's no
        // does: one path for both. A no wins over a yes in the same words, so nothing goes
        // ahead on a doubtful answer. Only a phrase begun after the question counts: words
        // said before it, the request's own among them, never answer it. A correction that
        // says more than no ("No, send it to Tom") steers instead: it ends the wait without
        // the step too, and keeps what was said.
        if let since = waitingSince, request != session.taskRequest, let answer = SpokenAnswer.answer(in: text),
            SpokenAnswer(text) != nil || !SpokenCorrection.corrects(text)
        {
            if let start = speechStart, start >= since {
                dismissReply(to: speechEnd)
                answer == .yes ? confirmNow() : declineNow()
                return
            }
            // An answer begun too early is no command either.
            if SpokenAnswer(text) != nil { return }
        }
        queueOrSteer(text, request: request, speechStart: speechStart, speechEnd: speechEnd, own: own)
    }

    /// The always-listening engine's reply to speech that was an answer is no turn.
    private func dismissReply(to speechEnd: Instant?) {
        guard voice?.listening != nil else { return }
        if let speechEnd { voice?.dismissed.insert(speechEnd) }
        if let pending = pendingSpoken, pending.speechEnd == speechEnd {
            pendingSpoken = nil
            drop(pending)
        }
        awaitingSpoken = false
    }

    /// What was said during a task, that is neither "stop" nor an answer: the running command
    /// carried on, a correction, or a command of its own.
    private func queueOrSteer(_ text: String, request: Int, speechStart: Instant?, speechEnd: Instant?, own: Bool) {
        guard let session = voice else { return }
        // Speech held from the always-listening engine while FlyHigh waited for an answer: the
        // engine never heard it, so the loop queues it, as on the turn-based engine.
        let engineHeard = session.listening != nil && !(speechStart.map(session.unheard.contains) ?? false)
        if own {
            // The running command, carried on after its pause: the task follows all of it.
            voice?.taskText = text
            mark(session.current) { $0.text = text }
            steer(text, request: request, speechEnd: speechEnd, engineHeard: engineHeard)
        } else if engineHeard {
            // The always-listening engine heard it and takes it into the running task: a
            // correction changes it, a command of its own follows in the order said.
            if SpokenCorrection.corrects(text) {
                mark(session.current) { $0.corrections += 1 }
            } else {
                let id = newCommand(text, .running)
                voice?.joined.append((id, request, speechEnd))
            }
        } else if let index = session.queue.firstIndex(where: { $0.request == request }) {
            // A command waiting its turn, carried on: it waits with all of it.
            voice?.queue[index].text = text
            voice?.queue[index].speechEnd = speechEnd
            mark(session.queue[index].id) { $0.text = text }
        } else if SpokenCorrection.corrects(text) {
            steer(text, request: request, speechEnd: speechEnd, engineHeard: false)
        } else {
            let id = newCommand(text, .queued)
            voice?.queue.append(Queued(id: id, text: text, request: request, speechEnd: speechEnd))
        }
    }

    /// Starts a spoken command as a task: one said with nothing running, or the next waiting.
    private func startCommand(_ text: String, request: Int?, speechEnd: Instant?, id: Int? = nil) {
        guard var session = voice else { return }
        session.taskBegan = parts.clock.now
        session.taskRequest = request
        session.taskText = text
        session.taskSpeechEnd = speechEnd
        session.heard = ""
        let openly = session.pushToTalk
        session.pushToTalk = false
        voice = session
        let command = id ?? newCommand(text, .running)
        mark(command) { $0.status = .running }
        voice?.current = command
        launch(.spoken(text, speechEnd: speechEnd))
        // Push to talk or not, "stop" and the next command must be heard while the task runs.
        if openly, let ears = parts.ears { Task { await ears.listenOpenly() } }
    }

    private func startCommand(_ next: Queued) {
        startCommand(next.text, request: next.request, speechEnd: next.speechEnd, id: next.id)
    }

    /// Starts the command the always-listening engine heard and began a reply to, with its
    /// words when they were heard already.
    private func beginHeard(_ reply: SpokenReply) {
        guard var session = voice else { return }
        let words = session.lastHeard.flatMap { $0.speechEnd == reply.speechEnd ? $0 : nil }
        session.lastHeard = nil
        // A command said during the task before, whose reply came only now.
        let waited = session.awaiting.firstIndex { $0.speechEnd == reply.speechEnd }.map { session.awaiting.remove(at: $0) }
        let text = words?.text ?? waited.flatMap { waited in session.commands.first { $0.id == waited.id }?.text }
        session.taskBegan = parts.clock.now
        session.taskRequest = words?.request ?? waited?.request
        session.taskText = text
        session.taskSpeechEnd = reply.speechEnd
        session.heard = ""
        let openly = session.pushToTalk
        session.pushToTalk = false
        voice = session
        let command = waited?.id ?? newCommand(text ?? "", .running)
        mark(command) { $0.status = .running }
        voice?.current = command
        launch(.heard(reply))
        if openly, let ears = parts.ears { Task { await ears.listenOpenly() } }
    }

    /// The user corrected the running task: the next turn carries the correction, and the reply
    /// under way ends now. When the always-listening engine heard it itself, its own reply to
    /// it is the next turn instead.
    private func steer(_ text: String, request: Int, speechEnd: Instant?, engineHeard: Bool) {
        mark(voice?.current) { $0.corrections += 1 }
        // Going on with the correction after a pause carries it on.
        voice?.taskSpeechEnd = speechEnd
        guard !engineHeard else { return }
        steering = (text, request, speechEnd)
        // Stopped or handed to the user: the correction waits for the next turn all the same.
        guard interrupt == nil else { return }
        interrupt = .steered
        pump?.cancel()
        // A pause before a risky step ends without the step: the correction may be about it.
        endPause(.cancelled)
    }

    /// A reply to speech that is not carried out: the engine stops writing it.
    private func drop(_ reply: SpokenReply) {
        reply.seen?.cancel()
        guard spokenSink != nil else { return }
        voice?.listening?.cancel()
        spokenSink?.finish()
        spokenSink = nil
    }

    private func newCommand(_ text: String, _ status: SpokenCommand.Status) -> Int {
        let id = (voice?.commands.last?.id ?? 0) + 1
        voice?.commands.append(SpokenCommand(id: id, text: text, status: status))
        if let commands = voice?.commands { commandEvents.yield(commands) }
        return id
    }

    private func mark(_ id: Int?, _ change: (inout SpokenCommand) -> Void) {
        guard let id, let index = voice?.commands.firstIndex(where: { $0.id == id }) else { return }
        change(&voice!.commands[index])
        if let commands = voice?.commands { commandEvents.yield(commands) }
    }

    /// Drops the commands waiting: the task before them was stopped, or failed. A reply of the
    /// always-listening engine to speech that ended before now starts nothing.
    private func dropQueue() {
        voice?.settledUntil = parts.clock.now
        let waiting = (voice?.queue.map(\.id) ?? []) + (voice?.awaiting.map(\.id) ?? [])
        voice?.queue = []
        voice?.awaiting = []
        for id in waiting { mark(id) { $0.status = .stopped } }
    }

    /// No reply came for commands said during a task that is over: the engine took them into
    /// that task in its own turns.
    private func stopAwaiting(_ ids: [Int], session: UUID?) {
        guard let current = voice, current.id == session else { return }
        let ended = current.awaiting.filter { ids.contains($0.id) }.map(\.id)
        voice?.awaiting.removeAll { ids.contains($0.id) }
        for id in ended { mark(id) { $0.status = .done } }
        startQuiet()
    }

    /// A reply of the always-listening engine with no task running starts one: to new speech,
    /// or to a command said during a task that ended before the reply came. A reply to speech
    /// a task already took in, or said before "stop", is dropped.
    private func startFromReply(_ reply: SpokenReply) {
        let awaited = voice?.awaiting.contains { $0.speechEnd == reply.speechEnd } == true
            || (reply.speechEnd != nil && voice?.lastHeard?.speechEnd == reply.speechEnd)
        if !awaited, let settled = voice?.settledUntil, let end = reply.speechEnd, end <= settled {
            drop(reply)
            return
        }
        beginHeard(reply)
    }

    /// What the always-listening engine says of its own accord.
    private func live(_ event: LiveEvent, session: UUID) async {
        guard voice?.id == session else { return }
        switch event {
        case .replyStarted:
            spokenSink?.finish()
            let (stream, sink) = AsyncThrowingStream<ModelEvent, any Error>.makeStream()
            spokenSink = sink
            // A reply that replaces one still waiting for the end of its speech answers the
            // same speech, and was shown the same screen.
            let seen = heardTurn ?? earlyReply?.seen
            heardTurn = nil
            earlyReply = nil
            // The engine found the end of the speech before Hearing did: the service's own
            // detection ends it after 500 ms of quiet (`servicePauseMilliseconds`), Hearing
            // after 600. The reply answers the speech under way, whose end is not known yet.
            if let voice, voice.speaking, !voice.heldSpeech {
                earlyReply = SpokenReply(stream: stream, seen: seen, speechEnd: nil)
                return
            }
            takeUp(SpokenReply(stream: stream, seen: seen, speechEnd: lastSpeechEnd))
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

    /// A reply to speech, with the end of the speech it answers: dropped, carried out by the
    /// running task, or started as a task.
    private func takeUp(_ reply: SpokenReply) {
        // A yes or no that answered a pause, or said with nothing to answer, is no turn.
        if let end = reply.speechEnd, voice?.dismissed.contains(end) == true {
            drop(reply)
            return
        }
        guard running == nil else {
            settleSpoken(reply)
            return
        }
        startFromReply(reply)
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
        let clock = parts.clock
        spokenTimer = Task {
            guard (try? await clock.sleep(for: Self.spokenPatience)) != nil else { return }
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

    /// How long after the end of speech its words are waited for. Hearing hands out the final
    /// phrase within 60 ms of the end it reports (p95, `make bench-hearing`); speech with no
    /// words in it gives none.
    static let wordsPatience = Duration.seconds(1)

    private func holdLines() {
        linesHeld = true
        linesTimer?.cancel()
        linesTimer = nil
    }

    private func releaseLines() {
        linesTimer?.cancel()
        linesTimer = nil
        linesHeld = false
        let waiters = linesWaiters
        linesWaiters = []
        for waiter in waiters { waiter.resume() }
    }

    private func linesReleased() async {
        guard linesHeld else { return }
        await withCheckedContinuation { linesWaiters.append($0) }
    }
}
