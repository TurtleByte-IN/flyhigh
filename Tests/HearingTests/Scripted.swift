import Clocks
import Foundation
import Synchronization

@testable import Hearing

/// A microphone the test plays by hand. `send` returns once the listener has dealt with the
/// audio, so a test can say exactly what was heard before its next step.
final class ScriptedSource: AudioSource {
    private let feed = Feed()
    private let state: Mutex<(cursor: Instant, starts: Int)>

    /// Audio is stamped as a minute old, so none of it counts as "just before the key went down".
    init() {
        state = Mutex((Instant.now.advanced(bySeconds: -60), 0))
    }

    /// How many times capture was started.
    var starts: Int { state.withLock { $0.starts } }

    func prepare() async {}

    func chunks() -> AsyncThrowingStream<AudioChunk, any Error> {
        let reader = state.withLock { state in
            state.starts += 1
            return state.starts
        }
        let feed = feed
        return AsyncThrowingStream {
            try await withTaskCancellationHandler {
                try await feed.pull(reader)
            } onCancel: {
                Task { await feed.stop(reader) }
            }
        }
    }

    /// Waits until the listener is capturing and has heard everything sent so far. `start`
    /// says which start of capture to wait for: 2 is the one after the microphone was stopped once.
    func waitUntilHeard(start: Int = 1) async {
        await feed.waitUntilPulling(start)
    }

    /// Sends audio in 20 ms chunks. Returns when its first and last sample reached the microphone.
    @discardableResult
    func send(_ sound: Sound, seconds: Double) async -> (start: Instant, end: Instant) {
        let chunks = Int((seconds / 0.02).rounded())
        let start = state.withLock { $0.cursor }
        for _ in 0..<chunks {
            let chunk = state.withLock { state in
                let chunk = AudioChunk(samples: sound.samples(320), start: state.cursor)
                state.cursor = chunk.end
                return chunk
            }
            await feed.push(.success(chunk))
        }
        return (start, state.withLock { $0.cursor })
    }

    func send(_ chunk: AudioChunk) async {
        await feed.push(.success(chunk))
    }

    func fail(_ error: HearingError) async {
        await feed.end(.failure(error))
    }

    enum Sound {
        case speech, hush, deadSilence

        func samples(_ count: Int) -> [Int16] {
            switch self {
            case .speech: (0..<count).map { $0 % 2 == 0 ? 8000 : -8000 }
            case .hush: (0..<count).map { $0 % 2 == 0 ? 10 : -10 }
            case .deadSilence: [Int16](repeating: 0, count: count)
            }
        }
    }

    private actor Feed {
        private var queue: [Result<AudioChunk?, any Error>] = []
        private var puller: CheckedContinuation<Result<AudioChunk?, any Error>, Never>?
        private var caughtUp: [CheckedContinuation<Void, Never>] = []
        /// Which start of capture is reading, and whether it has stopped.
        private var reader = 0
        private var gone = false

        func pull(_ reader: Int) async throws -> AudioChunk? {
            if reader != self.reader {
                self.reader = reader
                gone = false
            }
            if !queue.isEmpty {
                return try queue.removeFirst().get()
            }
            caughtUp.forEach { $0.resume() }
            caughtUp = []
            return try await withCheckedContinuation { puller = $0 }.get()
        }

        /// Returns once the listener has dealt with the item, or at once when nobody listens.
        func push(_ item: Result<AudioChunk?, any Error>) async {
            guard !gone else { return }
            end(item)
            await withCheckedContinuation { caughtUp.append($0) }
        }

        func end(_ item: Result<AudioChunk?, any Error>) {
            if let puller {
                self.puller = nil
                puller.resume(returning: item)
            } else {
                queue.append(item)
            }
        }

        func waitUntilPulling(_ reader: Int) async {
            while puller == nil || !queue.isEmpty || self.reader < reader {
                await withCheckedContinuation { caughtUp.append($0) }
            }
        }

        func stop(_ reader: Int) {
            guard reader == self.reader else { return }
            gone = true
            queue = []
            puller?.resume(returning: .success(nil))
            puller = nil
            caughtUp.forEach { $0.resume() }
            caughtUp = []
        }
    }
}

/// A transcriber that says what the script says. Each request takes the next reply; without
/// one it reports how much speech it was given, as "fed 0.50".
final class ScriptedTranscribing: Transcribing {
    let language = "en-US"
    private let replies: Mutex<[String]>

    init(replies: [String] = []) {
        self.replies = Mutex(replies)
    }

    func open() async throws -> any TranscriptionSession {
        Session(reply: replies.withLock { $0.isEmpty ? nil : $0.removeFirst() })
    }

    private final class Session: TranscriptionSession {
        let results: AsyncThrowingStream<Transcript, any Error>
        private let out: AsyncThrowingStream<Transcript, any Error>.Continuation
        private let reply: String?
        private let speechSeconds = Mutex(0.0)

        init(reply: String?) {
            self.reply = reply
            (results, out) = AsyncThrowingStream.makeStream()
        }

        func feed(_ chunk: AudioChunk) {
            guard chunk.samples.contains(where: { abs(Int($0)) > 1000 }) else { return }
            let first = speechSeconds.withLock { seconds in
                defer { seconds += chunk.seconds }
                return seconds == 0
            }
            // The first word arrives while the user is still talking.
            if first, let word = reply?.split(separator: " ").first {
                out.yield(Transcript(text: String(word), confidence: nil))
            }
        }

        func finish() async {
            let fed = String(format: "fed %.2f", speechSeconds.withLock { $0 })
            out.yield(Transcript(text: reply ?? fed, confidence: 0.9))
            out.finish()
        }

        func cancel() async {
            out.finish()
        }
    }
}

extension SpeechListener {
    static func scripted(
        _ source: ScriptedSource, _ settings: HearingSettings, replies: [String] = []
    ) -> SpeechListener {
        let transcribing = ScriptedTranscribing(replies: replies)
        return SpeechListener(source: source, settings: settings) { _ in transcribing }
    }
}

extension HearingSettings {
    static var open: HearingSettings { HearingSettings() }

    static var pushToTalk: HearingSettings {
        var settings = HearingSettings()
        settings.mode = .pushToTalk
        return settings
    }
}
