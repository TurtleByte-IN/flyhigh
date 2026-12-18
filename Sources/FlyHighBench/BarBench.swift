import Clocks
import CoreGraphics
import Foundation
import Hands

/// The bar bench: how long FlyHigh's command bar takes to open from its shortcut (FLY-65).
///
/// FlyHigh must be running with its setup done and its command bar hidden. One run presses
/// Control+Space through Hands, times the bar from outside FlyHigh by asking the window server
/// when it lists the bar and when it holds it fully opaque, reads what FlyHigh noted of the same
/// opening (`flyhigh.app.barTimingLog`), and presses Control+Space again to close the bar. It
/// presses real keys and the bar takes the keyboard, so it runs only in the virtual Mac
/// (`make vm-test ARGS=bar-bench`).
@MainActor
enum BarBench {
    struct Options {
        var runs = 20
        /// Seconds between an opening's bar having gone and the next press.
        var pause = 1.0
        var log: String?
        var output: String?
    }

    static let usage = """
        Usage: flyhigh-bench bar [options]

        Times FlyHigh's command bar opening from its shortcut, Control+Space. FlyHigh must be
        running, set up, with the bar hidden. Presses real keys: only in the virtual Mac.

          --runs N       measured openings (default 20), after the first opening since FlyHigh
                         started, which is printed apart; 0 times the first opening alone
          --log PATH     the file FlyHigh notes each opening in: the value of its setting
                         flyhigh.app.barTimingLog. Without it, or with a FlyHigh that notes
                         nothing, only \(BarSpan.listed.rawValue) and \(BarSpan.opaque.rawValue) are timed
          --output PATH  where to write every opening as JSON
          --pause S      seconds from the bar having gone to the next press (default 1)

        Each span runs from the moment the shortcut's first key was posted:
        \(BarSpan.allCases.map { "  " + $0.rawValue }.joined(separator: "\n"))
        """

    static func parse(_ arguments: [String]) throws(BenchOptions.UsageError) -> Options {
        var options = Options()
        var rest = arguments[...]
        while let flag = rest.popFirst() {
            guard let value = rest.popFirst() else { throw BenchOptions.UsageError(description: "\(flag) needs a value") }
            switch flag {
            case "--runs":
                guard let runs = Int(value), runs >= 0 else {
                    throw BenchOptions.UsageError(description: "--runs needs a whole number, 0 or more")
                }
                options.runs = runs
            case "--log": options.log = value
            case "--output": options.output = value
            case "--pause":
                guard let pause = Double(value), pause >= 0 else {
                    throw BenchOptions.UsageError(description: "--pause needs a number of seconds")
                }
                options.pause = pause
            default: throw BenchOptions.UsageError(description: "unknown option \(flag)")
            }
        }
        return options
    }

    struct Report: Codable {
        let date: Date
        /// The first opening since FlyHigh started; `nil` when its first press did not open the bar.
        let first: [String: Double]?
        let runs: [[String: Double]]
        let summaries: [String: Summary]
    }

    static func run(_ arguments: [String]) async throws {
        var options = try parse(arguments)
        guard AccessibilityPermission.canPostEvents else {
            throw BenchError("the app you run this from needs the Accessibility permission to press the shortcut")
        }
        guard barAlpha() == nil else { throw BenchError("FlyHigh's command bar is open; the bench starts with it hidden") }
        let runner = try CommandRunner()

        // The first press may come before FlyHigh holds its shortcut: then it is pressed again,
        // and that opening is not the first one any more.
        var first: [String: Double]?
        for attempt in 1...3 {
            if let opening = try await open(runner, log: &options.log, pause: options.pause, required: attempt == 3) {
                first = attempt == 1 ? opening : nil
                break
            }
        }
        var runs: [[String: Double]] = []
        for _ in 0..<options.runs {
            guard let opening = try await open(runner, log: &options.log, pause: options.pause, required: true) else { continue }
            runs.append(opening)
        }

        var summaries: [String: Summary] = [:]
        for span in BarSpan.allCases {
            if let summary = Summary(of: runs.compactMap { $0[span.rawValue] }) { summaries[span.rawValue] = summary }
        }
        print("Command bar, Control+Space pressed → (ms), \(runs.count) openings")
        print("span".padding(toLength: 26, withPad: " ", startingAt: 0) + "     p50      p95      min      max    first")
        for span in BarSpan.allCases {
            let summary = summaries[span.rawValue]
            let measured = first?[span.rawValue]
            guard summary != nil || measured != nil else { continue }
            let cells = [summary?.p50, summary?.p95, summary?.min, summary?.max, measured].map(cell)
            print(span.rawValue.padding(toLength: 26, withPad: " ", startingAt: 0) + cells.joined())
        }
        if options.log == nil { print("FlyHigh noted nothing: only the window server's spans were timed.") }
        if let output = options.output {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(Report(date: Date(), first: first, runs: runs, summaries: summaries))
                .write(to: URL(fileURLWithPath: output))
        }
    }

