import Foundation
import Testing

@testable import Model

@Suite struct TurnEngineTests {
    // MARK: Every provider's stream becomes the same events

    @Test func openAIStreamBecomesLinesUsageAndAnEnd() async throws {
        let transport = ScriptedTransport(.answer(body: try stream("openai-terra")))
        let reply = try await collect(try engine(.terra, transport).respond(to: TurnInput(instruction: "say hello")))

        #expect(reply.lines == ["click #12", "text hello world", "press enter", "done"])
        #expect(reply.end == .completed)
        let usage = try #require(reply.usage)
        // 2,400 input tokens, of which 1,800 were read from the cache and 500 written to it.
        #expect(usage.inputTokens == 100)
        #expect(usage.cachedInputTokens == 1800)
        #expect(usage.cacheWriteTokens == 500)
        #expect(usage.outputTokens == 14)
        #expect(usage.serviceTier == "fast")
        #expect(usage.firstTokenMilliseconds != nil)
        // Fast mode is twice Standard: (100 x $2 + 1,800 x $0.10 + 500 x $2.50 + 14 x $10) per million.
        #expect(abs(try #require(usage.estimatedCostUSD) - 0.00177) < 1e-9)
    }

    @Test func anthropicStreamBecomesLinesUsageAndAnEnd() async throws {
        let transport = ScriptedTransport(.answer(body: try stream("anthropic-haiku")))
        let reply = try await collect(try engine(.haiku, transport).respond(to: TurnInput(instruction: "open it")))

        #expect(reply.lines == ["move 640,400", "click 640,400", "say Opened it.", "done"])
        #expect(reply.end == .completed)
        let usage = try #require(reply.usage)
        #expect(usage.inputTokens == 310)
        #expect(usage.cachedInputTokens == 2100)
        #expect(usage.outputTokens == 22)
        // (310 x $0.10 + 2,100 x $0.01 + 22 x $0.50) per million.
        #expect(abs(try #require(usage.estimatedCostUSD) - 0.000063) < 1e-9)
    }

    @Test func geminiStreamBecomesLinesUsageAndAnEnd() async throws {
        let transport = ScriptedTransport(.answer(body: try stream("gemini-hydrogen")))
        let reply = try await collect(try engine(.hydrogen, transport).respond(to: TurnInput(instruction: "open Safari")))

        // The part marked as a thought is not reply text.
        #expect(reply.lines == ["press cmd+space", "text Safari", "press enter"])
        #expect(reply.end == .completed)
        let usage = try #require(reply.usage)
        #expect(usage.inputTokens == 1100)
        #expect(usage.cachedInputTokens == 4100)
        #expect(usage.outputTokens == 24)
    }

    @Test func localServerStreamBecomesLinesAndCostsNothing() async throws {
        let transport = ScriptedTransport(.answer(body: try stream("local-chat")))
        let local = ModelChoice(.local, model: "local-model")
        let reply = try await collect(
            try engine(local, transport, keys: FixedKey(key: nil)).respond(to: TurnInput(instruction: "scroll down"))
        )

        #expect(reply.lines == ["scroll -300", "done Scrolled"])
        #expect(reply.end == .completed)
        #expect(reply.usage?.inputTokens == 1500)
        #expect(reply.usage?.estimatedCostUSD == 0)
        // No key is saved, so none is sent.
        #expect(transport.requests[0].value(forHTTPHeaderField: "Authorization") == nil)
        #expect(transport.requests[0].url?.absoluteString == "http://localhost:11434/v1/chat/completions")
    }

    // MARK: Lines: at once, and never twice

    @Test func aLineIsEmittedWhileTheReplyIsStillStreamingAndCancelStopsItAtOnce() async throws {
        let half = """
            data: {"type":"response.output_text.delta","sequence_number":1,"delta":"move 10,20\\ncli"}
            """
        let transport = ScriptedTransport(.open(after: half))
        let engine = try engine(.terra, transport)

        var events: [ModelEvent] = []
        for try await event in engine.respond(to: TurnInput(instruction: "press it")) {
            events.append(event)
            // The connection is still open here: the line came with its line break, not at the end.
            if event == .commandLine("move 10,20") { engine.cancel() }
        }
        // The unfinished "cli" never becomes a command.
        #expect(events == [.commandLine("move 10,20"), .replyEnded(.cancelled)])
    }

