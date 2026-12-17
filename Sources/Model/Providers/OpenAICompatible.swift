import Foundation

/// Any server that speaks OpenAI's Chat Completions API with streaming: Ollama, LM Studio,
/// llama.cpp's server and others, for models on the user's own machine. The address is the
/// `localBaseURL` setting. A key is sent only when one is saved.
///
/// The stream is `data:` lines of `chat.completion.chunk` objects ending with `data: [DONE]`.
/// `stream_options.include_usage` asks for one last chunk that carries the token counts
/// (https://developers.openai.com/api/reference/resources/chat/subresources/completions/methods/create).
/// Servers that do not know the option ignore it, and the counts stay zero.
struct OpenAICompatible: Provider {
    let id = ProviderID.local
    let needsKey = false

    func request(_ request: ProviderRequest) throws(ModelError) -> URLRequest {
        var messages: [[String: Any]] = [["role": "system", "content": SystemPrompt.text]]
        for message in request.messages {
            switch message.role {
            case .user:
                let content: [[String: Any]] = message.parts.map { part in
                    switch part {
                    case .text(let text): ["type": "text", "text": text]
                    case .image(let image): ["type": "image_url", "image_url": ["url": Wire.dataURL(image)]]
                    }
                }
                messages.append(["role": "user", "content": content])
            case .assistant:
                messages.append(["role": "assistant", "content": message.text])
            }
        }
        let body: [String: Any] = [
            "model": request.model,
            "stream": true,
            "stream_options": ["include_usage": true],
            "max_tokens": request.settings.maxOutputTokens,
            "messages": messages,
        ]
        return Wire.post(
            try Self.base(request.settings).appending(path: "chat/completions"),
            headers: Self.headers(request.key), body: body
        )
    }

    func decoder() -> any StreamDecoder { Decoder() }

    func keyCheck(key: String?, settings: ModelSettings) throws(ModelError) -> URLRequest {
        Wire.get(try Self.base(settings).appending(path: "models"), headers: Self.headers(key))
    }

    private static func base(_ settings: ModelSettings) throws(ModelError) -> URL {
        guard let url = URL(string: settings.localBaseURL), let scheme = url.scheme, url.host != nil,
              scheme == "http" || scheme == "https"
        else { throw .badSetting("The local server address \"\(settings.localBaseURL)\" is not an http address.") }
        return url
    }

    private static func headers(_ key: String?) -> [String: String] {
        guard let key, !key.isEmpty else { return [:] }
        return ["Authorization": "Bearer \(key)"]
    }

    struct Decoder: StreamDecoder {
        private(set) var usage = Usage()
        let responseID: String? = nil
        private let json = JSONDecoder()

        mutating func decode(_ payload: String) -> [StreamSignal] {
            guard let chunk = try? json.decode(Chunk.self, from: Data(payload.utf8)) else { return [] }
            if let message = chunk.error?.message { return [.failed(message)] }
            if let counts = chunk.usage {
                let cached = counts.details?.cachedTokens ?? 0
                usage.cachedInputTokens = cached
                usage.inputTokens = max(0, (counts.promptTokens ?? 0) - cached)
                usage.outputTokens = counts.completionTokens ?? 0
            }
            guard let choice = chunk.choices?.first else { return [] }
            var signals: [StreamSignal] = []
            if let text = choice.delta?.content, !text.isEmpty { signals.append(.text(text)) }
            switch choice.finishReason {
            case nil: break
            case "length": signals.append(.ended(.truncated))
            case "content_filter": signals.append(.ended(.blocked("content_filter")))
            default: signals.append(.ended(.completed))
            }
            return signals
        }
    }

    private struct Chunk: Decodable {
        struct Delta: Decodable { let content: String? }
        struct Choice: Decodable {
            let delta: Delta?
            let finishReason: String?

            enum CodingKeys: String, CodingKey {
                case delta
                case finishReason = "finish_reason"
            }
        }
        struct Counts: Decodable {
            struct Details: Decodable {
                let cachedTokens: Int?
                enum CodingKeys: String, CodingKey { case cachedTokens = "cached_tokens" }
            }
            let promptTokens: Int?
            let completionTokens: Int?
            let details: Details?

            enum CodingKeys: String, CodingKey {
                case promptTokens = "prompt_tokens"
                case completionTokens = "completion_tokens"
                case details = "prompt_tokens_details"
            }
        }
        struct Failure: Decodable { let message: String? }

        let choices: [Choice]?
        let usage: Counts?
        let error: Failure?
    }
}
