import Foundation

/// OpenAI's Realtime API over a WebSocket, asked for text instead of speech.
///
/// Sources, read 17 December 2026:
/// - https://developers.openai.com/api/docs/guides/voice-websockets?api=realtime: the address
///   `wss://api.openai.com/v1/realtime?model=…` and the `Authorization: Bearer` header.
/// - https://developers.openai.com/api/docs/guides/realtime-conversations: a session lasts at
///   most 60 minutes; `output_modalities` is `["text"]` or `["audio"]`; an image is an
///   `input_image` part of a user message; with `turn_detection: null` the client sends
///   `input_audio_buffer.commit` and `response.create` itself; `response.cancel` stops a reply.
/// - https://developers.openai.com/api/reference/resources/realtime/client-events: PCM input is
///   "Always `24000`" Hz; `max_output_tokens` is 1 to 4096; an item's id "may be provided by the
///   client"; the reasoning efforts.
/// - https://developers.openai.com/api/reference/resources/realtime/server-events: the events
///   read below and the shape of `response.done`.
/// - https://developers.openai.com/api/docs/guides/realtime-vad: `server_vad` and its fields.
///
/// Nothing is kept on OpenAI's side between connections: after a reconnect the session is
/// empty, and the engine sends the state, the frame and the request again.
struct OpenAIRealtime: LiveProvider {
    let id = ProviderID.openAI
    /// The pages state no rate for images. Each one is a conversation item the model reads
    /// again with every reply, so more than one a second buys nothing.
    let maxFramesPerSecond = 1.0
    let turnsCarryFrames = false
    /// Five minutes short of the 60-minute limit.
    let connectionLimitSeconds = 55.0 * 60

    func connection(model: String, key: String) throws(ModelError) -> URLRequest {
        var address = URLComponents(string: "wss://api.openai.com/v1/realtime")
        address?.queryItems = [URLQueryItem(name: "model", value: model)]
        guard !model.isEmpty, let url = address?.url else {
            throw .badSetting("The model name \"\(model)\" cannot be used with OpenAI's Realtime API.")
        }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        return request
    }

    func codec(settings: ModelSettings) -> any LiveCodec { Codec(settings: settings) }

    struct Codec: LiveCodec {
        let settings: ModelSettings
        let continuesSession = false
        private var ready = false
        private var replying = false
        private var upsampler = Upsampler()
        /// Ids are ours, so an item can be deleted without waiting to be told its id.
        private var items = 0
        private var frames: [String] = []
        private var state: String?

        init(settings: ModelSettings) {
            self.settings = settings
        }

        private var detectsOnDevice: Bool { settings.live.speechDetection == .onDevice }

        mutating func open(summary: String?) -> [String] {
            ready = false
            replying = false
            upsampler.reset()
            frames = []
            state = nil
            let detection: Any = detectsOnDevice ? NSNull() : [
                "type": "server_vad",
                "silence_duration_ms": settings.live.servicePauseMilliseconds,
                "create_response": true,
                "interrupt_response": true,
            ] as [String: Any]
            let effort = switch settings.reasoning {
            case .off: "minimal"
            case .low: "low"
            case .medium: "medium"
            case .high: "high"
            }
            let session: [String: Any] = [
                "type": "realtime",
                "instructions": SystemPrompt.text + "\n\n" + LivePrompt.text,
                "output_modalities": ["text"],
                "max_output_tokens": min(4096, max(1, settings.maxOutputTokens)),
                "reasoning": ["effort": effort],
                "tool_choice": "none",
                "audio": ["input": [
                    "format": ["type": "audio/pcm", "rate": 24000],
                    "turn_detection": detection,
                ] as [String: Any]],
            ]
            var messages = [LiveWire.json(["type": "session.update", "session": session])]
            if let summary { messages.append(text(summary)) }
            return messages
        }