    @Test func aRepeatedStreamEventDoesNotEmitALineTwice() async throws {
        let transport = ScriptedTransport(.answer(body: try stream("openai-repeated-events")))
        let reply = try await collect(try engine(.terra, transport).respond(to: TurnInput(instruction: "say hello")))
        #expect(reply.lines == ["click #12", "text hello world", "press enter", "done"])
    }

    @Test func aRequestIsSentAgainOnlyWhileNoLineWasEmitted() async throws {
        // The first connection drops in the middle of the first line: nothing was emitted, so
        // the request is sent again and the half line is forgotten.
        let half = """
            data: {"type":"response.output_text.delta","sequence_number":1,"delta":"click #"}
            """
        let transport = ScriptedTransport(.dropped(after: half), .answer(body: try stream("openai-terra")))
        let reply = try await collect(try engine(.terra, transport).respond(to: TurnInput(instruction: "say hello")))
        #expect(reply.lines == ["click #12", "text hello world", "press enter", "done"])
        #expect(transport.requests.count == 2)
    }

    @Test func aRequestIsNotSentAgainAfterALineWasEmitted() async throws {
        let oneLine = """
            data: {"type":"response.output_text.delta","sequence_number":1,"delta":"click #12\\n"}
            """
        let transport = ScriptedTransport(.dropped(after: oneLine), .answer(body: try stream("openai-terra")))
        var lines: [String] = []
        await #expect(throws: ModelError.self) {
            for try await case .commandLine(let line) in try engine(.terra, transport).respond(to: TurnInput(instruction: "go")) {
                lines.append(line)
            }
        }
        // The click ran once. A second request could have made the model write it again.
        #expect(lines == ["click #12"])
        #expect(transport.requests.count == 1)
    }

    @Test func anOverloadedProviderIsAskedOnceMore() async throws {
        let transport = ScriptedTransport(
            .answer(body: try stream("anthropic-overloaded")), .answer(body: try stream("anthropic-haiku"))
        )
        let reply = try await collect(try engine(.haiku, transport).respond(to: TurnInput(instruction: "open it")))
        #expect(reply.lines.count == 4)
        #expect(transport.requests.count == 2)
    }

    @Test func aReplyCutOffAtTheOutputLimitDropsItsUnfinishedLine() async throws {
        let transport = ScriptedTransport(.answer(body: try stream("openai-incomplete")))
        let reply = try await collect(try engine(.terra, transport).respond(to: TurnInput(instruction: "say hello")))
        // The stream's last text is "done" with no line break after it.
        #expect(reply.lines == ["click #12", "text hello world", "press enter"])
        #expect(reply.end == .truncated)
    }

    @Test func aStreamThatStopsWithoutAnEndIsAnError() async throws {
        let transport = ScriptedTransport(
            .answer(body: "data: {\"type\":\"response.created\",\"sequence_number\":0}\n"),
            .answer(body: "data: {\"type\":\"response.created\",\"sequence_number\":0}\n")
        )
        await #expect(throws: ModelError.interrupted) {
            _ = try await collect(try engine(.terra, transport).respond(to: TurnInput(instruction: "go")))
        }
    }

    @Test(arguments: [URLError.Code.cannotConnectToHost, .notConnectedToInternet, .timedOut])
    func aProviderThatCannotBeReachedIsUnreachableNotAProviderError(_ code: URLError.Code) async throws {
        let transport = ScriptedTransport(.unreachable(code), .unreachable(code))
        do {
            _ = try await collect(try engine(.terra, transport).respond(to: TurnInput(instruction: "go")))
            Issue.record("the reply did not fail")
        } catch let error as ModelError {
            guard case .unreachable = error else { Issue.record("\(code.rawValue) became \(error)"); return }
        }
    }

    @Test func anErrorTheProviderSendsStaysTheProvidersAfterARetry() async throws {
        let transport = ScriptedTransport(.unreachable(.timedOut), .answer(status: 401, body: #"{"error":{"message":"bad key"}}"#))
        do {
            _ = try await collect(try engine(.terra, transport).respond(to: TurnInput(instruction: "go")))
            Issue.record("the reply did not fail")
        } catch let error as ModelError {
            guard case .rejected(401, _) = error else { Issue.record("a refused key became \(error)"); return }
        }
    }

    // MARK: Keys and errors

    @Test func aMissingKeyIsReportedWithoutAskingTheProvider() async throws {
        let transport = ScriptedTransport()
        await #expect(throws: ModelError.missingKey(provider: "openai")) {
            _ = try await collect(
                try engine(.terra, transport, keys: FixedKey(key: nil)).respond(to: TurnInput(instruction: "go"))
            )
        }
        #expect(transport.requests.isEmpty)
    }

    @Test func aProviderErrorThatEchoesTheKeyIsScrubbed() async throws {
        // A made-up key, put together here so that no key-shaped text sits in the source.
        let key = ["sk", "proj", "abcdefghijklmnopqrstuvwxyz", "6789"].joined(separator: "-")
        let starred = "\(key.prefix(11))*************************\(key.suffix(4))"
        let body = """
            {"error":{"message":"Incorrect API key provided: \(starred). You sent \(key).",\
            "type":"invalid_request_error","code":"invalid_api_key"}}
            """
        let transport = ScriptedTransport(.answer(status: 401, body: body))
        do {
            _ = try await collect(try engine(.terra, transport, keys: FixedKey(key: key)).respond(to: TurnInput(instruction: "go")))
            Issue.record("the request should have failed")
        } catch ModelError.rejected(let status, let message) {
            #expect(status == 401)
            #expect(message.hasPrefix("Incorrect API key provided: [key]"))
            #expect(!message.contains("sk-"))
            #expect(!message.contains("6789"))
        }
    }

    @Test func theKeyTravelsOnlyInTheProvidersOwnHeader() async throws {
        let key = "test-key-0123456789"
        for (choice, header, name) in [
            (ModelChoice.terra, "Authorization", "openai-terra"),
            (.haiku, "x-api-key", "anthropic-haiku"),
            (.hydrogen, "x-goog-api-key", "gemini-hydrogen"),
        ] {
            let transport = ScriptedTransport(.answer(body: try stream(name)))
            _ = try await collect(try engine(choice, transport).respond(to: TurnInput(instruction: "go")))
            let request = transport.requests[0]
            #expect(request.value(forHTTPHeaderField: header)?.hasSuffix(key) == true)
            #expect(request.url?.absoluteString.contains(key) == false)
            #expect(String(decoding: try #require(request.httpBody), as: UTF8.self).contains(key) == false)
        }
    }

    @Test func anEngineKindThisEngineDoesNotRunIsRefused() {
        let listening = ModelChoice(.google, model: "gemini-live-duplex-1", engine: .alwaysListening)
        #expect(throws: ModelError.unsupportedEngine(.alwaysListening)) {
            _ = try TurnEngine(settings: settings(listening), keys: FixedKey(), transport: ScriptedTransport())
        }
        #expect(throws: ModelError.unknownProvider("acme")) {
            _ = try TurnEngine(
                settings: settings(ModelChoice(provider: "acme", model: "m", engine: .turnBased)),
                keys: FixedKey(), transport: ScriptedTransport()
            )
        }
    }

    // MARK: A continuing conversation

    @Test func openAIIsSentOnlyTheNewTurnOnceAResponseIsStored() async throws {
        let transport = ScriptedTransport(
            .answer(body: try stream("openai-terra")), .answer(body: try stream("openai-terra"))
        )
        let engine = try engine(.terra, transport)
        _ = try await collect(engine.respond(to: TurnInput(instruction: "say hello", frame: frame())))
        _ = try await collect(engine.respond(to: TurnInput(instruction: "", frame: frame([1, 2, 3]))))

        let first = try transport.body(0)
        let firstInput = try #require(first["input"] as? [[String: Any]])
        #expect(first["previous_response_id"] == nil)
        #expect(first["store"] as? Bool == true)
        // The grammar goes first, as a developer message, where the provider's cache can hold it.
        #expect(firstInput.map { $0["role"] as? String } == ["developer", "user"])
        #expect(String(describing: firstInput[0]).contains("ACTION LINES"))

        let second = try transport.body(1)
        let secondInput = try #require(second["input"] as? [[String: Any]])
        #expect(second["previous_response_id"] as? String == "resp_001")
        #expect(secondInput.count == 1)
        let content = try #require(secondInput[0]["content"] as? [[String: Any]])
        #expect(content.map { $0["type"] as? String } == ["input_text", "input_image"])
        #expect(content[1]["image_url"] as? String == "data:image/jpeg;base64,AQID")
        #expect(content[1]["detail"] as? String == "original")
    }

    @Test func aFailedTurnMakesTheNextRequestCarryTheWholeConversation() async throws {
        let failure = "{\"error\":{\"message\":\"Bad request\"}}"
        let transport = ScriptedTransport(
            .answer(body: try stream("openai-terra")),
            .answer(status: 400, body: failure),
            .answer(body: try stream("openai-terra"))
        )
        let engine = try engine(.terra, transport)
        _ = try await collect(engine.respond(to: TurnInput(instruction: "first")))
        _ = try? await collect(engine.respond(to: TurnInput(instruction: "second")))
        _ = try await collect(engine.respond(to: TurnInput(instruction: "third")))

        // The stored response never saw the second turn, so it cannot be continued from.
        let third = try transport.body(2)
        #expect(third["previous_response_id"] == nil)
        let input = try #require(third["input"] as? [[String: Any]])
        #expect(input.map { $0["role"] as? String } == ["developer", "user", "assistant", "user"])
        let last = String(describing: input[3])
        #expect(last.contains("Request: second"))
        #expect(last.contains("Request: third"))
    }

    @Test func onlyTheNewestFramesAreKept() async throws {
        let transport = ScriptedTransport(
            .answer(body: try stream("anthropic-haiku")), .answer(body: try stream("anthropic-haiku")),
            .answer(body: try stream("anthropic-haiku")), .answer(body: try stream("anthropic-haiku")),
            .answer(body: try stream("anthropic-haiku"))
        )
        let engine = try engine(.haiku, transport) { $0.framesKept = 2 }
        for turn in 1...5 {
            _ = try await collect(engine.respond(to: TurnInput(instruction: "turn \(turn)", frame: frame([UInt8(turn)]))))
        }

        func images(_ index: Int) throws -> Int {
            let messages = try #require(try transport.body(index)["messages"] as? [[String: Any]])
            return messages.flatMap { $0["content"] as? [[String: Any]] ?? [] }.count { $0["type"] as? String == "image" }
        }
        // Frames are dropped in a batch once more than twice the setting are held, so the start
        // of the conversation stays the same between drops and the provider's cache still matches.
        #expect(try (0..<5).map(images) == [1, 2, 3, 4, 2])
        let last = String(decoding: try #require(transport.requests[4].httpBody), as: UTF8.self)
        #expect(last.contains(Conversation.droppedFrameNote))
    }

    @Test func aNewTurnReplacesTheRunningOneAndTheModelIsToldWhatItHadWritten() async throws {
        let half = """
            data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"click 5,5\\nmove"}}
            """
        let transport = ScriptedTransport(.open(after: half), .answer(body: try stream("anthropic-haiku")))
        let engine = try engine(.haiku, transport)

        var first: [ModelEvent] = []
        var second = Reply()
        for try await event in engine.respond(to: TurnInput(instruction: "press the button")) {
            first.append(event)
            if event == .commandLine("click 5,5") {
                second = try await collect(engine.respond(to: TurnInput(instruction: "no, the other one")))
            }
        }
        #expect(first == [.commandLine("click 5,5"), .replyEnded(.cancelled)])
        #expect(second.end == .completed)

        let messages = try #require(try transport.body(1)["messages"] as? [[String: Any]])
        #expect(messages.map { $0["role"] as? String } == ["user", "assistant", "user"])
        #expect(String(describing: messages[1]).contains("click 5,5"))
        #expect(!String(describing: messages[1]).contains("move"))
    }

    @Test func resetStartsANewTask() async throws {
        let transport = ScriptedTransport(
            .answer(body: try stream("openai-terra")), .answer(body: try stream("openai-terra"))
        )
        let engine = try engine(.terra, transport)
        _ = try await collect(engine.respond(to: TurnInput(instruction: "first task")))
        engine.reset()
        _ = try await collect(engine.respond(to: TurnInput(instruction: "second task")))

        let second = try transport.body(1)
        #expect(second["previous_response_id"] == nil)
        #expect(!String(describing: second).contains("first task"))
    }
}
