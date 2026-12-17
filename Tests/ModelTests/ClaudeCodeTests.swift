import Foundation
import Synchronization
import Testing

@testable import Model

/// A launcher that starts nothing. Every line a program is sent is answered with the next
/// scripted reply, whichever program it was sent to.
final class ScriptedLauncher: ProgramLauncher, Sendable {
    enum Reply: Sendable {
        /// Prints the lines and waits for the next message.
        case lines(String)
        /// Prints the lines, then exits.
        case exits(after: String)
    }

    struct Launch: Sendable {
        let executable: String
        let arguments: [String]
        let environment: [String: String]
    }

    private struct State {
        var replies: [Reply]
        var launches: [Launch] = []
        var programs: [ScriptedProgram] = []
    }

    static let path = "/opt/homebrew/bin/claude"

    private let state: Mutex<State>
    private let installed: Bool
    private let version: String
    private let authStatus: (status: Int32, output: String)

    init(
        _ replies: Reply..., installed: Bool = true, version: String = "2.1.351 (Claude Code)\n",
        authStatus: (status: Int32, output: String) = (0, #"{"loggedIn":true,"authMethod":"claude.ai"}"#)
    ) {
        state = Mutex(State(replies: replies))
        self.installed = installed
        self.version = version
        self.authStatus = authStatus
    }

    var launches: [Launch] { state.withLock { $0.launches } }
    var programs: [ScriptedProgram] { state.withLock { $0.programs } }

    func launch(_ executable: URL, arguments: [String], environment: [String: String], directory: URL) throws
        -> any RunningProgram
    {
        state.withLock { state in
            let program = ScriptedProgram { [unowned self] in
                self.state.withLock { $0.replies.isEmpty ? nil : $0.replies.removeFirst() }
            }
            state.launches.append(Launch(executable: executable.path, arguments: arguments, environment: environment))
            state.programs.append(program)
            return program
        }
    }

    func run(_ executable: URL, arguments: [String]) async throws -> (status: Int32, output: String) {
        arguments == ["--version"] ? (0, version) : authStatus
    }

    func isExecutable(_ path: String) -> Bool { installed && path == Self.path }
}

final class ScriptedProgram: RunningProgram, Sendable {
    let output: AsyncStream<String>
    let errorOutput = ""
    private let continuation: AsyncStream<String>.Continuation
    private let next: @Sendable () -> ScriptedLauncher.Reply?
    private let state = Mutex<(written: [Data], stopped: Bool)>(([], false))

    init(next: @escaping @Sendable () -> ScriptedLauncher.Reply?) {
        (output, continuation) = AsyncStream.makeStream(of: String.self)
        self.next = next
    }

    var stopped: Bool { state.withLock { $0.stopped } }

    /// The content blocks of each message this program was sent.
    var messages: [[[String: Any]]] {
        state.withLock { $0.written }.map { line in
            let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any]
            return (object?["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? []
        }
    }

    func write(_ line: Data) throws {
        try state.withLock { state in
            if state.stopped { throw CocoaError(.fileWriteUnknown) }
            state.written.append(line)
        }
        switch next() {
        case .lines(let text):
            text.split(separator: "\n").forEach { continuation.yield(String($0)) }
        case .exits(let text):
            text.split(separator: "\n").forEach { continuation.yield(String($0)) }
            continuation.finish()
        case nil:
            break
        }
    }

    func stop() {
        state.withLock { $0.stopped = true }
        continuation.finish()
    }
}

/// A key store that must not be asked: this route has no key.
private struct NoKeys: ModelKeyStore {
    func read(provider: String) throws -> String? {
        Issue.record("the key store was read for \(provider)")
        return nil
    }
    func save(_ key: String, provider: String) throws {}
    func delete(provider: String) throws {}
}

private func claudeCodeEngine(
    _ launcher: ScriptedLauncher, speedLog: UserDefaults? = nil, _ change: (inout ModelSettings) -> Void = { _ in }
) throws -> TurnEngine {
    try TurnEngine(
        settings: settings(.haikuThroughClaudeCode, change), keys: NoKeys(), transport: ScriptedTransport(),
        launcher: launcher, speedLog: speedLog
    )
}

private func texts(_ message: [[String: Any]]) -> [String] { message.compactMap { $0["text"] as? String } }
private func pictures(_ message: [[String: Any]]) -> Int { message.count { $0["type"] as? String == "image" } }

/// One delta of reply text, as Claude Code wraps the Claude API's event.
private func delta(_ text: String) -> String {
    let event: [String: Any] = [
        "type": "stream_event",
        "event": ["type": "content_block_delta", "index": 0, "delta": ["type": "text_delta", "text": text]],
    ]
    return String(decoding: try! JSONSerialization.data(withJSONObject: event), as: UTF8.self)
}

private let success = #"{"type":"result","subtype":"success","is_error":false,"stop_reason":"end_turn","usage":{"input_tokens":5,"output_tokens":2}}"#

private func answer(_ text: String) -> ScriptedLauncher.Reply { .lines(delta(text) + "\n" + success) }

@Suite struct ClaudeCodeTests {
    // MARK: A reply

