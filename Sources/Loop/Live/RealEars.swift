import Clocks
import Foundation
import Hearing
import Synchronization

/// The real ears: Hearing's `SpeechListener` behind the loop's `Ears`. The microphone in the
/// app; a recording in the bench.
public final class RealEars: Ears {
    private let listener: SpeechListener
    private let settings: @Sendable () -> HearingSettings
    /// The settings of the listening under way, so `listenOpenly()` can change only the mode.
    private let current: Mutex<HearingSettings>
    public let transcribes: Bool

    /// - Parameters:
    ///   - settings: read each time listening starts, so a change in Settings counts from the
    ///     next spoken task.
    ///   - transcribes: `false` gives sound and the moments speech starts and ends only, with no
    ///     speech to text: for the bench on a Mac that has no speech model and cannot fetch one
    ///     (the virtual Mac). The app always transcribes: without text, "stop" is not heard.
    public init(
        source: any AudioSource = Microphone(), settings: @escaping @Sendable () -> HearingSettings = { .load() },
        transcribes: Bool = true
    ) {
        let first = settings()
        listener = SpeechListener(source: source, settings: first)
        self.settings = settings
        self.transcribes = transcribes
        current = Mutex(first)
    }

    /// Builds the microphone's audio engine and loads the speech model, so the first request
    /// is as fast as the rest. Starts no capture and asks for nothing.
    public func prepare() async {
        await listener.prepare()
    }

    public var pushToTalk: Bool {
        get async { settings().mode == .pushToTalk }
    }

    public var carryOnSeconds: Double {
        current.withLock { $0.carryOnSeconds }
    }

    public func hear(audio: Bool) -> AsyncThrowingStream<Heard, any Error> {
        let listener = listener, transcribes = transcribes
        let settings = settings()
        current.withLock { $0 = settings }
        return AsyncThrowingStream { continuation in
            let started = Task {
                await listener.apply(settings)
                let phrases = transcribes ? listener.phrases() : nil
                let moments = await listener.speech()
                let sound = audio ? await listener.audio() : nil
                await withTaskGroup(of: Void.self) { group in
                    if let phrases {
                        group.addTask {
                            do {
                                for try await phrase in phrases {
                                    continuation.yield(.phrase(
                                        text: phrase.text, isFinal: phrase.isFinal, request: phrase.request,
                                        speechStart: phrase.speechStart, speechEnd: phrase.speechEnd
                                    ))
                                }
                                continuation.finish()
                            } catch {
                                continuation.finish(throwing: Self.named(error))
                            }
                        }
                    }
                    group.addTask {
                        for await moment in moments {
                            switch moment {
                            case .started(let at): continuation.yield(.speechStarted(at))
                            case .ended(let at): continuation.yield(.speechEnded(at))
                            }
                        }
                    }
                    if let sound {
                        group.addTask {
                            for await chunk in sound { continuation.yield(.audio(chunk.samples)) }
                        }
                    }
                }
            }
            // Dropping the stream stops every reader, and with the last one the microphone.
            continuation.onTermination = { _ in started.cancel() }
        }
    }

    public func beginTalking() async {
        await listener.beginTalking()
    }

    public func endTalking() async {
        await listener.endTalking()
    }

    public func listenOpenly() async {
        let open = current.withLock { settings -> HearingSettings in
            settings.mode = .open
            return settings
        }
        await listener.apply(open)
    }

    static func named(_ error: any Error) -> EarsError {
        guard let error = error as? HearingError else { return .speechFailed(error.localizedDescription) }
        return switch error {
        case .microphoneNotPermitted: .microphoneNotAllowed
        case .microphoneMissing: .microphoneMissing
        case .microphoneFailed(let message): .microphoneFailed(message)
        case .speechModelMissing(let language): .speechModelMissing(language: language)
        case .languageUnsupported(let language): .languageUnsupported(language)
        case .speechFailed(let message): .speechFailed(message)
        case .audioFileUnusable(let message): .microphoneFailed(message)
        // Notices, which never end listening.
        case .microphoneChanged, .microphoneSilent: .microphoneFailed("\(error)")
        }
    }
}
