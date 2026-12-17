/// The microphone and speech. No audio or speech framework is imported outside this module.
///
/// `SpeechListener` is the listener the app uses: it captures the microphone, turns speech into
/// text on this Mac and ends each request on a pause or on the release of the talk key.
/// Nothing in this module opens a network connection.

import Clocks

/// Something the user said, as far as it has been understood.
public struct HeardPhrase: Sendable, Equatable {
    /// The whole request so far, not only what was added since the last phrase.
    public var text: String
    /// `false` while the request may still grow or be revised as more audio arrives.
    /// `true` when the request ended: the user paused, or let go of the talk key.
    public var isFinal: Bool
    /// Counts requests from 1. Every phrase of one request carries the same number. When a phrase
    /// arrives with the number of a request that was already final, the user carried on after the
    /// pause: its text holds the earlier text and replaces it, so drop what was started and send
    /// the request again.
    public var request: Int
    /// The language the speech was read as, as a BCP 47 tag such as `en-US`.
    public var language: String?
    /// How sure the transcriber is, 0 to 1, as the mean over the words. Final phrases only.
    public var confidence: Double?
    /// When the first sound of the request reached the microphone. `nil` until speech is found.
    public var speechStart: Instant?
    /// When the last sound of the request reached the microphone. Final phrases only.
    public var speechEnd: Instant?
    /// When this phrase was handed out. `heardAt` of a request's first phrase, less
    /// `speechStart`, is the time to the first partial.
    public var heardAt: Instant?

    public init(
        text: String,
        isFinal: Bool,
        request: Int = 1,
        language: String? = nil,
        confidence: Double? = nil,
        speechStart: Instant? = nil,
        speechEnd: Instant? = nil,
        heardAt: Instant? = nil
    ) {
        self.text = text
        self.isFinal = isFinal
        self.request = request
        self.language = language
        self.confidence = confidence
        self.speechStart = speechStart
        self.speechEnd = speechEnd
        self.heardAt = heardAt
    }
}

/// What can go wrong with hearing. Two of these are notices: listening goes on, and they arrive
/// through `Listener.notices()`. The rest end the stream of phrases.
public enum HearingError: Error, Sendable, Equatable {
    /// The user has not allowed the microphone. See `MicrophonePermission`.
    case microphoneNotPermitted
    /// There is no microphone, or the one in use disappeared and no other took its place.
    case microphoneMissing
    /// Notice. The microphone or its format changed; capture restarted on the new one.
    case microphoneChanged
    /// Notice. The microphone has delivered nothing but digital silence for several seconds:
    /// muted on the device, or a dead input.
    case microphoneSilent
    /// The audio system refused to start or stopped. Holds the system's own message.
    case microphoneFailed(String)
    /// No on-device speech model reads this language (a BCP 47 tag).
    case languageUnsupported(String)
    /// The language is supported but its speech model is not on this Mac yet.
    /// `SpeechModels.download(language:engine:)` fetches it.
    case speechModelMissing(language: String)
    /// The transcriber failed. Holds the system's own message.
    case speechFailed(String)
    /// An audio file given to `AudioFileSource` is not 16 kHz mono PCM, or cannot be read.
    case audioFileUnusable(String)
}

/// A moment the endpointer decided on: speech started, or speech ended. Each holds when the
/// sound itself reached the microphone, on the uptime clock (`Clocks.Instant`), which is
/// earlier than the moment is handed out: a start by the 60 ms of sound it takes to tell speech
/// from a click, an end by the pause that ends speech (open listening) or by the release of the
/// talk key.
public enum SpeechMoment: Sendable, Equatable {
    /// Speech began at this instant: the start of its first sound.
    case started(Instant)
    /// The speech that started is over. Its last sound ended at this instant.
    case ended(Instant)
}

/// A source of the user's speech.
public protocol Listener: Sendable {
    /// Starts listening and gives what is heard: revisions first, then the final phrase of each
    /// request. The stream ends when its consumer stops reading it, and throws a `HearingError`
    /// when listening cannot go on.
    func phrases() -> AsyncThrowingStream<HeardPhrase, any Error>

    /// Trouble that did not stop listening: `.microphoneChanged`, `.microphoneSilent`.
    /// Notices from before this call are not repeated.
    func notices() async -> AsyncStream<HearingError>

    /// The microphone as 16 kHz mono PCM, for an engine that takes audio instead of text.
    /// Reading it starts the microphone, like `phrases()`. Silent while muted and, in push to
    /// talk, while the key is up.
    func audio() async -> AsyncStream<AudioChunk>

    /// When speech starts and when it ends, as the endpointer decides it, without waiting for
    /// the transcriber: for an engine that sends `audio()` on only around a request. Reading it
    /// starts the microphone, like `audio()`, and it works with or without a reader of
    /// `phrases()`.
    ///
    /// - Every `.started` is followed by exactly one `.ended` before the next `.started`. A
    ///   reader that begins during speech is given that speech's `.started` first.
    /// - Open listening: `.started` once 60 ms of sound were heard; `.ended` once the pause
    ///   (`HearingSettings.pauseSeconds`) has passed. Speech that resumes after that is a new
    ///   `.started`.
    /// - Push to talk: only while the key is held. `.started` when speech is found during the
    ///   hold, or as the key goes down when the user is speaking already (its instant can then
    ///   lie before the key went down); `.ended` on a pause or when the key comes up. A hold in
    ///   which no speech is found gives no moment.
    /// - Muting and the end of capture end speech that had started.
    func speech() async -> AsyncStream<SpeechMoment>

    var isMuted: Bool { get async }
    /// Muting stops the microphone at once and abandons the request being heard.
    func setMuted(_ muted: Bool) async
    /// The mute state now, then every change.
    func muteStates() async -> AsyncStream<Bool>

    /// Push to talk: the key went down. A new request starts. No effect in open listening.
    func beginTalking() async
    /// Push to talk: the key came up. The request ends and its final phrase follows.
    func endTalking() async
}
