import Foundation
import Testing

@testable import Model

/// The always-listening engine against recorded sessions: no network, no microphone.
@Suite(.timeLimit(.minutes(1)))
struct LiveEngineTests {
    private static let handshake = """
        > session.update
        {"type":"session.created","session":{"id":"sess_1"}}
        {"type":"session.updated","session":{"id":"sess_1"}}
        """

    private func response(_ id: String, _ deltas: [String], status: String? = "completed") -> String {
        var lines = [#"{"type":"response.created","response":{"id":"\#(id)","status":"in_progress"}}"#]
        for delta in deltas {
            let text = String(decoding: try! JSONEncoder().encode(delta), as: UTF8.self)
            lines.append(#"{"type":"response.output_text.delta","response_id":"\#(id)","delta":\#(text)}"#)
        }
        if let status {
            lines.append(#"{"type":"response.done","response":{"id":"\#(id)","status":"\#(status)","usage":{}}}"#)
        }
        return lines.joined(separator: "\n")
    }

    // MARK: OpenAI Realtime

    @Test func aSpokenRequestStreamsCommandLinesFromOpenAI() async throws {
        let service = try ScriptedLive(session: "live-openai-spoken")
        let engine = try liveEngine(.realtime, service) { $0.live.streaming = .always }
        var reader = LiveReader(engine)
        engine.send(.frame(frame()))
        tone().forEach { engine.send(.audio($0)) }

        let events = try await reader.throughReply()
        #expect(events.prefix(4) == [.connected, .speechStarted, .speechEnded, .replyStarted])
        #expect(lines(events) == ["hotkey spotlight", "text Safari", "press enter"])
        #expect(events.last == .reply(.replyEnded(.completed)))
        guard case .reply(.usage(let usage)) = events[events.count - 2] else {
            Issue.record("no usage before the end: \(events)")
            return
        }
        // The counts of `response.done` include the cached part; the estimate must not.
        #expect(usage.inputTokens == 500)
        #expect(usage.cachedInputTokens == 1000)
        #expect(usage.outputTokens == 30)
        #expect(usage.firstTokenMilliseconds != nil)
        // 100 text x $4 + 30 audio x $32 + 370 image x $5 + 1000 cached x $0.40 + 30 out x $24, per million.
        #expect(abs((usage.estimatedCostUSD ?? 0) - 0.00433) < 1e-9)

        let request = try #require(service.requests.first)
        #expect(request.url?.absoluteString == "wss://api.openai.com/v1/realtime?model=gpt-realtime-2.1")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer test-key-0123456789")

        let session = try #require(service.sent("session.update").first?["session"] as? [String: Any])
        #expect(session["output_modalities"] as? [String] == ["text"])
        #expect((session["instructions"] as? String)?.hasPrefix(SystemPrompt.text) == true)
        let input = try #require((session["audio"] as? [String: Any])?["input"] as? [String: Any])
        #expect((input["format"] as? [String: Any])?["rate"] as? Int == 24000)
        #expect((input["turn_detection"] as? [String: Any])?["type"] as? String == "server_vad")

        // 16 kHz in, 24 kHz out: three samples for every two, less the two held back at the end.
        let audio = service.sent("input_audio_buffer.append").compactMap { $0["audio"] as? String }
            .compactMap { Data(base64Encoded: $0) }.reduce(0) { $0 + $1.count }
        #expect(audio == (1600 * 3 / 2 - 3) * 2)
        let image = try #require(service.sent("conversation.item.create").first?["item"] as? [String: Any])
        let part = try #require((image["content"] as? [[String: Any]])?.first)
        #expect(part["type"] as? String == "input_image")
        #expect(part["image_url"] as? String == "data:image/jpeg;base64,/9j/2Q==")
    }

    @Test func onDeviceDetectionTellsOpenAIWhenToReply() async throws {
        let service = ScriptedLive(Self.handshake + "\n> response.create\n" + response("resp_1", ["done\n"]))
        let engine = try liveEngine(.realtime, service) { $0.live.speechDetection = .onDevice }
        var reader = LiveReader(engine)
        engine.send(.speechStarted)
        tone().forEach { engine.send(.audio($0)) }
        engine.send(.speechEnded)

        #expect(lines(try await reader.throughReply()) == ["done"])
        let session = try #require(service.sent("session.update").first?["session"] as? [String: Any])
        let input = try #require((session["audio"] as? [String: Any])?["input"] as? [String: Any])
        #expect(input["turn_detection"] is NSNull)
        let order = service.types().filter { $0 != "input_audio_buffer.append" }
        #expect(order == ["session.update", "input_audio_buffer.clear", "input_audio_buffer.commit", "response.create"])
    }

    @Test func speakingAgainCancelsTheReplyAtOnce() async throws {
        let late = #"{"type":"response.output_text.delta","response_id":"resp_1","delta":"click 2,2\n"}"#
        let cancelled = #"{"type":"response.done","response":{"id":"resp_1","status":"cancelled"}}"#
        let service = ScriptedLive(
            Self.handshake + "\n> response.create\n" + response("resp_1", ["click 1,1\n"], status: nil)
                + "\n> response.cancel\n" + late + "\n" + cancelled
                + "\n> response.create\n" + response("resp_2", ["done\n"])
        )
        let engine = try liveEngine(.realtime, service) { $0.live.speechDetection = .onDevice }
        var reader = LiveReader(engine)
        engine.send(.speechStarted)
        engine.send(.speechEnded)
        #expect(try await reader.next() == .connected)
        #expect(try await reader.next() == .replyStarted)
        #expect(try await reader.next() == .reply(.commandLine("click 1,1")))

        engine.send(.speechStarted)
        let first = try await reader.throughReply()
        #expect(first.last == .reply(.replyEnded(.cancelled)))
        #expect(lines(first).isEmpty)

        // What the cancelled reply still sent is not handed out, and the next reply is.
        engine.send(.speechEnded)
        #expect(lines(try await reader.throughReply()) == ["done"])
        #expect(service.sent("response.cancel").count == 1)
    }

    @Test func aTypedTurnGetsItsReplyOnItsOwnStream() async throws {
        let service = ScriptedLive(Self.handshake + "\n> response.create\n" + response("resp_1", ["click 5,5\n", "done"]))
        let engine = try liveEngine(.realtime, service)
        let turn = TurnInput(instruction: "Click the button", frame: frame(), liveMap: ["#1 button \"OK\" 0,0,10,10"])
        let reply = try await collect(engine.respond(to: turn))

        #expect(reply.lines == ["click 5,5", "done"])
        #expect(reply.end == .completed)
        let texts = service.sent("conversation.item.create").compactMap { $0["item"] as? [String: Any] }
            .compactMap { ($0["content"] as? [[String: Any]])?.first?["text"] as? String }
        #expect(texts.last?.contains("Request: Click the button") == true)
        #expect(texts.last?.contains("#1 button \"OK\" 0,0,10,10") == true)
    }

    @Test func stopCancelsATypedTurn() async throws {
        let service = ScriptedLive(
            Self.handshake + "\n> response.create\n" + response("resp_1", ["click 5,5\n"], status: nil)
        )
        let engine = try liveEngine(.realtime, service)
        var lines: [String] = []
        var end: ReplyEnd?
        for try await event in engine.respond(to: TurnInput(instruction: "Go")) {
            switch event {
            case .commandLine(let line):
                lines.append(line)
                engine.cancel()
            case .replyEnded(let reason): end = reason
            case .usage: break
            }
        }
        #expect(lines == ["click 5,5"])
        #expect(end == .cancelled)
        try await service.waitFor("response.cancel")
    }

    @Test func aDroppedConnectionNeverHandsALineOutTwice() async throws {
        let service = try ScriptedLive(session: "live-openai-dropped")
        let engine = try liveEngine(.realtime, service)
        let reply = try await collect(engine.respond(to: TurnInput(instruction: "Click both", frame: frame())))

        #expect(reply.lines == ["click 10,10", "click 20,20", "done"])
        #expect(reply.end == .completed)
        #expect(service.requests.count == 2)
        // The new session is empty, so it is told what was asked and what had already arrived.
        let texts = service.sent("conversation.item.create").compactMap { $0["item"] as? [String: Any] }
            .compactMap { ($0["content"] as? [[String: Any]])?.first?["text"] as? String }
        #expect(texts.contains { $0.contains("What happened so far") && $0.contains("Request: Click both") })
        #expect(texts.last?.contains("click 10,10") == true)
        #expect(service.types(connection: 2).contains("conversation.item.create"))
    }

    @Test func nothingIsStreamedUntilSomethingIsAsked() async throws {
        let service = ScriptedLive(Self.handshake + "\n> response.create\n" + response("resp_1", ["done\n"]))
        let engine = try liveEngine(.realtime, service) {
            $0.live.speechDetection = .onDevice
            $0.live.lingerSeconds = 0.05
        }
        var reader = LiveReader(engine)
        engine.start()
        #expect(try await reader.next() == .connected)

        // A second of room noise before anyone speaks: nothing goes out.
        for _ in 0..<10 { tone().forEach { engine.send(.audio($0)) } }
        engine.send(.frame(frame()))
        try await Task.sleep(for: .milliseconds(50))
        #expect(service.types() == ["session.update"])

        // Speech starts: the frame and the half second before it go first, then the speech.
        engine.send(.speechStarted)
        tone().forEach { engine.send(.audio($0)) }
        engine.send(.speechEnded)
        #expect(lines(try await reader.throughReply()) == ["done"])
        let sent = service.sent("input_audio_buffer.append").compactMap { $0["audio"] as? String }
            .compactMap { Data(base64Encoded: $0) }.reduce(0) { $0 + $1.count }
        #expect(sent == ((8000 + 1600) * 3 / 2 - 3) * 2)
        #expect(service.sent("conversation.item.create").count == 1)

        // After the reply and the linger, streaming stops again.
        try await Task.sleep(for: .milliseconds(200))
        let before = service.sent("input_audio_buffer.append").count
        tone().forEach { engine.send(.audio($0)) }
        try await Task.sleep(for: .milliseconds(50))
        #expect(service.sent("input_audio_buffer.append").count == before)
    }

    @Test func oldFramesAndOldStateAreTakenOutOfTheConversation() async throws {
        let service = ScriptedLive(Self.handshake)
        let engine = try liveEngine(.realtime, service) {
            $0.live.streaming = .always
            $0.live.framesPerSecond = 1000
            $0.framesKept = 1
        }
        engine.send(.state(liveMap: ["#1 button \"A\" 0,0,1,1"], heldKeys: [], clock: nil))
        engine.send(.frame(frame(at: 1)))
        try await service.waitFor("conversation.item.create", count: 2)
        engine.send(.frame(frame(at: 2)))
        let deleted = try await service.waitFor("conversation.item.delete")
        #expect(deleted.first?["item_id"] as? String == "flyhigh_frame_2")
    }

    @Test func aRefusedKeyEndsTheSessionWithoutTryingAgain() async throws {
        let service = ScriptedLive("", refusal: .rejected(status: 401, message: "Incorrect API key provided: test-key-0123456789"))
        let engine = try liveEngine(.realtime, service)
        var reader = LiveReader(engine)
        engine.start()
        await #expect(throws: ModelError.rejected(status: 401, message: "Incorrect API key provided: [key]")) {
            _ = try await reader.next()
        }
    }

    @Test func aMissingKeyIsSaid() async throws {
        let engine = try liveEngine(.realtime, ScriptedLive(""), keys: FixedKey(key: nil))
        await #expect(throws: ModelError.missingKey(provider: "openai")) {
            _ = try await collect(engine.respond(to: TurnInput(instruction: "Go")))
        }
    }

    // MARK: Gemini Live

    @Test func aSpokenRequestBringsCommandLinesFromGeminiAsAFunctionCall() async throws {
        let service = try ScriptedLive(session: "live-gemini-spoken")
        let engine = try liveEngine(.geminiLive, service) { $0.live.streaming = .always }
        var reader = LiveReader(engine)
        engine.send(.frame(frame()))
        tone().forEach { engine.send(.audio($0)) }

        let first = try await reader.throughReply()
        #expect(first.prefix(3) == [.connected, .heard("Open Safari"), .replyStarted])
        #expect(lines(first) == ["open Safari", "sleep 300"])
        guard case .reply(.usage(let usage)) = first[first.count - 2] else {
            Issue.record("no usage before the end: \(first)")
            return
        }
        // 567 text x $0.75 + 75 audio x $3 + 258 image x $1 + 20 out x $4.50, per million.
        #expect(abs((usage.estimatedCostUSD ?? 0) - 0.00099825) < 1e-9)

        // What ran goes back as the function's result; what the model then says is a `say` line.
        engine.send(.confirmed([ConfirmedCommand(line: "open Safari", result: "ok")]))
        #expect(lines(try await reader.throughReply()) == ["say Safari is open."])

        let request = try #require(service.requests.first)
        #expect(request.url?.absoluteString == "wss://generativelanguage.googleapis.com/v1beta/interactions/live")
        #expect(request.value(forHTTPHeaderField: "x-goog-api-key") == "test-key-0123456789")
        let create = try #require(service.sent("interaction.create").first)
        #expect(create["model"] as? String == "gemini-live-1")
        #expect(create["store"] as? Bool == false)
        #expect(((create["tools"] as? [[String: Any]])?.first)?["name"] as? String == "act")
        let audio = try #require((create["generation_config"] as? [String: Any])?["audio_config"] as? [String: Any])
        #expect(audio["vad_mode"] as? String == "auto")
        #expect(audio["input_stream"] as? String == "audio/pcm;rate=16000")
        // Hearing's 16 kHz goes as it is.
        let sent = service.sent("input.audio.append").compactMap { $0["data"] as? String }
            .compactMap { Data(base64Encoded: $0) }.reduce(0) { $0 + $1.count }
        #expect(sent == 1600 * 2)
        #expect(service.sent("input.video.append").first?["mime_type"] as? String == "image/jpeg")
        let result = try #require(service.sent("function_result").first)
        #expect(result["call_id"] as? String == "call_1")
        #expect(((result["result"] as? [String: Any])?["result"] as? String)?.contains("open Safari -> ok") == true)
    }

    /// Gemini Live 1 reports the session's running total on a status update (captured
    /// 19 December 2026), so each reply is priced by what the total grew by.
    @Test func eachGeminiReplyReportsWhatItAddedToTheSessionsTotal() async throws {
        let service = try ScriptedLive(session: "live-gemini-typed")
        let engine = try liveEngine(.geminiLive, service)
        var replies: [Reply] = []
        for text in ["Click the blue rectangle, then write done.", "The click ran. Write done.", "Ten clicks.", "Write done."] {
            replies.append(try await collect(engine.respond(to: TurnInput(instruction: text, frame: frame()))))
        }

        #expect(replies.map(\.lines.count) == [2, 1, 11, 1])
        #expect(replies.last?.lines == ["say done"])
        // Text in, image in, and output with thinking, as the total grew: 1807, 1092, 20 + 32;
        // then 1920, 1092, 28; 1974, 1370, 142; 2110, 1370, 33.
        #expect(replies.map { $0.usage?.inputTokens } == [2899, 3012, 3344, 3480])
        #expect(replies.map { $0.usage?.outputTokens } == [52, 28, 142, 33])
        #expect(replies.map { $0.usage?.cachedInputTokens } == [0, 0, 0, 0])
        // Per million: $0.75 text in, $1 image in, $4.50 out.
        let costs = replies.map { $0.usage?.estimatedCostUSD ?? 0 }
        for (cost, expected) in zip(costs, [0.00268125, 0.002658, 0.0034895, 0.003101]) {
            #expect(abs(cost - expected) < 1e-9)
        }
    }

    @Test func geminiPicksItsSessionUpAfterAReconnectAndRepeatsNothing() async throws {
        let service = try ScriptedLive(session: "live-gemini-reconnect")
        let engine = try liveEngine(.geminiLive, service)
        let reply = try await collect(engine.respond(to: TurnInput(instruction: "Click it")))

        #expect(reply.lines == ["click 10,10", "done"])
        #expect(service.requests.count == 2)
        #expect(service.types(connection: 2) == ["interaction.connect"])
        #expect(service.sent("interaction.connect").first?["id"] as? String == "int_7")
    }

    @Test func onDeviceDetectionMarksSpeechForGemini() async throws {
        let service = ScriptedLive("""
            > interaction.create
            {"event_type":"interaction.created","interaction_id":"int_1"}
            > input.audio.activity_end
            {"event_type":"function_call","call_id":"c1","name":"act","arguments":{"commands":"done"}}
            {"event_type":"interaction.status_update","status":"requires_action"}
            """)
        let engine = try liveEngine(.geminiLive, service) { $0.live.speechDetection = .onDevice }
        var reader = LiveReader(engine)
        engine.send(.state(liveMap: ["#1 button \"A\" 0,0,1,1"], heldKeys: [], clock: nil))
        engine.send(.speechStarted)
        tone().forEach { engine.send(.audio($0)) }
        engine.send(.speechEnded)

        #expect(lines(try await reader.throughReply()) == ["done"])
        let create = try #require(service.sent("interaction.create").first)
        let audio = try #require((create["generation_config"] as? [String: Any])?["audio_config"] as? [String: Any])
        #expect(audio["vad_mode"] as? String == "manual")
        // State travels as the system instruction, which asks for no reply.
        let update = try #require(service.sent("interaction.update").first?["system_instruction"] as? String)
        // Gemini Live writes on a scale of 0 to 1000 and is told so.
        #expect(update.hasPrefix(SystemPrompt.text(for: .normalized(extent: 1000))))
        #expect(update.contains("CURRENT STATE") && update.contains("#1 button \"A\" 0,0,1,1"))
        let order = service.types().filter { $0 != "input.audio.append" }
        #expect(order == ["interaction.create", "interaction.update", "input.audio.activity_start", "input.audio.activity_end"])
    }

    // MARK: Parts

    @Test func theUpsamplerKeepsLevelAndLengthAcrossChunks() {
        var upsampler = Upsampler()
        let whole = (0..<1600).map { Int16(1000 + $0 % 7) }
        var output: [Int16] = []
        for start in stride(from: 0, to: whole.count, by: 160) { output += upsampler.convert(Array(whole[start..<start + 160])) }
        #expect(output.count == 1600 * 3 / 2 - 3)
        #expect(output.allSatisfy { (1000...1006).contains($0) })
        var once = Upsampler()
        #expect(once.convert(whole) == output)
    }

    @Test func theSettingChoosesTheEngine() throws {
        #expect(try Engines.engine(settings: settings(.terra), keys: FixedKey()) is TurnEngine)
        #expect(try Engines.engine(settings: settings(.geminiLive), keys: FixedKey()) is LiveEngine)
        // Anthropic has no live service.
        let claude = ModelChoice(.anthropic, model: "claude-haiku-5-5", engine: .alwaysListening)
        #expect(throws: ModelError.unsupportedEngine(.alwaysListening)) {
            _ = try Engines.engine(settings: settings(claude), keys: FixedKey())
        }
    }

    @Test func settingsSavedBeforeTheLiveEngineStillLoad() throws {
        let old = #"{"choice":{"provider":"openai","model":"gpt-6.1-terra","engine":"turnBased"},"framesKept":5}"#
        let loaded = try JSONDecoder().decode(ModelSettings.self, from: Data(old.utf8))
        #expect(loaded.framesKept == 5)
        #expect(loaded.live == LiveSettings())
        let partial = #"{"live":{"streaming":"always"}}"#
        let live = try JSONDecoder().decode(ModelSettings.self, from: Data(partial.utf8)).live
        #expect(live.streaming == .always)
        #expect(live.lingerSeconds == 15)
    }
}
