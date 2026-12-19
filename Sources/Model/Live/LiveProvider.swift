import Foundation

/// What the engine asks a live service to take, in no service's words.
enum LiveAction: Sendable, Equatable {
    /// Microphone audio: 16 kHz mono, as Hearing gives it.
    case audio([Int16])
    case frame(EncodedFrame)
    /// The clock, held keys and live map, replacing the state sent before. Asks for no reply.
    case state(String)
    /// Text the model must answer: a typed request, or what ran since its last reply. The
    /// frame is set only for a provider whose `turnsCarryFrames` is true.
    case turn(String, EncodedFrame?)
    /// On-device detection: the user started, or stopped, speaking.
    case speechStarted
    case speechEnded
    /// Stop the running reply. `byService` when the service already did, on hearing speech.
    case cancelReply(byService: Bool)
}

/// What a live service says, in no service's words.
enum LiveSignal: Sendable, Equatable {
    /// The session is set up and takes input.
    case ready
    /// The service's own detection heard speech start, or stop.
    case speechStarted
    case speechStopped
    /// What the service heard the user say, where it gives a transcript.
    case heard(String)
    case replyStarted
    /// More text of the reply, to be cut into command lines.
    case text(String)
    case replyEnded(ReplyEnd, Usage)
    /// The session cannot go on.
    case failed(String)
    /// The service will close this connection soon and wants a new one.
    case reconnect
    /// The session is over on the service's side; the next connection starts a new one.
    case sessionEnded
}

/// The words of one service, for the length of one engine. It is told when a connection opens,
/// so it can keep what must outlive a connection (a session id, the calls already seen).
protocol LiveCodec: Sendable {
    /// `true` while the service still holds the session of an earlier connection, so nothing
    /// has to be sent again after a reconnect.
    var continuesSession: Bool { get }
    /// The first messages of a connection. `summary` is what happened so far, for a service
    /// that starts every connection with an empty session.
    mutating func open(summary: String?) -> [String]
    mutating func encode(_ action: LiveAction) -> [String]
    mutating func decode(_ message: String) -> [LiveSignal]
}

/// One live service: where to connect and how to talk to it. A new service is one more type
/// that conforms, under `Sources/Model/Live`, and a line in `LiveProviders`.
protocol LiveProvider: Sendable {
    var id: ProviderID { get }
    /// Frames sent faster than this are wasted or refused.
    var maxFramesPerSecond: Double { get }
    /// Whether a typed turn holds its frame itself, instead of the frame being sent ahead.
    var turnsCarryFrames: Bool { get }
    /// A connection is replaced before it gets this old, between two requests.
    var connectionLimitSeconds: Double { get }
    func connection(model: String, key: String) throws(ModelError) -> URLRequest
    func codec(settings: ModelSettings) -> any LiveCodec
}

enum LiveProviders {
    /// The live services FlyHigh can drive. Why GPT-Live and Gemini Live Duplex are not here is
    /// in `docs/research/live-services.md`.
    static func provider(named name: String) throws(ModelError) -> any LiveProvider {
        switch ProviderID(rawValue: name) {
        case .openAI: OpenAIRealtime()
        case .google: GeminiLive()
        case .anthropic, .local, .claudeCode: throw .unsupportedEngine(.alwaysListening)
        case nil: throw .unknownProvider(name)
        }
    }
}

/// Helpers the live codecs share.
enum LiveWire {
    static func json(_ object: [String: Any]) -> String {
        // Sorted keys make the same input the same bytes, which tests rely on.
        let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
        return data.map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    static func object(_ message: String) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: Data(message.utf8))) as? [String: Any]
    }

    /// 16-bit samples as the services take them: little-endian bytes, base64.
    static func base64(_ samples: [Int16]) -> String {
        samples.map(\.littleEndian).withUnsafeBufferPointer { Data(buffer: $0) }.base64EncodedString()
    }

    static func int(_ value: Any?) -> Int {
        (value as? NSNumber)?.intValue ?? 0
    }
}

/// Turns Hearing's 16 kHz audio into the 24 kHz OpenAI's Realtime API asks for: three samples
/// out for every two in, by straight-line interpolation. Speech holds little above 4 kHz, so
/// the faint images this leaves above 8 kHz do not change what a model hears; a filter would
/// add delay for no gain.
struct Upsampler: Sendable {
    /// The samples not yet used up: the next output still needs the one after them.
    private var carry: [Int16] = []

    mutating func reset() {
        carry = []
    }

