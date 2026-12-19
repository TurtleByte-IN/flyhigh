import Clocks
import Foundation
import Hearing

/// The hearing bench: `flyhigh-bench hearing`. It plays recorded phrases to the Hearing module
/// at the speed they were spoken, as if they came from the microphone, and measures how long the
/// first words and the final text take. Where speech starts and ends is read from the recording
/// itself, not from Hearing, so the numbers include Hearing's own detection.
///
/// It touches neither the microphone nor the screen. `--microphone` is a separate, manual check
/// that listens to the real microphone and prints what it hears.
enum HearingBench {
    struct Options: Equatable, Codable {
        /// The folder of 16 kHz mono recordings, with `phrases.json` saying what each one says.
        var samples = "Tests/HearingTests/Samples"
        /// Measured runs of each recording.
        var runs = 5
        var engines: [HearingSettings.Engine] = [.speech, .dictation]
        var modes: [HearingSettings.Mode] = [.open, .pushToTalk]
        /// Open listening: the pause that ends a request, in seconds.
        var pauseSeconds = HearingSettings().pauseSeconds
        /// The language the recordings are in, a BCP 47 tag.
        var language = "en-US"
        var output: String?
        /// Listen to the real microphone for this many seconds instead of measuring.
        var microphoneSeconds: Double?

        static let usage = """
            Usage: flyhigh-bench hearing [options]

              --samples DIR         recordings to play (default Tests/HearingTests/Samples)
              --runs N              measured runs of each recording (default 5)
              --engine NAME         speech, dictation or both (default both)
              --mode NAME           open, push or both (default both)
              --pause SECONDS       open listening: the pause that ends a request (default 0.6)
              --language TAG        the language of the recordings (default en-US); a speech
                                    model not on this Mac is downloaded from Apple first
              --output PATH         where to write the raw runs as JSON
                                    (default bench-results/flyhigh-hearing-<time>.json)
              --microphone SECONDS  instead of measuring, listen to the microphone for this
                                    long and print what is heard
              --help                print this

            The recordings are played to the transcriber, not to the speakers. Nothing is
            recorded and nothing leaves this Mac.
            """

        static func parse(_ arguments: [String]) throws(BenchOptions.UsageError) -> Options {
            var options = Options()
            var rest = arguments[...]
            while let flag = rest.popFirst() {
                func value() throws(BenchOptions.UsageError) -> String {
                    guard let value = rest.popFirst() else { throw .init(description: "\(flag) needs a value") }
                    return value
                }
                func seconds() throws(BenchOptions.UsageError) -> Double {
                    let text = try value()
                    guard let number = Double(text), number > 0, number.isFinite else {
                        throw .init(description: "\(flag) needs seconds, got \(text)")
                    }
                    return number
                }
                switch flag {
                case "--samples": options.samples = try value()
                case "--runs":
                    let text = try value()
                    guard let runs = Int(text), runs > 0 else {
                        throw .init(description: "--runs needs a whole number above 0, got \(text)")
                    }
                    options.runs = runs
                case "--engine":
                    switch try value() {
                    case "speech": options.engines = [.speech]
                    case "dictation": options.engines = [.dictation]
                    case "both": options.engines = [.speech, .dictation]
                    case let other: throw .init(description: "--engine is speech, dictation or both, got \(other)")
                    }
                case "--mode":
                    switch try value() {
                    case "open": options.modes = [.open]
                    case "push": options.modes = [.pushToTalk]
                    case "both": options.modes = [.open, .pushToTalk]
                    case let other: throw .init(description: "--mode is open, push or both, got \(other)")
                    }
                case "--pause": options.pauseSeconds = try seconds()
                case "--language": options.language = try value()
                case "--output": options.output = try value()
                case "--microphone": options.microphoneSeconds = try seconds()
                default: throw .init(description: "unknown option \(flag)")
                }
            }
            return options
        }
    }

    struct Run: Codable {
        let sample: String
        let engine: HearingSettings.Engine
        let mode: HearingSettings.Mode
        let run: Int
        let said: String
        let heard: String
        let correct: Bool
        /// How many revisions came before the final text.
        let partials: Int
        /// Keyed by `HearingSpan` name.
        let ms: [String: Double]
    }

    struct Report: Codable {
        struct Group: Codable {
            let engine: HearingSettings.Engine
            let mode: HearingSettings.Mode
            let correct: Int
            let runs: Int
            /// Keyed by `HearingSpan` name.
            let summary: [String: Summary]
        }

        var schema = 1
        let startedAt: Date
        let machine: String
        let system: String
        let options: Options
        let groups: [Group]
        let runs: [Run]
    }

    /// Where the speech in a recording starts and ends, in seconds from its first sample:
    /// the first and last sample louder than 1% of full scale.
    static func speechBounds(of samples: [Int16]) -> (start: Double, end: Double)? {
        let loud = { (sample: Int16) in abs(Int(sample)) > 327 }
        guard let first = samples.firstIndex(where: loud), let last = samples.lastIndex(where: loud) else {
            return nil
        }
        let rate = Double(AudioChunk.sampleRate)
        return (Double(first) / rate, Double(last + 1) / rate)
    }

