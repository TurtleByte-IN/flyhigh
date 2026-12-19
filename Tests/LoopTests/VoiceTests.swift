import Clocks
import Foundation
import Hands
@testable import Loop
import Model
import Safety
import Synchronization
import Testing

/// Ears that hear what the test says they hear.
final class ScriptedEars: Ears {
    struct State {
        var continuation: AsyncThrowingStream<Heard, any Error>.Continuation?
        var opened = 0
        var dropped = 0
        var withAudio = false
        var talking: [String] = []
    }

    let push: Bool
    let state = Mutex(State())

    init(pushToTalk: Bool = false) {
        push = pushToTalk
    }

    var pushToTalk: Bool { get async { push } }

    func hear(audio: Bool) -> AsyncThrowingStream<Heard, any Error> {
        let (stream, continuation) = AsyncThrowingStream<Heard, any Error>.makeStream()
        continuation.onTermination = { [self] _ in state.withLock { $0.dropped += 1 } }
        state.withLock {
            $0.continuation = continuation
            $0.opened += 1
            $0.withAudio = audio
        }
        return stream
    }

    func beginTalking() async { state.withLock { $0.talking.append("begin") } }
    func endTalking() async { state.withLock { $0.talking.append("end") } }
    func listenOpenly() async { state.withLock { $0.talking.append("openly") } }

    var isOpen: Bool { state.withLock { $0.opened > $0.dropped } }

    func hears(_ heard: Heard) {
        _ = state.withLock { $0.continuation }?.yield(heard)
    }

    func says(_ text: String, final: Bool = true, request: Int = 1, startedAt: Instant = .now) {
        hears(.phrase(text: text, isFinal: final, request: request, speechStart: startedAt, speechEnd: final ? .now : nil))
    }

    func fail(_ error: any Error) {
        state.withLock { $0.continuation }?.finish(throwing: error)
    }
}

/// The always-listening engine with its replies in the test's hands.
final class ScriptedListeningEngine: ListeningEngine {
    struct State {
        var sent: [LiveInput] = []
        var cancels = 0
        var stops = 0
        var starts = 0
    }

    let turns: ScriptedEngine
    let state = Mutex(State())
    private let stream: AsyncThrowingStream<LiveEvent, any Error>
    private let continuation: AsyncThrowingStream<LiveEvent, any Error>.Continuation

    init(_ turns: ScriptedEngine = ScriptedEngine(lines: [["done"]])) {
        self.turns = turns
        (stream, continuation) = AsyncThrowingStream.makeStream()
    }

    func respond(to turn: TurnInput) -> AsyncThrowingStream<ModelEvent, any Error> { turns.respond(to: turn) }
    func start() { state.withLock { $0.starts += 1 } }
    func send(_ input: LiveInput) { state.withLock { $0.sent.append(input) } }
    func events() -> AsyncThrowingStream<LiveEvent, any Error> { stream }
    func cancel() { state.withLock { $0.cancels += 1 } }
    func stop() { state.withLock { $0.stops += 1 } }

    var sent: [LiveInput] { state.withLock { $0.sent } }

    /// The kinds of what was sent, in order, with the audio left out.
    var sentKinds: [String] {
        sent.compactMap {
            switch $0 {
            case .audio: nil
            case .frame: "frame"
            case .state: "state"
            case .confirmed: "confirmed"
            case .speechStarted: "speechStarted"
            case .speechEnded: "speechEnded"
            }
        }
    }

    /// The model begins a reply to what the user said and writes these lines.
    func replies(_ lines: [String], ending: ReplyEnd? = .completed) {
        continuation.yield(.replyStarted)
        for line in lines { continuation.yield(.reply(.commandLine(line))) }
        if let ending { continuation.yield(.reply(.replyEnded(ending))) }
    }

    func emits(_ event: LiveEvent) { continuation.yield(event) }
    func fail(_ error: any Error) { continuation.finish(throwing: error) }
}

final class TimingLog: Sendable {
    let items = Mutex<[TurnTiming]>([])
}

/// A loop with scripted ears, and either engine.
struct VoiceHarness {
    let hands = ScriptedHands()
    let eyes = ScriptedEyes()
    let around = ScriptedSurroundings()
    let ears: ScriptedEars
    let loop: TaskLoop
    private let seen = StateLog()
    private let timed = TimingLog()
    private let collectors: [Task<Void, Never>]

