import Foundation

/// OpenAI's Responses API, streamed as server-sent events.
///
/// Sources, read 17 December 2026:
/// - Events: https://developers.openai.com/api/reference/resources/responses/streaming-events
/// - Fast mode (`service_tier`): https://developers.openai.com/api/docs/guides/fast-mode
/// - Continuing with `previous_response_id`: https://developers.openai.com/api/docs/guides/conversation-state
/// - Caching: https://developers.openai.com/api/docs/guides/prompt-caching says to put reusable
///   instructions in a `developer` message at the start of `input`: top-level `instructions` are
///   not cached on newer models and do not carry over with `previous_response_id`.
/// - Images: https://developers.openai.com/api/docs/guides/images-vision: `detail: "original"`
///   keeps the picture's own size, which coordinates need.
/// - On a ChatGPT plan: https://developers.openai.com/siwc, "Preview limitations": "Set
///   `store: false` and `stream: true`. Send `input` as an array containing the context needed
///   for each request", and omit `max_output_tokens` and `previous_response_id` among others.
///   Developer messages are allowed. `service_tier` is not on that list, but a plan refuses it:
///   `"fast"` was answered with HTTP 400 `{"detail":"Unsupported service_tier: fast"}` on
///   17 December 2026, so no tier is sent on a plan.
///
/// The model is asked for plain text lines, not the built-in computer tool: that tool answers
/// with a whole call and wants one screenshot back per call (docs/research/skydive-study.md, 5.3).
struct OpenAIResponses: Provider {
    let id = ProviderID.openAI
    let needsKey = true
    private static let base = URL(string: "https://api.openai.com/v1")!

    func request(_ request: ProviderRequest) throws(ModelError) -> URLRequest {
        var input: [[String: Any]] = []
        if request.chainID == nil {
            input.append(["role": "developer", "content": [["type": "input_text", "text": SystemPrompt.text]]])
        }
        for message in request.messages {
            switch message.role {
            case .user:
                let content: [[String: Any]] = message.parts.map { part in
                    switch part {
                    case .text(let text): ["type": "input_text", "text": text]
                    case .image(let image): ["type": "input_image", "image_url": Wire.dataURL(image), "detail": "original"]
                    }
                }
                input.append(["role": "user", "content": content])
            case .assistant:
                input.append(["role": "assistant", "content": message.text])
            }
        }

        var body: [String: Any] = [
            "model": request.model,
            "stream": true,
            "store": request.settings.continuesFromStoredResponse,
            "max_output_tokens": request.settings.maxOutputTokens,
            "reasoning": ["effort": request.settings.reasoning == .off ? "none" : request.settings.reasoning.rawValue],
            "input": input,
        ]
        if request.onChatGPTPlan {
            body["store"] = false
            body["max_output_tokens"] = nil
        } else {
            if let chainID = request.chainID { body["previous_response_id"] = chainID }
            switch request.settings.openAIServiceTier {
            case .automatic: break
            case .fast: body["service_tier"] = "fast"
            case .standard: body["service_tier"] = "default"
            }
        }
        return Wire.post(Self.base.appending(path: "responses"), headers: Self.headers(request.key), body: body)
    }

    func decoder() -> any StreamDecoder { Decoder() }

    func keyCheck(key: String?, settings: ModelSettings) throws(ModelError) -> URLRequest {
        Wire.get(Self.base.appending(path: "models"), headers: Self.headers(key))
    }

    private static func headers(_ key: String?) -> [String: String] {
        ["Authorization": "Bearer \(key ?? "")"]
    }

    struct Decoder: StreamDecoder {
        private(set) var usage = Usage()
        private(set) var responseID: String?
        private var lastSequence = -1
        private var refusal: String?
        private let json = JSONDecoder()

