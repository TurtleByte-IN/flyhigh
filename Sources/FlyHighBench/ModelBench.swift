import Clocks
import Foundation
import ImageIO
import Model

/// The model bench: `flyhigh-bench model`. It sends one real request per run to each provider
/// whose key is in the environment, with a real picture of the screen, and times the reply.
/// Nothing is clicked or typed: the commands that come back are printed, not executed.
///
/// What is measured, in milliseconds on the uptime clock:
/// - `model_first_token_ms`: the request was sent → the first text of the reply arrived.
/// - `model_first_command_ms`: the request was sent → the first whole command line arrived.
///   This is the moment FlyHigh's hands could start.
/// - `model_reply_ms`: the request was sent → the reply ended.
enum ModelBench {
    struct Options: Equatable, Codable {
        /// Provider names to run; empty means every provider whose key is in the environment.
        var providers: [String] = []
        /// A model to use instead of the provider's suggested one. Needs exactly one provider.
        var model: String?
        /// OpenAI service tiers to compare.
        var tiers: [ModelSettings.ServiceTier] = [.fast, .standard]
        var reasoning = ModelSettings.Reasoning.off
        var runs = 10
        /// Requests made first and reported apart: they pay for the connection and fill the cache.
        var warmups = 1
        var instruction = "Open Spotlight, type hello, then tell me in one short sentence what is on the screen."
        /// A picture to send instead of a fresh screenshot.
        var frame: String?
        /// The picture is scaled down so its longer side is at most this many pixels.
        var maxEdge = 1600
        var localBaseURL: String?
        var output: String?
        /// Ask OpenAI on the ChatGPT plan of whoever signs in, instead of with a key.
        var plan = false
        /// With `plan`: sign out of the bench's ChatGPT sign-in and stop.
        var planSignOut = false

        static let usage = """
            Usage: flyhigh-bench model [options]

              --provider NAME     openai, anthropic, google, local or claude-code; repeat for several
                                  (default: every provider whose key is in the environment, and
                                  claude-code when Claude Code is installed and signed in)
              --model ID          the model to ask, with exactly one --provider
              --tier TIER         OpenAI only: fast, standard or automatic; repeat to compare
                                  (default: fast and standard)
              --reasoning LEVEL   off, low, medium or high (default off)
              --runs N            measured requests per configuration (default 10)
              --warmups N         requests made first and reported apart (default 1)
              --instruction TEXT  what the model is asked to do
              --frame PATH        a picture to send (default: a screenshot taken now)
              --max-edge PIXELS   scale the picture down to this longer side (default 1600)
              --base-url URL      the local provider's server (default http://localhost:11434/v1)
              --output PATH       where to write the raw runs as JSON
                                  (default bench-results/flyhigh-model-bench-<time>.json)
              --plan              ask OpenAI on a ChatGPT plan instead of with a key: opens the
                                  browser to sign in with ChatGPT the first time, lists the
                                  models the account offers, then times them
                                  (no service tier: a plan refuses one)
              --plan-sign-out     sign the bench out of ChatGPT and stop

            Keys are read from the environment: OPENAI_API_KEY, ANTHROPIC_API_KEY, GEMINI_API_KEY,
            and FLYHIGH_LOCAL_API_KEY for a local server that wants one. Every request is billed
            to that key, or with --plan counted against the ChatGPT plan. The plan sign-in is
            kept in the Keychain apart from the app's. claude-code has no key and is billed to
            the Claude sign-in of the Claude Code on this Mac. Nothing is clicked or typed.
            """