    @Test func aReplyBecomesLinesUsageAndAnEndWithNoKeyAndNoPrice() async throws {
        let launcher = ScriptedLauncher(.lines(try stream("claude-code-haiku", type: "jsonl")))
        let reply = try await collect(try claudeCodeEngine(launcher).respond(to: TurnInput(instruction: "open it")))

        // The thinking the stream also carries is not reply text.
        #expect(reply.lines == ["move 640,400", "click 640,400", "say Opened it.", "done"])
        #expect(reply.end == .completed)
        let usage = try #require(reply.usage)
        #expect(usage.inputTokens == 310)
        #expect(usage.cachedInputTokens == 2100)
        #expect(usage.outputTokens == 22)
        #expect(usage.firstTokenMilliseconds != nil)
        // The user's plan pays: there is no price per token to estimate from.
        #expect(usage.estimatedCostUSD == nil)
        #expect(launcher.launches.map(\.executable) == [ScriptedLauncher.path])
    }

    @Test func claudeCodeIsStartedWithNoToolsItsOwnPromptReplacedAndNothingSaved() throws {
        let arguments = ClaudeCodeRoute.arguments(settings(.haikuThroughClaudeCode))
        func value(after flag: String) -> String? {
            arguments.firstIndex(of: flag).flatMap { $0 + 1 < arguments.count ? arguments[$0 + 1] : nil }
        }
        #expect(value(after: "--tools") == "")
        #expect(value(after: "--disallowedTools") == "mcp__*")
        #expect(value(after: "--system-prompt") == SystemPrompt.text)
        #expect(value(after: "--permission-mode") == "dontAsk")
        #expect(value(after: "--model") == "claude-haiku-5-5")
        for flag in ["--strict-mcp-config", "--safe-mode", "--no-session-persistence"] {
            #expect(arguments.contains(flag), "\(flag) is missing")
        }
        // Flags that would switch off a way of signing in, which Anthropic's terms forbid.
        for flag in ["--bare", "--restricted", "--setting-sources", "--settings"] {
            #expect(!arguments.contains(flag), "\(flag) must not be passed")
        }
    }

    @Test func aReplyThatWasNotStreamedIsReadFromItsWholeMessage() {
        var decoder = ClaudeCodeRoute.Decoder()
        let whole = #"{"type":"assistant","message":{"content":[{"type":"text","text":"click 5,5\ndone"}]}}"#
        #expect(decoder.decode(whole) == [.text("click 5,5\ndone")])
        // Streamed text is not handed out a second time when its whole message follows.
        #expect(decoder.decode(delta("press enter\n")) == [.text("press enter\n")])
        let repeated = #"{"type":"assistant","message":{"content":[{"type":"text","text":"press enter\n"}]}}"#
        #expect(decoder.decode(repeated) == [])
    }

    // MARK: The program stays open

    @Test func theSecondTurnGoesToTheSameProgramAndSendsOnlyItself() async throws {
        let launcher = ScriptedLauncher(answer("click 1,1\n"), answer("done\n"))
        let engine = try claudeCodeEngine(launcher)

        _ = try await collect(engine.respond(to: TurnInput(instruction: "first", frame: frame())))
        let second = try await collect(engine.respond(to: TurnInput(instruction: "second", frame: frame())))

        #expect(second.lines == ["done"])
        #expect(launcher.launches.count == 1)
        let messages = launcher.programs[0].messages
        #expect(messages.count == 2)
        // Claude Code holds the first turn; sending it again would bill and slow every turn.
        #expect(pictures(messages[1]) == 1)
        #expect(texts(messages[1]).count == 1)
        #expect(texts(messages[1])[0].contains("second") && !texts(messages[1])[0].contains("first"))
    }

