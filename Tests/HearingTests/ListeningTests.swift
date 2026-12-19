import Clocks
import Foundation
import Testing

@testable import Hearing

/// How `SpeechListener` cuts speech into requests, with the microphone and the transcriber
/// played by the test.
@Suite(.timeLimit(.minutes(1))) struct ListeningTests {
    @Test func openListeningEndsTheRequestOnAPause() async throws {
        let source = ScriptedSource()
        let listener = SpeechListener.scripted(source, .open, replies: ["open mail now"])
        var phrases = listener.phrases().makeAsyncIterator()
        await source.waitUntilHeard()

        await source.send(.hush, seconds: 0.3)
        let speech = await source.send(.speech, seconds: 0.5)
        let partial = try #require(await phrases.next())
        #expect(partial.text == "open")
        #expect(!partial.isFinal)
        #expect(partial.speechStart == speech.start)
        #expect(partial.speechEnd == nil)

        // Shorter than the pause: the request stays open.
        await source.send(.hush, seconds: 0.4)
        await source.send(.speech, seconds: 0.2)
        let end = await source.send(.hush, seconds: 0.7).start

        let final = try #require(await phrases.next())
        #expect(final.text == "open mail now")
        #expect(final.isFinal)
        #expect(final.request == 1)
        #expect(final.language == "en-US")
        #expect(final.confidence == 0.9)
        #expect(final.speechStart == speech.start)
        #expect(final.speechEnd == end)
    }

    @Test func speechSoonAfterThePauseCarriesTheRequestOn() async throws {
        let source = ScriptedSource()
        let listener = SpeechListener.scripted(
            source, .open, replies: ["open safari", "and search", "close it"]
        )
        var phrases = listener.phrases().makeAsyncIterator()
        await source.waitUntilHeard()
        var heard: [HeardPhrase] = []

        await source.send(.speech, seconds: 0.5)
        heard.append(try #require(await phrases.next()))
        await source.send(.hush, seconds: 0.7)
        heard.append(try #require(await phrases.next()))
        // 1.2 s after the speech ended: inside the 2 s in which a request can be carried on.
        await source.send(.hush, seconds: 0.5)
        await source.send(.speech, seconds: 0.5)
        heard.append(try #require(await phrases.next()))
        await source.send(.hush, seconds: 0.7)
        heard.append(try #require(await phrases.next()))
        // Long after: a new request.
        await source.send(.hush, seconds: 3)
        await source.send(.speech, seconds: 0.5)
        heard.append(try #require(await phrases.next()))
        await source.send(.hush, seconds: 0.7)
        heard.append(try #require(await phrases.next()))

        // The revision "open safari and" tells the caller to drop what it started on "open safari".
        #expect(
            heard.map(\.text) == [
                "open", "open safari", "open safari and", "open safari and search", "close", "close it",
            ])
        #expect(heard.map(\.isFinal) == [false, true, false, true, false, true])
        #expect(heard.map(\.request) == [1, 1, 1, 1, 2, 2])
    }

    @Test func aNoiseWithNoWordsInItIsNotARequest() async throws {
        let source = ScriptedSource()
        // The first noise comes out of the transcriber as nothing, the second as a lone full stop.
        let listener = SpeechListener.scripted(source, .open, replies: ["", ".", "hello"])
        var phrases = listener.phrases().makeAsyncIterator()
        await source.waitUntilHeard()

        await source.send(.speech, seconds: 0.3)
        await source.send(.hush, seconds: 0.7)
        await source.send(.hush, seconds: 3)
        await source.send(.speech, seconds: 0.3)
        await source.send(.hush, seconds: 0.7)
        await source.send(.hush, seconds: 3)
        await source.send(.speech, seconds: 0.3)
        await source.send(.hush, seconds: 0.7)

        let first = try #require(await phrases.next())
        #expect(first.text == "hello")
        #expect(first.request == 1)
    }

    @Test func aClickDoesNotStartARequest() async throws {
        let source = ScriptedSource()
        let listener = SpeechListener.scripted(source, .open)
        var phrases = listener.phrases().makeAsyncIterator()
        await source.waitUntilHeard()

        await source.send(.speech, seconds: 0.04)
        await source.send(.hush, seconds: 1)
        await source.send(.speech, seconds: 0.5)
        await source.send(.hush, seconds: 0.7)

        // The transcriber was given the half second of speech and none of the click.
        let final = try #require(await phrases.next())
        #expect(final.text == "fed 0.50")
    }

    @Test func pushToTalkHearsOnlyWhileTheKeyIsHeld() async throws {
        let source = ScriptedSource()
        let listener = SpeechListener.scripted(source, HearingSettings())
        var phrases = listener.phrases().makeAsyncIterator()
        await source.waitUntilHeard()
        var audio = await listener.audio().makeAsyncIterator()

        // The microphone is kept running between holds; what it picks up goes nowhere.
        await source.send(.speech, seconds: 1)

        await listener.beginTalking()
        let held = await source.send(.speech, seconds: 0.5)
        await listener.endTalking()

        let final = try #require(await phrases.next())
        #expect(final.text == "fed 0.50")
        #expect(final.isFinal)
        #expect(final.speechEnd == held.end)

        await source.send(.speech, seconds: 1)
        await listener.beginTalking()
        let heldAgain = await source.send(.speech, seconds: 0.2)
        await listener.endTalking()
        let second = try #require(await phrases.next())
        #expect(second.text == "fed 0.20")
        #expect(second.request == 2)

        // The raw audio follows the key too: 0.5 s and 0.2 s in 20 ms chunks, nothing between.
        var starts: [Instant] = []
        for _ in 0..<35 {
            starts.append(try #require(await audio.next()).start)
        }
        #expect(starts[0] == held.start)
        #expect(starts[25] == heldAgain.start)
    }

    @Test func aHoldTooQuietToBeFoundStillReachesTheTranscriber() async throws {
        let source = ScriptedSource()
        let listener = SpeechListener.scripted(source, HearingSettings(), replies: ["whispered"])
        var phrases = listener.phrases().makeAsyncIterator()
        await source.waitUntilHeard()

        await listener.beginTalking()
        await source.send(.hush, seconds: 0.5)
        await listener.endTalking()

        let final = try #require(await phrases.next())
        #expect(final.text == "whispered")
        #expect(final.isFinal)
        #expect(final.speechStart == nil)
    }

    @Test func pushToTalkCanLeaveTheMicrophoneOffBetweenHolds() async throws {
        var settings = HearingSettings()
        settings.keepsMicrophoneOpen = false
        let source = ScriptedSource()
        let listener = SpeechListener.scripted(source, settings)
        var phrases = listener.phrases().makeAsyncIterator()

        await listener.beginTalking()
        await source.waitUntilHeard()
        #expect(source.starts == 1)
        await source.send(.speech, seconds: 0.3)
        await listener.endTalking()
        #expect(try await phrases.next()?.text == "fed 0.30")

        // Capture stopped with the release: the next hold starts it again.
        await listener.beginTalking()
        await source.waitUntilHeard(start: 2)
        #expect(source.starts == 2)
    }

    @Test func mutingStopsTheMicrophoneAndDropsTheRequest() async throws {
        let source = ScriptedSource()
        let listener = SpeechListener.scripted(source, .open, replies: ["delete everything", "never mind"])
        var phrases = listener.phrases().makeAsyncIterator()
        var mute = await listener.muteStates().makeAsyncIterator()
        #expect(await mute.next() == false)
        await source.waitUntilHeard()

        await source.send(.speech, seconds: 0.5)
        #expect(try await phrases.next()?.text == "delete")

        await listener.setMuted(true)
        #expect(await listener.isMuted)
        #expect(await mute.next() == true)

        await listener.setMuted(false)
        #expect(await mute.next() == false)
        await source.waitUntilHeard(start: 2)
        #expect(source.starts == 2)

        await source.send(.speech, seconds: 0.5)
        // No final "delete everything" ever arrives. The first word is read while the request is
        // still open: a word that reaches the listener after the request ended is not handed out
        // before the final phrase, and how soon it comes depends on scheduling (FLY-62).
        #expect(try await phrases.next()?.text == "never")
        await source.send(.hush, seconds: 0.7)
        let final = try #require(await phrases.next())
        #expect(final.text == "never mind")
        #expect(final.isFinal)
    }

    @Test func aSilentMicrophoneAndAChangedOneAreNoticed() async throws {
        let source = ScriptedSource()
        let listener = SpeechListener.scripted(source, .open)
        var notices = await listener.notices().makeAsyncIterator()
        let phrases = listener.phrases()
        await source.waitUntilHeard()

        await source.send(.deadSilence, seconds: 3.1)
        #expect(await notices.next() == .microphoneSilent)

        await source.send(
            AudioChunk(samples: ScriptedSource.Sound.hush.samples(320), start: .now, afterDeviceChange: true)
        )
        #expect(await notices.next() == .microphoneChanged)
        _ = phrases
    }

    @Test func aMicrophoneThatDisappearsEndsListeningWithItsError() async throws {
        let source = ScriptedSource()
        let listener = SpeechListener.scripted(source, .open)
        var phrases = listener.phrases().makeAsyncIterator()
        await source.waitUntilHeard()

        await source.fail(.microphoneMissing)
        await #expect(throws: HearingError.microphoneMissing) {
            _ = try await phrases.next()
        }
    }

    @Test func anUnsupportedLanguageIsReportedBeforeAnyoneSpeaks() async throws {
        let listener = SpeechListener(source: ScriptedSource(), settings: .open) { _ in
            throw HearingError.languageUnsupported("tlh")
        }
        var phrases = listener.phrases().makeAsyncIterator()
        await #expect(throws: HearingError.languageUnsupported("tlh")) {
            _ = try await phrases.next()
        }
    }
}