    init(engine: any ModelEngine, ears: ScriptedEars = ScriptedEars(), safety: SafetySettings = SafetySettings()) {
        self.ears = ears
        let loop = TaskLoop(parts: LoopParts(
            eyes: eyes, hands: hands, surroundings: around, showing: ScriptedShowing(eyes: eyes),
            rules: { LocalRules(settings: safety) },
            model: { LoopModel(engine: engine, settings: LoopSettings()) },
            ears: ears
        ))
        self.loop = loop
        let seen = seen, timed = timed
        collectors = [
            Task { for await state in loop.states { seen.states.withLock { $0.append(state) } } },
            Task { for await timing in loop.timings { timed.items.withLock { $0.append(timing) } } },
        ]
    }

    var states: [TaskState] { seen.states.withLock { $0 } }
    var timings: [TurnTiming] { timed.items.withLock { $0 } }
    var failure: TaskFailure? {
        if case .failed(let failure) = states.last { return failure }
        return nil
    }

    func until(_ what: String, _ holds: @Sendable () -> Bool) async throws {
        for _ in 0..<2000 {
            if holds() { return }
            try await Task.sleep(for: .milliseconds(2))
        }
        throw Harness.Missing(what: "\(what); states were \(states)")
    }

    func listening() async throws {
        await loop.listen()
        try await until("the microphone to open") { ears.isOpen }
    }

    func ended() async throws -> TaskState? {
        try await until("the task to end") { states.contains(where: \.isFinal) }
        return states.last
    }
}

@Suite struct SpokenTaskTests {
    @Test func aSpokenRequestStartsTheTaskAndTheMicrophoneGoesOffAfterIt() async throws {
        let engine = ScriptedEngine(lines: [["click #1"], ["done Pressed"]])
        let harness = VoiceHarness(engine: engine)
        harness.hands.state.withLock { $0.map = SeenMap(version: 1, app: ScriptedSurroundings.notes, elements: [.button(1, "OK")]) }
        try await harness.listening()

        harness.ears.says("Press", final: false)
        try await harness.until("the words to show") { harness.states.contains(.listening(heard: "Press")) }
        let spoken = Instant.now
        harness.ears.hears(.phrase(text: "Press OK", isFinal: true, request: 1, speechStart: spoken, speechEnd: spoken))

        #expect(try await harness.ended() == .finished(summary: "Pressed"))
        #expect(engine.turns.withLock { $0[0].instruction } == "Press OK")
        #expect(harness.hands.ran == ["click #1", "done Pressed"])
        // The turn knows when the request was said, for the bench.
        try await harness.until("the turns") { harness.timings.count == 2 }
        #expect(harness.timings[0].heard == spoken)
        #expect(harness.timings[1].heard == nil)
        // Only the turn-based engine: no sound is asked for, and the microphone goes off.
        #expect(harness.ears.state.withLock { $0.withAudio } == false)
        try await harness.until("the microphone to close") { !harness.ears.isOpen }
        #expect(await !harness.loop.isListening)
    }

    @Test func pushToTalkRunsUntilTheKeyComesUpAndListensOpenlyDuringTheTask() async throws {
        let ears = ScriptedEars(pushToTalk: true)
        let harness = VoiceHarness(engine: ScriptedEngine(lines: [["done"]]), ears: ears)
        try await harness.listening()
        #expect(ears.state.withLock { $0.talking } == ["begin"])

        await harness.loop.endTalking()
        #expect(ears.state.withLock { $0.talking } == ["begin", "end"])
        ears.says("Open the notes")

        #expect(try await harness.ended() == .finished(summary: ""))
        // So that "stop" is heard while the task runs, without the talk key.
        #expect(ears.state.withLock { $0.talking } == ["begin", "end", "openly"])
    }

    @Test func saidStopStopsTheTaskAtOnceWhateverElseIsSaid() async throws {
        let rest = Latch()
        let engine = ScriptedEngine([[.line("move 5,5"), .hold(rest), .line("click 6,6")]])
        let harness = VoiceHarness(engine: engine)
        try await harness.listening()
        harness.ears.says("Move the window", startedAt: .now)
        try await harness.until("the first line") { harness.hands.ran == ["move 5,5"] }

        // A new request, still being said, with the word in the middle of it.
        harness.ears.says("no wait stop that", final: false, request: 2, startedAt: .now)

        #expect(try await harness.ended() == .stopped)
        rest.open()
        #expect(!harness.hands.ran.contains("click 6,6"))
        #expect(harness.hands.state.withLock { $0.stops } >= 1)
        try await harness.until("the microphone to close") { !harness.ears.isOpen }
    }

