import Foundation

/// Google's Gemini API, `streamGenerateContent` as server-sent events.
///
/// Sources, read 17 December 2026:
/// - https://aistudio.google.com/api-reference/generate-content/stream-generate-content: with
///   `alt=sse` each chunk is a whole `GenerateContentResponse` in one `data:` event.
/// - The key goes in the `x-goog-api-key` header (https://aistudio.google.com/docs/api-key), so
///   it never appears in a URL.
/// - Caching is implicit on Gemini 4 models: nothing to send (https://aistudio.google.com/docs/caching).
struct GeminiGenerate: Provider {
    let id = ProviderID.google
    let needsKey = true
    private static let base = URL(string: "https://generativelanguage.googleapis.com/v1beta")!

    func request(_ request: ProviderRequest) throws(ModelError) -> URLRequest {
        // The model's name becomes part of the address.
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._"))
        guard !request.model.isEmpty, request.model.unicodeScalars.allSatisfy(allowed.contains) else {
            throw .badSetting("The model name \"\(request.model)\" cannot be used with Gemini.")
        }
        let contents: [[String: Any]] = request.messages.map { message in
            let parts: [[String: Any]] = message.parts.map { part in
                switch part {
                case .text(let text): ["text": text]
                case .image(let image): ["inline_data": ["mime_type": image.mediaType, "data": image.base64]]
                }
            }
            return ["role": message.role == .user ? "user" : "model", "parts": parts]
        }
        var generation: [String: Any] = ["maxOutputTokens": request.settings.maxOutputTokens]
        if let level = Self.thinkingLevel(request.settings.reasoning, model: request.model) {
            generation["thinkingConfig"] = ["thinkingLevel": level]
        }
        let body: [String: Any] = [
            "systemInstruction": ["parts": [["text": SystemPrompt.text]]],
            "contents": contents,
            "generationConfig": generation,
        ]
        let url = Self.base
            .appending(path: "models/\(request.model):streamGenerateContent")
            .appending(queryItems: [URLQueryItem(name: "alt", value: "sse")])
        return Wire.post(url, headers: Self.headers(request.key), body: body)
    }

    func decoder() -> any StreamDecoder { Decoder() }

    func keyCheck(key: String?, settings: ModelSettings) throws(ModelError) -> URLRequest {
        Wire.get(Self.base.appending(path: "models"), headers: Self.headers(key))
    }

    private static func headers(_ key: String?) -> [String: String] {
        ["x-goog-api-key": key ?? ""]
    }

    /// Which thinking levels a family of models takes, where it differs from `low`, `medium`,
    /// `high`. From the table under "Controlling thinking" at
    /// https://ai.google.dev/gemini-api/docs/thinking, read 17 December 2026. A level a model
    /// does not take is refused with HTTP 400, so nothing is sent that the table does not allow.
    private struct ThinkingLevels {
        /// What "off" is sent as. `nil` sends no level: the model does not think unless asked.
        var lowest: String? = "LOW"
        var takesMedium = true
    }

    /// The first entry whose prefix the model's name starts with decides. Gemini 4 and every
    /// name not listed take `low`, `medium` and `high` and refuse `minimal`.
    private static let thinkingLevels: [(prefix: String, levels: ThinkingLevels)] = [
        ("gemini-3.6-flash", ThinkingLevels(lowest: "MINIMAL")),
        ("gemini-3.5-flash-lite", ThinkingLevels(lowest: "MINIMAL")),
        ("gemini-3.1-flash-lite", ThinkingLevels(lowest: "MINIMAL")),
        ("gemini-3-flash", ThinkingLevels(lowest: "MINIMAL")),
        ("gemini-robotics-er-2", ThinkingLevels(lowest: "MINIMAL")),
        ("gemini-3-pro", ThinkingLevels(takesMedium: false)),
        ("gemini-2.5-flash-lite", ThinkingLevels(lowest: nil)),
    ]

    /// The `thinkingLevel` to send, or `nil` to send none. "Off" is the least the model can
    /// think: Gemini 4 cannot think less than `low`.
    static func thinkingLevel(_ reasoning: ModelSettings.Reasoning, model: String) -> String? {
        let levels = thinkingLevels.first { model.hasPrefix($0.prefix) }?.levels ?? ThinkingLevels()
        return switch reasoning {
        case .off: levels.lowest
        case .low: "LOW"
        case .medium: levels.takesMedium ? "MEDIUM" : "HIGH"
        case .high: "HIGH"
        }
    }

    struct Decoder: StreamDecoder {
        private(set) var usage = Usage()
        let responseID: String? = nil
        private let json = JSONDecoder()

        mutating func decode(_ payload: String) -> [StreamSignal] {
            guard let chunk = try? json.decode(Chunk.self, from: Data(payload.utf8)) else { return [] }
            if let message = chunk.error?.message { return [.failed(message)] }
            if let counts = chunk.usageMetadata {
                // The prompt count includes the cached part; thinking is billed as output.
                let cached = counts.cachedContentTokenCount ?? 0
                usage.cachedInputTokens = cached
                usage.inputTokens = max(0, (counts.promptTokenCount ?? 0) - cached)
                usage.outputTokens = (counts.candidatesTokenCount ?? 0) + (counts.thoughtsTokenCount ?? 0)
            }
            if let reason = chunk.promptFeedback?.blockReason { return [.ended(.blocked(reason))] }
            guard let candidate = chunk.candidates?.first else { return [] }
            var signals: [StreamSignal] = (candidate.content?.parts ?? []).compactMap { part in
                guard part.thought != true, let text = part.text, !text.isEmpty else { return nil }
                return .text(text)
            }
            switch candidate.finishReason {
            case nil: break
            case "STOP": signals.append(.ended(.completed))
            case "MAX_TOKENS": signals.append(.ended(.truncated))
            case let reason?: signals.append(.ended(.blocked(reason)))
            }
            return signals
        }
    }

    private struct Chunk: Decodable {
        struct Part: Decodable {
            let text: String?
            let thought: Bool?
        }
        struct Content: Decodable { let parts: [Part]? }
        struct Candidate: Decodable {
            let content: Content?
            let finishReason: String?
        }
        struct Feedback: Decodable { let blockReason: String? }
        struct Counts: Decodable {
            let promptTokenCount: Int?
            let cachedContentTokenCount: Int?
            let candidatesTokenCount: Int?
            let thoughtsTokenCount: Int?
        }
        struct Failure: Decodable { let message: String? }

        let candidates: [Candidate]?
        let promptFeedback: Feedback?
        let usageMetadata: Counts?
        let error: Failure?
    }
}
