import Foundation

/// Claude through the user's own Claude Code, run as a program that stays open between turns.
///
/// Sources, read 17 December 2026, with Claude Code 2.1.351 on this Mac:
/// - Running it from another program: https://code.claude.com/docs/en/headless. `-p` with
///   `--output-format stream-json --verbose --include-partial-messages` prints one JSON object
///   per line; `stream_event` lines wrap the Claude API's own streaming events, and each
///   response ends with a `result` line.
/// - Staying open: `--input-format stream-json` reads one user message per line from standard
///   input, with pictures as base64 `image` blocks, and "keeps an Agent SDK session open so
///   your application can send it more than one message"
///   (https://code.claude.com/docs/en/agent-sdk/streaming-vs-single-mode). Claude Code keeps
///   the conversation, so a later turn sends only itself.
/// - Flags: https://code.claude.com/docs/en/cli-reference, "CLI flags".
///
/// Claude Code only answers here; it can do nothing on the Mac:
/// - `--tools ""` removes every built-in tool and `--disallowedTools "mcp__*"` every MCP tool;
///   `--strict-mcp-config` with no `--mcp-config` loads no MCP server.
/// - `--safe-mode` starts without the user's hooks, skills, plugins, custom commands and
///   CLAUDE.md, while "authentication, model selection, built-in tools, and permissions work
///   normally". `--bare` and `--restricted` are not used: the first refuses a Claude plan
///   sign-in and the second ignores the user's settings files, where a sign-in method can be
///   configured, and Anthropic's terms forbid restricting one (see `ClaudeCode`).
/// - `--permission-mode dontAsk` with `--permission-prompts none` denies whatever would ask.
/// - `--system-prompt` replaces Claude Code's own agent prompt with FlyHigh's.
/// - `--no-session-persistence` keeps the conversation, which holds pictures of the user's
///   screen, out of Claude Code's saved transcripts.
/// - A reply that starts a tool call anyway is refused and the program is stopped.
///
/// Speed. A new program is ready 130 to 500 ms after it starts (measured here, signed out,
/// 17 December 2026). It starts up before it is sent anything, so one program is kept open and
/// the next is started the moment the last is given up: a turn pays the start only when
/// nothing was started ahead of it. Stopping a reply stops the program: the documented way to
/// interrupt and keep a session is the Agent SDK's `interrupt()`, which has no documented form
/// on standard input, so the next turn uses a new program and sends the conversation again.
final class ClaudeCodeRoute: Sendable {
    /// How one reply ended, with what it used.
    struct Reply: Sendable {
        var end: ReplyEnd
        var usage: Usage
    }

    private struct Live {
        let number: Int
        let program: any RunningProgram
        /// The task whose conversation this program holds. `nil`: it has been sent nothing.
        var task: Int?
        var turns = 0
        var frames = 0
        var busy = false
    }

    private struct State {
        var live: Live?
        var started = 0
        var closed = false
    }

    private let settings: ModelSettings
    private let launcher: any ProgramLauncher
    private let environment: [String: String]
    private let state = Shared(State())

    init(
        settings: ModelSettings, launcher: any ProgramLauncher,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) {
        self.settings = settings
        self.launcher = launcher
        self.environment = environment
    }

    deinit { shutDown() }

    // MARK: A turn

