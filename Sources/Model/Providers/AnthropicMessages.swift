import Foundation

/// Anthropic's Messages API, streamed as server-sent events.
///
/// Sources, read 17 December 2026:
/// - Events: https://platform.claude.com/docs/en/build-with-claude/streaming
/// - Caching: https://platform.claude.com/docs/en/build-with-claude/prompt-caching. One top-level
///   `cache_control` caches up to the last block and moves forward as the conversation grows.
///   `input_tokens` leaves out the cached and cache-written tokens.
/// - Thinking: https://platform.claude.com/docs/en/build-with-claude/thinking. It is on when the
///   field is left out. Claude Sonnet 5.5 rejects `disabled`; its lowest setting is `between_tools`.
/// - Effort: https://platform.claude.com/docs/en/build-with-claude/effort (`output_config.effort`).
///
/// The model is asked for plain text lines, as every provider is; the computer-use tool is a
/// request-and-screenshot loop (docs/research/skydive-study.md, 3.5).
struct AnthropicMessages: Provider {
    let id = ProviderID.anthropic
    let needsKey = true
    private static let base = URL(string: "https://api.anthropic.com/v1")!
    /// The version the current documentation's examples send.
    private static let version = "2026-10-21"

    func request(_ request: ProviderRequest) throws(ModelError) -> URLRequest {
        let messages: [[String: Any]] = request.messages.map { message in
            let content: [[String: Any]] = message.parts.map { part in
                switch part {
                case .text(let text):
                    ["type": "text", "text": text]
                case .image(let image):
                    ["type": "image", "source": ["type": "base64", "media_type": image.mediaType, "data": image.base64]]
                }
            }
            return ["role": message.role == .user ? "user" : "assistant", "content": content]
        }
        var body: [String: Any] = [
            "model": request.model,
            "max_tokens": request.settings.maxOutputTokens,
            "stream": true,
            "cache_control": ["type": "ephemeral"],
            "system": SystemPrompt.text,
            "messages": messages,
        ]
        switch request.settings.reasoning {
        case .off:
            body["thinking"] = ["type": request.model.contains("sonnet-5-5") ? "between_tools" : "disabled"]
        case .low, .medium, .high:
            body["output_config"] = ["effort": request.settings.reasoning.rawValue]
        }
        return Wire.post(Self.base.appending(path: "messages"), headers: Self.headers(request.key), body: body)
    }

    func decoder() -> any StreamDecoder { Decoder() }

    func keyCheck(key: String?, settings: ModelSettings) throws(ModelError) -> URLRequest {
        Wire.get(Self.base.appending(path: "models"), headers: Self.headers(key))
    }

    private static func headers(_ key: String?) -> [String: String] {
        ["x-api-key": key ?? "", "anthropic-version": version]
    }

    struct Decoder: StreamDecoder {
        private(set) var usage = Usage()
        let responseID: String? = nil
        private var stopReason: String?
        private let json = JSONDecoder()

        mutating func decode(_ payload: String) -> [StreamSignal] {
            guard let event = try? json.decode(Event.self, from: Data(payload.utf8)) else { return [] }
            read(event.message?.usage)
            read(event.usage)
            switch event.type {
            case "content_block_delta":
                // Thinking and tool deltas have other types and carry no reply text.
                guard event.delta?.type == "text_delta", let text = event.delta?.text else { return [] }
                return [.text(text)]
            case "message_delta":
                stopReason = event.delta?.stopReason ?? stopReason
                return []
            case "message_stop":
                switch stopReason {
                case "max_tokens": return [.ended(.truncated)]
                case "refusal": return [.ended(.blocked("refusal"))]
                default: return [.ended(.completed)]
                }
            case "error":
                return [.failed(event.error?.message ?? "The provider reported an error.")]
            default:
                return []
            }
        }

        /// `message_start` carries the input counts; `message_delta` the output count so far.
        private mutating func read(_ counts: Event.Counts?) {
            guard let counts else { return }
            if let value = counts.inputTokens { usage.inputTokens = value }
            if let value = counts.cacheReadInputTokens { usage.cachedInputTokens = value }
            if let value = counts.cacheCreationInputTokens { usage.cacheWriteTokens = value }
            if let value = counts.outputTokens { usage.outputTokens = value }
        }
    }

    private struct Event: Decodable {
        struct Counts: Decodable {
            let inputTokens: Int?
            let outputTokens: Int?
            let cacheReadInputTokens: Int?
            let cacheCreationInputTokens: Int?

            enum CodingKeys: String, CodingKey {
                case inputTokens = "input_tokens"
                case outputTokens = "output_tokens"
                case cacheReadInputTokens = "cache_read_input_tokens"
                case cacheCreationInputTokens = "cache_creation_input_tokens"
            }
        }
        struct Start: Decodable { let usage: Counts? }
        struct Delta: Decodable {
            let type: String?
            let text: String?
            let stopReason: String?

            enum CodingKeys: String, CodingKey {
                case type, text
                case stopReason = "stop_reason"
            }
        }
        struct Failure: Decodable { let message: String? }

        let type: String
        let message: Start?
        let delta: Delta?
        let usage: Counts?
        let error: Failure?
    }
}
