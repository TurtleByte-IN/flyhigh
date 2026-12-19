import Clocks
import Foundation
import Model

// What the loop needs to take a task by voice, as plain protocols and values, like `Ports.swift`.
// The real ears are `RealEars`, over Hearing; the real listening engine is `LiveEngine`.

/// Something the ears heard, in the order it was heard.
public enum Heard: Sendable, Equatable {
    /// What the user said, as far as it is understood. `request` counts requests from 1; a
    /// phrase with the number of a request that was already final carries it on after a pause,
    /// and holds the earlier text too. `speechStart` is when the first sound of the request
    /// reached the microphone; `speechEnd`, the last sound of a final phrase.
    case phrase(text: String, isFinal: Bool, request: Int, speechStart: Instant?, speechEnd: Instant?)
    /// Microphone audio, 16 kHz mono 16-bit, for an engine that takes sound.
    case audio([Int16])
    /// Speech started, or ended, at the instant its sound did.
    case speechStarted(Instant)
    case speechEnded(Instant)
}

/// Why the ears cannot hear.
public enum EarsError: Error, Sendable, Equatable {
    /// The microphone is not allowed, or was never asked for. The ears never ask: macOS's
    /// question would come up in the middle of a task.
    case microphoneNotAllowed
    case microphoneMissing
    case microphoneFailed(String)
    /// The speech model for the language is not on this Mac yet.
    case speechModelMissing(language: String)
    case languageUnsupported(String)
    case speechFailed(String)
}

/// The microphone and speech to text, as the loop uses them.
public protocol Ears: Sendable {
    /// Push to talk: a request runs from `beginTalking()` to `endTalking()`. Otherwise a
    /// request ends on a pause.
    var pushToTalk: Bool { get async }
    /// Whether `hear` gives phrases. Without them a command said during a task cannot be told
    /// from a correction, nor queued, and "stop" is not heard.
    var transcribes: Bool { get }
    /// Speech that starts within this many seconds after a request ended carries that request
    /// on: its phrases keep the request's number and hold the earlier text too.
    var carryOnSeconds: Double { get }
    /// Starts the microphone and gives what is heard, until the stream is dropped, which stops
    /// the microphone. `audio` adds the raw sound. Throws an `EarsError` when hearing cannot go on.
    func hear(audio: Bool) -> AsyncThrowingStream<Heard, any Error>
    func beginTalking() async
    func endTalking() async
    /// Listens without the talk key from now on, until the stream is dropped: while a spoken
    /// task runs, so that "stop" is heard whatever the user's way of talking.
    func listenOpenly() async
}

/// One command said while listening, in the order it was said.
public struct SpokenCommand: Sendable, Equatable, Identifiable {
    public enum Status: Sendable, Equatable {
        /// Waiting for the commands said before it.
        case queued
        case running
        /// The model said the task was done.
        case done
        /// Stopped by the user, or dropped from the queue because the task before it stopped
        /// or failed.
        case stopped
        case failed
    }

    /// Counts from 1 in each listening.
    public let id: Int
    /// What the user said, as understood; empty while the always-listening engine has begun a
    /// command whose words are not known yet.
    public var text: String
    public var status: Status
    /// Corrections that changed it while it ran.
    public var corrections: Int = 0

    public init(id: Int, text: String, status: Status, corrections: Int = 0) {
        self.id = id
        self.text = text
        self.status = status
        self.corrections = corrections
    }

    /// A short label of the task for showing, never the words of a message dictated in it:
    /// what was said up to where the dictated words begin (a quote, a colon, or "saying" and
    /// the like), at most `labelWords` words. "Reply to Mira saying thanks for dinner" shows as
    /// "Reply to Mira". The words that start dictation are English only; in other languages
    /// the word limit alone keeps a message mostly out.
    public var label: String {
        Self.label(of: text)
    }

    static let labelWords = 7
    static let dictationStarts = [
        "saying", "that says", "which says", "to say", "and say", "telling them", "telling her", "telling him",
        "with the message", "with the text", "the message", "that reads",
    ]
    static let quotes: Set<Character> = ["\"", "“", "”", "«", "»", "„", "「", "『", ":", "："]

    static func label(of text: String) -> String {
        var cut = text.prefix { !quotes.contains($0) }
        // Where the earliest of the words that start dictation stands.
        let padded = String(cut) + " "
        let starts = dictationStarts.compactMap { padded.range(of: " \($0) ", options: .caseInsensitive)?.lowerBound }
        if let first = starts.min() { cut = cut.prefix(padded.distance(from: padded.startIndex, to: first)) }
        let words = cut.split(whereSeparator: \.isWhitespace)
        let kept = words.prefix(labelWords).joined(separator: " ")
            .trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
        return words.count > labelWords || cut.endIndex < text.endIndex ? kept + "…" : kept
    }
}

/// An engine that hears the user itself: the always-listening engine. The loop feeds it sound
/// and the screen, and carries out the replies it gives to speech.
public protocol ListeningEngine: ModelEngine {
    /// Opens the connection ahead of the first request.
    func start()
    func send(_ input: LiveInput)
    /// Replies to speech and the state of the connection; throws when the session cannot go on.
    func events() -> AsyncThrowingStream<LiveEvent, any Error>
    func cancel()
    func stop()
}

extension LiveEngine: ListeningEngine {}
