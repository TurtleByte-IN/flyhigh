import Model
import Testing

@testable import FlyHighBench

@Suite struct ModelBenchTests {
    @Test func comparesFastAndStandardByDefault() throws {
        let options = try ModelBench.Options.parse([])
        #expect(options.tiers == [.fast, .standard])
        #expect(options.runs == 10)
        #expect(options.providers.isEmpty)
    }

    @Test func readsItsOptions() throws {
        let options = try ModelBench.Options.parse([
            "--provider", "anthropic", "--model", "claude-sonnet-5-5", "--tier", "automatic", "--reasoning", "low",
            "--runs", "3", "--warmups", "0", "--frame", "shot.png", "--max-edge", "1280",
        ])
        #expect(options.providers == ["anthropic"])
        #expect(options.model == "claude-sonnet-5-5")
        #expect(options.tiers == [.automatic])
        #expect(options.reasoning == .low)
        #expect(options.runs == 3 && options.warmups == 0)
        #expect(options.frame == "shot.png" && options.maxEdge == 1280)
    }

    @Test(arguments: [
        ["--provider", "acme"], ["--tier", "turbo"], ["--runs", "0"], ["--model", "m"],
        ["--provider", "openai", "--provider", "google", "--model", "m"], ["--fast"],
        ["--plan", "--provider", "anthropic"],
    ])
    func refusesBadArguments(arguments: [String]) {
        #expect(throws: BenchOptions.UsageError.self) { try ModelBench.Options.parse(arguments) }
    }

    @Test func aLocalServerIsAskedOnlyWhenNamedAndOpenAIOncePerTier() throws {
        var options = ModelBench.Options()
        options.providers = ["local"]
        options.model = "llava"
        options.localBaseURL = "http://127.0.0.1:1234/v1"
        let local = try ModelBench.configurations(for: options)
        #expect(local.map(\.name) == ["local llava"])
        #expect(local[0].settings.localBaseURL == "http://127.0.0.1:1234/v1")
    }

    @Test func onAPlanOpenAIIsAskedOnceWithoutAKeyAndWithoutATier() throws {
        let options = try ModelBench.Options.parse(["--plan", "--model", "gpt-6.2-sol"])
        #expect(options.providers == ["openai"])
        let configurations = try ModelBench.configurations(for: options)
        #expect(configurations.map(\.name) == ["openai gpt-6.2-sol on a ChatGPT plan"])
        #expect(configurations.allSatisfy { $0.settings.openAIAuthentication == .chatGPTPlan })
        #expect(throws: BenchOptions.UsageError.self) { try ModelBench.Options.parse(["--plan", "--tier", "fast"]) }
    }

    @Test func claudeCodeIsAskedOnlyWhenSignedInAndThenStartedBothWays() throws {
        var options = ModelBench.Options()
        options.providers = ["claude-code"]
        let found = ClaudeCodeInstallation(path: "/opt/homebrew/bin/claude", version: "2.1.351")

        let ready = try ModelBench.configurations(for: options, claudeCode: .ready(found))
        #expect(ready.map(\.name) == [
            "claude-code claude-haiku-5-5, started with the request", "claude-code claude-haiku-5-5, started ahead",
        ])
        #expect(ready.map(\.startAheadSeconds) == [0, ModelBench.startAheadSeconds])
        // A signed-out Claude Code cannot be timed: say so instead of printing a row of nothing.
        #expect(throws: BenchError.self) { try ModelBench.configurations(for: options, claudeCode: .signedOut(found)) }
    }
}