    @Test func theTasksOwnWordsDoNotStopItButStopSaidAfterItsPauseDoes() async throws {
        let rest = Latch()
        let engine = ScriptedEngine([[.line("move 5,5"), .hold(rest), .line("done")]])
        let harness = VoiceHarness(engine: engine)
        try await harness.listening()
        let began = Instant.now
        harness.ears.hears(.phrase(text: "Stop the timer", isFinal: true, request: 1, speechStart: began, speechEnd: .now))
        try await harness.until("the first line") { harness.hands.ran == ["move 5,5"] }
        // The request is heard again as it was: no stop in what it added.
        harness.ears.hears(.phrase(text: "Stop the timer", isFinal: true, request: 1, speechStart: began, speechEnd: .now))
        try await Task.sleep(for: .milliseconds(30))
        let over = harness.states.contains { $0.isFinal }
        #expect(!over)
        #expect(engine.turns.withLock { $0[0].instruction } == "Stop the timer")

        // The user carries the same request on after its pause.
        harness.ears.hears(.phrase(text: "Stop the timer stop", isFinal: false, request: 1, speechStart: began, speechEnd: nil))
        #expect(try await harness.ended() == .stopped)
        rest.open()
    }

    @Test func stopAloneWithNoTaskEndsListening() async throws {
        let engine = ScriptedEngine(lines: [["done"]])
        let harness = VoiceHarness(engine: engine)
        try await harness.listening()

        harness.ears.says("Stop.")

        #expect(try await harness.ended() == .stopped)
        #expect(engine.turns.withLock { $0.isEmpty })
        try await harness.until("the microphone to close") { !harness.ears.isOpen }
    }

    @Test func aRequestCarriedOnAfterItsPauseIsSentAgainInFull() async throws {
        let rest = Latch()
        let engine = ScriptedEngine([[.hold(rest), .line("done")], [.line("done Both")]])
        let harness = VoiceHarness(engine: engine)
        try await harness.listening()
        let began = Instant.now
        harness.ears.hears(.phrase(text: "Open notes", isFinal: true, request: 1, speechStart: began, speechEnd: .now))
        try await harness.until("the first turn") { engine.turns.withLock { $0.count } == 1 }

        harness.ears.hears(.phrase(text: "Open notes and the calendar", isFinal: true, request: 1, speechStart: began, speechEnd: .now))

        try await harness.until("the second task") { engine.turns.withLock { $0.count } == 2 }
        #expect(engine.turns.withLock { $0[1].instruction } == "Open notes and the calendar")
        #expect(try await harness.ended() == .finished(summary: "Both"))
        // The first task was replaced, not shown as stopped.
        #expect(!harness.states.contains(.stopped))
        rest.open()
    }

    /// A spoken task that drafts a message and asks before sending it.
    private func asked(then: [[String]] = [["done"]]) async throws -> (VoiceHarness, ScriptedEngine, Instant) {
        let engine = ScriptedEngine(lines: [["click #2", "text Thanks, Mira", "click #1"]] + then)
        let harness = VoiceHarness(engine: engine)
        harness.hands.state.withLock {
            $0.map = SeenMap(version: 1, app: ScriptedSurroundings.notes, elements: [.field(2, "Message"), .button(1, "Send")])
        }
        try await harness.listening()
        let began = Instant.now
        harness.ears.hears(.phrase(text: "Write Mira a thank-you and send it", isFinal: true, request: 1, speechStart: began, speechEnd: .now))
        try await harness.until("the question") { harness.states.last == .askingToSend }
        return (harness, engine, began)
    }

    @Test func yesSaidAloudSendsButNotWordsBegunBeforeTheQuestion() async throws {
        let (harness, _, began) = try await asked()
        // Words whose speech began before the question answer nothing.
        harness.ears.says("yes", request: 2, startedAt: began)
        // Not yet final.
        harness.ears.says("yes", final: false, request: 2)
        try await Task.sleep(for: .milliseconds(30))
        #expect(!harness.hands.ran.contains("click #1"))
        #expect(harness.states.last == .askingToSend)

        harness.ears.says("Yes, send it.", request: 2)

        #expect(try await harness.ended() == .finished(summary: ""))
        #expect(harness.hands.ran.contains("click #1"))
    }

    @Test func noSaidAloudLeavesTheDraftUnsent() async throws {
        let (harness, engine, _) = try await asked(then: [["done Left it"]])

        harness.ears.says("No, don't send it", request: 2)

        #expect(try await harness.ended() == .finished(summary: "Left it"))
        #expect(!harness.hands.ran.contains("click #1"))
        #expect(engine.turns.withLock { $0[1] }.confirmed.contains { $0.result.contains("said no") })
    }