        static func parse(_ arguments: [String]) throws(BenchOptions.UsageError) -> Options {
            var options = Options()
            var tiers: [ModelSettings.ServiceTier] = []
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
                    guard ProviderID(rawValue: name) != nil else { throw .init(description: "unknown provider \(name)") }
                    options.providers.append(name)
                case "--model": options.model = try value()
                case "--tier":
                    let name = try value()
                    guard let tier = ModelSettings.ServiceTier(rawValue: name) else {
                        throw .init(description: "unknown tier \(name)")
                    }
                    tiers.append(tier)
                case "--reasoning":
                    let name = try value()
                    guard let level = ModelSettings.Reasoning(rawValue: name) else {
                        throw .init(description: "unknown reasoning level \(name)")
                    }
                    options.reasoning = level
                case "--runs": options.runs = try count(atLeast: 1)
                case "--warmups": options.warmups = try count(atLeast: 0)
                case "--instruction": options.instruction = try value()
                case "--frame": options.frame = try value()
                case "--max-edge": options.maxEdge = try count(atLeast: 64)
                case "--base-url": options.localBaseURL = try value()
                case "--output": options.output = try value()
                case "--plan": options.plan = true
                case "--plan-sign-out":
                    options.plan = true
                    options.planSignOut = true
                default: throw .init(description: "unknown option \(flag)")
                }
            }
            if options.plan {
                guard options.providers.allSatisfy({ $0 == ProviderID.openAI.rawValue }) else {
                    throw .init(description: "--plan asks OpenAI only")
                }
                options.providers = [ProviderID.openAI.rawValue]
                options.tiers = [.automatic]
            }
            if !tiers.isEmpty {
                if options.plan { throw .init(description: "--tier does nothing with --plan: a plan refuses a service tier") }
                options.tiers = tiers
            }
            if options.model != nil, options.providers.count != 1 {
                throw .init(description: "--model needs exactly one --provider")
            }
            return options
        }
    }

    /// Keys for the bench come from the environment of whoever runs it. The app never does this:
    /// it reads the user's key from the Keychain.
    struct EnvironmentKeys: ModelKeyStore {
        static let names: [String: String] = [
            ProviderID.openAI.rawValue: "OPENAI_API_KEY",
            ProviderID.anthropic.rawValue: "ANTHROPIC_API_KEY",
            ProviderID.google.rawValue: "GEMINI_API_KEY",
            ProviderID.local.rawValue: "FLYHIGH_LOCAL_API_KEY",
        ]

        func read(provider: String) throws -> String? {
            Self.names[provider].flatMap { ProcessInfo.processInfo.environment[$0] }.flatMap { $0.isEmpty ? nil : $0 }
        }
        func save(_ key: String, provider: String) throws {}
        func delete(provider: String) throws {}
    }

    struct Configuration: Codable {
        let name: String
        let settings: ModelSettings
        /// Claude Code only: how long before each turn the program is started. 0: by the turn.
        var startAheadSeconds = 0.0
    }

    struct Run: Codable {
        let run: Int
        let firstTokenMs: Double?
        let firstCommandMs: Double?
        let replyMs: Double
        let lines: [String]
        /// How many lines start with a verb of the command grammar. The bench does not parse further.
        let knownVerbLines: Int
        let end: String
        let inputTokens: Int
        let cachedInputTokens: Int
        let cacheWriteTokens: Int
        let outputTokens: Int
        let serviceTier: String?
        let estimatedCostUSD: Double?
    }

    struct Result: Codable {
        let configuration: Configuration
        let warmups: [Run]
        let runs: [Run]
        let summary: [String: Summary]
        let failure: String?
    }

    struct Report: Codable {
        var schema = 1
        let startedAt: Date
        let host: BenchReport.Host
        let options: Options
        let frameBytes: Int
        let results: [Result]
    }

    static func run(_ arguments: [String]) async throws {
        if arguments.contains("--help") {
            print(Options.usage)
            return
        }
        var options = try Options.parse(arguments)
        if options.plan {
            if options.planSignOut { return await PlanBench.signOut() }
            options.model = try await PlanBench.prepare(model: options.model)
        }
        let claudeCode = await ClaudeCode.status()
        print(describe(claudeCode))
        let configurations = try configurations(for: options, claudeCode: claudeCode)
        let frame = try loadFrame(options)
        let startedAt = Date()
        print("Frame: \(frame.pixelWidth)x\(frame.pixelHeight) pixels, \(frame.data.count / 1024) KB, \(frame.mediaType)")
        print("Request: \(options.instruction)")

        var results: [Result] = []
        for configuration in configurations {
            print("\n== \(configuration.name)")
            var warmups: [Run] = []
            var runs: [Run] = []
            var failure: String?
            do {
                for number in 0..<(options.warmups + options.runs) {
                    let measured = number >= options.warmups
                    let run = try await one(
                        number: measured ? number - options.warmups + 1 : number - options.warmups,
                        configuration, options: options, frame: frame
                    )
                    if number == 0 {
                        print("The first reply:")
                        run.lines.forEach { print("    \($0)") }
                        print(header)
                    }
                    print(row(measured ? String(run.run) : "warm", run))
                    if measured { runs.append(run) } else { warmups.append(run) }
                }
            } catch {
                failure = "\(error)"
                print("Stopped: \(error)")
            }
            let summary = summary(of: runs)
            for (name, statistic) in [("p50", \Summary.p50), ("p95", \.p95), ("min", \.min), ("max", \.max)] {
                print(name.padding(toLength: 6, withPad: " ", startingAt: 0)
                    + spans.map { cell(summary[$0.name].map { String(format: "%.0f", $0[keyPath: statistic]) } ?? "-", $0.name.count) }
                        .joined(separator: " "))
            }
            results.append(Result(
                configuration: configuration, warmups: warmups, runs: runs, summary: summary, failure: failure
            ))
        }

        let report = Report(
            startedAt: startedAt,
            host: .current(framePixelWidth: frame.pixelWidth, framePixelHeight: frame.pixelHeight),
            options: options, frameBytes: frame.data.count, results: results
        )
        let stamp = startedAt.formatted(.iso8601.timeSeparator(.omitted).dateSeparator(.omitted))
        let output = URL(fileURLWithPath: options.output ?? "bench-results/flyhigh-model-bench-\(stamp).json")
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(report).write(to: output)
        print("""

            Milliseconds from sending the request. "warm" rows are the warm-up: they pay for the
            connection and fill the provider's cache. Raw runs: \(output.path)
            """)
    }

    // MARK: What to run

    static func configurations(for options: Options, claudeCode: ClaudeCodeStatus = .notInstalled) throws -> [Configuration] {
        let keys = EnvironmentKeys()
        let named = !options.providers.isEmpty
        var claudeCodeReady = false
        if case .ready = claudeCode { claudeCodeReady = true }
        let providers = named ? options.providers : ProviderID.allCases.map(\.rawValue).filter {
            if $0 == ProviderID.claudeCode.rawValue { return claudeCodeReady }
            // A local server is asked only when named: nothing says one is running.
            return $0 != ProviderID.local.rawValue && (try? keys.read(provider: $0)) != nil
        }
        var configurations: [Configuration] = []
        for name in providers {
            guard let provider = ProviderID(rawValue: name) else { continue }
            let suggested = (ModelChoice.suggested + ModelChoice.onAPlan).first { $0.providerID == provider }?.model
            guard let model = options.model ?? suggested else {
                throw BenchError("\(name) has no suggested model; pass --model")
            }
            if provider == .claudeCode {
                guard claudeCodeReady else { throw BenchError("\(name) cannot be asked. \(describe(claudeCode))") }
                configurations += claudeCodeConfigurations(model: model, reasoning: options.reasoning)
                continue
            }
            if provider != .local, !options.plan, (try? keys.read(provider: name)) == nil {
                throw BenchError("\(name) needs its key in \(EnvironmentKeys.names[name] ?? "the environment")")
            }
            var settings = ModelSettings()
            settings.choice = ModelChoice(provider, model: model)
            settings.reasoning = options.reasoning
            // Every run is a new conversation, so nothing is stored to continue from.
            settings.continuesFromStoredResponse = false
            if let url = options.localBaseURL { settings.localBaseURL = url }
            if options.plan {
                settings.openAIAuthentication = .chatGPTPlan
                configurations.append(Configuration(name: "\(name) \(model) on a ChatGPT plan", settings: settings))
            } else if provider == .openAI {
                for tier in options.tiers {
                    settings.openAIServiceTier = tier
                    configurations.append(Configuration(name: "\(name) \(model), tier \(tier.rawValue)", settings: settings))
                }
            } else {
                configurations.append(Configuration(name: "\(name) \(model)", settings: settings))
            }
        }
        guard !configurations.isEmpty else {
            throw BenchError("""
                no provider to ask. Put a key in the environment (OPENAI_API_KEY, ANTHROPIC_API_KEY, \
                GEMINI_API_KEY), name a local server with --provider local --model NAME, or sign in \
                to Claude Code (\(ClaudeCode.signInCommand)).
                """)
        }
        return configurations
    }

    // MARK: One request

    static let verbs: Set<Substring> = [
        "move", "click", "hold", "release", "press", "hotkey", "text", "scroll", "sleep", "wait", "confirm",
        "open", "say", "done", "line", "circle", "arc", "polyline", "box", "label", "platter", "clear",
    ]

    private static func one(
        number: Int, _ configuration: Configuration, options: Options, frame: EncodedFrame
    ) async throws -> Run {
        let settings = configuration.settings
        let engine = try TurnEngine(settings: settings, keys: EnvironmentKeys(), plan: PlanBench.plan)
        if configuration.startAheadSeconds > 0 {
            engine.warmUp()
            try await Task.sleep(for: .seconds(configuration.startAheadSeconds))
        }
        var frame = frame
        let now = Instant.now
        frame.capturedAt = Double(now.nanoseconds) / 1e9
        let turn = TurnInput(
            instruction: options.instruction, frame: frame,
            clock: TurnClock(now: Date(), monotonicSeconds: Double(now.nanoseconds) / 1e9)
        )
        let asked = Instant.now
        var firstCommand: Instant?
        var lines: [String] = []
        var usage = Usage()
        var end = "none"
        for try await event in engine.respond(to: turn) {
            switch event {
            case .commandLine(let line):
                if firstCommand == nil { firstCommand = .now }
                lines.append(line)
            case .usage(let counts): usage = counts
            case .replyEnded(let reason): end = "\(reason)"
            }
        }
        return Run(
            run: number,
            firstTokenMs: usage.firstTokenMilliseconds,
            firstCommandMs: firstCommand?.milliseconds(since: asked),
            replyMs: Instant.now.milliseconds(since: asked),
            lines: lines,
            knownVerbLines: lines.count { verbs.contains($0.prefix { $0 != " " }) },
            end: end,
            inputTokens: usage.inputTokens, cachedInputTokens: usage.cachedInputTokens,
            cacheWriteTokens: usage.cacheWriteTokens, outputTokens: usage.outputTokens,
            serviceTier: usage.serviceTier, estimatedCostUSD: usage.estimatedCostUSD
        )
    }

    // MARK: The picture

    static func loadFrame(_ options: Options) throws -> EncodedFrame {
        let url: URL
        if let path = options.frame {
            url = URL(fileURLWithPath: path)
        } else {
            // The bench is a terminal tool, so it uses the system's own screenshot command; the
            // app's frames come from Capture.
            url = FileManager.default.temporaryDirectory.appendingPathComponent("flyhigh-bench-\(UUID().uuidString).png")
            let capture = Process()
            capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            capture.arguments = ["-x", "-m", "-t", "png", url.path]
            try capture.run()
            capture.waitUntilExit()
            guard capture.terminationStatus == 0, FileManager.default.fileExists(atPath: url.path) else {
                throw BenchError("""
                    could not take a screenshot. The app you run this from needs the Screen Recording \
                    permission; or pass a picture with --frame.
                    """)
            }
        }
        defer { if options.frame == nil { try? FileManager.default.removeItem(at: url) } }

        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceThumbnailMaxPixelSize: options.maxEdge,
                  kCGImageSourceCreateThumbnailWithTransform: true,
              ] as CFDictionary)
        else { throw BenchError("could not read the picture at \(url.path)") }

        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil) else {
            throw BenchError("could not encode the picture")
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw BenchError("could not encode the picture") }
        return EncodedFrame(
            data: data as Data, mediaType: "image/jpeg", pixelWidth: image.width, pixelHeight: image.height, capturedAt: 0
        )
    }

    // MARK: The table

    private static let spans: [(name: String, value: @Sendable (Run) -> Double?)] = [
        ("model_first_token_ms", { $0.firstTokenMs }),
        ("model_first_command_ms", { $0.firstCommandMs }),
        ("model_reply_ms", { $0.replyMs }),
    ]

    static func summary(of runs: [Run]) -> [String: Summary] {
        var summary: [String: Summary] = [:]
        for span in spans {
            summary[span.name] = Summary(of: runs.compactMap(span.value))
        }
        return summary
    }

    private static var header: String {
        "run".padding(toLength: 6, withPad: " ", startingAt: 0)
            + spans.map(\.name).joined(separator: " ") + "  lines  in/cached/written/out tokens  tier      cost"
    }

    private static func row(_ name: String, _ run: Run) -> String {
        name.padding(toLength: 6, withPad: " ", startingAt: 0)
            + spans.map { cell($0.value(run).map { String(format: "%.0f", $0) } ?? "-", $0.name.count) }.joined(separator: " ")
            + "  " + cell("\(run.knownVerbLines)/\(run.lines.count)", 5)
            + "  " + cell("\(run.inputTokens)/\(run.cachedInputTokens)/\(run.cacheWriteTokens)/\(run.outputTokens)", 30)
            + "  " + (run.serviceTier ?? "-").padding(toLength: 8, withPad: " ", startingAt: 0)
            + "  " + (run.estimatedCostUSD.map { String(format: "$%.5f", $0) } ?? "-")
    }

    private static func cell(_ text: String, _ width: Int) -> String {
        String(repeating: " ", count: max(width - text.count, 0)) + text
    }
}