        mutating func encode(_ action: LiveAction) -> [String] {
            switch action {
            case .audio(let samples):
                let converted = upsampler.convert(samples)
                guard !converted.isEmpty else { return [] }
                return [LiveWire.json(["type": "input_audio_buffer.append", "audio": LiveWire.base64(converted)])]
            case .frame(let frame):
                let id = nextID("frame")
                frames.append(id)
                let url = "data:\(frame.mediaType);base64,\(frame.data.base64EncodedString())"
                var messages = [item(id: id, part: ["type": "input_image", "image_url": url, "detail": "high"])]
                // Every reply reads the whole conversation again, so old frames are taken out.
                while frames.count > max(1, settings.framesKept) {
                    messages.append(delete(frames.removeFirst()))
                }
                return messages
            case .state(let text):
                let id = nextID("state")
                defer { state = id }
                return (state.map { [delete($0)] } ?? []) + [item(id: id, part: ["type": "input_text", "text": text])]
            case .turn(let text, _):
                return [self.text(text), LiveWire.json(["type": "response.create"])]
            case .speechStarted:
                return detectsOnDevice ? [LiveWire.json(["type": "input_audio_buffer.clear"])] : []
            case .speechEnded:
                guard detectsOnDevice else { return [] }
                return [
                    LiveWire.json(["type": "input_audio_buffer.commit"]),
                    LiveWire.json(["type": "response.create"]),
                ]
            case .cancelReply(let byService):
                // With `interrupt_response` the service cancels on speech by itself, and a
                // `response.cancel` with nothing to cancel is answered with an error.
                guard replying, !byService else { return [] }
                replying = false
                return [LiveWire.json(["type": "response.cancel"])]
            }
        }

        mutating func decode(_ message: String) -> [LiveSignal] {
            guard let event = LiveWire.object(message), let type = event["type"] as? String else { return [] }
            switch type {
            case "session.updated":
                guard !ready else { return [] }
                ready = true
                return [.ready]
            case "input_audio_buffer.speech_started":
                return [.speechStarted]
            case "input_audio_buffer.speech_stopped":
                return [.speechStopped]
            case "response.created":
                replying = true
                return [.replyStarted]
            case "response.output_text.delta":
                guard let delta = event["delta"] as? String, !delta.isEmpty else { return [] }
                return [.text(delta)]
            case "response.done":
                replying = false
                let response = event["response"] as? [String: Any] ?? [:]
                return [.replyEnded(Self.end(of: response), usage(of: response))]
            case "error":
                // "Most errors are recoverable and the session will stay open." One that comes
                // before the session is set up is not: nothing would ever be answered.
                let message = (event["error"] as? [String: Any])?["message"] as? String ?? "The service reported an error."
                return ready ? [] : [.failed(message)]
            default:
                return []
            }
        }

        private static func end(of response: [String: Any]) -> ReplyEnd {
            let details = response["status_details"] as? [String: Any]
            let reason = details?["reason"] as? String
            switch response["status"] as? String {
            case "completed": return .completed
            case "cancelled": return .cancelled
            case "incomplete": return reason == "max_output_tokens" ? .truncated : .blocked(reason ?? "incomplete")
            default:
                let message = (details?["error"] as? [String: Any])?["message"] as? String
                return .blocked(message ?? reason ?? "failed")
            }
        }

        /// The input counts of `response.done` include what came from the cache.
        private func usage(of response: [String: Any]) -> Usage {
            let usage = response["usage"] as? [String: Any] ?? [:]
            let input = usage["input_token_details"] as? [String: Any] ?? [:]
            let cached = input["cached_tokens_details"] as? [String: Any] ?? [:]
            let output = usage["output_token_details"] as? [String: Any] ?? [:]
            var counts = LiveCounts()
            counts.cachedText = LiveWire.int(cached["text_tokens"])
            counts.cachedAudio = LiveWire.int(cached["audio_tokens"])
            counts.cachedImage = LiveWire.int(cached["image_tokens"])
            counts.textIn = max(0, LiveWire.int(input["text_tokens"]) - counts.cachedText)
            counts.audioIn = max(0, LiveWire.int(input["audio_tokens"]) - counts.cachedAudio)
            counts.imageIn = max(0, LiveWire.int(input["image_tokens"]) - counts.cachedImage)
            counts.textOut = LiveWire.int(output["text_tokens"])
            counts.audioOut = LiveWire.int(output["audio_tokens"])
            return counts.usage(provider: .openAI, model: settings.choice.model)
        }

        private mutating func nextID(_ kind: String) -> String {
            items += 1
            return "flyhigh_\(kind)_\(items)"
        }

        private func text(_ text: String) -> String {
            LiveWire.json(["type": "conversation.item.create", "item": [
                "type": "message", "role": "user", "content": [["type": "input_text", "text": text]],
            ] as [String: Any]])
        }

        private func item(id: String, part: [String: Any]) -> String {
            LiveWire.json(["type": "conversation.item.create", "item": [
                "id": id, "type": "message", "role": "user", "content": [part],
            ] as [String: Any]])
        }

        private func delete(_ id: String) -> String {
            LiveWire.json(["type": "conversation.item.delete", "item_id": id])
        }
    }
}
