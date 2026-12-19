import Clocks
import Foundation
import Hands
@testable import Loop
import Model
import Safety
import Synchronization
import Testing

/// FlyHigh waits for the user's yes: a safety pause ("Delete"), or the question before
/// sending ("Send"), which has no deadline.
func waitsForAnAnswer(_ state: TaskState) -> Bool {
    switch state {
    case .pausing, .askingToSend: true
    default: false
    }
}

/// Ears that hear what the test says they hear. `settled()` returns once the loop has taken
/// in everything heard so far.
final class ScriptedEars: Ears {
    struct State {
        var withAudio = false
        var talking: [String] = []
    }

    let push: Bool
    let transcribes: Bool
    let state = Mutex(State())
    private let heard = Feed<Heard>()

    init(pushToTalk: Bool = false, transcribes: Bool = true) {
        push = pushToTalk
        self.transcribes = transcribes
    }

    var pushToTalk: Bool { get async { push } }
    var carryOnSeconds: Double { 2 }

    func hear(audio: Bool) -> AsyncThrowingStream<Heard, any Error> {
        state.withLock { $0.withAudio = audio }
        return heard.open()
    }

    func beginTalking() async { state.withLock { $0.talking.append("begin") } }
    func endTalking() async { state.withLock { $0.talking.append("end") } }
    func listenOpenly() async { state.withLock { $0.talking.append("openly") } }

    var isOpen: Bool { heard.isOpen }

    func hears(_ heard: Heard) {
        self.heard.yield(heard)
    }

    /// Returns once the loop has dealt with everything heard so far, or has stopped listening.
    func settled() async {
        await heard.settled()
    }

    func says(_ text: String, final: Bool = true, request: Int = 1, startedAt: Instant = .now) {
        hears(.phrase(text: text, isFinal: final, request: request, speechStart: startedAt, speechEnd: final ? .now : nil))
    }

    func fail(_ error: any Error) {
        heard.fail(error)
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
    private let feed = Feed<LiveEvent>()

    init(_ turns: ScriptedEngine = ScriptedEngine(lines: [["done"]])) {
        self.turns = turns
    }

    func respond(to turn: TurnInput) -> AsyncThrowingStream<ModelEvent, any Error> { turns.respond(to: turn) }
    func start() { state.withLock { $0.starts += 1 } }
    func send(_ input: LiveInput) { state.withLock { $0.sent.append(input) } }
    func events() -> AsyncThrowingStream<LiveEvent, any Error> { feed.open() }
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
        feed.yield(.replyStarted)
        for line in lines { feed.yield(.reply(.commandLine(line))) }
        if let ending { feed.yield(.reply(.replyEnded(ending))) }
    }

    func emits(_ event: LiveEvent) { feed.yield(event) }
    func fail(_ error: any Error) { feed.fail(error) }

    /// Returns once the loop has dealt with everything the engine said so far.
    func settled() async { await feed.settled() }
}

final class TimingLog: Sendable {
    let items = Mutex<[TurnTiming]>([])
}

final class CommandLog: Sendable {
    let lists = Mutex<[[SpokenCommand]]>([])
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
    private let listed = CommandLog()
    private let collectors: [Task<Void, Never>]

    init(
        engine: any ModelEngine, ears: ScriptedEars = ScriptedEars(), safety: SafetySettings = SafetySettings(),
        settings: LoopSettings = LoopSettings(), clock: any LoopClock = UptimeClock()
    ) {
        self.ears = ears
        let loop = TaskLoop(parts: LoopParts(
            eyes: eyes, hands: hands, surroundings: around, showing: ScriptedShowing(eyes: eyes),
            rules: { LocalRules(settings: safety) },
            model: { LoopModel(engine: engine, settings: settings) },
            ears: ears, clock: clock
        ))
        self.loop = loop
        let seen = seen, timed = timed, listed = listed
        collectors = [
            Task { for await state in loop.states { seen.states.withLock { $0.append(state) } } },
            Task { for await timing in loop.timings { timed.items.withLock { $0.append(timing) } } },
            Task { for await list in loop.commands { listed.lists.withLock { $0.append(list) } } },
        ]
    }

    var states: [TaskState] { seen.states.withLock { $0 } }
    var timings: [TurnTiming] { timed.items.withLock { $0 } }
    /// The newest list of this listening's commands.
    var commands: [SpokenCommand] { listed.lists.withLock { $0.last ?? [] } }
    var failure: TaskFailure? {
        if case .failed(let failure) = states.last { return failure }
        return nil
    }

    func until(_ what: String, _ holds: @Sendable () -> Bool) async throws {
        for _ in 0..<2000 {
            if holds() { return }
            try await Task.sleep(for: .milliseconds(2))
        }
        throw Harness.Missing(what: "\(what); states were \(states); commands were \(commands)")
    }

    func listening() async throws {
        await loop.listen()
        try await until("the microphone to open") { ears.isOpen }
    }

    func ended() async throws -> TaskState? {
        try await until("the task to end") { states.contains(where: \.isFinal) }
        return states.last
    }

    /// How many tasks ended with each state, in order.
    var ends: [TaskState] { states.filter(\.isFinal) }

    /// The commands' texts and how each stands.
    var standing: [String] { commands.map { "\($0.text): \($0.status)" } }

