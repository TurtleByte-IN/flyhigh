import Safety
import Testing

@Suite struct SpokenStopTests {
    @Test(arguments: ["stop", "Stop.", "no, STOP that", "wait—stop!", "Stöp"])
    func theWordAnywhereStops(text: String) {
        #expect(SpokenStop.matches(text))
    }

    @Test(arguments: ["stopwatch", "unstoppable", "nonstop", "Open Safari", ""])
    func theWordInsideAnotherDoesNot(text: String) {
        #expect(!SpokenStop.matches(text))
    }

    /// As a person says it in their own language, the way Hearing writes it.
    @Test(arguments: [
        "Arrêter tout de suite", "arreter", "Bitte stoppen!", "Stopp", "Detener", "Interrompi", "Parar agora",
        "Остановить", "durdur", "रोकें", "Dừng lại", "停止して", "请停止", "หยุดเดี๋ยวนี้", "중단해",
    ])
    func theWordInTheUsersLanguageStops(text: String) {
        #expect(SpokenStop.matches(text))
    }

    @Test(arguments: ["Ouvre Safari", "Öffne die Notizen", "Abre el correo", "メールを開いて", "打开邮件", "stoppenden"])
    func ordinaryWordsInOtherLanguagesDoNot(text: String) {
        #expect(!SpokenStop.matches(text))
    }

    struct Said: Sendable, CustomTestStringConvertible {
        let language: String
        let words: [String]
        var testDescription: String { language }
    }

    /// Each Indian language Hearing transcribes, in its own script and as Hearing writes it,
    /// in Latin letters.
    static let indian: [Said] = [
        Said(language: "Hindi", words: ["रुको", "रोको!", "Ruko.", "Rugo", "Roko, roko", "Rokiye"]),
        Said(language: "Bengali", words: ["থামো", "থামান", "Thaamu", "thamo"]),
        Said(language: "Gujarati", words: ["રોકો", "અટકો", "Roko", "atako"]),
        Said(language: "Kannada", words: ["ನಿಲ್ಲಿಸಿ", "ನಿಲ್ಲು", "nillu"]),
        Said(language: "Kashmiri", words: ["Ruko.", "Roko"]),
        Said(language: "Maithili", words: ["Rugo", "Roko"]),
        Said(language: "Malayalam", words: ["നിർത്തുക", "നിര്\u{200d}ത്തുക", "nirttuka"]),
        Said(language: "Marathi", words: ["थांबा", "थांबवा", "Tamba.", "Thambava."]),
        Said(language: "Nepali", words: ["रोक्नुहोस्", "रोक"]),
        Said(language: "Odia", words: ["ରୋକନ୍ତୁ"]),
        Said(language: "Punjabi", words: ["ਰੋਕੋ", "ਰੁਕੋ", "ਰੁਕ", "ruk"]),
        Said(language: "Tamil", words: ["நிறுத்து", "நிறுத்துங்கள்", "ஸ்டாப்", "நில்", "nirutthi", "niruththungal"]),
        Said(language: "Telugu", words: ["ఆపు", "ఆపండి", "ఆపివేయి", "ఆపివేయండి"]),
        Said(language: "Urdu", words: ["روکیں", "Ruko", "Roko"]),
    ]

    @Test(arguments: indian)
    func theWordInAnIndianLanguageStops(said: Said) {
        for text in said.words {
            #expect(SpokenStop.matches(text), "\(said.language): \(text)")
            #expect(SpokenStop.isOnly(text), "\(said.language): \(text)")
        }
    }

    /// What Hearing wrote for ordinary requests in these languages, and words left out because
    /// commands use them.
    @Test(arguments: [
        "Kripaya mail kholiye aur aaj ka sandesh badh lie.",
        "onugraho kore meyer khulun ebong aajker bar kati porun",
        "Diabusei to minna nilayaththilirunthu indraiya seithiyaip padiyungal.",
        "खिड़की बंद करें", "Window band karo", "बस का टिकट बुक करो", "Set the value to nil", "Send it to apu",
        "Za rok", "Tamo je", "Call Rocco",
    ])
    func ordinaryIndianRequestsDoNotStop(text: String) {
        #expect(!SpokenStop.matches(text))
    }

    @Test func onlyTheWordAloneIsAStopWithNothingToStop() {
        #expect(SpokenStop.isOnly("Stop."))
        #expect(SpokenStop.isOnly("Stopp!"))
        #expect(SpokenStop.isOnly("停止。"))
        #expect(!SpokenStop.isOnly("Stop the timer"))
        #expect(!SpokenStop.isOnly("停止して"))
        #expect(!SpokenStop.isOnly("..."))
    }

    @Test func whatACarriedOnRequestAddedIsWhatCounts() {
        #expect(SpokenStop.added(to: "Stop the timer", in: "Stop the timer and stop") == " and stop")
        #expect(SpokenStop.added(to: "Open notes", in: "Close notes") == "Close notes")
    }
}
