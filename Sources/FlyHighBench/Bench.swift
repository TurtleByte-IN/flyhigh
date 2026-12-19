import Capture
import Clocks
import CoreGraphics
import FixtureWire
import Foundation
import Hands
import Model

/// The speed bench. One run is one turn of the loop FlyHigh will run for real:
///
/// 1. the pointer goes home, which changes the screen;
/// 2. the frame showing that is captured (ScreenCaptureKit, real);
/// 3. a stand-in model replies with a script after delays you choose;
/// 4. each command is executed as it arrives (real input into the fixture app);
/// 5. the fixture app says when it handled each input.
@main
@MainActor
struct Bench {
    static func main() {
        let arguments = Array(CommandLine.arguments.dropFirst())
        Task {
            await execute(arguments)
            exit(0)
        }
        // AppKit must dispatch mouse events to the hover control, so the overlay bench runs
        // AppKit's own event loop. The other benches run the main thread's run loop, which
        // drains the main queue on the main thread. Never `dispatchMain()` here: it ends the
        // main thread and hands the main queue to another one, and AppKit then refuses to
        // make the capture bench's window (FLY-48).
        if arguments.first == "overlay", !arguments.contains("--help") {
            OverlayBench.runEventLoop()
        } else {
            CFRunLoopRun()
        }
    }

    private static func execute(_ arguments: [String]) async {
        let model = arguments.first == "model"
        do {
            if arguments.first == "overlay", !arguments.contains("--help") {
                if arguments.dropFirst().first == "preview" {
                    try await OverlayBench.preview(arguments.dropFirst(2).first)
                } else {
                    try await OverlayBench.run(options: BenchOptions.parse(Array(arguments.dropFirst())))
                }
                return
            }
            if model {
                try await ModelBench.run(Array(arguments.dropFirst()))
                return
            }
            if arguments.first == "safety" {
                try SafetyBench.run(Array(arguments.dropFirst()))
                return
            }
            if arguments.first == "hands" {
                if arguments.contains("--help") { return print(HandsBench.usage) }
                return try await HandsBench.run(Array(arguments.dropFirst()))
            }
            if arguments.first == "hearing" {
                try await HearingBench.run(Array(arguments.dropFirst()))
                return
            }
            if arguments.first == "live" {
                try await LiveBench.run(Array(arguments.dropFirst()))
                return
            }
            if arguments.first == "aim" {
                try await AimBench.run(Array(arguments.dropFirst()))
                return
            }
            if arguments.first == "bar" {
                if arguments.contains("--help") { return print(BarBench.usage) }
                return try await BarBench.run(Array(arguments.dropFirst()))
            }
            if arguments.first == "stalls" {
                if arguments.contains("--help") { return print(StallBench.usage) }
                return try await StallBench.run(Array(arguments.dropFirst()))
            }
            if arguments.first == "loop" {
                try await LoopBench.run(Array(arguments.dropFirst()))
                return
            }
            if arguments.contains("--help") {
                print(BenchOptions.usage)
                return
            }
            let options = try BenchOptions.parse(arguments)
            if options.capture {
                try await CaptureBench.run(options)
            } else {
                try await run(options)
            }
        } catch let error as BenchOptions.UsageError {
            let usage = model ? ModelBench.Options.usage : arguments.first == "safety" ? SafetyBench.usage : BenchOptions.usage
            fail("\(error)\n\n\(usage)", code: 64)
        } catch {
            fail("flyhigh-bench: \(error)", code: 1)
        }
    }

    private static func fail(_ message: String, code: Int32) -> Never {
        FileHandle.standardError.write(Data((message + "\n").utf8))
        exit(code)
    }

    private static func run(_ options: BenchOptions) async throws {
        guard ScreenRecordingPermission.isGranted else {
            throw BenchError("""
                the app you run this from needs the Screen Recording permission.
                Grant it at \(ScreenRecordingPermission.settingsURL.absoluteString)
                """)
        }
        guard AccessibilityPermission.canPostEvents else {
            throw BenchError("""
                the app you run this from needs the Accessibility permission.
                Grant it at \(AccessibilityPermission.settingsURL.absoluteString)
                """)
        }

        let startedAt = Date()
        let fixtureURL = options.fixture.map { URL(fileURLWithPath: $0) }
            ?? Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("flyhigh-fixture")
        guard let fixtureURL else { throw BenchError("could not work out where the fixture app is; pass --fixture") }

        let fixture = try FixtureProcess(executable: fixtureURL)
        defer { fixture.terminate() }
        var events = fixture.events.makeAsyncIterator()
        let ready = try await fixture.next(from: &events, within: .seconds(10), expecting: "its window") {
            if case .ready = $0 { true } else { false }
        }
        guard case .ready(let field, let button, let label) = ready else { fatalError("matched above") }
        let layout = Layout(field: field.center, button: button.center, home: label.center)

        let hands = try InputPoster()
        if !fixture.isActive {
            // Launched from a terminal, the fixture may open behind it. A click brings it forward;
            // typing before it has the keyboard would land in whatever app was in front.
            // The pointer goes back where it was once the click has arrived, as after every run.
            let users = hands.pointerLocation
            try hands.click(at: layout.home)
            _ = try await fixture.next(from: &events, within: .seconds(5), expecting: "that it has the keyboard") {
                if case .active(true, _) = $0 { true } else { false }
            }
            hands.putPointerBack(to: users)
        }
        let stream = try await ScreenStream.start()
        var turn = Turn(options: options, layout: layout, hands: hands, stream: stream, fixture: fixture)

        for warmup in 0..<options.warmups {
            _ = try await turn.run(number: -warmup, events: &events)
        }
        print(BenchReport.tableHeader)
        var runs: [RunRecord] = []
        for number in 1...options.runs {
            let record = try await turn.run(number: number, events: &events)
            print(BenchReport.tableRow(record))
            runs.append(record)
        }
        await stream.stop()

        let frame = stream.latestFrame
        let report = BenchReport(
            startedAt: startedAt,
            host: .current(framePixelWidth: frame?.pixelWidth ?? 0, framePixelHeight: frame?.pixelHeight ?? 0),
            options: options,
            runs: runs
        )
        print("")
        print(BenchReport.tableHeader)
        report.summaryRows.forEach { print($0) }

        let output = URL(fileURLWithPath: options.output ?? Self.defaultOutput(startedAt))
        try report.write(to: output)
        print("""

            \(options.runs) runs, \(options.warmups) warm-up. Milliseconds. click_to_ack_ms is the mean of \
            a run's two clicks in the rows, and every click in the summary.
            first_token_ms is the bench stand-in's delay (\(options.standInFirstTokenMs) ms asked), not a model.
            Raw runs: \(output.path)
            """)
    }