        mutating func decode(_ payload: String) -> [StreamSignal] {
            guard let event = try? json.decode(Event.self, from: Data(payload.utf8)) else { return [] }
            // Every event carries a rising sequence number. One seen before is a repeat.
            if let sequence = event.sequence {
                guard sequence > lastSequence else { return [] }
                lastSequence = sequence
            }
            switch event.type {
            case "response.output_text.delta":
                return event.delta.map { [.text($0)] } ?? []
            case "response.refusal.done":
                refusal = event.refusal
                return []
            case "response.completed":
                read(event.response)
                responseID = event.response?.id
                return [.ended(refusal.map { .blocked($0) } ?? .completed)]
            case "response.incomplete":
                read(event.response)
                let reason = event.response?.incompleteReason
                return [.ended(reason == "max_output_tokens" ? .truncated : .blocked(reason ?? "incomplete"))]
            case "response.failed":
                return [.failed(event.response?.errorMessage ?? "The response failed.", code: event.response?.errorCode)]
            case "error":
                return [.failed(event.message ?? "The provider reported an error.")]
            default:
                return []
            }
        }

        /// `input_tokens` counts cached and cache-written tokens too; each input token is billed
        /// at exactly one of the three rates.
        private mutating func read(_ response: Event.Response?) {
            guard let response else { return }
            usage.serviceTier = response.serviceTier
            usage.cachedInputTokens = response.cachedTokens
            usage.cacheWriteTokens = response.cacheWriteTokens
            usage.inputTokens = max(0, response.inputTokens - response.cachedTokens - response.cacheWriteTokens)
            usage.outputTokens = response.outputTokens
        }
    }

    private struct Event: Decodable {
        struct Response {
            var id: String?
            var serviceTier: String?
            var inputTokens = 0
            var cachedTokens = 0
            var cacheWriteTokens = 0
            var outputTokens = 0
            var errorMessage: String?
            var errorCode: String?
            var incompleteReason: String?
        }

        let type: String
        let sequence: Int?
        let delta: String?
        let refusal: String?
        let message: String?
        let response: Response?

        private enum Keys: String, CodingKey {
            case type, delta, refusal, message, response, id, usage, error, reason, code
            case sequenceNumber = "sequence_number"
            case serviceTier = "service_tier"
            case inputTokens = "input_tokens"
            case outputTokens = "output_tokens"
            case inputDetails = "input_tokens_details"
            case cachedTokens = "cached_tokens"
            case cacheWriteTokens = "cache_write_tokens"
            case incompleteDetails = "incomplete_details"
        }

        init(from decoder: any Swift.Decoder) throws {
            let values = try decoder.container(keyedBy: Keys.self)
            type = try values.decode(String.self, forKey: .type)
            sequence = values.lenient(Int.self, .sequenceNumber)
            delta = values.lenient(String.self, .delta)
            refusal = values.lenient(String.self, .refusal)
            message = values.lenient(String.self, .message)
            guard let body = try? values.nestedContainer(keyedBy: Keys.self, forKey: .response) else {
                response = nil
                return
            }
            var response = Response()
            response.id = body.lenient(String.self, .id)
            response.serviceTier = body.lenient(String.self, .serviceTier)
            if let usage = try? body.nestedContainer(keyedBy: Keys.self, forKey: .usage) {
                response.inputTokens = usage.lenient(Int.self, .inputTokens) ?? 0
                response.outputTokens = usage.lenient(Int.self, .outputTokens) ?? 0
                if let details = try? usage.nestedContainer(keyedBy: Keys.self, forKey: .inputDetails) {
                    response.cachedTokens = details.lenient(Int.self, .cachedTokens) ?? 0
                    response.cacheWriteTokens = details.lenient(Int.self, .cacheWriteTokens) ?? 0
                }
            }
            if let error = try? body.nestedContainer(keyedBy: Keys.self, forKey: .error) {
                response.errorMessage = error.lenient(String.self, .message)
                response.errorCode = error.lenient(String.self, .code)
            }
            if let details = try? body.nestedContainer(keyedBy: Keys.self, forKey: .incompleteDetails) {
                response.incompleteReason = details.lenient(String.self, .reason)
            }
            self.response = response
        }
    }
}

extension Message {
    /// The message's text parts, joined. An assistant message is only ever text.
    var text: String {
        parts.compactMap { if case .text(let text) = $0 { text } else { nil } }.joined(separator: "\n")
    }
}
