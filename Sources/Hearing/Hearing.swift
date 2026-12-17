/// The microphone and speech. No audio or speech framework is imported outside this module.
///
/// Interface only: nothing listens yet.

/// Something the user said, as far as it has been understood.
public struct HeardPhrase: Sendable, Equatable {
    public var text: String
    /// `false` while the phrase may still be revised as more audio arrives.
    public var isFinal: Bool

    public init(text: String, isFinal: Bool) {
        self.text = text
        self.isFinal = isFinal
    }
}

/// A source of the user's speech. The stream ends when listening stops.
public protocol Listener: Sendable {
    func phrases() -> AsyncThrowingStream<HeardPhrase, any Error>
}
