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

    @Test(arguments: ["Oui, envoie", "Ja", "Sí", "Да", "はい、送って", "是的", "हाँ", "Tak"])
    func aYesInTheUsersLanguage(text: String) {
        #expect(SpokenAnswer.answer(in: text) == .yes)
    }

    @Test(arguments: ["Non", "Nein, warte", "Нет", "いいえ", "不要发", "Não", "oui, non"])
    func aNoInTheUsersLanguage(text: String) {
        #expect(SpokenAnswer.answer(in: text) == .no)
    }

    @Test(arguments: ["Yes", "yes, yes.", "OK", "Oui", "Ja", "Sí", "Да", "はい", "是", "हाँ"])
    func allAnswerIsAYes(text: String) {
        #expect(SpokenAnswer(text) == .yes)
    }

    @Test(arguments: ["No", "Non!", "Nein", "Нет", "いいえ", "否"])
    func allAnswerIsANo(text: String) {
        #expect(SpokenAnswer(text) == .no)
    }

    /// Such a phrase is a command, or a correction, not an answer alone.
    @Test(arguments: ["Yes, and open Mail", "No, the other one", "Open notes", "", "okay go"])
    func anythingMoreIsNotAllAnswer(text: String) {
        #expect(SpokenAnswer(text) == nil)
    }
}
