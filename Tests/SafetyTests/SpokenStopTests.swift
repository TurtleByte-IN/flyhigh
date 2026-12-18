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