    /// Sends the turn and calls `onText` with each piece of the reply as it arrives. Returns
    /// when the reply has ended. Cancelling the task stops the reply at once.
    func exchange(_ request: ProviderRequest, onText: (String) -> Void) async throws -> Reply {
        let newFrames = Self.frames(in: request.newest.parts)
        let (number, program, whole) = try state.withLock { state throws -> (Int, any RunningProgram, Bool) in
            guard !state.closed else { throw ModelError.interrupted }
            if var live = state.live, !live.busy {
                let continues = live.task == request.task && live.turns == request.turn
                    // The engine keeps `framesKept` to twice that many pictures and drops the
                    // rest in one go. The program cannot forget one, so a new one takes over.
                    && live.frames + newFrames <= max(1, settings.framesKept) * 2
                if live.task == nil || continues {
                    live.busy = true
                    state.live = live
                    return (live.number, live.program, live.task == nil)
                }
            }
            state.live?.program.stop()
            state.live = nil
            var live = try start(&state)
            live.busy = true
            state.live = live
            return (live.number, live.program, true)
        }

        let parts = whole ? Self.retold(request.messages) : request.newest.parts
        var decoder = Decoder()
        var reply: Reply?
        var failure: String?
        do {
            try program.write(Self.userLine(parts))
            await withTaskCancellationHandler {
                for await line in program.output {
                    for signal in decoder.decode(line) {
                        switch signal {
                        case .text(let text): onText(text)
                        case .ended(let end): reply = Reply(end: end, usage: decoder.usage)
                        case .failed(let message, _): failure = message
                        }
                    }
                    if reply != nil || failure != nil { break }
                }
            } onCancel: {
                self.giveUp(number, startNext: true)
            }
        } catch {
            failure = "Claude Code could not be sent the turn: \(error.localizedDescription)"
        }

        if Task.isCancelled {
            giveUp(number, startNext: true)
            throw CancellationError()
        }
        if decoder.signedOut {
            giveUp(number, startNext: false)
            let installation = ClaudeCodeInstallation(
                path: locate() ?? "", version: decoder.version ?? ""
            )
            throw ModelError.claudeCodeNotReady(.signedOut(installation))
        }
        guard let reply, failure == nil else {
            let said = program.errorOutput.trimmingCharacters(in: .whitespacesAndNewlines)
            giveUp(number, startNext: true)
            // An answer Anthropic refused, such as a plan's usage limit (429), is reported
            // with its status, so the engine does not ask again at once.
            if let failure, let status = decoder.refusedStatus {
                throw ModelError.rejected(status: status, message: failure)
            }
            if let failure { throw ModelError.failed(failure) }
            // The program ended without a result: it crashed, or refused how it was started.
            if said.isEmpty { throw ModelError.interrupted }
            throw ModelError.failed("Claude Code stopped: \(said)")
        }
        state.withLock { state in
            guard var live = state.live, live.number == number else { return }
            live.busy = false
            live.task = request.task
            live.turns = request.turn + 1
            live.frames = whole ? Self.frames(in: parts) : live.frames + newFrames
            state.live = live
        }
        return reply
    }

    /// Starts a program ahead of the first turn, so the turn does not pay for the start.
    func warmUp() {
        state.withLock { state in
            guard state.live == nil, !state.closed else { return }
            state.live = try? start(&state)
        }
    }

    /// The conversation so far is over: a new task starts.
    func forget() {
        state.withLock { state in
            // A program that has been sent nothing is as good as new.
            guard let live = state.live, live.task != nil || live.busy else { return }
            live.program.stop()
            state.live = state.closed ? nil : try? start(&state)
        }
    }

    /// Nothing more will be sent.
    func shutDown() {
        state.withLock { state in
            state.closed = true
            state.live?.program.stop()
            state.live = nil
        }
    }

    // MARK: The program

    /// Stops a program, if it is still the one in use, and starts the next ahead of its turn.
    private func giveUp(_ number: Int, startNext: Bool) {
        state.withLock { state in
            guard state.live?.number == number else { return }
            state.live?.program.stop()
            state.live = startNext && !state.closed ? try? start(&state) : nil
        }
    }

    private func locate() -> String? {
        ClaudeCode.locate(settings: settings, launcher: launcher, environment: environment)
    }

    private func start(_ state: inout State) throws(ModelError) -> Live {
        guard let path = locate() else { throw .claudeCodeNotReady(.notInstalled) }
        var environment = environment
        // "Set to 0 to disable thinking on the Anthropic API", where the model allows it
        // (https://code.claude.com/docs/en/env-vars).
        if settings.reasoning == .off { environment["MAX_THINKING_TOKENS"] = "0" }
        do {
            // An empty folder of FlyHigh's own: no project there for Claude Code to read.
            let folder = FileManager.default.temporaryDirectory.appending(path: "flyhigh-claude-code")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let program = try launcher.launch(
                URL(fileURLWithPath: path), arguments: Self.arguments(settings), environment: environment,
                directory: folder
            )
            state.started += 1
            return Live(number: state.started, program: program)
        } catch {
            throw .failed("Claude Code could not be started: \(error.localizedDescription)")
        }
    }

