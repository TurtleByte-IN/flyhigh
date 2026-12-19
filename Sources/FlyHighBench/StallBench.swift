import Capture
import Clocks
import Foundation

/// The stall bench (`flyhigh-bench stalls`): how often ScreenCaptureKit leaves the setting up
/// of a stream unanswered, and whether a fresh start right after it works (FLY-88).
///
/// It starts and stops streams one after another, each waiting for its first frame, while
/// `screencapture` recordings start and end beside it, as in the runs where stalls were seen
/// (AGENTS.md, "Seeing the screen"). After a start that is given up on
/// (`CaptureError.notAnswering`) it starts a fresh stream at once, as the task loop does, and
/// again after that if the fresh one fails too. It posts no input and opens no window, but
/// it records the screen over and over: run it in the virtual Mac.
@MainActor
enum StallBench {
    static let usage = """
        Usage: flyhigh-bench stalls [--starts N] [--minutes M] [--no-frames] [--no-recordings] [--output PATH]

          --starts N         streams to start at most (default 100000)
          --minutes M        stop after this long, whichever comes first (default 30)
          --no-frames        do not wait for each stream's first frame, only for those of the
                             fresh starts after a stall and of the ten starts after those
          --no-recordings    start no screencapture recordings beside the streams
          --output PATH      where to write each start and each stall as JSON
          --help             print this

        Prints one line per stall: which start, how long it was waited for, and for each fresh
        start after it whether it was answered, how long that took and whether a frame came.
        Ends with the count of starts, of stalls, of starts that sent no frame within 5 s, and
        of fresh starts that worked.
        """

    /// A start and what came of it.
    struct Start: Codable {
        var number: Int
        /// From asking for the stream to having it, or to giving up on it.
        var milliseconds: Double
        var answered: Bool
        var waitedForFrame: Bool
        /// From having the stream to its first frame; `nil` when none came within `patience`
        /// or none was waited for.
        var firstFrameMilliseconds: Double?
        var stopAnswered: Bool?
        /// The fresh starts made after this one was given up on, in order.
        var retries: [Start]?
    }

    private static let patience = Duration.seconds(5)

    static func run(_ arguments: [String]) async throws {
        var starts = 100_000
        var minutes = 30.0
        var frames = true
        var recordings = true
        var output: String?
        var rest = arguments[...]
        while let flag = rest.popFirst() {
            switch flag {
            case "--starts":
                guard let text = rest.popFirst(), let number = Int(text), number > 0 else {
                    throw BenchOptions.UsageError(description: "--starts needs a whole number above 0")
                }
                starts = number
            case "--minutes":
                guard let text = rest.popFirst(), let number = Double(text), number > 0 else {
                    throw BenchOptions.UsageError(description: "--minutes needs a number above 0")
                }
                minutes = number
            case "--no-frames": frames = false
            case "--no-recordings": recordings = false
            case "--output":
                guard let text = rest.popFirst() else { throw BenchOptions.UsageError(description: "--output needs a path") }
                output = text
            default: throw BenchOptions.UsageError(description: "unknown option \(flag)")
            }
        }
        guard ScreenRecordingPermission.isGranted else {
            throw BenchError("the app you run this from needs the Screen Recording permission")
        }

        let recorder = recordings ? Task.detached { await record() } : nil
        defer { recorder?.cancel() }

        let began = Instant.now
        var results: [Start] = []
        var stalls = 0
        // After a stall, the next starts wait for their frames too, whatever `frames` says.
        var watched = 0
        for number in 1...starts {
            guard Instant.now.milliseconds(since: began) < minutes * 60_000 else { break }
            var start = await attempt(number, waitingForFrame: frames || watched > 0)
            watched = max(watched - 1, 0)
            if !start.answered {
                stalls += 1
                var retries: [Start] = []
                // A fresh start at once, as the loop makes one; a second when that fails too.
                for _ in 1...2 {
                    let retry = await attempt(number, waitingForFrame: true)
                    retries.append(retry)
                    if retry.answered, retry.firstFrameMilliseconds != nil { break }
                }
                start.retries = retries
                watched = 10
                say(describe(start))
            } else if start.waitedForFrame, start.firstFrameMilliseconds == nil {
                say("start \(number) was answered and sent no frame within 5 s")
            }
            if number % 500 == 0 { say("\(number) starts, \(stalls) stalls") }
            results.append(start)
        }

        let noFrame = results.filter { $0.answered && $0.waitedForFrame && $0.firstFrameMilliseconds == nil }.count
        let retried = results.compactMap { $0.retries?.first }
        let firstWorked = retried.filter { $0.answered && $0.firstFrameMilliseconds != nil }.count
        let answered = results.filter(\.answered).map(\.milliseconds).sorted()
        say("""
            \(results.count) starts in \(Int(Instant.now.milliseconds(since: began) / 1000)) s, \
            recordings beside them: \(recordings ? "yes" : "no"), \
            waiting for each first frame: \(frames ? "yes" : "no")
            answered: p50 \(percentile(answered, 50)) ms, p95 \(percentile(answered, 95)) ms, slowest \(answered.last.map { String(format: "%.0f", $0) } ?? "-") ms
            stalls (not answered within 5 s): \(stalls)
            started but no frame within 5 s: \(noFrame) of \(results.filter { $0.answered && $0.waitedForFrame }.count) waited for
            fresh start right after a stall answered with a frame: \(firstWorked) of \(retried.count)
            """)
        if let output {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(results).write(to: URL(fileURLWithPath: output))
        }
    }