    @Test func aMicrophoneNotAllowedSaysSoAndNoTaskStarts() async throws {
        let engine = ScriptedEngine(lines: [["done"]])
        let harness = VoiceHarness(engine: engine)
        try await harness.listening()

        harness.ears.fail(EarsError.microphoneNotAllowed)

        _ = try await harness.ended()
        #expect(harness.failure?.kind == .microphone)
        #expect(harness.failure?.message.contains("System Settings") == true)
        #expect(engine.turns.withLock { $0.isEmpty })
        #expect(await !harness.loop.isListening)
    }

    @Test func aMissingSpeechModelSaysSo() async throws {
        let harness = VoiceHarness(engine: ScriptedEngine(lines: [["done"]]))
        try await harness.listening()

        harness.ears.fail(EarsError.speechModelMissing(language: "en-US"))

        _ = try await harness.ended()
        #expect(harness.failure?.kind == .speechModel)
        #expect(harness.failure?.message.contains("en-US") == true)
    }

    @Test func theMicrophoneLostMidTaskEndsTheTaskBecauseStopCouldNoLongerBeHeard() async throws {
        let rest = Latch()
        let harness = VoiceHarness(engine: ScriptedEngine([[.line("move 5,5"), .hold(rest), .line("click 6,6")]]))
        try await harness.listening()
        harness.ears.says("Move it")
        try await harness.until("the first line") { harness.hands.ran == ["move 5,5"] }

        harness.ears.fail(EarsError.microphoneNotAllowed)

        _ = try await harness.ended()
        rest.open()
        #expect(harness.failure?.kind == .microphone)
        #expect(!harness.hands.ran.contains("click 6,6"))
        #expect(harness.hands.state.withLock { $0.stops } >= 1)
    }

    @Test func cancelWhileListeningTurnsTheMicrophoneOff() async throws {
        let harness = VoiceHarness(engine: ScriptedEngine(lines: [["done"]]))
        try await harness.listening()

        await harness.loop.stop(.stopButton)

        #expect(try await harness.ended() == .stopped)
        try await harness.until("the microphone to close") { !harness.ears.isOpen }
        #expect(harness.eyes.state.withLock { $0.closed } >= 1)
    }
}

@Suite struct AlwaysListeningTaskTests {
    private func notes(_ elements: [SeenElement]) -> SeenMap {
        SeenMap(version: 1, app: ScriptedSurroundings.notes, elements: elements)
    }

    /// Listens, says something, and waits until the engine was shown the screen.
    private func speak(_ harness: VoiceHarness, _ engine: ScriptedListeningEngine) async throws {
        try await harness.listening()
        harness.ears.hears(.speechStarted(.now))
        harness.ears.hears(.audio([1, 2, 3]))
        try await harness.until("the screen to be sent") { engine.sentKinds.contains("frame") }
        harness.ears.hears(.speechEnded(.now))
        try await harness.until("the end of speech") { engine.sentKinds.contains("speechEnded") }
    }

    @Test func soundAndSpeechMarksGoToTheEngineAndItsReplyIsCarriedOut() async throws {
        let engine = ScriptedListeningEngine(ScriptedEngine(lines: [["done Pressed"]]))
        let harness = VoiceHarness(engine: engine)
        harness.hands.state.withLock { $0.map = notes([.button(1, "OK")]) }
        try await speak(harness, engine)

        #expect(harness.ears.state.withLock { $0.withAudio })
        #expect(engine.sent.contains(.audio([1, 2, 3])))
        // The moment first, so the engine starts streaming; then what it is to see.
        #expect(engine.sentKinds == ["speechStarted", "state", "frame", "speechEnded"])
        guard case .state(let liveMap, _, _)? = engine.sent.first(where: { if case .state = $0 { true } else { false } }) else {
            Issue.record("no state sent")
            return
        }
        #expect(liveMap == ["#1 button \"OK\""])

        engine.replies(["click #1"])

        #expect(try await harness.ended() == .finished(summary: "Pressed"))
        #expect(harness.hands.ran == ["click #1", "done Pressed"])
        // The next turn tells the engine what ran, through the turn-based path.
        let second = engine.turns.turns.withLock { $0 }
        #expect(second.count == 1)
        #expect(second[0].instruction.isEmpty)
        #expect(second[0].confirmed == [ConfirmedCommand(line: "click #1", result: "ok")])
        // One engine for the task, closed with the microphone once it is over.
        try await harness.until("the session to close") { engine.state.withLock { $0.stops } == 1 }
        #expect(!harness.ears.isOpen)
    }

