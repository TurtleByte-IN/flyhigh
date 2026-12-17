import Model
import Testing

@testable import FlyHighBench

@Suite struct LiveBenchTests {
    @Test func comparesEveryWayByDefault() throws {
        let options = try LiveBench.Options.parse([])
        #expect(options.ways == LiveBench.Way.allCases)
        #expect(options.runs == 5)
        #expect(options.maxEdge == 1280)
    }

    @Test func readsItsOptions() throws {
        let options = try LiveBench.Options.parse([
            "--provider", "google", "--way", "live/push", "--way", "turn/open", "--live-model", "gemini-live-1",
            "--runs", "2", "--service-pause", "300",
        ])
        #expect(options.providers == ["google"])
        #expect(options.ways == [.livePush, .turnOpen])
        #expect(options.liveModel == "gemini-live-1")
        #expect(options.runs == 2)
        #expect(options.servicePauseMs == 300)
    }

    @Test(arguments: [
        ["--provider", "anthropic"], ["--way", "live"], ["--runs", "0"], ["--live-model", "m"], ["--fast"],
    ])
    func refusesWhatItCannotRun(arguments: [String]) {
        #expect(throws: BenchOptions.UsageError.self) { try LiveBench.Options.parse(arguments) }
    }

    @Test func eachWayGetsItsEngineAndItsDetection() {
        let options = LiveBench.Options()
        let service = LiveBench.settings(provider: "openai", way: .liveService, options: options)
        #expect(service.choice == .realtime)
        #expect(service.live.speechDetection == .service)
        let push = LiveBench.settings(provider: "google", way: .livePush, options: options)
        #expect(push.choice == .geminiLive)
        #expect(push.live.speechDetection == .onDevice)
        let turn = LiveBench.settings(provider: "openai", way: .turnPush, options: options)
        #expect(turn.choice == .terra)
        #expect(turn.openAIServiceTier == .fast)
    }
}
