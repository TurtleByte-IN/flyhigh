@testable import Loop
import Testing

@Suite struct SpokenCorrectionTests {
    @Test(arguments: [
        "No, open Mail instead", "no the other one", "Non, ouvre Mail", "Nein, die andere", "Não, o outro",
        "Nee, die andere", "Нет, другой", "नहीं, दूसरा वाला", "いいえ、メールです", "아니요 다른 거", "否，打开邮件",
        "Nahin, Mail kholo", "না, অন্যটা", "Vendaam, Mail open pannu", "Kadhu, vere di",
    ])
    func whatStartsWithTheWordForNoCorrects(text: String) {
        #expect(SpokenCorrection.corrects(text))
    }

    /// In doubt, a new command: it waits its turn instead of changing the task.
    @Test(arguments: [
        "Open Mail", "Now open Mail", "Note this down", "Then say no to the invite", "", "Notizen öffnen",
        "Nai file banao", "Na otwartym pliku", "Mail kholo, nahin to der ho jayegi",
    ])
    func anythingElseIsANewCommand(text: String) {
        #expect(!SpokenCorrection.corrects(text))
    }
}