    @Test func aNewTaskGetsANewProgram() async throws {
        let launcher = ScriptedLauncher(answer("click 1,1\n"), answer("done\n"))
        let engine = try claudeCodeEngine(launcher)

        _ = try await collect(engine.respond(to: TurnInput(instruction: "first task")))
        engine.reset()
        _ = try await collect(engine.respond(to: TurnInput(instruction: "second task")))

        #expect(launcher.programs.count == 2)
        #expect(launcher.programs[0].stopped)
        // The old task is not told to the new program.
        #expect(!texts(launcher.programs[1].messages[0]).joined().contains("first task"))
    }

    @Test func aProgramThatHoldsTooManyFramesIsReplacedAndToldTheConversation() async throws {
        let launcher = ScriptedLauncher(answer("click 1,1\n"), answer("click 2,2\n"), answer("done\n"))
        let engine = try claudeCodeEngine(launcher) { $0.framesKept = 1 }

        for instruction in ["one", "two", "three"] {
            _ = try await collect(engine.respond(to: TurnInput(instruction: instruction, frame: frame())))
        }

        // The third frame is one more than twice `framesKept`: the engine drops the old ones,
        // and a program cannot forget, so a new one takes over with what is kept.
        #expect(launcher.programs.count == 2)
        #expect(launcher.programs[0].stopped)
        let retold = try #require(launcher.programs[1].messages.first)
        #expect(pictures(retold) == 1)
        let text = texts(retold).joined(separator: "\n")
        #expect(text.contains("one") && text.contains("two") && text.contains("three"))
        #expect(text.contains(Conversation.droppedFrameNote))
        #expect(text.contains(ClaudeCodeRoute.retoldReply + "\nclick 2,2"))
    }

    // MARK: Stopping

    @Test func cancelStopsTheProgramAtOnceAndTheNextTurnRetellsWhatWasWritten() async throws {
        // The first reply never ends: a line, half a line, then silence.
        let launcher = ScriptedLauncher(.lines(delta("move 10,20\ncli")), answer("done\n"))
        let engine = try claudeCodeEngine(launcher)

        var events: [ModelEvent] = []
        for try await event in engine.respond(to: TurnInput(instruction: "press it")) {
            events.append(event)
            if event == .commandLine("move 10,20") { engine.cancel() }
        }
        #expect(events == [.commandLine("move 10,20"), .replyEnded(.cancelled)])
        #expect(launcher.programs[0].stopped)

        let next = try await collect(engine.respond(to: TurnInput(instruction: "now this")))
        #expect(next.lines == ["done"])
        // The stopped program was replaced, and its replacement is told the whole conversation,
        // with what the model had already written.
        #expect(launcher.programs.count == 2)
        #expect(launcher.programs[0].messages.count == 1)
        let text = texts(try #require(launcher.programs[1].messages.first)).joined(separator: "\n")
        #expect(text.contains("press it") && text.contains("now this"))
        #expect(text.contains(ClaudeCodeRoute.retoldReply + "\nmove 10,20"))
    }

    @Test func droppingTheEngineStopsItsProgram() async throws {
        let launcher = ScriptedLauncher(answer("done\n"))
        var engine: TurnEngine? = try claudeCodeEngine(launcher)
        _ = try await collect(try #require(engine).respond(to: TurnInput(instruction: "go")))
        #expect(!launcher.programs[0].stopped)
        engine = nil
        #expect(launcher.programs.map(\.stopped) == [true])
    }

    @Test func aReplyThatStartsAToolIsRefusedAndTheProgramStopped() async throws {
        let tool = #"{"type":"stream_event","event":{"type":"content_block_start","index":1,"content_block":{"type":"tool_use","id":"toolu_1","name":"Bash","input":{}}}}"#
        let launcher = ScriptedLauncher(.lines(delta("click 3,3\n") + "\n" + tool + "\n" + delta("click 9,9\n")))
        let engine = try claudeCodeEngine(launcher)

        var lines: [String] = []
        let failure = await #expect(throws: ModelError.self) {
            for try await case .commandLine(let line) in engine.respond(to: TurnInput(instruction: "go")) {
                lines.append(line)
            }
        }
        // Nothing after the tool call is acted on.
        #expect(lines == ["click 3,3"])
        guard case .failed(let message) = failure, message.contains("Bash") else {
            Issue.record("expected a failure that names the tool, got \(String(describing: failure))")
            return
        }
        #expect(launcher.programs[0].stopped)
    }

    @Test func aProgramThatExitsBeforeItRepliedIsStartedOnceMore() async throws {
        let launcher = ScriptedLauncher(.exits(after: ""), answer("done\n"))
        let reply = try await collect(try claudeCodeEngine(launcher).respond(to: TurnInput(instruction: "go")))
        #expect(reply.lines == ["done"])
        #expect(launcher.programs.count == 2)
    }

    // MARK: Not ready

    @Test func aSignedOutClaudeCodeIsReportedAsSignedOut() async throws {
        // Captured from Claude Code 2.1.351 with an expired sign-in.
        let launcher = ScriptedLauncher(.lines(try stream("claude-code-signed-out", type: "jsonl")))
        let engine = try claudeCodeEngine(launcher)

        let failure = await #expect(throws: ModelError.self) {
            _ = try await collect(engine.respond(to: TurnInput(instruction: "go")))
        }
        let installation = ClaudeCodeInstallation(path: ScriptedLauncher.path, version: "2.1.351")
        #expect(failure == .claudeCodeNotReady(.signedOut(installation)))
        // Its message "Failed to authenticate…" is not a command and never becomes one; and a
        // program that cannot sign in is not started again behind the user's back.
        #expect(launcher.programs.count == 1)
        #expect(launcher.programs[0].stopped)
    }

