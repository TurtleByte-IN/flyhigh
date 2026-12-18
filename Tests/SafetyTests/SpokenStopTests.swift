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

    @Test func onlyTheWordAloneIsAStopWithNothingToStop() {
        #expect(SpokenStop.isOnly("Stop."))
        #expect(!SpokenStop.isOnly("Stop the timer"))
        #expect(!SpokenStop.isOnly("..."))
    }

    @Test func whatACarriedOnRequestAddedIsWhatCounts() {
        #expect(SpokenStop.added(to: "Stop the timer", in: "Stop the timer and stop") == " and stop")
        #expect(SpokenStop.added(to: "Open notes", in: "Close notes") == "Close notes")
    }
}
