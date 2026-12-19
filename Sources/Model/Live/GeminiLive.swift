import Foundation

/// Google's Gemini Live 1 over the Live Interactions WebSocket.
///
/// Sources, read 17 December 2026:
/// - https://aistudio.google.com/docs/live-api/live-interactions: the address
///   `wss://generativelanguage.googleapis.com/v1beta/interactions/live`, the `x-goog-api-key`
///   header, `"store": false`, and every event named below ("Wire events reference").
///   Audio in is 16 kHz 16-bit mono PCM; video is JPEG "at up to 1 FPS (frames sent faster …
///   are dropped silently)"; `interaction.update` overwrites `system_instruction` in a running
///   session; `vad_mode: "manual"` with `input.audio.activity_start` and `…activity_end`;
///   a reconnect sends `interaction.connect` with the same id; a connection lasts up to 60
///   minutes and a session 24 hours.
/// - https://aistudio.google.com/docs/live-api/capabilities, "Response modalities": the live
///   models "only support the `AUDIO` response modality".
///
/// So this model cannot write command lines. It is given one function, `act`, whose argument
/// holds the lines; a call arrives whole, so its lines are handed out together. What it says
/// aloud is not played: the transcript of it becomes a `say` line.
///
/// The session lives on Google's side under its interaction id, so a reconnect picks it up
/// where it was and nothing is sent twice.
struct GeminiLive: LiveProvider {
    let id = ProviderID.google
    let maxFramesPerSecond = 1.0
    /// A frame streamed just ahead of a typed turn was not seen by the model (a click at
    /// 100,200 for a button at 400,250, 17 December 2026); inside the turn it is.
    let turnsCarryFrames = true
    /// Google asks for a reconnect itself before a connection's 60 minutes are over
    /// (`interaction.requires_reconnection`); this is only the backstop.
    let connectionLimitSeconds = 55.0 * 60

    func connection(model: String, key: String) throws(ModelError) -> URLRequest {
        var request = URLRequest(url: URL(string: "wss://generativelanguage.googleapis.com/v1beta/interactions/live")!)
        request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        return request
    }

    func codec(settings: ModelSettings) -> any LiveCodec { Codec(settings: settings) }

    static let functionName = "act"

    struct Codec: LiveCodec {
        let settings: ModelSettings
        private var interaction: String?
        private var ready = false
        private var replying = false
        /// After Stop: what the cancelled turn still sends is dropped until the user asks again.
        private var muted = false
        /// Calls the model waits to hear the result of.
        private var pending: [(id: String, name: String)] = []
        /// Every call handed out, so one repeated after a reconnect is not handed out again.
        private var seen: Set<String> = []
        private var transcripts: [String: (fromUser: Bool, text: String)] = [:]
        private var counts = LiveCounts()
        /// The session's running total, as the last `interaction.status_update` reported it.
        private var sessionTotal = LiveCounts()

        init(settings: ModelSettings) {
            self.settings = settings
        }

        var continuesSession: Bool { interaction != nil }

        private var detectsOnDevice: Bool { settings.live.speechDetection == .onDevice }
        private var instruction: String {
            SystemPrompt.text(for: settings.choice.coordinateScale) + "\n\n" + LivePrompt.functionText
        }

        mutating func open(summary: String?) -> [String] {
            ready = false
            if let interaction {
                return [LiveWire.json(["event_type": "interaction.connect", "id": interaction])]
            }
            replying = false
            pending = []
            transcripts = [:]
            sessionTotal = LiveCounts()
            var audio: [String: Any] = ["input_stream": "audio/pcm;rate=16000"]
            if detectsOnDevice {
                audio["vad_mode"] = "manual"
            } else {
                audio["vad_mode"] = "auto"
                audio["silence_duration_ms"] = settings.live.servicePauseMilliseconds
            }
            let thinking = switch settings.reasoning {
            case .off: "minimal"
            case .low: "low"
            case .medium: "medium"
            case .high: "high"
            }
            var create: [String: Any] = [
                "event_type": "interaction.create",
                "model": settings.choice.model,
                "store": false,
                "system_instruction": instruction,
                "tools": [[
                    "type": "function",
                    "name": GeminiLive.functionName,
                    "description": "Carries out FlyHigh command lines on the person's Mac, in order.",
                    "parameters": [
                        "type": "object",
                        "properties": ["commands": [
                            "type": "string",
                            "description": "One FlyHigh command per line.",
                        ]],
                        "required": ["commands"],
                    ] as [String: Any],
                ] as [String: Any]],
                "generation_config": ["thinking_level": thinking, "audio_config": audio] as [String: Any],
            ]
            // "create-time silent history seeding": context that asks for no reply.
            if let summary {
                create["input"] = summary
                create["input_mode"] = "silent"
            }
            return [LiveWire.json(create)]
        }