    @Test func aMissingClaudeCodeIsReportedAsNotInstalled() async throws {
        let launcher = ScriptedLauncher(installed: false)
        let engine = try claudeCodeEngine(launcher)
        let failure = await #expect(throws: ModelError.self) {
            _ = try await collect(engine.respond(to: TurnInput(instruction: "go")))
        }
        #expect(failure == .claudeCodeNotReady(.notInstalled))
    }

    @Test func aUsedUpPlanIsReportedInClaudeCodesWordsAndNotAskedAgain() async throws {
        // Captured from Claude Code 2.1.351 on a plan that had hit its 5-hour limit.
        let launcher = ScriptedLauncher(
            .lines(try stream("claude-code-plan-limit", type: "jsonl")), answer("click 1,1\n")
        )
        let engine = try claudeCodeEngine(launcher)
        let failure = await #expect(throws: ModelError.self) {
            _ = try await collect(engine.respond(to: TurnInput(instruction: "go")))
        }
        #expect(failure == .rejected(status: 429, message: "You've hit your 5-hour limit · resets 11:40pm (Asia/Calcutta)"))
        // Asking again at once would only be refused again.
        #expect(launcher.programs.flatMap(\.messages).count == 1)
    }

    // MARK: The status the screens show

    private static let installation = ClaudeCodeInstallation(path: ScriptedLauncher.path, version: "2.1.351")
    /// What `claude auth status` printed on 17 December 2026 with an expired sign-in.
    private static let signedOut = #"{"loggedIn": false, "authMethod": "none", "apiProvider": "firstParty", "analyticsDisabled": false, "projectsDirectory": "/Users/someone/.claude/projects", "configDirectory": "/Users/someone/.claude", "loginExpiresAt": null, "consoleProfileSignInOffered": true}"#

    private func status(_ launcher: ScriptedLauncher, _ change: (inout ModelSettings) -> Void = { _ in }) async -> ClaudeCodeStatus {
        await ClaudeCode.status(
            settings: settings(.haikuThroughClaudeCode, change), launcher: launcher,
            environment: ["PATH": "/usr/bin:/bin", "HOME": "/Users/someone"]
        )
    }