    private static func defaultOutput(_ date: Date) -> String {
        let stamp = date.formatted(.iso8601.timeSeparator(.omitted).dateSeparator(.omitted))
        return "bench-results/flyhigh-bench-\(stamp).json"
    }
}

/// Where the script points, in global display coordinates.
struct Layout {
    let field: CGPoint
    let button: CGPoint
    let home: CGPoint
}

@MainActor
struct Turn {
    let options: BenchOptions
    let layout: Layout
    let hands: InputPoster
    let stream: ScreenStream
    let fixture: FixtureProcess

    private static let patience = Duration.seconds(5)

    mutating func run(number: Int, events: inout FixtureProcess.Events.Iterator) async throws -> RunRecord {
        let text = "fly\(abs(number))"
        let script: [BenchCommand] = [
            .move(layout.field), .click, .text(text), .move(layout.button), .click,
        ]
        let engine = BenchStandInEngine(
            script: script.map(\.line),
            firstTokenDelay: .milliseconds(options.standInFirstTokenMs),
            commandGap: .milliseconds(options.standInCommandGapMs)
        )

        // This bench measures a real pointer move reaching the screen, so it borrows the Mac's
        // pointer for the run and puts it back where the user had it.
        let users = hands.pointerLocation
        defer { hands.putPointerBack(to: users) }
        let home = try hands.move(to: layout.home)
        let frame = try await stream.nextFrame(arrivingAfter: home.first, timeout: Self.patience)
        // The picture a model would be sent: the frame is ready when this exists.
        let still = try frame.encoded()

        let asked = Instant.now
        var firstToken: Instant?
        var pointer = layout.home
        var clicks: [PostedInput] = []
        var typed: PostedInput?
        var firstPost: Instant?
        for try await event in engine.respond(to: TurnInput(instruction: "Type \(text) and submit it")) {
            guard case .commandLine(let line) = event else { continue }
            if firstToken == nil { firstToken = .now }
            let posted: PostedInput
            switch try BenchCommand(line: line) {
            case .move(let point):
                pointer = point
                posted = try hands.move(to: point)
            case .click:
                posted = try hands.click(at: pointer)
                clicks.append(posted)
            case .text(let text):
                posted = try hands.type(text)
                typed = posted
            }
            if firstPost == nil { firstPost = posted.first }
        }
        guard let firstToken, let firstPost, let typed, clicks.count == 2 else {
            throw BenchError("the stand-in's script ended early")
        }

        let focusAck = try await ack("focus in the text field", &events) {
            if case .focus(let at) = $0 { at } else { nil }
        }
        let textAck = try await ack("the text \(text)", &events) {
            if case .text(text, let at) = $0 { at } else { nil }
        }
        let buttonAck = try await ack("the button press", &events) {
            if case .button(text, let at) = $0 { at } else { nil }
        }

        let actions = [
            ActionRecord(command: "click", postToAckMs: focusAck.milliseconds(since: clicks[0].first)),
            ActionRecord(command: "text", postToAckMs: textAck.milliseconds(since: typed.first)),
            ActionRecord(command: "click", postToAckMs: buttonAck.milliseconds(since: clicks[1].first)),
        ]
        let ms: [Span: Double] = [
            .moveToFrame: frame.arrived.milliseconds(since: home.first),
            .frameLead: frame.displayTime.milliseconds(since: frame.arrived),
            .captureToReady: still.ready.milliseconds(since: frame.arrived),
            .firstToken: firstToken.milliseconds(since: asked),
            .readyToStart: firstPost.milliseconds(since: still.ready),
            .execution: buttonAck.milliseconds(since: firstPost),
            .clickToAck: (actions[0].postToAckMs + actions[2].postToAckMs) / 2,
            .textToAck: actions[1].postToAckMs,
            .total: buttonAck.milliseconds(since: frame.arrived),
        ]
        return RunRecord(
            run: number,
            ms: Dictionary(uniqueKeysWithValues: ms.map { ($0.key.rawValue, $0.value) }),
            actions: actions
        )
    }

    private func ack(
        _ what: String, _ events: inout FixtureProcess.Events.Iterator, at: (FixtureEvent) -> Instant?
    ) async throws -> Instant {
        let event = try await fixture.next(from: &events, within: Self.patience, expecting: what) { at($0) != nil }
        guard let instant = at(event) else { fatalError("matched above") }
        return instant
    }
}

private extension CGRect {
    var center: CGPoint { CGPoint(x: midX, y: midY) }
}

private extension Duration {
    static func milliseconds(_ value: Double) -> Duration {
        .nanoseconds(Int64(value * 1_000_000))
    }
}