    /// Starts one stream, waits for its first frame when asked to, and stops it.
    private static func attempt(_ number: Int, waitingForFrame: Bool) async -> Start {
        let asked = Instant.now
        let stream: ScreenStream
        do {
            stream = try await ScreenStream.start(ScreenStream.Configuration(settings: CaptureSettings()))
        } catch {
            return Start(
                number: number, milliseconds: Instant.now.milliseconds(since: asked), answered: false,
                waitedForFrame: false
            )
        }
        let started = Instant.now
        let frame = waitingForFrame
            ? try? await stream.nextFrame(arrivingAfter: Instant(nanoseconds: 0), timeout: patience) : nil
        await stream.stop()
        return Start(
            number: number,
            milliseconds: started.milliseconds(since: asked),
            answered: true,
            waitedForFrame: waitingForFrame,
            firstFrameMilliseconds: frame.map { _ in Instant.now.milliseconds(since: started) },
            stopAnswered: stream.answers.stopCapture != nil
        )
    }

    /// A line out at once: the bench runs for long, behind a pipe.
    private static func say(_ text: String) {
        FileHandle.standardOutput.write(Data((text + "\n").utf8))
    }

    /// Records the screen for a second at a time, one recording after another, each ended
    /// after two seconds at most: on a still screen `screencapture` waits for a frame that
    /// does not come (FLY-75).
    private nonisolated static func record() async {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("flyhigh-stalls.mov").path
        while !Task.isCancelled {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            process.arguments = ["-x", "-V", "1", file]
            guard (try? process.run()) != nil else { return }
            for _ in 0..<20 where process.isRunning { try? await Task.sleep(for: .milliseconds(100)) }
            if process.isRunning { process.terminate() }
            process.waitUntilExit()
        }
    }

    private static func describe(_ start: Start) -> String {
        let retries = (start.retries ?? []).enumerated().map { index, retry in
            let frame = retry.firstFrameMilliseconds.map { String(format: "frame after %.0f ms", $0) } ?? "no frame"
            return "fresh start \(index + 1): " + (retry.answered ? String(format: "answered in %.0f ms, ", retry.milliseconds) + frame : "not answered")
        }
        return "stall at start \(start.number), given up after \(String(format: "%.0f", start.milliseconds)) ms; " + retries.joined(separator: "; ")
    }

    private static func percentile(_ sorted: [Double], _ p: Double) -> String {
        guard !sorted.isEmpty else { return "-" }
        let rank = max(Int((p / 100 * Double(sorted.count)).rounded(.up)) - 1, 0)
        return String(format: "%.0f", sorted[rank])
    }
}
