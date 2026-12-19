/// The always-listening engine's settings. Stored inside `ModelSettings`, as its `live` field.
public struct LiveSettings: Sendable, Equatable, Codable {
    /// Who decides that the user has finished speaking.
    public enum SpeechDetection: String, Sendable, Codable, CaseIterable {
        /// The service listens for the pause itself and replies when it hears one.
        case service
        /// The Mac decides: `LiveInput.speechStarted` and `.speechEnded` come from Hearing's own
        /// detection or from the talk key, and the service is told when to reply.
        case onDevice
    }

    /// When audio and frames are sent. The services bill what they are sent, so this is the
    /// setting that decides what an idle hour costs.
    public enum Streaming: String, Sendable, Codable, CaseIterable {
        /// Only around a request: from `LiveInput.speechStarted` (with the half second before
        /// it) or a typed turn, until `lingerSeconds` after the last speech or reply. The
        /// connection stays open in between, which costs nothing, so no request waits for it.
        case whileAsking
        /// Everything, all the time. Needed when nothing on the Mac says that speech started.
        case always
    }

    public var speechDetection = SpeechDetection.service
    public var streaming = Streaming.whileAsking
    /// With `whileAsking`: how long streaming goes on after the last speech, reply or result.
    public var lingerSeconds = 15.0
    /// The most frames sent a second. Gemini Live takes at most 1 and drops the rest.
    public var framesPerSecond = 1.0
    /// With `service` detection: the silence the service waits for before it replies.
    public var servicePauseMilliseconds = 500

    public init() {}

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = LiveSettings()
        speechDetection = try values.decodeIfPresent(SpeechDetection.self, forKey: .speechDetection)
            ?? defaults.speechDetection
        streaming = try values.decodeIfPresent(Streaming.self, forKey: .streaming) ?? defaults.streaming
        lingerSeconds = try values.decodeIfPresent(Double.self, forKey: .lingerSeconds) ?? defaults.lingerSeconds
        framesPerSecond = try values.decodeIfPresent(Double.self, forKey: .framesPerSecond) ?? defaults.framesPerSecond
        servicePauseMilliseconds = try values.decodeIfPresent(Int.self, forKey: .servicePauseMilliseconds)
            ?? defaults.servicePauseMilliseconds
    }
}

extension ModelChoice {
    /// OpenAI's Realtime model, asked for text. Offered first: it names a control the live map
    /// lists by its `#ID` every time, but often clicks beside one it can only see in the picture
    /// (FLY-46, "The aim bench" in AGENTS.md).
    public static let realtime = ModelChoice(.openAI, model: "gpt-realtime-2.1", engine: .alwaysListening)
    /// The smaller and cheaper Realtime model. Not offered: against the real service on
    /// 17 December 2026 it did not keep to the command grammar (`docs/research/live-services.md`).
    public static let realtimeMini = ModelChoice(.openAI, model: "gpt-realtime-2.1-mini", engine: .alwaysListening)
    /// Google's Gemini Live 1. It writes coordinates on a scale of 0 to 1000, which
    /// `coordinateScale` states. Offered as experimental (Tilak, 20 December 2026, FLY-47): some
    /// of its lines are not the grammar's and it misheard a one-word request
    /// (`docs/research/live-services.md`).
    public static let geminiLive = ModelChoice(.google, model: "gemini-live-1", engine: .alwaysListening)

    /// The always-listening choices offered first.
    public static let suggestedLive: [ModelChoice] = [.realtime]
    /// The always-listening choices offered after those, labelled Experimental.
    public static let experimentalLive: [ModelChoice] = [.geminiLive]

    /// Whether the model picker labels this choice Experimental.
    public var isExperimental: Bool { Self.experimentalLive.contains(self) }
}
