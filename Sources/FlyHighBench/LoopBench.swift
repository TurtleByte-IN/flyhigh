import AppKit
import Capture
import Clocks
import Commands
import FixtureWire
import Foundation
import Hands
import Hearing
import Loop
import Model
import Safety

/// The loop bench: one real turn of the task loop, end to end, timed from inside the loop.
///
/// One run is one task, "type a word into the fixture's field and submit it", carried out by
/// the same `TaskLoop` and the same parts the app uses: the real screen stream, the real live
/// map and command runner, the real rules, the real overlay. Only the model is a parameter:
/// a stand-in that answers at once from the live map it is sent (the default), which shows
/// what FlyHigh itself adds to a turn, or a real model through either engine.
///
/// With the default settings FlyHigh clicks and types through accessibility, so a run posts
/// no pointer event; it still acts on the Mac it runs on, and so runs only in the virtual Mac
/// (`make vm-test ARGS=loop-bench`). `--dry` acts on nothing: the hands answer "done" without
/// doing anything and the fixture opens behind every window, so it can run on a Mac somebody
/// is using. It then measures everything up to the moment a line is handed to the hands.
@MainActor
enum LoopBench {
    struct Options {
        var runs = 20
        var warmups = 1
        var dry = false
        /// As if macOS's screen recording question were due: no capture opens ahead of a task.
        var questionDue = false
        var firstTokenMs = 0.0
        /// `nil` is the stand-in.
        var model: ModelChoice?
        var output: String?
        var fixture: String?
        /// The request is spoken instead of typed: these words, recorded with the system voice
        /// and played to Hearing in place of the microphone. Several commands are separated by
        /// `|` and spoken one after another, `gapMs` apart.
        var voice: String?
        var gapMs = 2500
        /// The stand-in is the always-listening engine: it replies when speech ends.
        var liveStandIn = false
        /// Sound and speech marks only, no speech to text: the always-listening engine on a
        /// Mac without a speech model.
        var soundOnly = false
        /// No speech to text, but each request's words given when its speech ends, from the
        /// script: for the queue of commands on a Mac without a speech model (the virtual Mac).
        var knownWords = false
        /// Prints every line the model wrote, what came of it, and every state of the task.
        var trace = false

