import Clocks
import Foundation
import Hearing
import Model
import Synchronization

/// The engine bench: `flyhigh-bench live`. It plays the recorded phrases under
/// `Tests/HearingTests/Samples` as if they came from the microphone, with a real picture of the
/// screen, to both engines, and times each from the last sound of the request:
///
/// - `speech_end_to_first_command_ms`: → the first whole command line arrived.
/// - `speech_end_to_reply_end_ms`: → the reply ended.
///
/// The ways a request is made:
/// - `turn/open`, `turn/push`: the turn-based engine. Hearing turns the speech into text on the
///   Mac, in open listening or push to talk, and the text goes to the model with the frame.
/// - `live/service`: the always-listening engine, everything streamed, the service's own
///   detection of the pause.
/// - `live/push`: the always-listening engine told when speech ends, as the talk key coming up
///   with the last word.
/// - `live/hearing`: the always-listening engine told when speech ends by Hearing's open
///   listening, at the moment it hands out its final phrase.
///
/// Nothing is clicked or typed, no sound is played and the microphone is not used. Every
/// request is billed to the key in the environment.
enum LiveBench {
    enum Way: String, Codable, CaseIterable {
        case turnOpen = "turn/open"
        case turnPush = "turn/push"
        case liveService = "live/service"
        case livePush = "live/push"
        case liveHearing = "live/hearing"

        var isLive: Bool { rawValue.hasPrefix("live") }
    }

    struct Options: Equatable, Codable {
        var providers: [String] = []
        var ways = Way.allCases
        /// Models to use instead of the suggested ones, for one provider.
        var liveModel: String?
        var turnModel: String?
        var turnReasoning = ModelSettings.Reasoning.off
        var runs = 5
        var samples = "Tests/HearingTests/Samples"
        var frame: String?
        /// Gemini Live advises at most 1280 pixels on the longer side for a screen.
        var maxEdge = 1280
        var servicePauseMs = 500
        var output: String?

        static let usage = """
            Usage: flyhigh-bench live [options]

              --provider NAME     openai or google; repeat for both
                                  (default: each whose key is in the environment)
              --way WAY           turn/open, turn/push, live/service, live/push or live/hearing;
                                  repeat for several (default: all five)
              --live-model ID     the live model, with exactly one --provider
              --turn-model ID     the turn-based model, with exactly one --provider
              --turn-reasoning L  how much the turn-based model thinks: off, low, medium, high
                                  (default off)
              --runs N            measured runs of each phrase (default 5), after one unmeasured
              --samples PATH      the recordings and their phrases.json
                                  (default Tests/HearingTests/Samples)
              --frame PATH        a picture to send (default: a screenshot taken now)
              --max-edge PIXELS   scale the picture down to this longer side (default 1280)
              --service-pause MS  the silence the service waits for in live/service (default 500)
              --output PATH       where to write the raw runs as JSON
                                  (default bench-results/flyhigh-live-bench-<time>.json)

            Keys are read from the environment: OPENAI_API_KEY and GEMINI_API_KEY. Every request
            is billed to that key. Nothing is clicked or typed; no sound is played or recorded.
            """

        static func parse(_ arguments: [String]) throws(BenchOptions.UsageError) -> Options {
            var options = Options()
            var ways: [Way] = []
            var rest = arguments[...]
            while let flag = rest.popFirst() {
                func value() throws(BenchOptions.UsageError) -> String {
                    guard let value = rest.popFirst() else { throw .init(description: "\(flag) needs a value") }
                    return value
                }
                func count(atLeast minimum: Int) throws(BenchOptions.UsageError) -> Int {
                    let text = try value()
                    guard let number = Int(text), number >= minimum else {
                        throw .init(description: "\(flag) needs a whole number of at least \(minimum), got \(text)")
                    }
                    return number
                }
                switch flag {
                case "--provider":
                    let name = try value()
                    guard name == ProviderID.openAI.rawValue || name == ProviderID.google.rawValue else {
                        throw .init(description: "no live service for provider \(name)")
                    }
                    options.providers.append(name)
                case "--way":
                    let name = try value()
                    guard let way = Way(rawValue: name) else { throw .init(description: "unknown way \(name)") }
                    ways.append(way)
                case "--live-model": options.liveModel = try value()
                case "--turn-model": options.turnModel = try value()
                case "--turn-reasoning":
                    let name = try value()
                    guard let level = ModelSettings.Reasoning(rawValue: name) else {
                        throw .init(description: "unknown reasoning level \(name)")
                    }
                    options.turnReasoning = level
                case "--runs": options.runs = try count(atLeast: 1)
                case "--samples": options.samples = try value()
                case "--frame": options.frame = try value()
                case "--max-edge": options.maxEdge = try count(atLeast: 64)
                case "--service-pause": options.servicePauseMs = try count(atLeast: 100)
                case "--output": options.output = try value()
                default: throw .init(description: "unknown option \(flag)")
                }
            }
            if !ways.isEmpty { options.ways = ways }
            if options.liveModel != nil || options.turnModel != nil, options.providers.count != 1 {
                throw .init(description: "--live-model and --turn-model need exactly one --provider")
            }
            return options
        }
    }

