import Safety
import Testing

@Suite struct SpokenAnswerTests {
    @Test(arguments: ["yes", "Yes.", "Yeah, send it", "OK", "sure", "Send it!", "Yés"])
    func aYesSends(text: String) {
        #expect(SpokenAnswer.answer(in: text) == .yes)
    }

    @Test(arguments: ["no", "No.", "nope", "cancel that", "Don't send it", "do not send", "yes, wait", "send it, no"])
    func aNoWinsOverAYes(text: String) {
        #expect(SpokenAnswer.answer(in: text) == .no)
    }

    @Test(arguments: ["", "Mira", "nobody", "sender", "yesterday", "okapi", "Open Safari"])
    func otherWordsAnswerNothing(text: String) {
        #expect(SpokenAnswer.answer(in: text) == nil)
    }
}