    /// Waits until the newest list of commands stands so. The lists come on a stream of their
    /// own, so the one before a state may reach the test after that state.
    func commandsStand(_ expected: [String]) async throws {
        try await until("the commands to stand as \(expected)") { standing == expected }
    }

    func commandsAre(_ expected: [SpokenCommand]) async throws {
        try await until("the commands to be \(expected)") { commands == expected }
    }
}

@Suite struct SpokenTaskTests {
    @Test func aSpokenRequestStartsTheTaskAtOnceAndListeningGoesOnAfterIt() async throws {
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
        // Only the turn-based engine: no sound is asked for.
        #expect(harness.ears.state.withLock { $0.withAudio } == false)
        try await harness.commandsStand(["Press OK: done"])
        // The microphone stays on for the next command, and the screen stays open for it.
        #expect(harness.ears.isOpen)
        #expect(await harness.loop.isListening)
        #expect(harness.eyes.state.withLock { $0.closed } == 0)

        await harness.loop.stop(.stopButton)
        try await harness.until("the microphone to close") { !harness.ears.isOpen }
        #expect(await !harness.loop.isListening)
        try await harness.until("the commands to be cleared") { harness.commands.isEmpty }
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
        // Said aloud, stop leaves listening on for the next command.
        #expect(harness.ears.isOpen)
        #expect(await harness.loop.isListening)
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

    @Test func theRunningCommandCarriedOnAfterItsPauseChangesTheTaskInPlace() async throws {
        let rest = Latch()
        let engine = ScriptedEngine([[.line("move 5,5"), .hold(rest), .line("done Half")], [.line("done Both")]])
        let harness = VoiceHarness(engine: engine)
        try await harness.listening()
        let began = Instant.now
        harness.ears.hears(.phrase(text: "Open notes", isFinal: true, request: 1, speechStart: began, speechEnd: .now))
        try await harness.until("the first line") { harness.hands.ran == ["move 5,5"] }

        // A pause inside the sentence ended the request early; the rest comes as the same request.
        let end = Instant.now
        harness.ears.hears(.phrase(text: "Open notes and the calendar", isFinal: true, request: 1, speechStart: began, speechEnd: end))

        #expect(try await harness.ended() == .finished(summary: "Both"))
        rest.open()
        // The same task, told the whole request with the next turn; the reply it cut short is
        // not carried out, and nothing was done twice.
        let turns = engine.turns.withLock { $0 }
        #expect(turns.count == 2)
        #expect(turns[1].instruction == "Open notes and the calendar")
        #expect(turns[1].confirmed.contains(ConfirmedCommand(line: "note", result: TaskLoop.correctedNote)))
        #expect(harness.hands.ran == ["move 5,5", "done Both"])
        #expect(harness.ends == [.finished(summary: "Both")])
        try await harness.commandsAre([SpokenCommand(id: 1, text: "Open notes and the calendar", status: .done, corrections: 1)])
        try await harness.until("the turns") { harness.timings.count == 2 }
        #expect(harness.timings[1].heard == end)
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
        // One engine for every command of the listening: open while it listens on, closed
        // with the microphone once it ends.
        #expect(engine.state.withLock { $0.stops } == 0)
        #expect(harness.ears.isOpen)
        await harness.loop.stop(.stopButton)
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

    @Test func saidStopStopsALiveTaskAndListeningGoesOn() async throws {
        let engine = ScriptedListeningEngine(ScriptedEngine([[.hold(Latch())]]))
        let harness = VoiceHarness(engine: engine)
        try await speak(harness, engine)
        engine.replies(["move 5,5"])
        try await harness.until("the first line") { harness.hands.ran == ["move 5,5"] }

        harness.ears.says("stop", final: false, request: 2, startedAt: .now)

        #expect(try await harness.ended() == .stopped)
        #expect(engine.state.withLock { $0.cancels } >= 1)
        #expect(engine.state.withLock { $0.stops } == 0)
        // "Stop" again, with nothing running, ends listening and closes the session.
        harness.ears.says("Stop", request: 3, startedAt: .now)
        // The loop ends listening while it still takes in that "Stop": the microphone goes
        // off once it is done with it, which may come after the session closed.
        try await harness.until("the session and the microphone to close") {
            engine.state.withLock { $0.stops } == 1 && !harness.ears.isOpen
        }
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

    @Test func withoutWordsWhatTheUserSaysDuringATaskBecomesItsNextTurn() async throws {
        let first = Latch()
        let engine = ScriptedListeningEngine(ScriptedEngine([[.hold(first)], [.line("done")]]))
        // Ears that give sound and speech marks only, as on a Mac with no speech model.
        let harness = VoiceHarness(engine: engine, ears: ScriptedEars(transcribes: false))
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

@Suite struct SpokenQueueTests {
    private func notes(_ elements: [SeenElement] = []) -> SeenMap {
        SeenMap(version: 1, app: ScriptedSurroundings.notes, elements: elements)
    }

    /// The user says a final request, with its speech ending now.
    @discardableResult
    private func say(_ harness: VoiceHarness, _ text: String, request: Int) -> Instant {
        let end = Instant.now
        harness.ears.hears(.phrase(text: text, isFinal: true, request: request, speechStart: end, speechEnd: end))
        return end
    }

    private func instructions(_ engine: ScriptedEngine) -> [String] {
        engine.turns.withLock { $0.map(\.instruction).filter { !$0.isEmpty } }
    }

    @Test func twoCommandsInARowRunOneAfterTheOtherWithNoClick() async throws {
        let first = Latch()
        let engine = ScriptedEngine([[.line("move 5,5"), .hold(first)], [.line("done One")], [.line("done Two")]])
        let harness = VoiceHarness(engine: engine)
        try await harness.listening()
        say(harness, "Open notes", request: 1)
        try await harness.until("the first line") { harness.hands.ran == ["move 5,5"] }

        let second = say(harness, "Open the calendar", request: 2)
        try await harness.until("the second to wait") { harness.standing == ["Open notes: running", "Open the calendar: queued"] }
        // It waits: nothing of it is asked while the first runs.
        try await Task.sleep(for: .milliseconds(20))
        #expect(engine.turns.withLock { $0.count } == 1)

        first.open()
        try await harness.until("both to end") { harness.ends.count == 2 }
        #expect(harness.ends == [.finished(summary: "One"), .finished(summary: "Two")])
        #expect(instructions(engine) == ["Open notes", "Open the calendar"])
        try await harness.commandsStand(["Open notes: done", "Open the calendar: done"])
        // The second command's first turn is timed from the end of its own speech.
        try await harness.until("the turns") { harness.timings.count == 3 }
        #expect(harness.timings[2].heard == second)
        #expect(harness.ears.isOpen)
    }

    @Test func threeCommandsRunInTheOrderSaid() async throws {
        let first = Latch()
        let engine = ScriptedEngine([[.hold(first), .line("done 1")], [.line("done 2")], [.line("done 3")]])
        let harness = VoiceHarness(engine: engine)
        try await harness.listening()
        say(harness, "Open notes", request: 1)
        try await harness.until("the first turn") { engine.turns.withLock { $0.count } == 1 }

        say(harness, "Open the calendar", request: 2)
        say(harness, "Open mail", request: 3)
        try await harness.until("both to wait") { harness.commands.count == 3 }
        #expect(harness.standing == ["Open notes: running", "Open the calendar: queued", "Open mail: queued"])

        first.open()
        try await harness.until("all three to end") { harness.ends.count == 3 }
        #expect(harness.ends == [.finished(summary: "1"), .finished(summary: "2"), .finished(summary: "3")])
        #expect(instructions(engine) == ["Open notes", "Open the calendar", "Open mail"])
    }

    @Test func aCorrectionChangesTheRunningTaskInsteadOfWaiting() async throws {
        let first = Latch()
        let engine = ScriptedEngine([[.line("move 5,5"), .hold(first), .line("done Safari")], [.line("done Mail")]])
        let harness = VoiceHarness(engine: engine)
        try await harness.listening()
        say(harness, "Open Safari", request: 1)
        try await harness.until("the first line") { harness.hands.ran == ["move 5,5"] }

        say(harness, "No, open Mail instead", request: 2)

        #expect(try await harness.ended() == .finished(summary: "Mail"))
        first.open()
        let turns = engine.turns.withLock { $0 }
        #expect(turns.count == 2)
        #expect(turns[1].instruction == "No, open Mail instead")
        #expect(turns[1].confirmed == [
            ConfirmedCommand(line: "move 5,5", result: "ok"), ConfirmedCommand(line: "note", result: TaskLoop.correctedNote),
        ])
        #expect(!harness.hands.ran.contains("done Safari"))
        try await harness.commandsAre([SpokenCommand(id: 1, text: "Open Safari", status: .done, corrections: 1)])
    }

    @Test func aCorrectionDuringASafetyPauseCancelsThePausedStep() async throws {
        var safety = SafetySettings()
        safety.pauseMilliseconds = 60_000
        let engine = ScriptedEngine([["click #1"], ["done Kept"]].map { $0.map(ScriptedEngine.Step.line) })
        let harness = VoiceHarness(engine: engine, safety: safety)
        harness.hands.state.withLock { $0.map = notes([.button(1, "Send")]) }
        try await harness.listening()
        say(harness, "Send the message", request: 1)
        try await harness.until("the pause") { harness.states.contains(where: waitsForAnAnswer) }

        say(harness, "No, don't send it", request: 2)

        #expect(try await harness.ended() == .finished(summary: "Kept"))
        #expect(!harness.hands.ran.contains("click #1"))
        #expect(engine.turns.withLock { $0[1].instruction } == "No, don't send it")
    }

    @Test func stopStopsTheRunningTaskAndEmptiesTheQueue() async throws {
        let first = Latch()
        let engine = ScriptedEngine([[.line("move 5,5"), .hold(first), .line("click 6,6")]])
        let harness = VoiceHarness(engine: engine)
        try await harness.listening()
        say(harness, "Open notes", request: 1)
        try await harness.until("the first line") { harness.hands.ran == ["move 5,5"] }
        say(harness, "Open the calendar", request: 2)
        say(harness, "Open mail", request: 3)
        try await harness.until("both to wait") { harness.commands.count == 3 }

        harness.ears.says("stop", final: false, request: 4, startedAt: .now)

        #expect(try await harness.ended() == .stopped)
        first.open()
        try await harness.commandsStand(["Open notes: stopped", "Open the calendar: stopped", "Open mail: stopped"])
        try await Task.sleep(for: .milliseconds(30))
        #expect(engine.turns.withLock { $0.count } == 1)
        #expect(!harness.hands.ran.contains("click 6,6"))
        // Listening goes on: the next command is heard.
        #expect(harness.ears.isOpen)
        say(harness, "Open notes again", request: 5)
        try await harness.until("the next command") { harness.ends.count == 2 }
        #expect(instructions(engine).last == "Open notes again")
    }

    @Test func aTakeoverHoldsTheQueueUntilResume() async throws {
        let first = Latch()
        let engine = ScriptedEngine([[.line("move 5,5"), .hold(first)], [.line("done One")], [.line("done Two")]])
        let harness = VoiceHarness(engine: engine)
        try await harness.listening()
        say(harness, "Open notes", request: 1)
        try await harness.until("the first line") { harness.hands.ran == ["move 5,5"] }
        say(harness, "Open the calendar", request: 2)
        try await harness.until("the second to wait") { harness.commands.count == 2 }

        await harness.loop.pause()
        try await harness.until("the takeover") { harness.states.contains(.takenOver) }
        first.open()
        try await Task.sleep(for: .milliseconds(30))
        #expect(engine.turns.withLock { $0.count } == 1)
        #expect(harness.standing == ["Open notes: running", "Open the calendar: queued"])

        await harness.loop.resume()
        try await harness.until("both to end") { harness.ends.count == 2 }
        #expect(instructions(engine) == ["Open notes", "Open the calendar"])
    }

    @Test func aSafetyPauseHoldsTheQueue() async throws {
        var safety = SafetySettings()
        safety.pauseMilliseconds = 60_000
        let engine = ScriptedEngine(lines: [["click #1"], ["done One"], ["done Two"]])
        let harness = VoiceHarness(engine: engine, safety: safety)
        harness.hands.state.withLock { $0.map = notes([.button(1, "Send")]) }
        try await harness.listening()
        say(harness, "Send the message", request: 1)
        try await harness.until("the pause") { harness.states.contains(where: waitsForAnAnswer) }
        say(harness, "Open the calendar", request: 2)
        try await harness.until("the second to wait") { harness.commands.count == 2 }
        try await Task.sleep(for: .milliseconds(30))
        #expect(engine.turns.withLock { $0.count } == 1)

        await harness.loop.confirmNow()
        try await harness.until("both to end") { harness.ends.count == 2 }
        #expect(harness.hands.ran.contains("click #1"))
        #expect(instructions(engine) == ["Send the message", "Open the calendar"])
    }

    @Test func aRefusedCommandIsRefusedWhereverItStandsInTheQueue() async throws {
        let first = Latch()
        let engine = ScriptedEngine([[.hold(first), .line("done One")], [.line("click 50,50")]])
        let harness = VoiceHarness(engine: engine)
        try await harness.listening()
        say(harness, "Open notes", request: 1)
        try await harness.until("the first turn") { engine.turns.withLock { $0.count } == 1 }
        say(harness, "Open the keychain", request: 2)
        try await harness.until("the second to wait") { harness.commands.count == 2 }
        harness.around.state.withLock {
            $0.under = SeenApp(processIdentifier: 7, bundleIdentifier: "com.apple.keychainaccess", name: "Keychain Access")
        }

        first.open()
        try await harness.until("the refusal") { !harness.hands.refused.isEmpty }
        #expect(harness.hands.refused[0].reason.contains("Keychain Access is off limits"))
        await harness.loop.stop(.stopButton)
    }

    @Test func aFailedCommandDropsTheQueueAndEndsListening() async throws {
        let first = Latch()
        let engine = ScriptedEngine([[.hold(first), .fail(ModelError.rejected(status: 401, message: "bad key"))]])
        let harness = VoiceHarness(engine: engine)
        try await harness.listening()
        say(harness, "Open notes", request: 1)
        try await harness.until("the first turn") { engine.turns.withLock { $0.count } == 1 }
        say(harness, "Open the calendar", request: 2)
        try await harness.until("the second to wait") { harness.commands.count == 2 }

        first.open()

        _ = try await harness.ended()
        #expect(harness.failure != nil)
        try await harness.until("the microphone to close") { !harness.ears.isOpen }
        #expect(engine.turns.withLock { $0.count } == 1)
    }

    @Test func escapeTwiceWhileListeningBetweenCommandsEndsListening() async throws {
        let harness = VoiceHarness(engine: ScriptedEngine(lines: [["done"]]))
        try await harness.listening()
        let now = Instant.now
        await harness.loop.noteUser(UserEvent(.escape, at: now))
        await harness.loop.noteUser(UserEvent(.escape, at: Instant(nanoseconds: now.nanoseconds + 300_000_000)))
        #expect(try await harness.ended() == .stopped)
        try await harness.until("the microphone to close") { !harness.ears.isOpen }
    }

    /// The person goes on half a second after the pause that ended the first half, and the
    /// loop has heard them begin before the model's reply to that half arrives. The loop's
    /// clock stands still, so the words are waited for however late they come.
    @Test func aPauseInsideASentenceActsOnNothingSaidAfterIt() async throws {
        let clock = TestClock()
        let first = Latch()
        let engine = ScriptedEngine([[.hold(first), .line("click 6,6"), .line("done Half")], [.line("done Whole")]])
        let harness = VoiceHarness(engine: engine, clock: clock)
        try await harness.listening()
        let began = clock.now
        harness.ears.hears(.phrase(text: "Create a folder", isFinal: true, request: 1, speechStart: began, speechEnd: began))
        try await harness.until("the first turn") { engine.turns.withLock { $0.count } == 1 }

        harness.ears.hears(.speechStarted(began.advanced(by: .milliseconds(500))))
        await harness.ears.settled()
        first.open()
        harness.ears.hears(.speechEnded(began.advanced(by: .milliseconds(1500))))
        harness.ears.hears(.phrase(
            text: "Create a folder called invoices", isFinal: true, request: 1, speechStart: began,
            speechEnd: began.advanced(by: .milliseconds(1500))
        ))

        #expect(try await harness.ended() == .finished(summary: "Whole"))
        #expect(harness.hands.ran == ["done Whole"])
        #expect(engine.turns.withLock { $0[1].instruction } == "Create a folder called invoices")
    }

    @Test func aCommandSaidDuringATaskHoldsItOnlyUntilItsWordsAreKnown() async throws {
        let clock = TestClock()
        let first = Latch()
        let engine = ScriptedEngine([[.hold(first), .line("move 5,5"), .line("done One")], [.line("done Two")]])
        let harness = VoiceHarness(engine: engine, clock: clock)
        try await harness.listening()
        let said = clock.now
        harness.ears.hears(.phrase(text: "Open notes", isFinal: true, request: 1, speechStart: said, speechEnd: said))
        try await harness.until("the first turn") { engine.turns.withLock { $0.count } == 1 }

        harness.ears.hears(.speechStarted(said.advanced(by: .milliseconds(500))))
        await harness.ears.settled()
        first.open()
        let end = said.advanced(by: .milliseconds(1500))
        harness.ears.hears(.speechEnded(end))
        harness.ears.hears(.phrase(
            text: "Open the calendar", isFinal: true, request: 2, speechStart: said.advanced(by: .milliseconds(500)), speechEnd: end
        ))

        // A command of its own: the running reply goes on where it waited, nothing dropped.
        try await harness.until("both to end") { harness.ends.count == 2 }
        #expect(harness.hands.ran == ["move 5,5", "done One", "done Two"])
        #expect(engine.turns.withLock { $0.count } == 2)
    }

    @Test func speechWithNoWordsLetsTheReplyGoOn() async throws {
        let first = Latch()
        let engine = ScriptedEngine([[.hold(first), .line("move 5,5"), .line("done")]])
        let harness = VoiceHarness(engine: engine)
        try await harness.listening()
        say(harness, "Open notes", request: 1)
        try await harness.until("the first turn") { engine.turns.withLock { $0.count } == 1 }

        // A cough: speech starts and ends, and Hearing finds no words in it.
        harness.ears.hears(.speechStarted(.now))
        first.open()
        harness.ears.hears(.speechEnded(.now))

        #expect(try await harness.ended() == .finished(summary: ""))
        #expect(harness.hands.ran == ["move 5,5", "done"])
    }

    @Test func aCommandSaidLongAfterTheRunningOneEndedDoesNotHoldIt() async throws {
        let first = Latch()
        let next = Latch()
        let engine = ScriptedEngine([[.hold(first), .line("move 5,5"), .hold(next), .line("done One")], [.line("done Two")]])
        let harness = VoiceHarness(engine: engine)
        try await harness.listening()
        // The running command ended three seconds ago, longer than Hearing carries a request on.
        let long = Instant(nanoseconds: Instant.now.nanoseconds - 3_000_000_000)
        harness.ears.hears(.phrase(text: "Open notes", isFinal: true, request: 1, speechStart: long, speechEnd: long))
        try await harness.until("the first turn") { engine.turns.withLock { $0.count } == 1 }

        harness.ears.hears(.speechStarted(.now))
        first.open()
        // A new request: the task goes on acting while it is said.
        try await harness.until("the line to run") { harness.hands.ran == ["move 5,5"] }
        harness.ears.hears(.speechEnded(.now))
        say(harness, "Open the calendar", request: 2)
        try await harness.until("it to wait") { harness.commands.count == 2 }
        next.open()
        try await harness.until("both to end") { harness.ends.count == 2 }
    }

    // MARK: The always-listening engine

    /// The first command is begun by the engine from the sound; the task's next turn holds.
    private func liveTask(_ engine: ScriptedListeningEngine, _ harness: VoiceHarness) async throws {
        try await harness.listening()
        harness.ears.hears(.speechStarted(.now))
        try await harness.until("the screen to be sent") { engine.sentKinds.contains("frame") }
        harness.ears.hears(.speechEnded(.now))
        engine.replies(["move 5,5"])
        try await harness.until("the next turn") { engine.turns.turns.withLock { $0.count } == 1 }
    }

    /// The user speaks during the task and the engine begins a reply to it. Returns when the
    /// speech started and ended, as the ears said.
    @discardableResult
    private func speaksDuring(
        _ engine: ScriptedListeningEngine, _ harness: VoiceHarness, replying lines: [String]
    ) async throws -> (start: Instant, end: Instant) {
        let frames = engine.sentKinds.filter { $0 == "frame" }.count
        let start = Instant.now
        harness.ears.hears(.speechStarted(start))
        try await harness.until("the new screen") { engine.sentKinds.filter { $0 == "frame" }.count == frames + 1 }
        let end = Instant.now
        harness.ears.hears(.speechEnded(end))
        engine.replies(lines, ending: nil)
        return (start, end)
    }

    private func words(_ harness: VoiceHarness, _ text: String, request: Int, of speech: (start: Instant, end: Instant)) {
        harness.ears.hears(.phrase(text: text, isFinal: true, request: request, speechStart: speech.start, speechEnd: speech.end))
    }

    /// The always-listening engine hears every command, also one said during a task, and works
    /// through them itself in the order said: queued as well, each was carried out twice
    /// (GPT-Realtime-2.1, virtual Mac, 18 December 2026). So a command said during a task joins it.
    @Test func onTheLiveEngineACommandSaidDuringATaskJoinsIt() async throws {
        let first = Latch()
        let engine = ScriptedListeningEngine(ScriptedEngine([[.hold(first)], [.line("done Both")]]))
        let harness = VoiceHarness(engine: engine)
        try await liveTask(engine, harness)

        let speech = try await speaksDuring(engine, harness, replying: ["click 9,9"])
        words(harness, "Open the calendar", request: 2, of: speech)
        try await harness.until("it to join") { harness.commands.count == 2 }
        first.open()
        try await harness.until("its line") { harness.hands.ran.contains("click 9,9") }
        engine.emits(.reply(.replyEnded(.completed)))

        #expect(try await harness.ended() == .finished(summary: "Both"))
        #expect(harness.ends.count == 1)
        #expect(harness.hands.ran == ["move 5,5", "click 9,9", "done Both"])
        try await harness.commandsStand([": done", "Open the calendar: done"])
        // Its first turn is timed from the end of its own speech.
        try await harness.until("the turns") { harness.timings.contains { $0.heard == speech.end } }
    }

    @Test func onTheLiveEngineACorrectionIsTheEnginesNextTurn() async throws {
        let first = Latch()
        let engine = ScriptedListeningEngine(ScriptedEngine([[.hold(first)], [.line("done")]]))
        let harness = VoiceHarness(engine: engine)
        try await liveTask(engine, harness)

        let speech = try await speaksDuring(engine, harness, replying: ["click 7,7"])
        words(harness, "No, the other one", request: 2, of: speech)
        first.open()

        try await harness.until("the spoken line") { harness.hands.ran.contains("click 7,7") }
        engine.emits(.reply(.replyEnded(.completed)))
        #expect(try await harness.ended() == .finished(summary: ""))
        #expect(harness.hands.ran == ["move 5,5", "click 7,7", "done"])
        try await harness.until("one command, corrected once") {
            harness.commands.count == 1 && harness.commands.first?.corrections == 1
        }
    }

    @Test func onTheLiveEngineACommandWhoseReplyComesAfterTheTaskStartsATaskOfItsOwn() async throws {
        let first = Latch()
        let engine = ScriptedListeningEngine(ScriptedEngine([[.hold(first), .line("done One")], [.line("done Two")]]))
        let harness = VoiceHarness(engine: engine)
        try await liveTask(engine, harness)

        // Said during the task; the engine has not replied to it when the task ends.
        let speech = (start: Instant.now, end: Instant.now)
        harness.ears.hears(.speechStarted(speech.start))
        harness.ears.hears(.speechEnded(speech.end))
        words(harness, "Open the calendar", request: 2, of: speech)
        try await harness.until("it to join") { harness.commands.count == 2 }
        first.open()
        try await harness.until("the first to end") { harness.ends.count == 1 }
        try await harness.until("it to wait") { harness.standing == [": done", "Open the calendar: queued"] }

        engine.replies(["click 9,9"])

        try await harness.until("its task to end") { harness.ends.count == 2 }
        #expect(harness.hands.ran == ["move 5,5", "done One", "click 9,9", "done Two"])
        try await harness.commandsStand([": done", "Open the calendar: done"])
    }

    @Test func onTheLiveEngineStopDropsAReplyToWhatWasSaidBeforeIt() async throws {
        let engine = ScriptedListeningEngine(ScriptedEngine([[.hold(Latch())]]))
        let harness = VoiceHarness(engine: engine)
        try await liveTask(engine, harness)
        let speech = (start: Instant.now, end: Instant.now)
        harness.ears.hears(.speechStarted(speech.start))
        harness.ears.hears(.speechEnded(speech.end))
        words(harness, "Open the calendar", request: 2, of: speech)
        try await harness.until("it to join") { harness.commands.count == 2 }

        harness.ears.says("stop", final: false, request: 3, startedAt: .now)
        #expect(try await harness.ended() == .stopped)
        // The engine's reply to the command said before "stop" comes only now.
        engine.replies(["click 9,9"])
        await engine.settled()
        #expect(await !harness.loop.isRunning)

        #expect(harness.ends == [.stopped])
        #expect(!harness.hands.ran.contains("click 9,9"))
        try await harness.commandsStand([": stopped", "Open the calendar: stopped"])
        #expect(harness.ears.isOpen)
    }

    /// The real service may answer speech again after the task that took it in is over:
    /// GPT-Realtime-2.1 then did the same commands a second time (virtual Mac, 18 December 2026).
    @Test func onTheLiveEngineAReplyToSpeechATaskTookInStartsNothingAfterIt() async throws {
        let first = Latch()
        let engine = ScriptedListeningEngine(ScriptedEngine([[.hold(first)], [.line("done Both")]]))
        let harness = VoiceHarness(engine: engine)
        try await liveTask(engine, harness)
        let speech = try await speaksDuring(engine, harness, replying: ["click 9,9"])
        words(harness, "Open the calendar", request: 2, of: speech)
        first.open()
        try await harness.until("its line") { harness.hands.ran.contains("click 9,9") }
        engine.emits(.reply(.replyEnded(.completed)))
        try await harness.until("the task to end") { harness.ends.count == 1 }

        engine.replies(["click 8,8"])
        await engine.settled()

        #expect(await !harness.loop.isRunning)
        #expect(harness.ends.count == 1)
        #expect(!harness.hands.ran.contains("click 8,8"))
        try await harness.commandsStand([": done", "Open the calendar: done"])
    }

    /// The service's own detection ends speech after 500 ms of quiet and begins its reply then;
    /// Hearing ends it after 600. A reply that begins before Hearing has said the speech ended
    /// answers that speech: a command said after a task ended starts its own task. Before
    /// FLY-86 the reply was taken for one to the speech before, which that task had taken in,
    /// and was dropped: the command was lost.
    @Test func onTheLiveEngineAReplyThatBeginsBeforeHearingEndsTheSpeechAnswersIt() async throws {
        let clock = TestClock()
        let engine = ScriptedListeningEngine(ScriptedEngine(lines: [["done One"], ["done Two"]]))
        let harness = VoiceHarness(engine: engine, clock: clock)
        try await harness.listening()
        harness.ears.hears(.speechStarted(clock.now))
        try await harness.until("the screen to be sent") { engine.sentKinds.contains("frame") }
        clock.advance(by: .seconds(1))
        harness.ears.hears(.speechEnded(clock.now))
        await harness.ears.settled()
        engine.replies(["move 5,5"])
        try await harness.until("the first to end") { harness.ends.count == 1 }

        clock.advance(by: .seconds(1))
        harness.ears.hears(.speechStarted(clock.now))
        try await harness.until("the new screen") { engine.sentKinds.filter { $0 == "frame" }.count == 2 }
        engine.replies(["click 9,9"])
        await engine.settled()
        clock.advance(by: .seconds(1))
        let end = clock.now
        harness.ears.hears(.speechEnded(end))

        try await harness.until("the second to end") { harness.ends.count == 2 }
        #expect(harness.ends == [.finished(summary: "One"), .finished(summary: "Two")])
        #expect(harness.hands.ran == ["move 5,5", "done One", "click 9,9", "done Two"])
        // Its turn is timed from the end of its own speech.
        try await harness.until("the turns") { harness.timings.contains { $0.heard == end } }
    }
}

@Suite struct SpokenAnswerAndQuietTests {
    private func say(_ harness: VoiceHarness, _ text: String, request: Int) {
        let end = Instant.now
        harness.ears.hears(.phrase(text: text, isFinal: true, request: request, speechStart: end, speechEnd: end))
    }

    private func pausing(_ harness: VoiceHarness) async throws {
        try await harness.until("the pause") { harness.states.contains(where: waitsForAnAnswer) }
    }

    /// "Send" asks before sending, with no deadline; "Delete" pauses with one.
    private func sendHarness(_ engine: ScriptedEngine, button: String = "Send") -> VoiceHarness {
        var safety = SafetySettings()
        safety.pauseMilliseconds = 60_000
        let harness = VoiceHarness(engine: engine, safety: safety)
        harness.hands.state.withLock { $0.map = SeenMap(version: 1, app: ScriptedSurroundings.notes, elements: [.button(1, button)]) }
        return harness
    }

    @Test func aSpokenYesAnswersThePauseAndTheStepRuns() async throws {
        let harness = sendHarness(ScriptedEngine(lines: [["click #1"], ["done Sent"]]))
        try await harness.listening()
        say(harness, "Send the message", request: 1)
        try await pausing(harness)

        say(harness, "Oui", request: 2)

        #expect(try await harness.ended() == .finished(summary: "Sent"))
        #expect(harness.hands.ran.contains("click #1"))
        // An answer is no command of its own.
        #expect(harness.commands.count == 1)
    }

    @Test func aSpokenNoDeclinesTheStepAndTheTaskGoesOn() async throws {
        let engine = ScriptedEngine(lines: [["click #1"], ["done Kept"]])
        let harness = sendHarness(engine, button: "Delete")
        try await harness.listening()
        say(harness, "Delete the note", request: 1)
        try await pausing(harness)

        say(harness, "いいえ", request: 2)

        #expect(try await harness.ended() == .finished(summary: "Kept"))
        #expect(!harness.hands.ran.contains("click #1"))
        let told = engine.turns.withLock { $0[1].confirmed }
        #expect(told.last?.result.hasPrefix("failed (declined)") == true)
        // The request stays the same: the no was an answer, not a correction.
        #expect(engine.turns.withLock { $0[1].instruction }.isEmpty)
        #expect(harness.commands.first?.corrections == 0)
    }

    @Test func aYesWithNothingToAnswerStartsNothing() async throws {
        let engine = ScriptedEngine(lines: [["done"]])
        let harness = VoiceHarness(engine: engine)
        try await harness.listening()
        say(harness, "Yes.", request: 1)
        try await Task.sleep(for: .milliseconds(30))
        #expect(engine.turns.withLock { $0.isEmpty })
        #expect(harness.commands.isEmpty)
    }

    @Test func listeningEndsAfterTheQuietThatFollowsTheLastCommand() async throws {
        let clock = TestClock()
        let quiet = LoopSettings().listeningQuiet
        let harness = VoiceHarness(engine: ScriptedEngine(lines: [["done One"], ["done Two"]]), clock: clock)
        try await harness.listening()
        say(harness, "Open notes", request: 1)
        try await harness.until("the first to end") { harness.ends.count == 1 }
        await clock.sleeping(for: quiet)

        // Speech within the quiet calls it off, and its command runs.
        harness.ears.hears(.speechStarted(clock.now))
        await harness.ears.settled()
        #expect(!clock.isSleeping(for: quiet))
        clock.advance(by: quiet)
        harness.ears.hears(.speechEnded(clock.now))
        say(harness, "Open the calendar", request: 2)
        try await harness.until("the second to end") { harness.ends.count == 2 }
        #expect(harness.ears.isOpen)

        // The quiet after the last command runs out.
        await clock.sleeping(for: quiet)
        clock.advance(by: quiet)
        try await harness.until("listening to end") { !harness.ears.isOpen && harness.ends.count == 3 }
        #expect(harness.ends == [.finished(summary: "One"), .finished(summary: "Two"), .stopped])
        #expect(await !harness.loop.isListening)
    }

    @Test func beforeTheFirstCommandListeningWaits() async throws {
        var settings = LoopSettings()
        settings.listeningQuiet = .milliseconds(50)
        let harness = VoiceHarness(engine: ScriptedEngine(lines: [["done"]]), settings: settings)
        try await harness.listening()
        harness.ears.hears(.speechStarted(.now))
        harness.ears.hears(.speechEnded(.now))
        try await Task.sleep(for: .milliseconds(150))
        #expect(harness.ears.isOpen)
        await harness.loop.stop(.stopButton)
    }

    @Test func onTheLiveEngineAnAnswerIsHeldFromTheEngine() async throws {
        var safety = SafetySettings()
        safety.pauseMilliseconds = 60_000
        let engine = ScriptedListeningEngine(ScriptedEngine(lines: [["done"]]))
        let harness = VoiceHarness(engine: engine, safety: safety)
        harness.hands.state.withLock { $0.map = SeenMap(version: 1, app: ScriptedSurroundings.notes, elements: [.button(1, "Send")]) }
        try await harness.listening()
        harness.ears.hears(.speechStarted(.now))
        try await harness.until("the screen to be sent") { engine.sentKinds.contains("frame") }
        harness.ears.hears(.speechEnded(.now))
        engine.replies(["click #1", "say after"])
        try await pausing(harness)
        let before = engine.sent.count

        let start = Instant.now
        harness.ears.hears(.speechStarted(start))
        harness.ears.hears(.audio([4, 5, 6]))
        let end = Instant.now
        harness.ears.hears(.speechEnded(end))
        harness.ears.hears(.phrase(text: "Oui", isFinal: true, request: 2, speechStart: start, speechEnd: end))

        #expect(try await harness.ended() == .finished(summary: "after"))
        // The engine heard nothing of the answer, so the reply under way went on after it.
        #expect(!engine.sent[before...].contains { $0 == .audio([4, 5, 6]) || $0 == .speechStarted })
        #expect(engine.state.withLock { $0.cancels } == 0)
        #expect(harness.hands.ran == ["move #1", "click #1", "say after", "done"])
    }

    @Test func onTheLiveEngineACommandSaidWhileWaitingIsQueuedAsText() async throws {
        var safety = SafetySettings()
        safety.pauseMilliseconds = 60_000
        let engine = ScriptedListeningEngine(ScriptedEngine(lines: [["done One"], ["done Two"]]))
        let harness = VoiceHarness(engine: engine, safety: safety)
        harness.hands.state.withLock { $0.map = SeenMap(version: 1, app: ScriptedSurroundings.notes, elements: [.button(1, "Send")]) }
        try await harness.listening()
        harness.ears.hears(.speechStarted(.now))
        try await harness.until("the screen to be sent") { engine.sentKinds.contains("frame") }
        harness.ears.hears(.speechEnded(.now))
        engine.replies(["click #1"])
        try await pausing(harness)

        let start = Instant.now
        harness.ears.hears(.speechStarted(start))
        harness.ears.hears(.speechEnded(.now))
        harness.ears.hears(.phrase(text: "Open the calendar", isFinal: true, request: 2, speechStart: start, speechEnd: .now))
        try await harness.until("it to wait") { harness.standing.last == "Open the calendar: queued" }
        await harness.loop.confirmNow()

        try await harness.until("both to end") { harness.ends.count == 2 }
        #expect(engine.turns.turns.withLock { $0.map(\.instruction) } == ["", "Open the calendar"])
        await harness.loop.stop(.stopButton)
    }
}

@Suite struct SpokenLabelTests {
    @Test(arguments: [
        ("Reply to Mira saying thanks for dinner, see you soon", "Reply to Mira…"),
        ("Send Mira a WhatsApp: thanks for the lovely evening", "Send Mira a WhatsApp…"),
        ("Open Safari", "Open Safari"),
        ("Open Safari and search for flights to Tokyo next week please", "Open Safari and search for flights to…"),
        ("Text Tom that says I'll be late", "Text Tom…"),
    ])
    func aLabelNeverHoldsADictatedMessage(text: String, label: String) {
        #expect(SpokenCommand(id: 1, text: text, status: .queued).label == label)
    }
}