    struct Run: Codable {
        let provider: String
        let model: String
        let way: Way
        let sample: String
        let run: Int
        /// What Hearing or the service made of the speech, where one of them says.
        let heard: String?
        let ms: [String: Double]
        let lines: [String]
        let knownVerbLines: Int
        let end: String
        let estimatedCostUSD: Double?
    }

    struct Group: Codable {
        let provider: String
        let model: String
        let way: Way
        let runs: Int
        /// Runs whose reply held at least one line, all of them starting with a grammar verb.
        let valid: Int
        let summary: [String: Summary]
        let failure: String?
    }

    struct Report: Codable {
        var schema = 1
        let startedAt: Date
        let host: BenchReport.Host
        let options: Options
        let frameBytes: Int
        let groups: [Group]
        let runs: [Run]
    }

    /// Silence played before and after each phrase, in seconds.
    private static let lead = 0.5
    private static let tail = 3.0

    static func run(_ arguments: [String]) async throws {
        if arguments.contains("--help") { return print(Options.usage) }
        let options: Options
        do {
            options = try Options.parse(arguments)
        } catch {
            FileHandle.standardError.write(Data("\(error)\n\n\(Options.usage)\n".utf8))
            exit(64)
        }
        let keys = ModelBench.EnvironmentKeys()
        let named = options.providers.isEmpty ? [ProviderID.openAI.rawValue, ProviderID.google.rawValue] : options.providers
        let providers = named.filter { (try? keys.read(provider: $0)) != nil }
        guard !providers.isEmpty else {
            throw BenchError("no key in the environment: set OPENAI_API_KEY or GEMINI_API_KEY (doppler run -- …)")
        }
        var frameOptions = ModelBench.Options()
        frameOptions.frame = options.frame
        frameOptions.maxEdge = options.maxEdge
        let frame = try ModelBench.loadFrame(frameOptions)
        let folder = URL(fileURLWithPath: options.samples)
        let said = try JSONDecoder().decode(
            [String: String].self, from: Data(contentsOf: folder.appending(path: "phrases.json"))
        )
        let startedAt = Date()
        print("Frame: \(frame.pixelWidth)x\(frame.pixelHeight) pixels, \(frame.data.count / 1024) KB, \(frame.mediaType)")

        var runs: [Run] = []
        var groups: [Group] = []
        for provider in providers {
            for way in options.ways {
                let settings = settings(provider: provider, way: way, options: options)
                print("\n== \(provider) \(settings.choice.model), \(way.rawValue)")
                print("sample              run   first_command  reply_end  lines  heard / first line")
                var group: [Run] = []
                var failure: String?
                do {
                    for (file, _) in said.sorted(by: { $0.key < $1.key }) {
                        // One unmeasured run first: it pays for the connection and the speech model.
                        for number in (group.isEmpty ? 0 : 1)...options.runs {
                            let run = try await one(
                                folder.appending(path: file), way: way, settings: settings, frame: frame, number: number
                            )
                            print(row(run, warm: number == 0))
                            if number > 0 { group.append(run) }
                        }
                    }
                } catch {
                    failure = "\(error)"
                    print("Stopped: \(error)")
                }
                var summary: [String: Summary] = [:]
                for span in LiveSpan.allCases {
                    summary[span.rawValue] = Summary(of: group.compactMap { $0.ms[span.rawValue] })
                }
                groups.append(Group(
                    provider: provider, model: settings.choice.model, way: way, runs: group.count,
                    valid: group.count { !$0.lines.isEmpty && $0.knownVerbLines == $0.lines.count },
                    summary: summary, failure: failure
                ))
                runs += group
            }
        }

        print("\nprovider  model                    way           valid  span                            p50     p95     min     max")
        for group in groups {
            for span in LiveSpan.allCases {
                guard let numbers = group.summary[span.rawValue] else { continue }
                print(
                    pad(group.provider, 10) + pad(group.model, 25) + pad(group.way.rawValue, 14)
                        + pad("\(group.valid)/\(group.runs)", 7) + pad(span.rawValue, 32)
                        + [numbers.p50, numbers.p95, numbers.min, numbers.max].map { pad(String(format: "%.0f", $0), 8) }.joined()
                )
            }
        }

        let report = Report(
            startedAt: startedAt,
            host: .current(framePixelWidth: frame.pixelWidth, framePixelHeight: frame.pixelHeight),
            options: options, frameBytes: frame.data.count, groups: groups, runs: runs
        )
        let stamp = startedAt.formatted(.iso8601.timeSeparator(.omitted).dateSeparator(.omitted))
        let output = URL(fileURLWithPath: options.output ?? "bench-results/flyhigh-live-bench-\(stamp).json")
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(report).write(to: output)
        print("\nMilliseconds from the last sound of the request. Raw runs: \(output.path)")
    }

