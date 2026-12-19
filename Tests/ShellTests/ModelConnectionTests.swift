import Foundation
@testable import Model
@testable import ShellState
import Testing

@MainActor struct ModelConnectionTests {
    @Test func aPlanNeverBorrowsAKeyOrAnotherProvidersStatus() throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let models = Models(defaults: defaults)
        models.connect(usingPlan: true)
        #expect(ModelSettings.load(from: defaults).openAIAuthentication == .chatGPTPlan)
        var registration = PlanRegistration(clientID: "account", subject: "person")
        registration.accessToken = "test"
        registration.refreshToken = "test"
        models.receive(.signedIn(ChatGPTAccount(registration)))
        #expect(!models.ready)
        registration.scopes = [PlanAuth.planScope]
        models.receive(.signedIn(ChatGPTAccount(registration)))
        #expect(models.ready)
        models.receive(.signedOut)
        #expect(!models.ready)
        models.select(.haiku)
        models.connect(usingPlan: true)
        #expect(ModelSettings.load(from: defaults).choice == .haikuThroughClaudeCode)
        let installation = ClaudeCodeInstallation(path: "/test", version: ClaudeCode.minimumVersion)
        models.receive(.signedOut(installation))
        #expect(!models.ready)
        models.receive(.ready(installation))
        #expect(models.ready)
        models.connect(usingPlan: false)
        #expect(models.settings.choice == .haiku)
        #expect(!models.ready)
        models.receive(.ready(installation))
        #expect(!models.ready)
        models.select(.hydrogen)
        #expect(!models.usesPlan)
        models.select(.terra)
        models.connect(usingPlan: false)
        #expect(ModelSettings.load(from: defaults).openAIAuthentication == .apiKey)
    }

    @Test func thePickerOffersBothListeningModelsTheExperimentalOneLast() throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let models = Models(defaults: defaults)
        #expect(models.offered(planModels: []) == [.terra, .haiku, .hydrogen, .realtime, .geminiLive])
        #expect(ModelChoice.suggestedLive == [.realtime])
        #expect(ModelChoice.geminiLive.isExperimental)
        #expect(!ModelChoice.realtime.isExperimental && !ModelChoice.hydrogen.isExperimental)

        // A ChatGPT plan replaces OpenAI's turn-based models, never the listening ones, which take a key.
        models.connect(usingPlan: true)
        let plan = [ChatGPTPlanModel(id: "gpt-6.1-terra", displayName: "GPT-6.1 Terra")]
        #expect(models.offered(planModels: plan) == [.terra, .haiku, .hydrogen, .realtime, .geminiLive])
        let other = [ChatGPTPlanModel(id: "gpt-6.2", displayName: "GPT-6.2")]
        #expect(models.offered(planModels: other)
            == [ModelChoice(.openAI, model: "gpt-6.2"), .haiku, .hydrogen, .realtime, .geminiLive])

        models.select(.geminiLive)
        #expect(ModelSettings.load(from: defaults).choice == .geminiLive)
        #expect(!models.usesPlan)
    }
}