    static func arguments(_ settings: ModelSettings) -> [String] {
        let effort =
            switch settings.reasoning {
            case .off, .low: "low"
            case .medium: "medium"
            case .high: "high"
            }
        return [
            "--print", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
            "--include-partial-messages",
            "--model", settings.choice.model, "--effort", effort,
            "--system-prompt", SystemPrompt.text,
            "--tools", "", "--disallowedTools", "mcp__*", "--strict-mcp-config", "--safe-mode",
            "--disable-slash-commands", "--permission-mode", "dontAsk", "--permission-prompts", "none",
            "--no-session-persistence",
        ]
    }

    // MARK: What is sent

    /// One user message, as one line of JSON.
    static func userLine(_ parts: [Message.Part]) -> Data {
        let content: [[String: Any]] = parts.map { part in
            switch part {
            case .text(let text):
                ["type": "text", "text": text]
            case .image(let image):
                ["type": "image", "source": ["type": "base64", "media_type": image.mediaType, "data": image.base64]]
            }
        }
        let line: [String: Any] = [
            "type": "user", "message": ["role": "user", "content": content], "parent_tool_use_id": NSNull(),
        ]
        // Never pretty-printed: the whole message must stay on one line.
        return (try? JSONSerialization.data(withJSONObject: line, options: [.sortedKeys, .withoutEscapingSlashes]))
            ?? Data()
    }

    static let retoldReply = "(You replied:)"

    /// A whole conversation as one user message, for a program that has seen none of it. Only
    /// a user's message can be sent, so what the model wrote before is told back to it.
    static func retold(_ messages: [Message]) -> [Message.Part] {
        messages.flatMap { message -> [Message.Part] in
            switch message.role {
            case .user: message.parts
            case .assistant:
                message.parts.map { part in
                    if case .text(let text) = part { .text(retoldReply + "\n" + text) } else { part }
                }
            }
        }
    }

    private static func frames(in parts: [Message.Part]) -> Int {
        parts.count { if case .image = $0 { true } else { false } }
    }

    // MARK: What comes back

    /// Reads the lines Claude Code prints for one response.
    struct Decoder: StreamDecoder {
        private(set) var usage = Usage()
        let responseID: String? = nil
        /// Claude Code said its sign-in is missing or has run out.
        private(set) var signedOut = false
        /// Claude Code's version, from the line that opens a session.
        private(set) var version: String?
        /// The HTTP status Anthropic refused the request with, when it did.
        private(set) var refusedStatus: Int?
        private var stopReason: String?
        /// Whether the message being read has arrived piece by piece. One that was not streamed
        /// ("a fallback to a non-streaming request") arrives whole, and is read from there.
        private var streamed = false
        private let json = JSONDecoder()

        mutating func decode(_ payload: String) -> [StreamSignal] {
            guard let line = try? json.decode(Line.self, from: Data(payload.utf8)) else { return [] }
            switch line.type {
            case "system":
                if line.subtype == "init" { version = line.version }
                return []
            case "stream_event":
                guard let event = line.event else { return [] }
                switch event.type {
                case "message_start":
                    streamed = false
                case "content_block_start":
                    if let kind = event.block?.type, kind.hasSuffix("tool_use") {
                        return [.failed("Claude Code tried to use a tool (\(event.block?.name ?? kind)); it was stopped.")]
                    }
                case "content_block_delta":
                    // Thinking deltas have another type and carry no reply text.
                    guard event.delta?.type == "text_delta", let text = event.delta?.text else { return [] }
                    streamed = true
                    return [.text(text)]
                case "message_delta":
                    stopReason = event.delta?.stopReason ?? stopReason
                default:
                    break
                }
                return []
            case "assistant":
                if line.error == "authentication_failed" { signedOut = true }
                defer { streamed = false }
                var signals: [StreamSignal] = []
                for block in line.message?.content ?? [] {
                    if block.type?.hasSuffix("tool_use") == true {
                        signals.append(.failed("Claude Code tried to use a tool (\(block.name ?? "unnamed")); it was stopped."))
                    } else if block.type == "text", !streamed, line.error == nil, let text = block.text {
                        signals.append(.text(text))
                    }
                }
                return signals
            case "result":
                if let counts = line.usage {
                    usage.inputTokens = counts.inputTokens ?? 0
                    usage.cachedInputTokens = counts.cacheReadInputTokens ?? 0
                    usage.cacheWriteTokens = counts.cacheCreationInputTokens ?? 0
                    usage.outputTokens = counts.outputTokens ?? 0
                    usage.serviceTier = counts.serviceTier
                }
                // A failed response is `is_error`, whatever its subtype says: a refused sign-in
                // arrives as subtype `success` with `is_error` true.
                refusedStatus = line.isError == true ? line.apiErrorStatus : nil
                guard line.isError != true, line.subtype == "success" else {
                    return [.failed(line.result ?? "Claude Code reported \(line.subtype ?? "an error").")]
                }
                switch line.stopReason ?? stopReason {
                case "max_tokens": return [.ended(.truncated)]
                case "refusal": return [.ended(.blocked("refusal"))]
                default: return [.ended(.completed)]
                }
            default:
                return []
            }
        }
    }