        mutating func encode(_ action: LiveAction) -> [String] {
            switch action {
            case .audio(let samples):
                return [LiveWire.json(["event_type": "input.audio.append", "data": LiveWire.base64(samples)])]
            case .frame(let frame):
                // The service takes JPEG only. Capture's stills are JPEG unless set otherwise.
                guard frame.mediaType == "image/jpeg" else { return [] }
                return [LiveWire.json([
                    "event_type": "input.video.append", "mime_type": "image/jpeg",
                    "data": frame.data.base64EncodedString(),
                ])]
            case .state(let text):
                return [LiveWire.json([
                    "event_type": "interaction.update",
                    "system_instruction": instruction + "\n\nCURRENT STATE\n" + text,
                ])]
            case .turn(let text, let frame):
                muted = false
                let picture = frame.flatMap { $0.mediaType == "image/jpeg" ? $0 : nil }
                guard !pending.isEmpty else {
                    var content: [[String: Any]] = []
                    if let picture {
                        content.append(["type": "image", "mime_type": "image/jpeg", "data": picture.data.base64EncodedString()])
                    }
                    content.append(["type": "text", "text": text])
                    return [LiveWire.json(["event_type": "input", "content": content])]
                }
                defer { pending = [] }
                // A function's result holds no picture, so the frame goes ahead of it.
                return (picture.map { encode(.frame($0)) } ?? []) + pending.map { result($0, isError: false, text: text) }
            case .speechStarted:
                muted = false
                return detectsOnDevice ? [LiveWire.json(["event_type": "input.audio.activity_start"])] : []
            case .speechEnded:
                return detectsOnDevice ? [LiveWire.json(["event_type": "input.audio.activity_end"])] : []
            case .cancelReply(let byService):
                // The API has no "stop this reply": `interaction.cancel` ends the whole session.
                // The calls it waits on are answered as cancelled, and the rest is dropped here.
                if !byService { muted = true }
                replying = false
                defer { pending = [] }
                return pending.map { result($0, isError: true, text: "Cancelled by the person. Do nothing more until asked.") }
            }
        }

        mutating func decode(_ message: String) -> [LiveSignal] {
            guard let event = LiveWire.object(message), let type = event["event_type"] as? String else { return [] }
            switch type {
            case "interaction.created":
                interaction = event["interaction_id"] as? String ?? event["id"] as? String
                ready = true
                return [.ready]
            case "interaction.connected":
                ready = true
                return [.ready]
            case "function_call":
                guard let id = event["call_id"] as? String, seen.insert(id).inserted else { return [] }
                let name = event["name"] as? String ?? GeminiLive.functionName
                pending.append((id, name))
                let commands = (event["arguments"] as? [String: Any])?["commands"] as? String ?? ""
                guard !muted, name == GeminiLive.functionName, !commands.isEmpty else { return [] }
                return begin() + [.text(commands + "\n")]
            case "output.transcript.start", "output.transcript.delta", "output.transcript.stop":
                return transcript(event, ended: type.hasSuffix(".stop"))
            case "output.interrupted":
                replying = false
                return [.speechStarted]
            case "interaction.status_update":
                if let usage = event["usage"] as? [String: Any] { addTotal(usage) }
                switch event["status"] as? String {
                case "idle", "requires_action": return end(.completed)
                case "failed": return [.failed("Gemini Live reported that the session failed.")]
                default: return []
                }
            case "interaction.requires_reconnection":
                return [.reconnect]
            case "interaction.completed", "interaction.cancelled":
                interaction = nil
                return end(.cancelled) + [.sessionEnded]
            case "error":
                let message = (event["error"] as? [String: Any])?["message"] as? String ?? "Gemini Live reported an error."
                if ready { return [] }
                // An old session that is gone: start a new one instead of giving up.
                if interaction != nil {
                    interaction = nil
                    return [.sessionEnded]
                }
                return [.failed(message)]
            default:
                return []
            }
        }