    private static func cell(_ value: Double?) -> String {
        (value.map { String(format: "%.1f", $0) } ?? "-").leftPadded(to: 9)
    }

    /// One opening: presses the shortcut, times the bar, closes it and waits until it has gone
    /// and FlyHigh has stood down. `nil` when the bar did not open and `required` is false.
    /// `log` is cleared when FlyHigh noted nothing of the opening.
    private static func open(
        _ runner: CommandRunner, log: inout String?, pause: Double, required: Bool
    ) async throws -> [String: Double]? {
        let outcome = await runner.run(line: "press ctrl+space")
        guard outcome.succeeded, let press = outcome.started else {
            throw BenchError("Control+Space could not be pressed: \(outcome.failure?.message ?? "no input was posted")")
        }
        var listed: Instant?
        var opaque: Instant?
        var last: Double?
        while opaque == nil, Instant.now.milliseconds(since: press) < 10_000 {
            last = barAlpha()
            let now = Instant.now
            if last != nil, listed == nil { listed = now }
            if let last, last >= 1 { opaque = now }
            try await Task.sleep(for: .milliseconds(1))
        }
        guard let listed, let opaque else {
            if let last { throw BenchError("the command bar was listed but stayed at opacity \(last) for 10 seconds") }
            if listed != nil { throw BenchError("the command bar was listed, then went before it was fully opaque") }
            if required { throw BenchError("Control+Space did not open FlyHigh's command bar") }
            return nil
        }
        var spans = [
            BarSpan.listed.rawValue: listed.milliseconds(since: press),
            BarSpan.opaque.rawValue: opaque.milliseconds(since: press),
        ]
        if let path = log {
            // FlyHigh writes the line once the bar is fully drawn; it is told by its press.
            func noted() throws -> [String: UInt64]? {
                for line in lines(of: path) {
                    guard let marks = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: UInt64],
                          let pressed = marks[BarMark.hotKey.rawValue], pressed >= press.nanoseconds else { continue }
                    return marks
                }
                return nil
            }
            var marks = try noted()
            let asked = Instant.now
            while marks == nil, Instant.now.milliseconds(since: asked) < 10_000 {
                try await Task.sleep(for: .milliseconds(10))
                marks = try noted()
            }
            if let marks {
                for span in BarSpan.allCases {
                    guard let mark = span.mark, let nanoseconds = marks[mark.rawValue] else { continue }
                    spans[span.rawValue] = Instant(nanoseconds: nanoseconds).milliseconds(since: press)
                }
            } else {
                log = nil
            }
        }

        guard (await runner.run(line: "press ctrl+space")).succeeded else { throw BenchError("Control+Space could not be pressed to close the bar") }
        let closed = Instant.now
        while barAlpha() != nil {
            guard Instant.now.milliseconds(since: closed) < 10_000 else {
                throw BenchError("Control+Space did not close the command bar within 10 seconds")
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        // As a person would before pressing again; FlyHigh stands down its screen and engine.
        try await Task.sleep(for: .seconds(pause))
        return spans
    }

    private static func lines(of path: String) -> [String] {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").map(String.init)
    }

    /// The command bar's opacity as the window server holds it; `nil` while it is not listed.
    /// The window's name is given only to a caller that may record the screen.
    private static func barAlpha() -> Double? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        for window in list
        where window[kCGWindowOwnerName as String] as? String == "FlyHigh"
            && window[kCGWindowName as String] as? String == "FlyHigh command bar" {
            return (window[kCGWindowAlpha as String] as? NSNumber)?.doubleValue
        }
        return nil
    }
}

private extension String {
    func leftPadded(to width: Int) -> String {
        count >= width ? self : String(repeating: " ", count: width - count) + self
    }
}