    static func settings(provider: String, way: Way, options: Options) -> ModelSettings {
        var settings = ModelSettings()
        let openAI = provider == ProviderID.openAI.rawValue
        if way.isLive {
            settings.choice = openAI ? .realtime : .geminiLive
            if let model = options.liveModel { settings.choice.model = model }
            settings.live.streaming = .always
            settings.live.speechDetection = way == .liveService ? .service : .onDevice
            settings.live.servicePauseMilliseconds = options.servicePauseMs
        } else {
            settings.choice = openAI ? .terra : .hydrogen
            if let model = options.turnModel { settings.choice.model = model }
            settings.reasoning = options.turnReasoning
            // Our own OpenAI usage runs in Fast mode.
            settings.openAIServiceTier = .fast
            // Every run is a new conversation, so nothing is stored to continue from.
            settings.continuesFromStoredResponse = false
        }
        return settings
    }

    // MARK: One request

    private static func one(
        _ url: URL, way: Way, settings: ModelSettings, frame: EncodedFrame, number: Int
    ) async throws -> Run {
        guard let bounds = HearingBench.speechBounds(of: try AudioFileSource.samples(of: url)) else {
            throw HearingError.audioFileUnusable("\(url.lastPathComponent) holds no sound")
        }
        let measured = way.isLive
            ? try await live(url, way: way, settings: settings, frame: frame, speechEnd: lead + bounds.end)
            : try await turn(url, way: way, settings: settings, frame: frame, speechEnd: lead + bounds.end)
        var ms: [String: Double] = [:]
        if let first = measured.firstCommand {
            ms[LiveSpan.speechEndToFirstCommand.rawValue] = first.milliseconds(since: measured.speechEnd)
        }
        if let ended = measured.replyEnd {
            ms[LiveSpan.speechEndToReplyEnd.rawValue] = ended.milliseconds(since: measured.speechEnd)
        }
        return Run(
            provider: settings.choice.provider, model: settings.choice.model, way: way,
            sample: url.lastPathComponent, run: number, heard: measured.heard, ms: ms, lines: measured.lines,
            knownVerbLines: measured.lines.count { ModelBench.verbs.contains($0.prefix { $0 != " " }) },
            end: measured.end, estimatedCostUSD: measured.cost
        )
    }

    private struct Measured {
        var speechEnd = Instant.now
        var firstCommand: Instant?
        var replyEnd: Instant?
        var heard: String?
        var lines: [String] = []
        var end = "none"
        var cost: Double?

        mutating func take(_ event: ModelEvent) {
            switch event {
            case .commandLine(let line):
                if firstCommand == nil { firstCommand = .now }
                lines.append(line)
            case .usage(let usage):
                cost = usage.estimatedCostUSD
            case .replyEnded(let reason):
                replyEnd = .now
                end = "\(reason)"
            }
        }
    }

    private static func clock() -> TurnClock {
        TurnClock(now: Date(), monotonicSeconds: Double(Instant.now.nanoseconds) / 1e9)
    }

