import Foundation

/// The one module that talks to model providers. No provider SDK, type or network call lives
/// outside it; the rest of FlyHigh sees only what is declared public here.
///
/// The turn-based engine is `TurnEngine`; the always-listening engine is `LiveEngine`, under
/// `Live/`. `Engines.engine(settings:keys:)` gives the one the settings choose.

/// How an engine converses with its model.
public enum EngineKind: String, Sendable, Codable, CaseIterable {
    /// One request per turn; commands are executed line by line as the reply streams.
    case turnBased
    /// One open session that hears and sees continuously.
    case alwaysListening
}

/// The providers FlyHigh can talk to. The raw values are the names stored in `ModelChoice`.
public enum ProviderID: String, Sendable, Codable, CaseIterable {
    /// OpenAI's Responses API.
    case openAI = "openai"
    /// Anthropic's Messages API.
    case anthropic
    /// Google's Gemini API.
    case google
    /// Any server that speaks OpenAI's Chat Completions API, such as a local model server.
    case local
    /// Claude through the Claude Code program the user installed and signed in to. No key: the
    /// user's Claude plan pays. The slower route, see `ClaudeCode`.
    case claudeCode = "claude-code"
}

/// Which model runs. A setting, never a code change.
public struct ModelChoice: Sendable, Hashable, Codable {
    /// The provider's name, such as `openai`, `anthropic`, `google`, `local` or `claude-code`.
    public var provider: String
    /// The provider's own identifier for the model.
    public var model: String
    public var engine: EngineKind

    public init(provider: String, model: String, engine: EngineKind) {
        self.provider = provider
        self.model = model
        self.engine = engine
    }

    public init(_ provider: ProviderID, model: String, engine: EngineKind = .turnBased) {
        self.init(provider: provider.rawValue, model: model, engine: engine)
    }

    /// `nil` when the stored name is not a provider this build knows.
    public var providerID: ProviderID? { ProviderID(rawValue: provider) }

    /// Whether this choice runs through a second program and is therefore the slower way to
    /// the same model. True only for Claude through Claude Code. `RouteSpeed` holds what was
    /// measured on this Mac.
    public var isSlowerRoute: Bool { providerID == .claudeCode }

    public static let terra = ModelChoice(.openAI, model: "gpt-6.1-terra")
    public static let haiku = ModelChoice(.anthropic, model: "claude-haiku-5-5")
    public static let hydrogen = ModelChoice(.google, model: "gemini-4-hydrogen")
    /// Claude Haiku 5.5 on the user's Claude plan, through their own Claude Code.
    public static let haikuThroughClaudeCode = ModelChoice(.claudeCode, model: "claude-haiku-5-5")

    /// The turn-based choices offered first. A local model has no fixed name, so none is listed.
    public static let suggested: [ModelChoice] = [.terra, .haiku, .hydrogen]

    /// The choices paid by a subscription the user already has instead of a key.
    public static let onAPlan: [ModelChoice] = [.haikuThroughClaudeCode]
}

/// One picture of the screen, already encoded for sending.
public struct EncodedFrame: Sendable, Equatable {
    /// The encoded picture, for example JPEG bytes.
    public var data: Data
    /// The picture's media type, such as `image/jpeg` or `image/png`.
    public var mediaType: String
    /// The size the model's coordinates refer to.
    public var pixelWidth: Int
    public var pixelHeight: Int
    /// When the frame was captured, in seconds on the monotonic clock the model is given.
    public var capturedAt: Double

    public init(data: Data, mediaType: String, pixelWidth: Int, pixelHeight: Int, capturedAt: Double) {
        self.data = data
        self.mediaType = mediaType
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.capturedAt = capturedAt
    }
}

/// A command that ran since the last frame, with what came of it.
public struct ConfirmedCommand: Sendable, Equatable {
    /// The command line as the model wrote it.
    public var line: String
    /// What happened, in a few words: `ok`, or why it failed or was skipped.
    public var result: String

    public init(line: String, result: String) {
        self.line = line
        self.result = result
    }
}

/// The times the model is told, so it can write `wait TIMESTAMP` and judge how old a frame is.
public struct TurnClock: Sendable, Equatable {
    /// The wall clock, for the date and time lines.
    public var now: Date
    public var timeZone: TimeZone
    /// Now on the monotonic clock, in seconds.
    public var monotonicSeconds: Double
    /// How long the last request and reply took, when one has been measured.
    public var roundTripMilliseconds: Double?

    public init(
        now: Date, timeZone: TimeZone = .current, monotonicSeconds: Double, roundTripMilliseconds: Double? = nil
    ) {
        self.now = now
        self.timeZone = timeZone
        self.monotonicSeconds = monotonicSeconds
        self.roundTripMilliseconds = roundTripMilliseconds
    }
}