    /// Lower case, no punctuation: what was said, whatever the transcriber's style.
    static func words(_ text: String) -> String {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
    }

    static func run(_ arguments: [String]) async throws {
        if arguments.contains("--help") {
            print(Options.usage)
            return
        }
        let options: Options
        do {
            options = try Options.parse(arguments)
        } catch {
            FileHandle.standardError.write(Data("\(error)\n\n\(Options.usage)\n".utf8))
            exit(64)
        }
        if let seconds = options.microphoneSeconds {
            try await listenToMicrophone(seconds: seconds, options: options)
            return
        }

        let folder = URL(fileURLWithPath: options.samples)
        let said = try JSONDecoder().decode(
            [String: String].self, from: Data(contentsOf: folder.appending(path: "phrases.json"))
        )
        let startedAt = Date()
        var runs: [Run] = []
        print(
            "sample              engine     mode        run  speech_to_started_ms  speech_end_to_ended_ms  "
                + "speech_to_first_partial_ms  speech_end_to_final_ms  heard")
        for engine in options.engines {
            switch await SpeechLanguages.state(language: options.language, engine: engine) {
            case .installed: break
            case .downloadable:
                print("Downloading the \(options.language) model of the \(engine.rawValue) engine.")
                try await SpeechLanguages.download(language: options.language, engine: engine)
            case .unsupported:
                print("The \(engine.rawValue) engine does not read \(options.language); skipped.")
                continue
            }
            for mode in options.modes {
                for (file, phrase) in said.sorted(by: { $0.key < $1.key }) {
                    // One unmeasured run first, so loading the model is not in the first number.
                    for number in 0...options.runs {
                        let run = try await measure(
                            folder.appending(path: file), said: phrase, engine: engine, mode: mode, run: number,
                            options: options
                        )
                        guard number > 0 else { continue }
                        runs.append(run)
                        print(row(run))
                    }
                }
            }
        }

        var groups: [Report.Group] = []
        print("\nengine     mode        correct  span                        p50     p95     min     max")
        for engine in options.engines {
            for mode in options.modes {
                let group = runs.filter { $0.engine == engine && $0.mode == mode }
                guard !group.isEmpty else { continue }
                var summary: [String: Summary] = [:]
                for span in HearingSpan.allCases {
                    guard let numbers = Summary(of: group.compactMap { $0.ms[span.rawValue] }) else { continue }
                    summary[span.rawValue] = numbers
                    print(
                        pad(engine.rawValue, 11) + pad(mode.rawValue, 12)
                            + pad("\(group.count(where: \.correct))/\(group.count)", 9) + pad(span.rawValue, 28)
                            + [numbers.p50, numbers.p95, numbers.min, numbers.max]
                            .map { pad(String(format: "%.0f", $0), 8) }.joined()
                    )
                }
                groups.append(
                    .init(
                        engine: engine, mode: mode, correct: group.count(where: \.correct), runs: group.count,
                        summary: summary
                    ))
            }
        }

        let host = BenchReport.Host.current(framePixelWidth: 0, framePixelHeight: 0)
        let report = Report(
            startedAt: startedAt, machine: host.machine, system: host.system, options: options, groups: groups,
            runs: runs
        )
        let stamp = startedAt.formatted(.iso8601.timeSeparator(.omitted).dateSeparator(.omitted))
        let output = URL(fileURLWithPath: options.output ?? "bench-results/flyhigh-hearing-\(stamp).json")
        try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(report).write(to: output)
        print("\n\(host.machine), \(host.system). Raw runs: \(output.path)")
    }