    mutating func convert(_ samples: [Int16]) -> [Int16] {
        let input = carry + samples
        var output: [Int16] = []
        output.reserveCapacity(samples.count * 3 / 2 + 3)
        var index = 0
        while index + 2 < input.count {
            let (a, b, c) = (Int(input[index]), Int(input[index + 1]), Int(input[index + 2]))
            output.append(Int16(a))
            output.append(Int16((a + 2 * b) / 3))
            output.append(Int16((2 * b + c) / 3))
            index += 2
        }
        carry = Array(input[index...])
        return output
    }
}

/// Token counts by what was sent, as the live services report and price them.
struct LiveCounts: Sendable, Equatable {
    var textIn = 0, audioIn = 0, imageIn = 0
    var cachedText = 0, cachedAudio = 0, cachedImage = 0
    var textOut = 0, audioOut = 0

    static func += (total: inout LiveCounts, more: LiveCounts) {
        total.textIn += more.textIn
        total.audioIn += more.audioIn
        total.imageIn += more.imageIn
        total.cachedText += more.cachedText
        total.cachedAudio += more.cachedAudio
        total.cachedImage += more.cachedImage
        total.textOut += more.textOut
        total.audioOut += more.audioOut
    }

    /// What was added since `before`, for a service that reports running totals.
    static func - (total: LiveCounts, before: LiveCounts) -> LiveCounts {
        LiveCounts(
            textIn: total.textIn - before.textIn, audioIn: total.audioIn - before.audioIn,
            imageIn: total.imageIn - before.imageIn, cachedText: total.cachedText - before.cachedText,
            cachedAudio: total.cachedAudio - before.cachedAudio, cachedImage: total.cachedImage - before.cachedImage,
            textOut: total.textOut - before.textOut, audioOut: total.audioOut - before.audioOut
        )
    }

    /// Whether every count is at least the one in `other`: a running total that went on from it.
    func includes(_ other: LiveCounts) -> Bool {
        textIn >= other.textIn && audioIn >= other.audioIn && imageIn >= other.imageIn
            && cachedText >= other.cachedText && cachedAudio >= other.cachedAudio && cachedImage >= other.cachedImage
            && textOut >= other.textOut && audioOut >= other.audioOut
    }

    /// The counts as a `Usage`. The input counts here exclude what came from the cache.
    func usage(provider: ProviderID, model: String) -> Usage {
        var usage = Usage()
        usage.inputTokens = textIn + audioIn + imageIn
        usage.cachedInputTokens = cachedText + cachedAudio + cachedImage
        usage.outputTokens = textOut + audioOut
        usage.estimatedCostUSD = LivePricing.cost(of: self, provider: provider, model: model)
        return usage
    }
}

/// What the live models cost, in US dollars per million tokens. Read on 17 December 2026;
/// the sums for an hour of listening are in `docs/research/live-services.md`.
/// - OpenAI: https://developers.openai.com/api/docs/pricing, "GPT-Realtime".
/// - Google: https://aistudio.google.com/docs/models/gemini-live-1, "Pricing", paid tier;
///   read again on 19 December 2026, unchanged. Output includes thinking tokens.
enum LivePricing {
    struct Price: Sendable {
        var textIn: Double, audioIn: Double, imageIn: Double
        var cachedText: Double, cachedAudio: Double, cachedImage: Double
        var textOut: Double, audioOut: Double
    }

    static let table: [ProviderID: [String: Price]] = [
        .openAI: [
            "gpt-realtime-2.1": Price(
                textIn: 4, audioIn: 32, imageIn: 5, cachedText: 0.40, cachedAudio: 0.40, cachedImage: 0.50,
                textOut: 24, audioOut: 64
            ),
            "gpt-realtime-2.1-mini": Price(
                textIn: 0.60, audioIn: 10, imageIn: 0.80, cachedText: 0.06, cachedAudio: 0.30, cachedImage: 0.08,
                textOut: 2.40, audioOut: 20
            ),
        ],
        .google: [
            "gemini-live-1": Price(
                textIn: 0.75, audioIn: 3, imageIn: 1, cachedText: 0.0375, cachedAudio: 0.15, cachedImage: 0.05,
                textOut: 4.50, audioOut: 12
            ),
        ],
    ]

    static func cost(of counts: LiveCounts, provider: ProviderID, model: String) -> Double? {
        guard let price = table[provider]?[model] else { return nil }
        let dollars = Double(counts.textIn) * price.textIn
            + Double(counts.audioIn) * price.audioIn
            + Double(counts.imageIn) * price.imageIn
            + Double(counts.cachedText) * price.cachedText
            + Double(counts.cachedAudio) * price.cachedAudio
            + Double(counts.cachedImage) * price.cachedImage
            + Double(counts.textOut) * price.textOut
            + Double(counts.audioOut) * price.audioOut
        return dollars / 1_000_000
    }
}
