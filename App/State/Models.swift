import Foundation
import Model
import Observation

@MainActor @Observable final class Models {
    enum Status { case checking, empty, ready, failed(String) }
    private(set) var settings: ModelSettings
    private(set) var status = Status.empty
    private(set) var chat: ChatGPTPlanState = .signedOut
    private(set) var code: ClaudeCodeStatus?
    private let store: any ModelKeyStore = KeychainKeyStore()
    private let defaults: UserDefaults
    private var prefersCode: Bool
    private var firstVisit: Bool

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let saved = ModelSettings.load(from: defaults)
        settings = saved
        firstVisit = defaults.object(forKey: ModelSettings.storageKey) == nil
        prefersCode = saved.choice.isSlowerRoute || (saved.choice.providerID != .anthropic &&
            (defaults.object(forKey: "flyhigh.model.prefersCode") as? Bool ?? true))
    }

    var usesChat: Bool {
        settings.choice.providerID == .openAI && settings.choice.engine == .turnBased && settings.openAIAuthentication == .chatGPTPlan
    }
    var usesPlan: Bool { usesChat || settings.choice.isSlowerRoute }
    var ready: Bool { if case .ready = status { true } else { false } }
    var busy: Bool { if case .checking = status { true } else { false } }

    /// What the model picker lists, in order: the turn-based models, with the ChatGPT plan's own
    /// models in place of OpenAI's while signed in with one, then the always-listening models,
    /// the suggested before the experimental. Those take a key only, plan or not. The picker
    /// adds the local model itself.
    func offered(planModels: [ChatGPTPlanModel]) -> [ModelChoice] {
        let turnBased = usesChat && !planModels.isEmpty
            ? planModels.map { ModelChoice(.openAI, model: $0.id) } + ModelChoice.suggested.filter { $0.providerID != .openAI }
            : ModelChoice.suggested
        return turnBased + ModelChoice.suggestedLive + ModelChoice.experimentalLive
    }

    func select(_ choice: ModelChoice) {
        var next = settings
        next.choice = choice == .haiku && prefersCode ? .haikuThroughClaudeCode : choice
        save(next)
    }

    func connect(usingPlan: Bool) {
        var next = settings
        switch next.choice.providerID {
        case .openAI:
            next.openAIAuthentication = usingPlan ? .chatGPTPlan : .apiKey
            if !usingPlan { next.choice = .terra }
        case .anthropic, .claudeCode:
            next.choice = usingPlan ? .haikuThroughClaudeCode : .haiku
        default: return
        }
        save(next)
    }

    private func save(_ next: ModelSettings) {
        guard next != settings else { return }
        do {
            try next.save(to: defaults)
            firstVisit = false
            if next.choice == .haiku || next.choice == .haikuThroughClaudeCode {
                prefersCode = next.choice.isSlowerRoute
                defaults.set(prefersCode, forKey: "flyhigh.model.prefersCode")
            }
            if usesChat && chat == .signingIn { ChatGPTPlan.shared.cancelSignIn() }
            status = .empty
            code = nil
            settings = next
        } catch { status = .failed(String(localized: "Couldn’t save the model.")) }
    }

    func receive(_ state: ChatGPTPlanState) {
        chat = state
        guard usesChat else { return }
        if case .signedIn(let account) = state, account.allowsPlanUsage { status = .ready }
        else { status = .empty }
    }

    func receive(_ state: ClaudeCodeStatus) {
        guard settings.choice.isSlowerRoute else { return }
        code = state
        if case .ready = state { status = .ready } else { status = .empty }
    }

    enum Operation { case load, save(String), remove }
    func perform(_ operation: Operation) async {
        guard !busy else { return }
        let choice = settings.choice
        if choice.providerID == .local {
            status = choice.model.isEmpty ? .empty : .ready
            return
        }
        status = .checking
        if usesChat {
            receive(await ChatGPTPlan.shared.currentState())
            return
        }
        if choice.isSlowerRoute {
            receive(await ClaudeCode.status(settings: settings))
            return
        }
        if case .save(let key) = operation {
            switch await KeyCheck.check(key, for: choice, settings: settings) {
            case .works: break
            case .refused: status = .failed(String(localized: "The provider rejected that key.")); return
            case .unknown: status = .failed(String(localized: "Couldn’t verify the key. Check your connection.")); return
            }
        }
        do {
            let saved = try await Task.detached { [store] in
                switch operation {
                case .load: return try store.read(provider: choice.provider) != nil
                case .save(let key): try store.save(key, provider: choice.provider); return true
                case .remove: try store.delete(provider: choice.provider); return false
                }
            }.value
            status = saved ? .ready : .empty
            if firstVisit, choice == .terra, case .load = operation {
                firstVisit = false
                if !saved { connect(usingPlan: true) }
            }
        } catch { status = .failed(String(localized: "Couldn’t access the login Keychain.")) }
    }
}