    private struct Line: Decodable {
        struct Counts: Decodable {
            let inputTokens: Int?
            let outputTokens: Int?
            let cacheReadInputTokens: Int?
            let cacheCreationInputTokens: Int?
            let serviceTier: String?

            enum CodingKeys: String, CodingKey {
                case inputTokens = "input_tokens"
                case outputTokens = "output_tokens"
                case cacheReadInputTokens = "cache_read_input_tokens"
                case cacheCreationInputTokens = "cache_creation_input_tokens"
                case serviceTier = "service_tier"
            }

            init(from decoder: any Swift.Decoder) throws {
                let values = try decoder.container(keyedBy: CodingKeys.self)
                inputTokens = values.lenient(Int.self, .inputTokens)
                outputTokens = values.lenient(Int.self, .outputTokens)
                cacheReadInputTokens = values.lenient(Int.self, .cacheReadInputTokens)
                cacheCreationInputTokens = values.lenient(Int.self, .cacheCreationInputTokens)
                serviceTier = values.lenient(String.self, .serviceTier)
            }
        }
        struct Block: Decodable {
            let type: String?
            let text: String?
            let name: String?
        }
        struct Delta: Decodable {
            let type: String?
            let text: String?
            let stopReason: String?

            enum CodingKeys: String, CodingKey {
                case type, text
                case stopReason = "stop_reason"
            }
        }
        struct Event: Decodable {
            let type: String?
            let delta: Delta?
            let block: Block?

            enum CodingKeys: String, CodingKey {
                case type, delta
                case block = "content_block"
            }

            init(from decoder: any Swift.Decoder) throws {
                let values = try decoder.container(keyedBy: CodingKeys.self)
                type = values.lenient(String.self, .type)
                delta = values.lenient(Delta.self, .delta)
                block = values.lenient(Block.self, .block)
            }
        }
        struct Whole: Decodable {
            let content: [Block]?
        }

        let type: String?
        let subtype: String?
        let event: Event?
        let message: Whole?
        let error: String?
        let isError: Bool?
        let apiErrorStatus: Int?
        let result: String?
        let stopReason: String?
        let usage: Counts?
        let version: String?

        enum CodingKeys: String, CodingKey {
            case type, subtype, event, message, error, result, usage
            case isError = "is_error"
            case apiErrorStatus = "api_error_status"
            case stopReason = "stop_reason"
            case version = "claude_code_version"
        }

        init(from decoder: any Swift.Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            type = values.lenient(String.self, .type)
            subtype = values.lenient(String.self, .subtype)
            event = values.lenient(Event.self, .event)
            message = values.lenient(Whole.self, .message)
            error = values.lenient(String.self, .error)
            isError = values.lenient(Bool.self, .isError)
            apiErrorStatus = values.lenient(Int.self, .apiErrorStatus)
            result = values.lenient(String.self, .result)
            stopReason = values.lenient(String.self, .stopReason)
            usage = values.lenient(Counts.self, .usage)
            version = values.lenient(String.self, .version)
        }
    }
}
