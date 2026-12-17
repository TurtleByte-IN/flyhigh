import Foundation

/// What one line of a provider's stream means, in no provider's words.
enum StreamSignal: Sendable, Equatable {
    /// More text of the reply.
    case text(String)
    /// The provider said the reply is over.
    case ended(ReplyEnd)
    /// The provider reported an error inside the stream, with its machine-readable code if any.
    case failed(String, code: String? = nil)
}

/// Reads one reply's stream. A new one is made for every request, so it may keep state.
protocol StreamDecoder {
    /// The token counts read so far. Complete once the stream has ended.
    var usage: Usage { get }
    /// The provider's id for the response, where a later request can continue from it.
    var responseID: String? { get }
    /// Reads the payload of one `data:` line of the stream.
    mutating func decode(_ payload: String) -> [StreamSignal]
}

/// Everything a provider needs to write one request.
struct ProviderRequest: Sendable {
    var model: String
    /// The key, or on a ChatGPT plan the access token.
    var key: String?
    var settings: ModelSettings
    var messages: [Message]
    /// OpenAI only: the stored response this request continues from.
    var chainID: String?
    /// OpenAI only: the request runs on the person's ChatGPT plan.
    var onChatGPTPlan = false
    /// The newest turn alone, for a route whose far side already holds the rest.
    var newest = Message(role: .user, parts: [])
    /// Which task of the engine this is, and which turn of that task, counted from zero.
    var task = 0
    var turn = 0
}

/// One model provider: how to ask it, and how to read its answer. This is the boundary of the
/// module: a new provider is one more type that conforms, and nothing else changes.
protocol Provider: Sendable {
    var id: ProviderID { get }
    /// Whether a request cannot be made without a key.
    var needsKey: Bool { get }
    func request(_ request: ProviderRequest) throws(ModelError) -> URLRequest
    func decoder() -> any StreamDecoder
    /// A cheap request that succeeds only with a working key: listing the models.
    func keyCheck(key: String?, settings: ModelSettings) throws(ModelError) -> URLRequest
}

enum Providers {
    static func provider(named name: String) throws(ModelError) -> any Provider {
        switch ProviderID(rawValue: name) {
        case .openAI: OpenAIResponses()
        case .anthropic: AnthropicMessages()
        case .google: GeminiGenerate()
        case .local: OpenAICompatible()
        // Claude Code is a program, not an address: it has no request to write and no key.
        case .claudeCode: throw .badSetting("claude-code is reached through the user's Claude Code, not with a key")
        case nil: throw .unknownProvider(name)
        }
    }
}

/// Helpers the providers share.
enum Wire {
    static func post(_ url: URL, headers: [String: String], body: [String: Any]) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        headers.forEach { request.setValue($1, forHTTPHeaderField: $0) }
        // Sorted keys make the same conversation the same bytes, which tests rely on.
        request.httpBody = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys, .withoutEscapingSlashes])
        return request
    }

    static func get(_ url: URL, headers: [String: String]) -> URLRequest {
        var request = URLRequest(url: url)
        headers.forEach { request.setValue($1, forHTTPHeaderField: $0) }
        return request
    }

    static func dataURL(_ image: EncodedImage) -> String {
        "data:\(image.mediaType);base64,\(image.base64)"
    }

    /// The message of an error body. OpenAI, Anthropic, Google and OpenAI-compatible servers
    /// all answer `{"error": {"message": "..."}}`, each with other fields around it.
    static func errorMessage(in body: String) -> String? {
        struct Body: Decodable {
            struct Failure: Decodable { let message: String? }
            let error: Failure?
        }
        return (try? JSONDecoder().decode(Body.self, from: Data(body.utf8)))?.error?.message
    }

    /// Removes a key from text a provider sent back. Providers echo the key they were given,
    /// whole or with its middle starred out, in their "incorrect key" messages.
    static func scrub(_ text: String, key: String?) -> String {
        var text = text
        if let key, key.count >= 8 {
            text = text.replacingOccurrences(of: key, with: "[key]")
            // A partly hidden echo keeps the key's first characters: drop the whole word.
            let start = NSRegularExpression.escapedPattern(for: String(key.prefix(6)))
            text = text.replacingOccurrences(of: start + #"[^\s"',]*"#, with: "[key]", options: .regularExpression)
        }
        // Key shapes worth removing even when they are not the key in use. The last is a signed
        // token (a JWT), the shape of an ID token and of some access tokens.
        for pattern in [
            #"sk-[A-Za-z0-9_\-*.]{8,}"#, #"AIza[A-Za-z0-9_\-*.]{8,}"#,
            #"eyJ[A-Za-z0-9_\-]{8,}\.[A-Za-z0-9_\-]+\.[A-Za-z0-9_\-]*"#,
        ] {
            text = text.replacingOccurrences(of: pattern, with: "[key]", options: .regularExpression)
        }
        return text
    }
}

/// Decodes one field, treating a missing field or one of another type as absent. Stream events
/// are read by their `type`; a field this code does not need must never make an event unreadable.
extension KeyedDecodingContainer {
    func lenient<T: Decodable>(_ type: T.Type, _ key: Key) -> T? {
        try? decodeIfPresent(type, forKey: key)
    }
}
