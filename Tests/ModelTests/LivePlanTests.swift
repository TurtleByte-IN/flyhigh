import Foundation
import Testing

@testable import Model

/// One real request on a ChatGPT plan. Off unless asked for, because it needs a person: the
/// first run opens the browser to sign in with ChatGPT, and the request counts against that
/// person's plan:
///
///     FLYHIGH_LIVE_PLAN=1 swift test --filter LivePlan
///
/// The sign-in is the one `flyhigh-bench model --plan` keeps (`KeychainKeyStore.developerTools`).
/// macOS asks before this test may read an item the bench made; allow it, or sign in again here.
/// `FLYHIGH_LIVE_PLAN_MODEL` names a model other than the plan's GPT-6.1 Terra.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["FLYHIGH_LIVE_PLAN"] == "1"), .serialized)
struct LivePlanTests {
    private static let plan = ChatGPTPlan(keys: KeychainKeyStore.developerTools)

    private static func signedIn() async throws -> ChatGPTAccount {
        var state = await plan.currentState()
        let ready = if case .signedIn(let account) = state { account.allowsPlanUsage } else { false }
        if !ready {
            plan.startSignIn()
            for await next in plan.states() where next != .signingIn {
                state = next
                break
            }
        }
        guard case .signedIn(let account) = state else {
            throw ChatGPTSignInFailure.refused("the sign-in did not finish: \(state)")
        }
        return account
    }

    @Test func theAccountAllowsPlanUsageAndListsItsModels() async throws {
        let account = try await Self.signedIn()
        #expect(account.allowsPlanUsage)
        let models = try await Self.plan.models()
        #expect(!models.isEmpty, "the account offers no model on its plan")
    }

    @Test func aRealRequestWithAFrameStreamsCommandLinesOnThePlan() async throws {
        _ = try await Self.signedIn()
        var settings = ModelSettings()
        settings.openAIAuthentication = .chatGPTPlan
        if let model = ProcessInfo.processInfo.environment["FLYHIGH_LIVE_PLAN_MODEL"] {
            settings.choice = ModelChoice(.openAI, model: model)
        }
        let engine = try TurnEngine(settings: settings, keys: FixedKey(key: nil), plan: Self.plan)

        let first = try await collect(engine.respond(to: TurnInput(
            instruction: "Click the blue rectangle, then write done.",
            frame: try LiveProviderTests.picture(),
            clock: TurnClock(now: Date(), monotonicSeconds: 10.5)
        )))
        #expect(first.end == .completed)
        // The rectangle spans 340...460 across and 220...280 down.
        let click = try #require(first.lines.first { $0.hasPrefix("click ") }, "no click in \(first.lines)")
        let numbers = click.dropFirst(6).prefix { $0 != " " }.split(separator: ",").compactMap { Int($0) }
        try #require(numbers.count == 2, "not a pixel click: \(click)")
        #expect((340...460).contains(numbers[0]) && (220...280).contains(numbers[1]), "clicked outside: \(click)")
        #expect(first.usage?.firstTokenMilliseconds != nil)
        #expect(first.usage?.estimatedCostUSD == nil)

        // A second turn: with nothing stored at OpenAI, the conversation is sent again and accepted.
        let second = try await collect(engine.respond(to: TurnInput(
            instruction: "Write done and nothing else.", clock: TurnClock(now: Date(), monotonicSeconds: 12)
        )))
        #expect(second.end == .completed)
        #expect(second.lines.last?.hasPrefix("done") == true)
    }
}
