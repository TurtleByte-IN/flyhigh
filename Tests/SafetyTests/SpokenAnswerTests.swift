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

    struct Answers: Sendable, CustomTestStringConvertible {
        let language: String
        let yes: [String]
        let no: [String]
        var testDescription: String { language }
    }

    /// Each Indian language Hearing transcribes, in its own script and as Hearing writes it,
    /// in Latin letters. A phrase of them alone is all answer.
    static let indian: [Answers] = [
        Answers(language: "Hindi", yes: ["हां", "हाँ", "Hanji."], no: ["नहीं", "Nahin.", "nahi"]),
        Answers(language: "Bengali", yes: ["হ্যাঁ"], no: ["না"]),
        Answers(language: "Gujarati", yes: ["હા"], no: ["ના", "નહીં", "નથી", "nathi"]),
        Answers(language: "Kannada", yes: ["ಹೌದು", "haudu"], no: ["ಇಲ್ಲ", "Ila."]),
        Answers(language: "Kashmiri", yes: ["آ"], no: ["نع"]),
        Answers(language: "Maithili", yes: ["हाँ"], no: ["नहीं", "Nahin"]),
        Answers(language: "Malayalam", yes: ["ഉവ്വ്", "അതെ", "ശരി"], no: ["ഇല്ല", "അല്ല", "വേണ്ട", "illa"]),
        Answers(language: "Marathi", yes: ["होय", "हो", "Ho.", "hoy"], no: ["नाही", "नको", "Nako."]),
        Answers(language: "Nepali", yes: ["हो"], no: ["होइन", "नाई", "अहँ", "हुन्न", "hoina"]),
        Answers(language: "Odia", yes: ["ହଁ"], no: ["ନା", "ନାହିଁ"]),
        Answers(language: "Punjabi", yes: ["ਹਾਂ"], no: ["ਨਹੀਂ"]),
        Answers(
            language: "Tamil", yes: ["ஆம்", "ஆமாம்", "amam"],
            no: ["இல்லை", "வேண்டாம்", "அல்ல", "illai", "Inley.", "vendaam"]),
        Answers(
            language: "Telugu", yes: ["అవును", "ఔను", "Avunu.", "aunu"],
            no: ["కాదు", "లేదు", "వద్దు", "kadhu", "ledhu", "vadhu"]),
        Answers(language: "Urdu", yes: ["ہاں"], no: ["نہیں", "نہ", "نا"]),
    ]

    @Test(arguments: indian)
    func anIndianLanguageAnswers(answers: Answers) {
        for text in answers.yes {
            #expect(SpokenAnswer.answer(in: text) == .yes, "\(answers.language): \(text)")
            #expect(SpokenAnswer(text) == .yes, "\(answers.language): \(text)")
        }
        for text in answers.no {
            #expect(SpokenAnswer.answer(in: text) == .no, "\(answers.language): \(text)")
            #expect(SpokenAnswer(text) == .no, "\(answers.language): \(text)")
        }
    }

    /// A yes that is also "is", "today" or "come" counts only on its own; inside a request it
    /// answers nothing. Left-out words answer nothing anywhere.
    @Test(arguments: [
        "Ye kya ho raha hai", "यह क्या हो रहा है", "Abre el correo de hoy", "یہاں آ جاؤ", "Ho mandato la mail",
        "Nai file banao", "Na stole", "Ha ha", "Aam lao", "Alla stazione", "La venta de hoy", "Huh?", "Um",
        "Kripaya mail kholiye aur aaj ka sandesh badh lie.",
    ])
    func wordsCommonInRequestsAnswerNothing(text: String) {
        #expect(SpokenAnswer.answer(in: text) == nil)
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