    private static func measure(
        _ url: URL, said: String, engine: HearingSettings.Engine, mode: HearingSettings.Mode, run: Int,
        options: Options
    ) async throws -> Run {
        let lead = 0.5
        guard let bounds = speechBounds(of: try AudioFileSource.samples(of: url)) else {
            throw HearingError.audioFileUnusable("\(url.lastPathComponent) holds no sound")
        }
        var settings = HearingSettings()
        settings.mode = mode
        settings.engine = engine
        settings.language = options.language
        settings.pauseSeconds = options.pauseSeconds
        settings.keepsMicrophoneOpen = false
        let source = AudioFileSource(
            url: url, realTime: true, leadingSilence: lead, trailingSilence: options.pauseSeconds + 1
        )
        let listener = SpeechListener(source: source, settings: settings)
        await listener.prepare()

        // The source stamps its first chunk with the moment it started to play.
        var audio = await listener.audio().makeAsyncIterator()
        let phrases = listener.phrases()
        // When each moment was handed out: the first start and the last end.
        let moments = await listener.speech()
        let watching = Task {
            var started: Instant?
            var ended: Instant?
            for await moment in moments {
                switch moment {
                case .started: started = started ?? .now
                case .ended: ended = .now
                }
            }
            return (started, ended)
        }
        if mode == .pushToTalk {
            await listener.beginTalking()
        }
        guard let began = await audio.next()?.start else {
            throw HearingError.audioFileUnusable("\(url.lastPathComponent) did not play")
        }
        let speechStart = began.nanoseconds + UInt64((lead + bounds.start) * 1_000_000_000)
        let speechEnd = began.nanoseconds + UInt64((lead + bounds.end) * 1_000_000_000)
        if mode == .pushToTalk {
            // The key comes up as the last word ends.
            Task {
                let wait = Instant(nanoseconds: speechEnd).milliseconds(since: .now)
                try? await Task.sleep(for: .milliseconds(max(wait, 0)))
                await listener.endTalking()
            }
        }

        var firstPartial: Instant?
        var final: HeardPhrase?
        var partials = 0
        for try await phrase in phrases {
            if phrase.isFinal {
                final = phrase
                break
            }
            partials += 1
            firstPartial = firstPartial ?? phrase.heardAt
        }
        watching.cancel()
        let (startedAt, endedAt) = await watching.value
        var ms: [String: Double] = [:]
        if let startedAt {
            ms[HearingSpan.speechToStarted.rawValue] = startedAt.milliseconds(since: Instant(nanoseconds: speechStart))
        }
        if let endedAt {
            ms[HearingSpan.speechEndToEnded.rawValue] = endedAt.milliseconds(since: Instant(nanoseconds: speechEnd))
        }
        if let firstPartial {
            ms[HearingSpan.speechToFirstPartial.rawValue] =
                firstPartial.milliseconds(since: Instant(nanoseconds: speechStart))
        }
        if let heardAt = final?.heardAt {
            ms[HearingSpan.speechEndToFinal.rawValue] = heardAt.milliseconds(since: Instant(nanoseconds: speechEnd))
        }
        let heard = final?.text ?? ""
        return Run(
            sample: url.lastPathComponent, engine: engine, mode: mode, run: run, said: said, heard: heard,
            correct: words(heard) == words(said), partials: partials, ms: ms
        )
    }

    private static func row(_ run: Run) -> String {
        let number = { (span: HearingSpan) in run.ms[span.rawValue].map { String(format: "%.0f", $0) } ?? "-" }
        return pad(run.sample, 20) + pad(run.engine.rawValue, 11) + pad(run.mode.rawValue, 12)
            + pad(String(run.run), 5) + pad(number(.speechToStarted), 22) + pad(number(.speechEndToEnded), 24)
            + pad(number(.speechToFirstPartial), 28) + pad(number(.speechEndToFinal), 24)
            + (run.correct ? "" : "WRONG: ") + run.heard
    }

    private static func pad(_ text: String, _ width: Int) -> String {
        text + String(repeating: " ", count: max(width - text.count, 1))
    }

    /// The manual check: the real microphone, open listening, what is heard printed as it comes.
    private static func listenToMicrophone(seconds: Double, options: Options) async throws {
        // A person asked for this check, so this is the moment to ask macOS.
        guard await MicrophonePermission.request() else {
            throw HearingError.microphoneNotPermitted
        }
        var settings = HearingSettings()
        settings.mode = .open
        settings.engine = options.engines[0]
        settings.pauseSeconds = options.pauseSeconds
        let listener = SpeechListener(settings: settings)
        let preparing = Instant.now
        await listener.prepare()
        let ready = Instant.now.milliseconds(since: preparing)
        print(String(format: "Ready after %.0f ms. Listening for %.0f s; speak.", ready, seconds))

        let noticing = Task {
            for await notice in await listener.notices() { print("notice: \(notice)") }
        }
        let hearing = Task {
            for try await phrase in listener.phrases() {
                let since = { (earlier: Instant?) -> String in
                    guard let earlier, let heardAt = phrase.heardAt else { return "-" }
                    return String(format: "%.0f ms", heardAt.milliseconds(since: earlier))
                }
                if phrase.isFinal {
                    print(
                        "final   #\(phrase.request) \(phrase.text)  [\(phrase.language ?? "?"), confidence "
                            + String(format: "%.2f", phrase.confidence ?? 0)
                            + ", \(since(phrase.speechEnd)) after the last sound]"
                    )
                } else {
                    print("partial #\(phrase.request) \(phrase.text)  [\(since(phrase.speechStart)) after the first sound]")
                }
            }
        }
        // The loudest and quietest 10 ms: shows that audio arrives, and how loud the room is.
        let measuring = Task {
            var levels: [Double] = []
            var first: Instant?
            for await chunk in await listener.audio() {
                first = first ?? .now
                let power = chunk.samples.reduce(0.0) { $0 + pow(Double($1) / 32768, 2) }
                levels.append(10 * log10(max(power / Double(max(chunk.samples.count, 1)), 1e-10)))
            }
            return (levels, first)
        }
        try await Task.sleep(for: .seconds(seconds))
        hearing.cancel()
        noticing.cancel()
        measuring.cancel()
        try await hearing.value
        _ = await noticing.value
        let (levels, first) = await measuring.value
        if let loudest = levels.max(), let quietest = levels.min(), let first {
            print(
                String(
                    format: "audio: %d chunks, first %.0f ms after listening began, %.0f to %.0f dB of full scale",
                    levels.count, first.milliseconds(since: preparing) - ready, quietest, loudest
                ))
        } else {
            print("audio: none arrived")
        }
    }
}