    @Test func theStatusTellsTheFourStatesApart() async {
        #expect(await status(ScriptedLauncher(installed: false)) == .notInstalled)
        #expect(await status(ScriptedLauncher(authStatus: (1, Self.signedOut))) == .signedOut(Self.installation))
        #expect(await status(ScriptedLauncher()) == .ready(Self.installation))
        let old = ClaudeCodeInstallation(path: ScriptedLauncher.path, version: "2.1.99")
        #expect(
            await status(ScriptedLauncher(version: "2.1.99 (Claude Code)\n"))
                == .outdated(old, needs: ClaudeCode.minimumVersion)
        )
    }

    @Test func aPathInTheSettingsIsTheOnlyPlaceLooked() async {
        // Claude Code is installed in the usual place, but the user named another.
        #expect(await status(ScriptedLauncher()) { $0.claudeCodePath = "/somewhere/else/claude" } == .notInstalled)
        #expect(await status(ScriptedLauncher()) { $0.claudeCodePath = ScriptedLauncher.path } == .ready(Self.installation))
    }

    @Test func versionsCompareByNumberNotByText() {
        #expect(ClaudeCode.isVersion("2.1.351", atLeast: "2.1.259"))
        #expect(ClaudeCode.isVersion("2.10.0", atLeast: "2.9.9"))
        #expect(ClaudeCode.isVersion("2.1.259", atLeast: "2.1.259"))
        #expect(!ClaudeCode.isVersion("2.1.99", atLeast: "2.1.259"))
        #expect(!ClaudeCode.isVersion("1.9", atLeast: "2.1.259"))
    }

    // MARK: Measured speed

    @Test func everyFinishedReplyAddsItsTimeAndTheMiddleOneIsShown() async throws {
        let name = "flyhigh.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }

        #expect(RouteSpeed.measured(for: .haikuThroughClaudeCode, in: defaults) == nil)
        for time in [900.0, 300, 500] { RouteSpeed.record(time, for: .haikuThroughClaudeCode, in: defaults) }
        let measured = try #require(RouteSpeed.measured(for: .haikuThroughClaudeCode, in: defaults))
        #expect(measured.firstCommandMilliseconds == 500)
        #expect(measured.replies == 3)
        // A key and a plan route to the same model are measured apart.
        #expect(RouteSpeed.measured(for: .haiku, in: defaults) == nil)

        let launcher = ScriptedLauncher(answer("done\n"))
        _ = try await collect(try claudeCodeEngine(launcher, speedLog: defaults).respond(to: TurnInput(instruction: "go")))
        #expect(RouteSpeed.measured(for: .haikuThroughClaudeCode, in: defaults)?.replies == 4)

        for _ in 0..<50 { RouteSpeed.record(1, for: .haikuThroughClaudeCode, in: defaults) }
        #expect(RouteSpeed.measured(for: .haikuThroughClaudeCode, in: defaults)?.replies == RouteSpeed.kept)
    }

    // MARK: A real program

    private static func isRunning(_ id: Int32) -> Bool { kill(id, 0) == 0 }

    private static func waitUntilGone(_ id: Int32) async -> Bool {
        for _ in 0..<300 where isRunning(id) { try? await Task.sleep(for: .milliseconds(10)) }
        return !isRunning(id)
    }

    /// A stand-in that answers every line it reads, as Claude Code does, and exits when its
    /// input closes.
    private static let echo = ["-c", #"while IFS= read -r line; do echo "got $line"; done"#]

    private func program(_ arguments: [String]) throws -> SystemProgram {
        let program = try SystemLauncher().launch(
            URL(fileURLWithPath: "/bin/sh"), arguments: arguments, environment: [:],
            directory: FileManager.default.temporaryDirectory
        )
        return try #require(program as? SystemProgram)
    }

    @Test func aStartedProgramAnswersLineByLineAndStopLeavesNoProcess() async throws {
        let program = try program(Self.echo)
        var lines = program.output.makeAsyncIterator()
        try program.write(Data("one".utf8))
        #expect(await lines.next() == "got one")
        try program.write(Data("two".utf8))
        #expect(await lines.next() == "got two")

        program.stop()
        #expect(await Self.waitUntilGone(program.processID))
        #expect(await lines.next() == nil)
        // Writing to a program that has gone is an error, not the end of this process.
        #expect(throws: (any Error).self) { try program.write(Data("three".utf8)) }
    }

    @Test func aProgramThatIgnoresTheSignalIsKilled() async throws {
        let program = try program(["-c", "trap '' TERM; echo ready; while true; do sleep 1; done"])
        var lines = program.output.makeAsyncIterator()
        #expect(await lines.next() == "ready")
        program.stop()
        #expect(await Self.waitUntilGone(program.processID))
    }

    @Test func aProgramIsStoppedWhenNothingHoldsItAnyMore() async throws {
        // An engine that is dropped without a word must not leave its program behind.
        var program: SystemProgram? = try program(Self.echo)
        let id = try #require(program).processID
        program = nil
        #expect(await Self.waitUntilGone(id))
    }

    @Test func aProgramRunToItsEndGivesItsStatusAndWhatItPrinted() async throws {
        let launcher = SystemLauncher()
        let result = try await launcher.run(URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "echo hello; exit 3"])
        #expect(result.status == 3)
        #expect(result.output == "hello\n")
        #expect(launcher.isExecutable("/bin/sh"))
        #expect(!launcher.isExecutable("/bin"))
    }
}