    /// The always-listening engine. The connection is opened first, as the app keeps it open.
    private static func live(
        _ url: URL, way: Way, settings: ModelSettings, frame: EncodedFrame, speechEnd: Double
    ) async throws -> Measured {
        let engine = try LiveEngine(settings: settings, keys: ModelBench.EnvironmentKeys())
        defer { engine.stop() }
        var events = engine.events().makeAsyncIterator()
        engine.start()
        while let event = try await events.next(), event != .connected {}
        var frame = frame
        frame.capturedAt = Double(Instant.now.nanoseconds) / 1e9
        engine.send(.state(liveMap: [], heldKeys: [], clock: clock()))
        engine.send(.frame(frame))

        let began = Mutex<Instant?>(nil)
        let playing: Task<Void, any Error>
        if way == .liveHearing {
            var hearing = HearingSettings()
            hearing.mode = .open
            hearing.language = "en-US"
            hearing.keepsMicrophoneOpen = false
            let listener = SpeechListener(
                source: AudioFileSource(url: url, realTime: true, leadingSilence: lead, trailingSilence: tail),
                settings: hearing
            )
            await listener.prepare()
            let audio = await listener.audio()
            let phrases = listener.phrases()
            engine.send(.speechStarted)
            let ending = Task {
                for try await phrase in phrases where phrase.isFinal {
                    engine.send(.speechEnded)
                    break
                }
            }
            playing = Task {
                defer { ending.cancel() }
                for await chunk in audio {
                    began.withLock { $0 = $0 ?? chunk.start }
                    engine.send(.audio(chunk.samples))
                }
            }
        } else {
            let source = AudioFileSource(url: url, realTime: true, leadingSilence: lead, trailingSilence: tail)
            if way == .livePush { engine.send(.speechStarted) }
            playing = Task {
                var keyIsDown = way == .livePush
                for try await chunk in source.chunks() {
                    let start = began.withLock { started -> Instant in
                        started = started ?? chunk.start
                        return started ?? chunk.start
                    }
                    engine.send(.audio(chunk.samples))
                    // The key comes up as the last word ends.
                    if keyIsDown, chunk.start.milliseconds(since: start) >= speechEnd * 1000 {
                        keyIsDown = false
                        engine.send(.speechEnded)
                    }
                }
            }
        }
        defer { playing.cancel() }
        // A reply that never comes must not hang the bench.
        let giveUp = Task {
            try await Task.sleep(for: .seconds(speechEnd + tail + 30))
            engine.stop()
        }
        defer { giveUp.cancel() }

        var measured = Measured()
        while let event = try await events.next() {
            switch event {
            case .heard(let text): measured.heard = text
            case .reply(let reply): measured.take(reply)
            default: break
            }
            if measured.replyEnd != nil { break }
        }
        guard let started = began.withLock({ $0 }) else { throw BenchError("\(url.lastPathComponent) did not play") }
        measured.speechEnd = after(started, seconds: speechEnd)
        return measured
    }

    /// The turn-based engine behind Hearing's speech to text.
    private static func turn(
        _ url: URL, way: Way, settings: ModelSettings, frame: EncodedFrame, speechEnd: Double
    ) async throws -> Measured {
        var hearing = HearingSettings()
        hearing.mode = way == .turnPush ? .pushToTalk : .open
        hearing.language = "en-US"
        hearing.keepsMicrophoneOpen = false
        let listener = SpeechListener(
            source: AudioFileSource(url: url, realTime: true, leadingSilence: lead, trailingSilence: tail),
            settings: hearing
        )
        await listener.prepare()
        var audio = await listener.audio().makeAsyncIterator()
        let phrases = listener.phrases()
        if way == .turnPush { await listener.beginTalking() }
        guard let began = await audio.next()?.start else { throw BenchError("\(url.lastPathComponent) did not play") }
        var measured = Measured()
        measured.speechEnd = after(began, seconds: speechEnd)
        if way == .turnPush {
            let keyUp = measured.speechEnd
            Task {
                try? await Task.sleep(for: .milliseconds(max(keyUp.milliseconds(since: .now), 0)))
                await listener.endTalking()
            }
        }
        for try await phrase in phrases where phrase.isFinal {
            measured.heard = phrase.text
            break
        }
        guard let request = measured.heard, !request.isEmpty else { return measured }

        let engine = try TurnEngine(settings: settings, keys: ModelBench.EnvironmentKeys())
        var frame = frame
        frame.capturedAt = Double(Instant.now.nanoseconds) / 1e9
        for try await event in engine.respond(to: TurnInput(instruction: request, frame: frame, clock: clock())) {
            measured.take(event)
        }
        return measured
    }

    private static func after(_ instant: Instant, seconds: Double) -> Instant {
        Instant(nanoseconds: instant.nanoseconds + UInt64((seconds * 1_000_000_000).rounded()))
    }

    // MARK: The table

    private static func row(_ run: Run, warm: Bool) -> String {
        let number = { (span: LiveSpan) in run.ms[span.rawValue].map { String(format: "%.0f", $0) } ?? "-" }
        return pad(run.sample, 20) + pad(warm ? "warm" : String(run.run), 6)
            + pad(number(.speechEndToFirstCommand), 15) + pad(number(.speechEndToReplyEnd), 11)
            + pad("\(run.knownVerbLines)/\(run.lines.count)", 7)
            + (run.heard.map { "\"\($0)\" / " } ?? "") + (run.lines.first ?? "(\(run.end))")
    }

    private static func pad(_ text: String, _ width: Int) -> String {
        text.padding(toLength: max(width, text.count + 1), withPad: " ", startingAt: 0)
    }
}
