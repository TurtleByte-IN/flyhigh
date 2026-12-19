import Foundation
import Testing

@testable import Model

@Suite struct ModelPartsTests {
    // MARK: The system prompt

    /// The command grammar, version 1, as the project agreed it. The prompt must carry every
    /// line of it word for word: `Commands` and `Overlay` parse exactly this.
    private static let grammar = #"""
        move X,Y [SPEED]            SPEED in desktop points per second; omitted uses the user's cursor speed
        click X,Y [left|right|middle] [COUNT]     default left, 1
        hold KEY                    or: hold mouse [left|right|middle]
        release                     no arguments; clears every hold
        press KEY[+KEY...]          a chord, for example press cmd+shift+t
        hotkey NAME                 a named system shortcut read from the user's settings, for example hotkey spotlight
        text LITERAL                the rest of the line, typed literally; \n is a line break, \\ a backslash
        scroll DY[,DX]              whole pixels, at the pointer
        sleep [MILLISECONDS]
        wait TIMESTAMP              seconds on the monotonic clock the model is given
        confirm MILLISECONDS X,Y    pause before the next click at that point; also: confirm cancel
        open NAME                   an app by name, bundle identifier or path; or a link or a file's path, opened in its app
        say TEXT                    a short answer shown on screen
        done [SUMMARY]              the task is finished
        #ID role "name" X,Y,W,H [secure] [disabled] [focused]
        When a line fails, the rest of that reply is skipped and everything held is released.
        Coordinates are whole pixels of the frame you were sent, origin top left.
        equal minus left_bracket right_bracket apostrophe semicolon backslash comma slash period grave
        """#

    @Test func thePromptTeachesTheGrammarWordForWord() {
        let prompt = SystemPrompt.text.split(separator: "\n").joined(separator: " ")
        for line in Self.grammar.split(separator: "\n") {
            #expect(prompt.contains(line), "missing from the prompt: \(line)")
        }
        for verb in ["line", "circle", "arc", "polyline", "box", "label", "platter"] {
            #expect(SystemPrompt.text.contains("\n\(verb) "), "no drawing form for \(verb)")
        }
    }

    @Test func aModelThatWritesOnAnotherScaleIsToldSoAndTheOthersPromptIsUntouched() {
        #expect(SystemPrompt.text(for: .framePixels) == SystemPrompt.text)
        // Each sentence that names the scale is in the prompt exactly once, so each is replaced.
        for sentence in SystemPrompt.pixelSentences {
            #expect(SystemPrompt.text.ranges(of: sentence).count == 1)
        }
        let normalized = SystemPrompt.text(for: .normalized(extent: 1000))
        #expect(!normalized.contains("frame pixels") && !normalized.contains("whole pixels"))
        #expect(normalized.contains("on a scale of 0 to 1000 across the frame"))
        #expect(normalized.contains("X,Y,W,H is the element's box on the same scale of 0 to 1000."))
        // Measured on Gemini Live 1 (FLY-47): told only "whole pixels" it wrote scroll 0,N to
        // scroll down; a size it wrote on the scale across the frame.
        #expect(normalized.contains("\nscroll DY[,DX]              at the pointer; DY first, how far down, then DX, how far right;"))
        #expect(normalized.contains("scroll 250 shows a quarter frame further down, scroll 0,250 a quarter frame further right\n"))
        #expect(normalized.contains("A size is on the scale across the frame: 1000 is the frame's width."))
        // The grammar itself is the same.
        #expect(normalized.contains("\nclick X,Y [left|right|middle] [COUNT]"))
    }

    @Test func everySuggestedModelStatesTheScaleItWasMeasuredToWriteIn() {
        #expect(ModelChoice.terra.coordinateScale == .framePixels)
        #expect(ModelChoice.haiku.coordinateScale == .framePixels)
        #expect(ModelChoice.hydrogen.coordinateScale == .framePixels)
        #expect(ModelChoice.realtime.coordinateScale == .framePixels)
        #expect(ModelChoice.geminiLive.coordinateScale == .normalized(extent: 1000))
        // What the loop builds its frame mapping with, for a 1568 by 882 frame.
        #expect(CoordinateScale.framePixels.space(pixelWidth: 1568, pixelHeight: 882) == (1568, 882))
        #expect(CoordinateScale.normalized(extent: 1000).space(pixelWidth: 1568, pixelHeight: 882) == (1000, 1000))
    }

    // MARK: The turn's text

    @Test func aTurnIsWrittenAsTheLinesThePromptExplains() throws {
        let turn = TurnInput(
            instruction: "Reply to Maya",
            frame: frame(at: 4521.0421),
            liveMap: [#"#7 button "Send" 900,640,80,28"#, #"#8 textfield "Message" 300,640,580,28 focused"#],
            confirmed: [ConfirmedCommand(line: "click #8", result: "ok"), ConfirmedCommand(line: "text Hi", result: "ok")],
            heldKeys: ["shift"],
            clock: TurnClock(
                now: Date(timeIntervalSince1970: 1_797_510_600),
                timeZone: try #require(TimeZone(identifier: "Asia/Kolkata")),
                monotonicSeconds: 4521.25,
                roundTripMilliseconds: 812.4
            )
        )
        #expect(TurnText.render(turn) == """
            Frame: 1280x800 pixels
            Date: 2026-12-17
            Time: 18:00:00 +05:30
            Monotonic time: 4521.250
            Frame time: 4521.042
            Round-trip time: 812 ms
            Held: shift
            Confirmed commands:
            click #8 -> ok
            text Hi -> ok
            Live map:
            #7 button "Send" 900,640,80,28
            #8 textfield "Message" 300,640,580,28 focused
            Request: Reply to Maya
            """)
    }

    @Test func aTurnWithNothingButAnInstructionSaysSo() {
        #expect(TurnText.render(TurnInput(instruction: "Open Notes")) == "Frame: none\nHeld: none\nRequest: Open Notes")
    }

    // MARK: Lines

    @Test func linesComeOutWhenTheirLineBreakArrives() {
        var assembler = LineAssembler()
        #expect(assembler.add("mo") == [])
        #expect(assembler.add("ve 1,2\ncli") == ["move 1,2"])
        #expect(assembler.add("ck 1,2\r\n\n  \ntext  two spaces \n") == ["click 1,2", "text  two spaces "])
        #expect(assembler.add("done") == [])
        #expect(assembler.finish() == "done")
        #expect(assembler.finish() == nil)
    }

    // MARK: Settings

    @Test func settingsAreSavedUnderTheModulesKeyAndReadBack() throws {
        let name = "flyhigh.model.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }

        #expect(ModelSettings.load(from: defaults) == ModelSettings())
        var settings = ModelSettings()
        settings.choice = .haiku
        settings.openAIServiceTier = .fast
        settings.framesKept = 5
        try settings.save(to: defaults)
        #expect(defaults.data(forKey: "flyhigh.model.settings") != nil)
        #expect(ModelSettings.load(from: defaults) == settings)
    }

    @Test func aSavedValueFromBeforeASettingExistedKeepsWhatItHas() throws {
        // The stored names are a contract with settings already on disk.
        let saved = #"{"choice":{"provider":"anthropic","model":"claude-haiku-5-5","engine":"turnBased"},"openAIServiceTier":"fast"}"#
        let settings = try JSONDecoder().decode(ModelSettings.self, from: Data(saved.utf8))
        #expect(settings.choice == .haiku)
        #expect(settings.openAIServiceTier == .fast)
        #expect(settings.framesKept == ModelSettings().framesKept)
        #expect(settings.localBaseURL == "http://localhost:11434/v1")
    }

    // MARK: Requests

    private func request(_ choice: ModelChoice, _ change: (inout ModelSettings) -> Void = { _ in }) throws -> [String: Any] {
        let request = try Providers.provider(named: choice.provider).request(ProviderRequest(
            model: choice.model, key: "k", settings: settings(choice, change),
            messages: [Message(role: .user, parts: [.text("hi"), .image(EncodedImage(mediaType: "image/png", base64: "AAAA"))])],
            chainID: nil
        ))
        let body = try #require(request.httpBody)
        return try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
    }

    @Test func openAIsServiceTierIsASetting() throws {
        #expect(try request(.terra)["service_tier"] == nil)
        #expect(try request(.terra) { $0.openAIServiceTier = .fast }["service_tier"] as? String == "fast")
        #expect(try request(.terra) { $0.openAIServiceTier = .standard }["service_tier"] as? String == "default")
        // Without stored responses there is nothing to continue from, and OpenAI is told not to keep the request.
        #expect(try request(.terra) { $0.continuesFromStoredResponse = false }["store"] as? Bool == false)
    }

    @Test func eachProviderIsAskedInItsOwnShape() throws {
        let anthropic = try request(.haiku)
        #expect(anthropic["system"] as? String == SystemPrompt.text)
        #expect(anthropic["stream"] as? Bool == true)
        #expect((anthropic["cache_control"] as? [String: String])?["type"] == "ephemeral")
        #expect((anthropic["thinking"] as? [String: String])?["type"] == "disabled")
        #expect(String(describing: anthropic["messages"]).contains("base64"))
        // Claude Sonnet 5.5 rejects "disabled"; its lowest setting has another name.
        let sonnet = try request(ModelChoice(.anthropic, model: "claude-sonnet-5-5"))
        #expect((sonnet["thinking"] as? [String: String])?["type"] == "between_tools")

        let gemini = try request(.hydrogen)
        #expect(String(describing: gemini["systemInstruction"]).contains("ACTION LINES"))
        #expect(String(describing: gemini["contents"]).contains("inline_data"))

        let local = try request(ModelChoice(.local, model: "llava"))
        let messages = try #require(local["messages"] as? [[String: Any]])
        #expect(messages.first?["role"] as? String == "system")
        #expect(String(describing: messages.last).contains("data:image/png;base64,AAAA"))
    }

    @Test func geminiIsSentOnlyAThinkingLevelItsModelTakes() throws {
        func level(_ model: String, _ reasoning: ModelSettings.Reasoning) throws -> String? {
            let body = try request(ModelChoice(.google, model: model)) { $0.reasoning = reasoning }
            let generation = try #require(body["generationConfig"] as? [String: Any])
            return (generation["thinkingConfig"] as? [String: String])?["thinkingLevel"]
        }
        // Gemini 4 refuses "minimal": with thinking off, the default, it is asked for its least.
        #expect(try level("gemini-4-hydrogen", ModelSettings().reasoning) == "LOW")
        #expect(try level("gemini-4-hydrogen", .low) == "LOW")
        #expect(try level("gemini-4-hydrogen", .medium) == "MEDIUM")
        #expect(try level("gemini-4-hydrogen", .high) == "HIGH")
        #expect(try level("gemini-4-carbon", .off) == "LOW")
        // A name the table does not hold is treated like the newest models.
        #expect(try level("gemini-5-later", .off) == "LOW")
        // Models that take "minimal" are asked for it.
        #expect(try level("gemini-3.6-flash", .off) == "MINIMAL")
        #expect(try level("gemini-3-flash-preview", .off) == "MINIMAL")
        #expect(try level("gemini-3.6-flash", .medium) == "MEDIUM")
        // Gemini 3 Pro has no "medium".
        #expect(try level("gemini-3-pro-preview", .off) == "LOW")
        #expect(try level("gemini-3-pro-preview", .medium) == "HIGH")
        // Gemini 2.5 Flash-Lite does not think unless asked, so off sends nothing.
        #expect(try level("gemini-2.5-flash-lite", .off) == nil)
        #expect(try level("gemini-2.5-flash-lite", .low) == "LOW")
    }

    @Test func anAddressOrModelNameThatCannotBeUsedIsRefused() {
        #expect(throws: ModelError.self) { _ = try request(ModelChoice(.local, model: "m")) { $0.localBaseURL = "not an address" } }
        #expect(throws: ModelError.self) { _ = try request(ModelChoice(.google, model: "../v1/other?x=")) }
    }

    // MARK: Cost

    @Test func aReplysPriceFollowsTheTierTheProviderUsed() {
        var usage = Usage()
        usage.inputTokens = 200_000
        usage.outputTokens = 20_000
        #expect(Pricing.estimate(usage, provider: .openAI, model: "gpt-6.1-terra") == 0.3)
        usage.serviceTier = "fast"
        #expect(Pricing.estimate(usage, provider: .openAI, model: "gpt-6.1-terra") == 0.6)
        // Asked for Fast mode but handled at standard speed: OpenAI answers "default" and charges standard rates.
        usage.serviceTier = "default"
        #expect(Pricing.estimate(usage, provider: .openAI, model: "gpt-6.1-terra") == 0.3)
        // Above 272,000 input tokens the whole request costs twice the input rate and 1.5 times the output rate.
        usage.inputTokens = 1_000_000
        usage.outputTokens = 100_000
        #expect(Pricing.estimate(usage, provider: .openAI, model: "gpt-6.1-terra") == 2.75)
        #expect(Pricing.estimate(usage, provider: .openAI, model: "a-model-not-in-the-table") == nil)
        #expect(Pricing.estimate(usage, provider: .local, model: "anything") == 0)
    }

    // MARK: Testing a key

    @Test func aKeyIsTestedByListingTheProvidersModels() async {
        let works = ScriptedTransport(.answer(body: #"{"data":[]}"#))
        #expect(await KeyCheck.check("good", for: .terra, settings: ModelSettings(), transport: works) == .works)
        #expect(works.requests[0].url?.absoluteString == "https://api.openai.com/v1/models")
        #expect(works.requests[0].value(forHTTPHeaderField: "Authorization") == "Bearer good")

        let refused = ScriptedTransport(.answer(
            status: 401, body: #"{"type":"error","error":{"type":"authentication_error","message":"invalid x-api-key"}}"#
        ))
        #expect(await KeyCheck.check("bad", for: .haiku, settings: ModelSettings(), transport: refused) == .refused("invalid x-api-key"))

        let down = ScriptedTransport(.answer(status: 503, body: ""))
        #expect(await KeyCheck.check("any", for: .hydrogen, settings: ModelSettings(), transport: down) == .unknown("HTTP 503"))
    }

    // MARK: The Keychain

    /// Writes to the login keychain of whoever runs the tests, so it runs only when asked:
    /// `FLYHIGH_KEYCHAIN_TEST=1 swift test --filter keychain`.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["FLYHIGH_KEYCHAIN_TEST"] == "1"))
    func theKeychainSavesReplacesReadsAndDeletesAKey() throws {
        let store = KeychainKeyStore(service: "in.turtlebyte.flyhigh.model-key.tests")
        let provider = "test-\(UUID().uuidString)"
        defer { try? store.delete(provider: provider) }

        #expect(try store.read(provider: provider) == nil)
        try store.save("first", provider: provider)
        try store.save("second", provider: provider)
        #expect(try store.read(provider: provider) == "second")
        try store.delete(provider: provider)
        #expect(try store.read(provider: provider) == nil)
        try store.delete(provider: provider)
    }
}
