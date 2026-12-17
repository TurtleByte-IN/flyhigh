import Foundation

/// The Model module's settings. Stored as one JSON value in `UserDefaults` under
/// `flyhigh.model.settings`. A field missing from a stored value takes its default, so a
/// setting added later does not lose the ones already saved.
public struct ModelSettings: Sendable, Equatable, Codable {
    /// OpenAI's `service_tier`. Fast mode costs twice the Standard price for GPT-6.1 Terra.
    public enum ServiceTier: String, Sendable, Codable, CaseIterable {
        /// Send no tier: the user's OpenAI project setting decides.
        case automatic
        /// Fast mode, `service_tier: "fast"`.
        case fast
        /// Standard processing, `service_tier: "default"`.
        case standard
    }

    /// How much the model thinks before it answers. Less is faster.
    public enum Reasoning: String, Sendable, Codable, CaseIterable {
        case off, low, medium, high
    }

    /// How FlyHigh pays for OpenAI's models.
    public enum OpenAIAuthentication: String, Sendable, Codable, CaseIterable {
        /// The person's own API key, from the key store.
        case apiKey
        /// The person's ChatGPT plan, after Sign in with ChatGPT (`ChatGPTPlan`).
        case chatGPTPlan
    }

    public var choice: ModelChoice = .terra
    public var openAIServiceTier: ServiceTier = .automatic
    /// OpenAI only. On a plan OpenAI stores nothing, takes no output limit and refuses a service
    /// tier, so `continuesFromStoredResponse`, `maxOutputTokens` and `openAIServiceTier` do not
    /// apply: every request carries the conversation.
    public var openAIAuthentication: OpenAIAuthentication = .apiKey
    public var reasoning: Reasoning = .off
    /// The most output tokens one reply may use.
    public var maxOutputTokens = 1024
    /// How many of the newest frames stay in a conversation. Older ones are dropped in batches,
    /// so up to twice this many are held between drops.
    public var framesKept = 3
    /// OpenAI only: continue a task from the stored previous response, so each request sends
    /// only the new turn. OpenAI keeps the task's requests and replies on its servers for this.
    /// Off sends the whole conversation every time and asks OpenAI not to store it.
    public var continuesFromStoredResponse = true
    /// Where the `local` provider's server is: the address its `/chat/completions` hangs from.
    public var localBaseURL = "http://localhost:11434/v1"
    /// The always-listening engine's own settings.
    public var live = LiveSettings()
    /// Where the user's Claude Code is, for the `claude-code` provider. Empty means: find it.
    public var claudeCodePath = ""

    public init() {}

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = ModelSettings()
        choice = try values.decodeIfPresent(ModelChoice.self, forKey: .choice) ?? defaults.choice
        openAIServiceTier = try values.decodeIfPresent(ServiceTier.self, forKey: .openAIServiceTier)
            ?? defaults.openAIServiceTier
        openAIAuthentication = try values.decodeIfPresent(OpenAIAuthentication.self, forKey: .openAIAuthentication)
            ?? defaults.openAIAuthentication
        reasoning = try values.decodeIfPresent(Reasoning.self, forKey: .reasoning) ?? defaults.reasoning
        maxOutputTokens = try values.decodeIfPresent(Int.self, forKey: .maxOutputTokens) ?? defaults.maxOutputTokens
        framesKept = try values.decodeIfPresent(Int.self, forKey: .framesKept) ?? defaults.framesKept
        continuesFromStoredResponse = try values.decodeIfPresent(Bool.self, forKey: .continuesFromStoredResponse)
            ?? defaults.continuesFromStoredResponse
        localBaseURL = try values.decodeIfPresent(String.self, forKey: .localBaseURL) ?? defaults.localBaseURL
        live = try values.decodeIfPresent(LiveSettings.self, forKey: .live) ?? defaults.live
        claudeCodePath = try values.decodeIfPresent(String.self, forKey: .claudeCodePath) ?? defaults.claudeCodePath
    }

    public static let storageKey = "flyhigh.model.settings"

    /// The saved settings, or the defaults when none are saved or the saved value cannot be read.
    public static func load(from defaults: UserDefaults = .standard) -> ModelSettings {
        guard let data = defaults.data(forKey: storageKey),
              let settings = try? JSONDecoder().decode(ModelSettings.self, from: data)
        else { return ModelSettings() }
        return settings
    }

    public func save(to defaults: UserDefaults = .standard) throws {
        defaults.set(try JSONEncoder().encode(self), forKey: Self.storageKey)
    }
}
