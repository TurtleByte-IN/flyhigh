import Clocks
import CoreGraphics
import Model
import Testing

@testable import FlyHighBench

@Suite struct BenchCommandTests {
    @Test func readsTheThreeCommands() throws {
        #expect(try BenchCommand(line: "move 120,340") == .move(CGPoint(x: 120, y: 340)))
        #expect(try BenchCommand(line: "click") == .click)
        #expect(try BenchCommand(line: "text hello there") == .text("hello there"))
    }

    @Test func writesWhatItReads() throws {
        for command in [BenchCommand.move(CGPoint(x: 7, y: 9)), .click, .text("fly 3")] {
            #expect(try BenchCommand(line: command.line) == command)
        }
    }

    @Test(arguments: ["", "move", "move 1", "move 1,2,3", "move a,b", "click now", "text", "text ", "scroll 3"])
    func refusesALineItCannotRead(line: String) {
        #expect(throws: BenchCommand.Unreadable(line: line)) { try BenchCommand(line: line) }
    }
}

@Suite struct BenchOptionsTests {
    @Test func defaultsToTwentyRunsAndNoModelDelay() throws {
        let options = try BenchOptions.parse([])
        #expect(options.runs == 20)
        #expect(options.standInFirstTokenMs == 0)
        #expect(options.standInCommandGapMs == 0)
    }

    @Test func readsEveryOption() throws {
        let options = try BenchOptions.parse([
            "--runs", "5", "--warmups", "0", "--first-token-ms", "250", "--command-gap-ms", "12.5",
            "--output", "out.json", "--fixture", "/tmp/fixture", "--capture",
        ])
        var expected = BenchOptions()
        expected.runs = 5
        expected.warmups = 0
        expected.standInFirstTokenMs = 250
        expected.standInCommandGapMs = 12.5
        expected.output = "out.json"
        expected.fixture = "/tmp/fixture"
        expected.capture = true
        #expect(options == expected)
    }

    @Test(arguments: [["--runs"], ["--runs", "0"], ["--runs", "-1"], ["--first-token-ms", "soon"], ["--fast"]])
    func refusesBadArguments(arguments: [String]) {
        #expect(throws: BenchOptions.UsageError.self) { try BenchOptions.parse(arguments) }
    }
}

@Suite struct BenchStandInEngineTests {
    @Test func repliesWithItsScriptInOrderAfterTheDelaysAsked() async throws {
        let engine = BenchStandInEngine(
            script: ["move 1,2", "click", "text hi"],
            firstTokenDelay: .milliseconds(40),
            commandGap: .milliseconds(20)
        )
        let asked = Instant.now
        var arrivals: [(line: String, ms: Double)] = []
        for try await case .commandLine(let line) in engine.respond(to: TurnInput(instruction: "anything")) {
            arrivals.append((line, Instant.now.milliseconds(since: asked)))
        }
        #expect(arrivals.map(\.line) == ["move 1,2", "click", "text hi"])
        #expect(arrivals[0].ms >= 40)
        #expect(arrivals[2].ms >= 80)
    }
}

@Suite struct BenchReportTests {
    @Test func summarisesEveryClickNotTheRunMeans() {
        let runs = [
            RunRecord(run: 1, ms: [Span.clickToAck.rawValue: 2, Span.total.rawValue: 10], actions: [
                ActionRecord(command: "click", postToAckMs: 1),
                ActionRecord(command: "text", postToAckMs: 9),
                ActionRecord(command: "click", postToAckMs: 3),
            ]),
            RunRecord(run: 2, ms: [Span.clickToAck.rawValue: 6, Span.total.rawValue: 30], actions: [
                ActionRecord(command: "click", postToAckMs: 5),
                ActionRecord(command: "click", postToAckMs: 7),
            ]),
        ]
        let report = BenchReport(
            startedAt: .now,
            host: .init(machine: "test", system: "test", framePixelWidth: 1, framePixelHeight: 1),
            options: BenchOptions(),
            runs: runs
        )
        #expect(report.summary[Span.clickToAck.rawValue] == Summary(of: [1, 3, 5, 7]))
        #expect(report.summary[Span.total.rawValue] == Summary(of: [10, 30]))
        #expect(report.summary[Span.captureToReady.rawValue] == nil)
    }
}