/// Everything the model is sent for one turn.
public struct TurnInput: Sendable, Equatable {
    /// What the user asked for. Empty on a turn that only brings a new frame.
    public var instruction: String
    public var frame: EncodedFrame?
    /// The live map of the front app, one element per line, as `Hands` writes them.
    public var liveMap: [String]
    /// The commands that ran since the last frame.
    public var confirmed: [ConfirmedCommand]
    /// Keys and mouse buttons held right now, by their grammar names.
    public var heldKeys: [String]
    public var clock: TurnClock?

    public init(
        instruction: String,
        frame: EncodedFrame? = nil,
        liveMap: [String] = [],
        confirmed: [ConfirmedCommand] = [],
        heldKeys: [String] = [],
        clock: TurnClock? = nil
    ) {
        self.instruction = instruction
        self.frame = frame
        self.liveMap = liveMap
        self.confirmed = confirmed
        self.heldKeys = heldKeys
        self.clock = clock
    }
}

/// What one reply used, and what that is estimated to cost.
public struct Usage: Sendable, Equatable {
    /// Input tokens billed at the full input rate.
    public var inputTokens = 0
    /// Input tokens read from the provider's prompt cache.
    public var cachedInputTokens = 0
    /// Input tokens written to the provider's prompt cache.
    public var cacheWriteTokens = 0
    /// Output tokens, including any the model spent thinking.
    public var outputTokens = 0
    /// From sending the request to the first text of the reply. `nil` when no text came.
    public var firstTokenMilliseconds: Double?
    /// The service tier the provider says it used, when it says.
    public var serviceTier: String?
    /// The estimated price in US dollars. `nil` when the model's prices are not known.
    public var estimatedCostUSD: Double?

    public init() {}
}

/// Why a reply ended.
public enum ReplyEnd: Sendable, Equatable {
    /// The model finished.
    case completed
    /// The reply hit the output limit. Its unfinished last line was dropped.
    case truncated
    /// The provider or the model refused. The text says why, when a reason was given.
    case blocked(String)
    /// `TurnEngine.cancel()` was called, or a newer turn replaced this one.
    case cancelled
}

/// What a model sends back while it replies.
public enum ModelEvent: Sendable, Equatable {
    /// One complete command line, ready to execute. Emitted the moment its line break arrives.
    case commandLine(String)
    /// What the reply used. Sent once, just before `replyEnded`.
    case usage(Usage)
    /// The last event of every reply that did not fail.
    case replyEnded(ReplyEnd)
}

/// Why a reply failed. Messages are scrubbed: they never hold a key.
public enum ModelError: Error, Equatable, Sendable {
    /// `ModelChoice.provider` names no provider this build knows.
    case unknownProvider(String)
    /// The engine kind is not one this engine runs.
    case unsupportedEngine(EngineKind)
    /// The provider needs a key and the key store has none.
    case missingKey(provider: String)
    /// A setting cannot be used, such as a server address that is not a URL.
    case badSetting(String)
    /// The choice runs through Claude Code and Claude Code cannot be used. The status says why
    /// and is never `.ready`.
    case claudeCodeNotReady(ClaudeCodeStatus)
    /// The provider answered with an HTTP error.
    case rejected(status: Int, message: String)
    /// The provider reported an error inside the stream.
    case failed(String)
    /// The stream stopped before the provider said the reply was complete.
    case interrupted
    /// The provider could not be reached: no network, the connection refused, a name that does
    /// not resolve, no answer in time. The text is the system's, scrubbed.
    case unreachable(String)
    /// OpenAI runs on a ChatGPT plan and nobody is signed in, or the sign-in stopped working.
    /// The person has to sign in again (`ChatGPTPlan.startSignIn`).
    case planSignInNeeded
    /// The ChatGPT plan, or FlyHigh's share of it, is used up for now. Send the person to
    /// `ChatGPTPlan.usageSettingsURL`; no reset time is known.
    case planUsageLimitReached
    /// This account may not use its ChatGPT plan in FlyHigh. The text is OpenAI's reason.
    case planUnavailable(String)
}

extension ModelError {
    /// What a refusal of a request on a ChatGPT plan means, by the code OpenAI sends with it
    /// (https://developers.openai.com/siwc, "Errors and recovery", "Structured Responses errors").
    /// `nil` for a code with no meaning of its own here.
    static func onPlan(code: String?, message: String) -> ModelError? {
        switch code {
        case "subscription_sharing_usage_limit_exceeded": .planUsageLimitReached
        case "subscription_sharing_user_not_eligible": .planUnavailable(message)
        case "subscription_sharing_invalid_user": .planSignInNeeded
        default: nil
        }
    }

    /// The error a request failed with, as `unreachable` when the provider could not be reached
    /// at all or the connection broke off on the network; `nil` for any other error.
    static func reaching(_ error: any Error, key: String?) -> ModelError? {
        let error = error as NSError
        guard error.domain == NSURLErrorDomain else { return nil }
        return .unreachable(Wire.scrub(error.localizedDescription, key: key))
    }
}

/// A model that turns a request into a stream of commands. The stream ends when the reply ends.
/// Dropping the stream cancels the reply.
public protocol ModelEngine: Sendable {
    func respond(to turn: TurnInput) -> AsyncThrowingStream<ModelEvent, any Error>
}