    @Test func aReplyToSpeechIsJudgedByTheSameRules() async throws {
        let engine = ScriptedListeningEngine(ScriptedEngine(lines: [["done"]]))
        let harness = VoiceHarness(engine: engine)
        harness.around.state.withLock {
            $0.under = SeenApp(processIdentifier: 7, bundleIdentifier: "com.apple.keychainaccess", name: "Keychain Access")
        }
        try await speak(harness, engine)

        engine.replies(["click 50,50", "text never"])

        _ = try await harness.ended()
        #expect(harness.hands.refused.map(\.line) == ["click 50,50"])
        #expect(harness.hands.refused[0].reason.contains("Keychain Access is off limits"))
        #expect(!harness.hands.ran.contains("text never"))
        let told = engine.turns.turns.withLock { $0[0].confirmed }
        #expect(told.first?.result.hasPrefix("failed (refused): Keychain Access is off limits") == true)
    }

    @Test func aPromptOnScreenHaltsASpokenTaskToo() async throws {
        let engine = ScriptedListeningEngine(ScriptedEngine(lines: [["done"]]))
        let harness = VoiceHarness(engine: engine)
        harness.around.state.withLock { $0.prompts = .showing(["com.apple.UserNotificationCenter"]) }
        try await speak(harness, engine)

        engine.replies(["click 5,5"])

        try await harness.until("the wait for the prompt") {
            harness.states.contains { if case .waitingForPrompt = $0 { true } else { false } }
        }
        #expect(harness.hands.ran.isEmpty)
        harness.around.answerPrompt()
        #expect(try await harness.ended() == .finished(summary: ""))
        // What the engine began against the screen before the prompt is dropped, never run.
        #expect(engine.state.withLock { $0.cancels } >= 1)
        #expect(harness.hands.ran == ["done"])
    }

    @Test func saidStopStopsALiveTaskAndClosesTheSession() async throws {
        let engine = ScriptedListeningEngine(ScriptedEngine([[.hold(Latch())]]))
        let harness = VoiceHarness(engine: engine)
        try await speak(harness, engine)
        engine.replies(["move 5,5"])
        try await harness.until("the first line") { harness.hands.ran == ["move 5,5"] }

        harness.ears.says("stop", final: false, request: 2, startedAt: .now)

        #expect(try await harness.ended() == .stopped)
        #expect(engine.state.withLock { $0.cancels } >= 1)
        try await harness.until("the session to close") { engine.state.withLock { $0.stops } == 1 }
    }

    @Test func theConnectionDroppingMidTaskEndsItAndSaysWhy() async throws {
        let engine = ScriptedListeningEngine()
        let harness = VoiceHarness(engine: engine)
        try await speak(harness, engine)
        engine.replies(["move 5,5"], ending: nil)
        try await harness.until("the first line") { harness.hands.ran == ["move 5,5"] }

        engine.fail(ModelError.interrupted)

        _ = try await harness.ended()
        #expect(harness.failure?.kind == .network)
        #expect(harness.failure?.message.contains("connection") == true)
        #expect(!harness.ears.isOpen)
    }

    @Test func whatTheUserSaysDuringATaskBecomesItsNextTurn() async throws {
        let first = Latch()
        let engine = ScriptedListeningEngine(ScriptedEngine([[.hold(first)], [.line("done")]]))
        let harness = VoiceHarness(engine: engine)
        try await speak(harness, engine)
        engine.replies(["move 5,5"])
        // Turn two asks the engine and waits on it.
        try await harness.until("the second turn") { engine.turns.turns.withLock { $0.count } == 1 }

        // The user speaks: the engine drops its reply and answers the speech instead.
        harness.ears.hears(.speechStarted(.now))
        try await harness.until("the new screen") { engine.sentKinds.filter { $0 == "frame" }.count == 2 }
        first.open()
        harness.ears.hears(.speechEnded(.now))
        engine.replies(["click 7,7"])

        try await harness.until("the spoken line") { harness.hands.ran.contains("click 7,7") }
        #expect(try await harness.ended() == .finished(summary: ""))
        #expect(harness.hands.ran == ["move 5,5", "click 7,7", "done"])
        // What ran before the speech reached the engine with it.
        #expect(engine.sentKinds.contains("confirmed") || engine.turns.turns.withLock { $0.count } == 2)
    }
}