        private mutating func begin() -> [LiveSignal] {
            guard !replying else { return [] }
            replying = true
            return [.replyStarted]
        }

        private mutating func end(_ reason: ReplyEnd) -> [LiveSignal] {
            guard replying else { return [] }
            replying = false
            defer { counts = LiveCounts() }
            return [.replyEnded(reason, counts.usage(provider: .google, model: settings.choice.model))]
        }

        /// Transcripts arrive in pieces "keyed by `transcript_id`, `source` … `transcription_type`
        /// (`"interim"` or `"final"`), and `text`". Only final text is kept.
        private mutating func transcript(_ event: [String: Any], ended: Bool) -> [LiveSignal] {
            let id = event["transcript_id"] as? String ?? ""
            var entry = transcripts[id] ?? (fromUser: false, text: "")
            if let source = event["source"] as? String { entry.fromUser = source == "user" }
            if event["transcription_type"] as? String != "interim", let text = event["text"] as? String {
                entry.text += text
            }
            guard ended else {
                transcripts[id] = entry
                return []
            }
            transcripts[id] = nil
            let text = entry.text.split(whereSeparator: \.isNewline).joined(separator: " ")
                .trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { return [] }
            if entry.fromUser {
                muted = false
                return [.heard(text)]
            }
            return muted ? [] : begin() + [.text("say \(text)\n")]
        }

        /// What Gemini Live 1 sends is not what its page says. The page: `usage_update` "reports
        /// incremental per-turn token usage deltas" on `gemini-live-1`, and only
        /// `gemini-live-duplex-1` carries "cumulative usage statistics" on
        /// `interaction.status_update` (https://aistudio.google.com/docs/live-api/live-interactions,
        /// "Wire events reference", read 19 December 2026). Captured from `gemini-live-1` the
        /// same day, typed and spoken (`Streams/live-gemini-typed.session`): no `usage_update` at
        /// all, and a `usage` on an `in_progress` status update after the reply's lines and just
        /// before the `requires_action` or `idle` that ends it, holding the session's running
        /// total: over four replies the output read 20, 20, 130 and 130, the third reply being ten
        /// clicks. So a reply's usage is what the total grew by. One that comes after its reply
        /// has ended counts towards the next. A total smaller than the last one counts whole, in
        /// case a new connection starts its own.
        private mutating func addTotal(_ usage: [String: Any]) {
            let total = Self.counts(of: usage)
            counts += total.includes(sessionTotal) ? total - sessionTotal : total
            sessionTotal = total
        }

        /// The field names are those of the Interactions API's usage object
        /// (https://aistudio.google.com/api-reference/interactions).
        private static func counts(of usage: [String: Any]) -> LiveCounts {
            func byModality(_ key: String) -> [String: Int] {
                var tokens: [String: Int] = [:]
                for entry in usage[key] as? [[String: Any]] ?? [] {
                    tokens[(entry["modality"] as? String ?? "").lowercased(), default: 0] += LiveWire.int(entry["tokens"])
                }
                return tokens
            }
            let input = byModality("input_tokens_by_modality")
            let cached = byModality("cached_tokens_by_modality")
            let output = byModality("output_tokens_by_modality")
            var more = LiveCounts()
            more.cachedAudio = cached["audio"] ?? 0
            more.cachedImage = (cached["image"] ?? 0) + (cached["video"] ?? 0)
            more.cachedText = max(0, LiveWire.int(usage["total_cached_tokens"]) - more.cachedAudio - more.cachedImage)
            more.audioIn = max(0, (input["audio"] ?? 0) - more.cachedAudio)
            more.imageIn = max(0, (input["image"] ?? 0) + (input["video"] ?? 0) - more.cachedImage)
            more.textIn = max(
                0,
                LiveWire.int(usage["total_input_tokens"]) - LiveWire.int(usage["total_cached_tokens"])
                    - more.audioIn - more.imageIn
            )
            more.audioOut = output["audio"] ?? 0
            // Thinking is billed as output.
            more.textOut = max(
                0, LiveWire.int(usage["total_output_tokens"]) + LiveWire.int(usage["total_thought_tokens"]) - more.audioOut
            )
            return more
        }

        private func result(_ call: (id: String, name: String), isError: Bool, text: String) -> String {
            LiveWire.json([
                "event_type": "function_result", "call_id": call.id, "name": call.name,
                "is_error": isError, "result": ["result": text],
            ])
        }
    }
}
