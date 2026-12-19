import Clocks
import Foundation
import Testing

@testable import Hearing

/// `Listener.speech()`: when speech starts and ends, as the endpointer decides it.
@Suite(.timeLimit(.minutes(1))) struct SpeechMomentTests {
    /// A transcriber that never answers: whatever arrives did not wait for it.
    private struct SilentTranscribing: Transcribing {
        let language = "en-US"

        func open() async throws -> any TranscriptionSession { Session() }

        private final class Session: TranscriptionSession {
            let results: AsyncThrowingStream<Transcript, any Error>
            private let out: AsyncThrowingStream<Transcript, any Error>.Continuation

            init() {
                (results, out) = AsyncThrowingStream.makeStream()
            }

            func feed(_ chunk: AudioChunk) {}
            func finish() async {}
            func cancel() async { out.finish() }
        }
    }

    /// The first and last sample of a recording above 1% of full scale, in seconds.
    private static func bounds(of samples: [Int16]) throws -> (start: Double, end: Double) {
        let loud = { (sample: Int16) in abs(Int(sample)) > 327 }
        let first = try #require(samples.firstIndex(where: loud))
        let last = try #require(samples.lastIndex(where: loud))
        return (Double(first) / Double(AudioChunk.sampleRate), Double(last + 1) / Double(AudioChunk.sampleRate))
    }

    @Test(arguments: Samples.phrases.keys.sorted())
    func aRecordingsSpeechIsFoundWhereItIs(file: String) async throws {
        let url = Samples.folder.appending(path: file)
        let bounds = try Self.bounds(of: AudioFileSource.samples(of: url))
        let lead = 0.5
        let source = AudioFileSource(url: url, realTime: false, leadingSilence: lead, trailingSilence: 1)
        // Nobody reads phrases: the moments need no transcriber at all.
        let listener = SpeechListener(source: source, settings: .open) { _ in SilentTranscribing() }
        var audio = await listener.audio().makeAsyncIterator()
        var moments = await listener.speech().makeAsyncIterator()
        let began = try #require(await audio.next()).start

        var starts: [Double] = []
        var ends: [Double] = []
        // A pause inside a phrase longer than the 0.6 s would give more than one pair.
        while ends.isEmpty || ends.last! < lead + bounds.end - 0.1 {
            switch try #require(await moments.next()) {
            case .started(let at): starts.append(at.seconds(since: began))
            case .ended(let at): ends.append(at.seconds(since: began))
            }
            #expect(starts.count - ends.count == (starts.count > ends.count ? 1 : 0))
        }
        // Within 50 ms of the recording's own first and last sound.
        #expect(abs(try #require(starts.first) - (lead + bounds.start)) < 0.05, "\(starts)")
        #expect(abs(try #require(ends.last) - (lead + bounds.end)) < 0.05, "\(ends)")
    }

    @Test func aRecordingHeldWithTheTalkKeyStartsAndEndsWithItsSpeech() async throws {
        let url = Samples.folder.appending(path: Samples.phrases.keys.sorted()[0])
        let bounds = try Self.bounds(of: AudioFileSource.samples(of: url))
        var settings = HearingSettings.pushToTalk
        settings.keepsMicrophoneOpen = false
        // No trailing silence: the file runs out while the key is still held.
        let source = AudioFileSource(url: url, realTime: false, leadingSilence: 0.5)
        let listener = SpeechListener(source: source, settings: settings) { _ in SilentTranscribing() }
        var moments = await listener.speech().makeAsyncIterator()
        var audio = await listener.audio().makeAsyncIterator()
        await listener.beginTalking()
        let began = try #require(await audio.next()).start

        guard case .started(let start) = await moments.next() else {
            Issue.record("no start")
            return
        }
        #expect(abs(start.seconds(since: began) - (0.5 + bounds.start)) < 0.05)
        guard case .ended(let end) = await moments.next() else {
            Issue.record("no end")
            return
        }
        #expect(abs(end.seconds(since: began) - (0.5 + bounds.end)) < 0.05)
    }

    @Test func theStartDoesNotWaitForTheTranscriber() async throws {
        let source = ScriptedSource()
        let listener = SpeechListener(source: source, settings: .open) { _ in SilentTranscribing() }
        let phrases = listener.phrases()
        var moments = await listener.speech().makeAsyncIterator()
        await source.waitUntilHeard()

        await source.send(.hush, seconds: 0.3)
        // 60 ms of sound is enough; the transcriber has said nothing and never will.
        let speech = await source.send(.speech, seconds: 0.06)
        #expect(await moments.next() == .started(speech.start))

        await source.send(.speech, seconds: 0.4)
        // Shorter than the pause: still the same speech.
        await source.send(.hush, seconds: 0.4)
        await source.send(.speech, seconds: 0.2)
        let end = await source.send(.hush, seconds: 0.6).start
        #expect(await moments.next() == .ended(end))

        let again = await source.send(.speech, seconds: 0.2)
        #expect(await moments.next() == .started(again.start))
        _ = phrases
    }

    @Test func aClickIsNotSpeech() async throws {
        let source = ScriptedSource()
        let listener = SpeechListener.scripted(source, .open)
        var moments = await listener.speech().makeAsyncIterator()
        await source.waitUntilHeard()

        await source.send(.speech, seconds: 0.04)
        await source.send(.hush, seconds: 1)
        let speech = await source.send(.speech, seconds: 0.5)
        #expect(await moments.next() == .started(speech.start))
    }

    @Test func pushToTalkGivesMomentsOnlyWhileTheKeyIsHeld() async throws {
        let source = ScriptedSource()
        let listener = SpeechListener.scripted(source, .pushToTalk)
        var moments = await listener.speech().makeAsyncIterator()
        await source.waitUntilHeard()

        // Key up: the microphone runs, and what it hears is nobody's business.
        await source.send(.speech, seconds: 0.5)
        await source.send(.hush, seconds: 1)

        await listener.beginTalking()
        await source.send(.hush, seconds: 0.2)
        let held = await source.send(.speech, seconds: 0.5)
        #expect(await moments.next() == .started(held.start))
        await listener.endTalking()
        #expect(await moments.next() == .ended(held.end))

        // Speaking already as the key goes down: the start is the speech's own.
        await source.send(.hush, seconds: 1)
        let early = await source.send(.speech, seconds: 0.3)
        await listener.beginTalking()
        #expect(await moments.next() == .started(early.start))
        let more = await source.send(.speech, seconds: 0.2)
        // A pause during the hold ends the speech before the key comes up.
        await source.send(.hush, seconds: 0.7)
        #expect(await moments.next() == .ended(more.end))
        await listener.endTalking()
    }

    @Test func mutingEndsSpeechThatHadStarted() async throws {
        let source = ScriptedSource()
        let listener = SpeechListener.scripted(source, .open)
        var moments = await listener.speech().makeAsyncIterator()
        await source.waitUntilHeard()

        let speech = await source.send(.speech, seconds: 0.5)
        #expect(await moments.next() == .started(speech.start))
        // A reader that begins now is told of the speech under way.
        var late = await listener.speech().makeAsyncIterator()
        #expect(await late.next() == .started(speech.start))

        await listener.setMuted(true)
        #expect(await moments.next() == .ended(speech.end))
        #expect(await late.next() == .ended(speech.end))
    }

    @Test func aRecordingThatRanOutIsHeardAgainByTheNextListening() async throws {
        let url = Samples.folder.appending(path: Samples.phrases.keys.sorted()[0])
        let source = AudioFileSource(url: url, realTime: false, leadingSilence: 0.3, trailingSilence: 1)
        let listener = SpeechListener(source: source, settings: .open) { _ in SilentTranscribing() }
        // One listening hears the recording to its end, and the recording runs out.
        do {
            var moments = await listener.speech().makeAsyncIterator()
            #expect(await moments.next().map { if case .started = $0 { true } else { false } } == true)
            #expect(await moments.next().map { if case .ended = $0 { true } else { false } } == true)
            // Not played in real time: the rest of the file is read at once.
            try await Task.sleep(for: .milliseconds(100))
        }
        try await Task.sleep(for: .milliseconds(50))

        // The next listening, with nobody reading phrases, hears it again from the start.
        var again = await listener.speech().makeAsyncIterator()
        #expect(await again.next().map { if case .started = $0 { true } else { false } } == true)
    }
}