        /// The spoken commands, in order.
        var commands: [String] {
            voice?.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } ?? []
        }
    }

    static let spokenRequest = "Type hello into the text field, then press the Submit button."

    /// Three commands said one after another, each typing its own word.
    static let spokenCommands = ["apple", "banana", "cherry"]
        .map { "Type \($0) into the text field, then press the Submit button." }.joined(separator: " | ")

    static let models: [String: ModelChoice] = [
        "terra": .terra, "hydrogen": .hydrogen, "haiku": .haiku, "realtime": .realtime, "gemini-live": .geminiLive,
    ]

    static let usage = """
        Usage: flyhigh-bench loop [options]

        Times one turn of the task loop end to end, on the fixture app.

          --runs N              measured tasks (default 20)
          --warmups N           tasks run first and thrown away (default 1)
          --model NAME          a real model instead of the stand-in: \(models.keys.sorted().joined(separator: ", "))
                                (its key is read from the environment: OPENAI_API_KEY, GEMINI_API_KEY,
                                ANTHROPIC_API_KEY; every request is billed to it)
          --dry                 act on nothing and open the fixture behind every window: safe on a
                                Mac somebody is using. Times a turn up to the hand-over to the hands.
          --question-due        as if macOS's screen recording question were due, so the screen is
                                not opened while the command field is typed into but when the task
                                is sent; with --dry only
          --voice [WORDS]       speak the request instead of typing it: the words, recorded with
                                the system voice and played to Hearing in place of the microphone,
                                in open listening (default: "\(spokenRequest)"). Commands separated
                                by | are said one after another, and each is timed from its own end
          --commands            --voice with three commands in a row, each typing its own word
          --gap MS              the silence between spoken commands (default 2500)
          --live-stand-in       the stand-in model is the always-listening engine (with --voice)
          --sound-only          no speech to text, only the sound and when speech starts and ends:
                                for the always-listening engine on a Mac with no speech model
          --known-words         no speech to text, but each request's words given when Hearing
                                says its speech ended, from the script: commands in a row on a Mac
                                with no speech model (the virtual Mac)
          --trace               print every line run or refused and every state of the task
          --output PATH         where to write the raw turns as JSON
          --fixture PATH        the fixture app's executable (default: beside this one)

        Without --dry it works the fixture for real and belongs in the virtual Mac.
        """

    static func parse(_ arguments: [String]) throws -> Options {
        var options = Options()
        var rest = arguments[...]
        while let flag = rest.popFirst() {
            func value() throws -> String {
                guard let value = rest.popFirst() else { throw BenchOptions.UsageError(description: "\(flag) needs a value") }
                return value
            }
            switch flag {
            case "--runs": options.runs = max(1, Int(try value()) ?? 20)
            case "--warmups": options.warmups = max(0, Int(try value()) ?? 1)
            case "--dry": options.dry = true
            case "--question-due": options.questionDue = true
            case "--voice":
                if let next = rest.first, !next.hasPrefix("--") {
                    options.voice = String(next)
                    rest = rest.dropFirst()
                } else {
                    options.voice = spokenRequest
                }
            case "--commands": options.voice = spokenCommands
            case "--gap": options.gapMs = max(0, Int(try value()) ?? 2500)
            case "--live-stand-in": options.liveStandIn = true
            case "--sound-only": options.soundOnly = true
            case "--known-words": options.knownWords = true
            case "--trace": options.trace = true
            case "--first-token-ms": options.firstTokenMs = Double(try value()) ?? 0
            case "--model":
                let name = try value()
                guard let choice = models[name] else {
                    throw BenchOptions.UsageError(description: "no model named \(name)")
                }
                options.model = choice
            case "--output": options.output = try value()
            case "--fixture": options.fixture = try value()
            default: throw BenchOptions.UsageError(description: "unknown option \(flag)")
            }
        }
        guard !options.questionDue || options.dry else {
            throw BenchOptions.UsageError(description: "--question-due needs --dry")
        }
        return options
    }

    /// Answers from the live map it is sent, as a model would that needed no time to think:
    /// focus the field, type, press the button; on the next turn, done.
    struct StandIn: ModelEngine {
        let text: String
        let firstTokenDelay: Duration

        static func id(in map: [String], _ matches: (String) -> Bool) -> String? {
            map.first(where: matches).flatMap { $0.split(separator: " ").first.map(String.init) }
        }

        /// The lines that work the fixture, from its live map.
        static func lines(for map: [String], typing text: String) -> [String] {
            let field = id(in: map) { $0.contains(" field ") && !$0.contains(" secure") }
            let button = id(in: map) { $0.contains(" button \"Submit\"") }
            return field.flatMap { field in button.map { ["click \(field)", "text \(text)", "click \($0)"] } }
                ?? ["say The fixture is not in the live map", "done"]
        }

        /// The word after "type" in the request, so each of several spoken commands types its
        /// own; the bench's word when there is none.
        static func word(in instruction: String, or fallback: String) -> String {
            let words = instruction.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
            guard let index = words.firstIndex(where: { $0.lowercased() == "type" }), index + 1 < words.count else {
                return fallback
            }
            return words[index + 1].lowercased()
        }

        func respond(to turn: TurnInput) -> AsyncThrowingStream<ModelEvent, any Error> {
            let reply = turn.instruction.isEmpty
                ? ["done"] : Self.lines(for: turn.liveMap, typing: Self.word(in: turn.instruction, or: text))
            return AsyncThrowingStream { continuation in
                let task = Task {
                    try? await Task.sleep(for: firstTokenDelay)
                    for line in reply { continuation.yield(.commandLine(line)) }
                    continuation.yield(.replyEnded(.completed))
                    continuation.finish()
                }
                continuation.onTermination = { _ in task.cancel() }
            }
        }
    }

    /// The always-listening engine as a stand-in: it keeps the live map it is shown as the user
    /// begins to speak, and the moment speech ends it replies from it, as the fixture task. It
    /// does not hear words: the n-th request it replies to types the n-th of `texts`.
    final class LiveStandIn: ListeningEngine, @unchecked Sendable {
        private let texts: [String]
        private let firstTokenDelay: Duration
        private let lock = NSLock()
        private var map: [String] = []
        private var heard = 0
        private let stream: AsyncThrowingStream<LiveEvent, any Error>
        private let sink: AsyncThrowingStream<LiveEvent, any Error>.Continuation

        init(texts: [String], firstTokenDelay: Duration) {
            self.texts = texts
            self.firstTokenDelay = firstTokenDelay
            (stream, sink) = AsyncThrowingStream.makeStream()
        }

        private var text: String { texts.first ?? "" }

        func start() {}
        func cancel() {}
        func stop() { sink.finish() }
        func events() -> AsyncThrowingStream<LiveEvent, any Error> { stream }

        func send(_ input: LiveInput) {
            switch input {
            case .state(let liveMap, _, _): lock.withLock { map = liveMap }
            case .speechEnded:
                let (seen, word) = lock.withLock { () -> ([String], String) in
                    defer { heard += 1 }
                    return (map, texts[min(heard, texts.count - 1)])
                }
                let lines = StandIn.lines(for: seen, typing: word)
                let events = sink, delay = firstTokenDelay
                Task {
                    try? await Task.sleep(for: delay)
                    events.yield(.replyStarted)
                    for line in lines { events.yield(.reply(.commandLine(line))) }
                    events.yield(.reply(.replyEnded(.completed)))
                }
            default: break
            }
        }

        /// A typed turn, or a command that waited its turn and comes as text.
        func respond(to turn: TurnInput) -> AsyncThrowingStream<ModelEvent, any Error> {
            StandIn(text: text, firstTokenDelay: firstTokenDelay).respond(to: turn)
        }
    }

    /// Hands that print what they are handed, for `--trace`.
    struct TracingHands: HandsPort {
        let inner: any HandsPort

        func map() async -> SeenMap { await inner.map() }
        func lines(of map: SeenMap, in mapping: FrameMapping) async -> [String] { await inner.lines(of: map, in: mapping) }
        func beginReply(mapping: FrameMapping, shown: SeenMap) async { await inner.beginReply(mapping: mapping, shown: shown) }
        func run(line: String, command: Command?) async -> ActionResult {
            let result = await inner.run(line: line, command: command)
            print("  ran: \(line) → \(result.failure.map { "failed: \($0.message)" } ?? "ok")")
            return result
        }
        func refuse(line: String, reason: String) async {
            print("  refused: \(line) → \(reason)")
            await inner.refuse(line: line, reason: reason)
        }
        func finishReply() async -> [String] { await inner.finishReply() }
        func stop() async { await inner.stop() }
    }

    /// Hands that see for real and act on nothing.
    struct DryHands: HandsPort {
        let real: RealHands

        func map() async -> SeenMap { await real.map() }
        func lines(of map: SeenMap, in mapping: FrameMapping) async -> [String] { await real.lines(of: map, in: mapping) }
        func beginReply(mapping: FrameMapping, shown: SeenMap) async { await real.beginReply(mapping: mapping, shown: shown) }
        func run(line: String, command: Command?) async -> ActionResult { ActionResult(started: .now) }
        func refuse(line: String, reason: String) async { await real.refuse(line: line, reason: reason) }
        func finishReply() async -> [String] { await real.finishReply() }
        func stop() async { await real.stop() }
    }

    /// An overlay that shows nothing, for a dry run.
    struct NoShowing: Showing {
        func open() async {}
        func secure(_ fields: [CGRect]?) async {}
        func draw(line: String, mapping: FrameMapping, elements: [SeenElement]) async throws {}
        func pointer(_ state: PointerState) async {}
        func close() async {}
    }

    /// The real screen, for a dry run. The bench opens no window of its own then, and the
    /// screen stream reports own windows as hidden only once there is one to hide: with none,
    /// there is nothing of FlyHigh's in the picture.
    struct DryEyes: Eyes {
        let real: ScreenEyes
        let questionMayBeDue: Bool

        func open(longEdge: @Sendable (Int, Int, Int) -> Int) async throws(EyesError) { try await real.open(longEdge: longEdge) }
        func follow(_ app: SeenApp?) async throws(EyesError) { try await real.follow(app) }
        var ownWindowsHidden: Bool { true }
        func frame(after: Instant?, patience: Duration, masking: [CGRect]) async throws(EyesError) -> SeenFrame {
            try await real.frame(after: after, patience: patience, masking: masking)
        }
        func close() async { await real.close() }
    }

    struct TurnRecord: Codable {
        var run: Int
        /// Which of the run's spoken commands, from 1; 1 for a typed task.
        var command: Int = 1
        var turn: Int
        var lines: Int
        var ms: [String: Double]
    }

    struct Report: Codable {
        var startedAt: Date
        var host: BenchReport.Host
        var model: String
        var dry: Bool
        var runs: Int
        var completed: Int
        var turns: [TurnRecord]
    }

    static func spans(_ timing: TurnTiming) -> [LoopSpan: Double] {
        var ms: [LoopSpan: Double] = [
            .gate: timing.gated.milliseconds(since: timing.began),
            .map: timing.mapRead.milliseconds(since: timing.gated),
            .frameTake: timing.frameTaken.milliseconds(since: timing.mapRead),
            .frameToAsk: timing.asked.milliseconds(since: timing.frameTaken),
        ]
        if let firstLine = timing.firstLine { ms[.firstLine] = firstLine.milliseconds(since: timing.asked) }
        if let firstLine = timing.firstLine, let handed = timing.firstHandedOver {
            ms[.lineToHandOver] = handed.milliseconds(since: firstLine)
        }
        if let handed = timing.firstHandedOver, let action = timing.firstAction {
            ms[.handOverToAction] = action.milliseconds(since: handed)
            ms[.frameToFirstAction] = action.milliseconds(since: timing.frameTaken)
            ms[.turnToFirstAction] = action.milliseconds(since: timing.began)
        }
        if let last = timing.lastAction { ms[.frameToLastAction] = last.milliseconds(since: timing.frameTaken) }
        if let heard = timing.heard, let action = timing.firstAction {
            ms[.speechEndToFirstAction] = action.milliseconds(since: heard)
        }
        return ms
    }

    /// Records the commands with the system voice, as the hearing bench's samples were, one
    /// after another with `gapMs` of silence between, and gives ears that hear the recording in
    /// real time in place of the microphone, in open listening.
    static func spokenEars(saying commands: [String], gapMs: Int, transcribes: Bool, knownWords: Bool) async throws -> any Ears {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("flyhigh-loop-request.wav")
        let say = Process()
        say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        say.arguments = [
            "-o", url.path, "--file-format=WAVE", "--data-format=LEI16@16000",
            commands.joined(separator: " [[slnc \(gapMs)]] "),
        ]
        try say.run()
        say.waitUntilExit()
        guard say.terminationStatus == 0 else { throw BenchError("say could not record the request") }
        var settings = HearingSettings()
        settings.mode = .open
        settings.language = "en-US"
        // The speech model has to be on the Mac, as setup makes sure it is for a person.
        let state = await SpeechLanguages.state(language: "en-US", engine: settings.engine)
        if transcribes, state != .installed {
            print("The speech model for en-US is \(state); downloading it…")
            try await SpeechLanguages.download(language: "en-US", engine: settings.engine)
            print("Now it is \(await SpeechLanguages.state(language: "en-US", engine: settings.engine)).")
        }
        let source = AudioFileSource(url: url, realTime: true, leadingSilence: 0.5, trailingSilence: 2)
        let fixed = settings
        let ears = RealEars(source: source, settings: { fixed }, transcribes: transcribes && !knownWords)
        await ears.prepare()
        return knownWords ? KnownWordsEars(inner: ears, words: commands) : ears
    }

    /// Ears that hear the sound and find where speech starts and ends, and give each request's
    /// words from the script the moment its speech ends, in place of speech to text: a Mac
    /// without a speech model (the virtual Mac) then still hears commands in a row. Real
    /// Hearing hands out the final text about 50 ms after the end (`make bench-hearing`); this
    /// gives it at once.
    struct KnownWordsEars: Ears {
        let inner: RealEars
        let words: [String]

        var pushToTalk: Bool { get async { await inner.pushToTalk } }
        var transcribes: Bool { true }
        var carryOnSeconds: Double { inner.carryOnSeconds }

        func hear(audio: Bool) -> AsyncThrowingStream<Heard, any Error> {
            let heard = inner.hear(audio: audio), words = words
            return AsyncThrowingStream { continuation in
                let task = Task {
                    var request = 0
                    var start: Instant?
                    do {
                        for try await item in heard {
                            continuation.yield(item)
                            switch item {
                            case .speechStarted(let at): start = at
                            case .speechEnded(let at):
                                guard request < words.count else { continue }
                                request += 1
                                continuation.yield(.phrase(
                                    text: words[request - 1], isFinal: true, request: request, speechStart: start, speechEnd: at
                                ))
                            default: break
                            }
                        }
                        continuation.finish()
                    } catch {
                        continuation.finish(throwing: error)
                    }
                }
                continuation.onTermination = { _ in task.cancel() }
            }
        }

        func beginTalking() async { await inner.beginTalking() }
        func endTalking() async { await inner.endTalking() }
        func listenOpenly() async { await inner.listenOpenly() }
    }

    static func run(_ arguments: [String]) async throws {
        if arguments.contains("--help") { return print(usage) }
        let options = try parse(arguments)
        guard ScreenRecordingPermission.isGranted, AccessibilityPermission.isGranted else {
            throw BenchError("whatever runs this needs the Screen Recording and Accessibility permissions")
        }
        let startedAt = Date()
        let fixtureURL = options.fixture.map { URL(fileURLWithPath: $0) }
            ?? Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("flyhigh-fixture")
        guard let fixtureURL else { throw BenchError("could not work out where the fixture app is; pass --fixture") }
        let fixture = try FixtureProcess(executable: fixtureURL, behind: options.dry)
        defer { fixture.terminate() }
        var events = fixture.events.makeAsyncIterator()
        _ = try await fixture.next(from: &events, within: .seconds(10), expecting: "its window") {
            if case .ready = $0 { true } else { false }
        }
        if !options.dry { try await bringForward(fixture.processIdentifier) }

        let real = try RealHands(settings: HandsSettings(), following: options.dry ? fixture.processIdentifier : nil)
        let acting: any HandsPort = options.dry ? DryHands(real: real) : real
        let hands: any HandsPort = options.trace ? TracingHands(inner: acting) : acting
        // Printed lines reach a pipe at once, so a run that is stopped still shows how far it got.
        if options.trace { setvbuf(stdout, nil, _IOLBF, 0) }
        // Dry, nothing is shown either: the run puts no window over the Mac's own.
        let overlay = options.dry ? nil : OverlayShowing(hands: real)
        let showing: any Showing = overlay ?? NoShowing()
        var modelSettings = ModelSettings()
        if let model = options.model { modelSettings.choice = model }
        let settings = modelSettings
        let chosen = options.model
        let delay = Duration.nanoseconds(Int64(options.firstTokenMs * 1_000_000))
        let word = WordBox()
        // The bench is not FlyHigh.app: macOS's question about FlyHigh's recording is not its own.
        // A real model on a Mac somebody uses is sent the fixture alone, never their screen.
        let scope: ScreenEyes.Sharing.Scope = options.dry && chosen != nil ? .appInFront : .everything
        let screen = ScreenEyes(sharing: { ScreenEyes.Sharing(settings: CaptureSettings(), scope: scope) }, questionMayBeDue: { false })
        let live = options.liveStandIn
        var ears: (any Ears)?
        let commands = options.commands
        if !commands.isEmpty {
            ears = try await spokenEars(
                saying: commands, gapMs: options.gapMs, transcribes: !options.soundOnly && !options.knownWords,
                knownWords: options.knownWords
            )
        }
        let spoken = ears
        let loop = TaskLoop(parts: LoopParts(
            eyes: options.dry ? DryEyes(real: screen, questionMayBeDue: options.questionDue) : screen, hands: hands,
            surroundings: RealSurroundings(), showing: showing, rules: { LocalRules() },
            model: {
                let loopSettings = LoopSettings(model: settings, hands: HandsSettings())
                guard chosen != nil else {
                    let engine: any ModelEngine = live
                        ? LiveStandIn(texts: word.values, firstTokenDelay: delay)
                        : StandIn(text: word.value, firstTokenDelay: delay)
                    return LoopModel(engine: engine, settings: loopSettings)
                }
                return LoopModel(
                    engine: try Engines.engine(settings: settings, keys: ModelBench.EnvironmentKeys()), settings: loopSettings
                )
            },
            ears: spoken
        ))

        // The live map has to hold the fixture before the first task.
        let mapped = Instant.now
        while await real.map().elements.isEmpty {
            guard Instant.now.milliseconds(since: mapped) < 5000 else {
                throw BenchError("the fixture did not show up in the live map; is it the front app?")
            }
            try await Task.sleep(for: .milliseconds(20))
        }

        var states = loop.states.makeAsyncIterator()
        let timings = TimingBox()
        let said = CommandsBox()
        let collectors = [
            Task { for await timing in loop.timings { await timings.add(timing) } },
            Task { for await list in loop.commands { await said.set(list) } },
        ]
        defer { collectors.forEach { $0.cancel() } }
        var records: [TurnRecord] = []
        var completed = 0
        for number in (1 - options.warmups)...options.runs {
            // A spoken request says its own words; the words of the recording cannot change per run.
            let words = commands.isEmpty ? ["fly\(abs(number))"] : commands.map { StandIn.word(in: $0, or: "hello") }
            let text = words[0]
            word.values = words
            let instruction = chosen == nil ? "Type \(text) and submit it"
                : "In the window titled FlyHigh Fixture, type \(text) into the text field, then press the Submit button."
            let sent: Instant
            if ears != nil {
                // As in the app: the microphone button, then the requests are spoken.
                sent = .now
                await loop.listen()
            } else {
                // As in the app: the command field opens, the loop gets ready, the person types.
                await loop.prepare()
                try await Task.sleep(for: .seconds(1))
                sent = .now
                await loop.start(instruction)
            }
            // A run that does not end in a minute is stopped and counts as not finished.
            let watchdog = Task {
                guard (try? await Task.sleep(for: .seconds(60))) != nil else { return }
                await loop.stop(.stopButton)
            }
            var end: TaskState?
            while let state = await states.next() {
                if options.trace { print("  state: \(state)") }
                guard state.isFinal else { continue }
                end = state
                // Spoken commands run while listening goes on, one task each, or, on the
                // always-listening engine, taken into the running task: done when all are over.
                if ears != nil, case .finished = state, !(await said.over(count: words.count)) { continue }
                break
            }
            watchdog.cancel()
            let over = ears == nil ? 1 : await said.done
            if ears != nil, await loop.isListening {
                // Listening goes on after the last command: end it, as Cancel does.
                await loop.stop(.stopButton)
                while let state = await states.next(), state != TaskState.stopped {}
            }
            guard case .finished = end, over >= words.count else {
                print("run \(number): \(over) of \(words.count) commands done, then \(end.map { "\($0)" } ?? "no end")")
                _ = await timings.take()
                continue
            }
            if !options.dry {
                for text in words {
                    _ = try await fixture.next(from: &events, within: .seconds(5), expecting: "the press of Submit with \(text)") {
                        // Speech to text writes the word as it heard it.
                        if case .button(let value, _) = $0 { value.lowercased().contains(text) } else { false }
                    }
                }
            }
            // Every turn of the task was published before the task ended; the collector reads
            // them a moment later.
            try await Task.sleep(for: .milliseconds(50))
            let turns = await timings.take()
            guard number >= 1 else { continue }
            completed += 1
            var command = 0
            for (index, timing) in turns.enumerated() {
                // A command's first turn: the one that heard it.
                if timing.heard != nil || (ears == nil && timing.turn == 1) { command += 1 }
                var ms = spans(timing)
                if timing.turn > 1 { ms[.nextFrame] = timing.frameTaken.milliseconds(since: timing.began) }
                // A spoken request is sent while it is still being said: the span is for typing.
                if index == 0, ears == nil, let action = timing.firstAction { ms[.sentToFirstAction] = action.milliseconds(since: sent) }
                records.append(TurnRecord(
                    run: number, command: command, turn: timing.turn, lines: timing.lines,
                    ms: Dictionary(uniqueKeysWithValues: ms.map { ($0.key.rawValue, $0.value) })
                ))
            }
        }
        await loop.standDown()
        overlay?.close()

        let name = chosen.map { "\($0.provider)/\($0.model) (\($0.engine.rawValue))" } ?? "stand-in"
        print("Loop bench: \(completed) of \(options.runs) tasks finished, model \(name)\(options.dry ? ", dry" : "")\(options.questionDue ? ", question due" : ""). Milliseconds.")
        print("The turn that acts:")
        table(records.filter { $0.turn == 1 }, LoopSpan.allCases.filter { $0 != .nextFrame })
        print("The turn after it, which sees the result:")
        table(records.filter { $0.turn == 2 }, [.nextFrame, .frameToAsk, .firstLine])
        if commands.count > 1 {
            // A command waits for those said before it: from its own end of speech, that wait is
            // in the first number; from the moment its turn began, it is not.
            for command in 1...commands.count {
                print("Command \(command) of \(commands.count), its first turn:")
                let first = records.filter { $0.command == command && $0.ms[LoopSpan.speechEndToFirstAction.rawValue] != nil }
                table(first, [.speechEndToFirstAction, .turnToFirstAction])
            }
        }

        let report = Report(
            startedAt: startedAt, host: .current(framePixelWidth: 0, framePixelHeight: 0), model: name,
            dry: options.dry, runs: options.runs, completed: completed, turns: records
        )
        let stamp = startedAt.formatted(.iso8601.timeSeparator(.omitted).dateSeparator(.omitted))
        let output = URL(fileURLWithPath: options.output ?? "bench-results/flyhigh-loop-\(stamp).json")
        try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(report).write(to: output)
        print("Raw turns: \(output.path)")
        guard completed == options.runs else { throw BenchError("\(options.runs - completed) tasks did not finish") }
    }

    /// Started from a tool, the fixture asks to come forward and macOS may leave another app in
    /// front. FlyHigh works in the app in front, so the bench brings the fixture there through
    /// System Events, as the virtual Mac's checks do, and waits until it is.
    private static func bringForward(_ processIdentifier: Int32) async throws {
        let script = "tell application \"System Events\" to set frontmost of "
            + "(first process whose unix id is \(processIdentifier)) to true"
        let started = Instant.now
        while NSWorkspace.shared.frontmostApplication?.processIdentifier != processIdentifier {
            guard Instant.now.milliseconds(since: started) < 5000 else {
                throw BenchError("the fixture would not come to the front")
            }
            let osascript = Process()
            osascript.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            osascript.arguments = ["-e", script]
            osascript.standardOutput = FileHandle.nullDevice
            try osascript.run()
            osascript.waitUntilExit()
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    /// The turns of the tasks so far, as the loop published them.
    actor TimingBox {
        private var items: [TurnTiming] = []
        func add(_ timing: TurnTiming) { items.append(timing) }
        func take() -> [TurnTiming] {
            defer { items = [] }
            return items
        }
    }

    /// The newest list of the listening's commands, as the loop published it.
    actor CommandsBox {
        private var list: [SpokenCommand] = []
        func set(_ list: [SpokenCommand]) { self.list = list }
        var done: Int { list.count(where: { $0.status == .done }) }

        /// Whether that many commands were said and none is queued or running, waiting up to
        /// half a second for the list, which comes on its own stream, to catch up with a state.
        func over(count: Int) async -> Bool {
            for _ in 0..<25 {
                if list.count >= count, !list.contains(where: { $0.status == .queued || $0.status == .running }) {
                    return true
                }
                try? await Task.sleep(for: .milliseconds(20))
            }
            return false
        }
    }

    private static func table(_ records: [TurnRecord], _ spans: [LoopSpan]) {
        func pad(_ text: String, _ width: Int) -> String {
            text + String(repeating: " ", count: max(0, width - text.count))
        }
        print("  " + pad("span", 32) + pad("p50", 10) + pad("p95", 10) + pad("min", 10) + "max")
        for span in spans {
            guard let summary = Summary(of: records.compactMap { $0.ms[span.rawValue] }) else { continue }
            let numbers = [summary.p50, summary.p95, summary.min, summary.max].map { pad(String(format: "%.3f", $0), 10) }
            print("  " + pad(span.rawValue, 32) + numbers.joined())
        }
    }
}

/// The words of the task in hand, one per spoken command, read by the stand-in when the loop
/// asks for its engine.
final class WordBox: @unchecked Sendable {
    private let lock = NSLock()
    private var words = [""]

    var value: String { values.first ?? "" }

    var values: [String] {
        get { lock.withLock { words } }
        set { lock.withLock { words = newValue.isEmpty ? [""] : newValue } }
    }
}
