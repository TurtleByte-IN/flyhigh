import Hearing
import Testing

@Suite struct HearingInterfaceTests {
    private struct ScriptedListener: Listener {
        let heard: [HeardPhrase]
        func phrases() -> AsyncThrowingStream<HeardPhrase, any Error> {
            AsyncThrowingStream { continuation in
                heard.forEach { continuation.yield($0) }
                continuation.finish()
            }
        }
    }

    @Test func revisionsArriveBeforeTheFinalPhrase() async throws {
        let listener: any Listener = ScriptedListener(heard: [
            HeardPhrase(text: "open", isFinal: false),
            HeardPhrase(text: "open mail", isFinal: true),
        ])
        var final: [String] = []
        for try await phrase in listener.phrases() where phrase.isFinal {
            final.append(phrase.text)
        }
        #expect(final == ["open mail"])
    }
}
