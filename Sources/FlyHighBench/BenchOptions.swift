import Foundation

struct BenchOptions: Equatable, Codable {
    /// Measured runs.
    var runs = 20
    /// Runs made first and thrown away, so one-time costs do not land in the first measured run.
    var warmups = 1
    /// How long the stand-in model waits before its first command.
    var standInFirstTokenMs = 0.0
    /// How long the stand-in model waits between commands.
    var standInCommandGapMs = 0.0
    /// Where the raw runs are written. `nil` means a dated file under `bench-results/`.
    var output: String?
    /// The fixture app's executable. `nil` means the one built beside the bench.
    var fixture: String?
    /// Run the capture bench instead of the turn bench.
    var capture = false

    static let usage = """
        Usage: flyhigh-bench [options]
               flyhigh-bench model [options]    times real model providers; see model --help
               flyhigh-bench safety [--runs N]  times Safety's verdict; see safety --help
               flyhigh-bench overlay [options]  draws and types into the fixture without moving the mouse
               flyhigh-bench stalls [options]   how often screen capture stalls; see stalls --help

          --runs N              measured runs (default 20)
          --warmups N           unmeasured runs made first (default 1)
          --first-token-ms MS   stand-in model: delay before its first command (default 0)
          --command-gap-ms MS   stand-in model: delay between commands (default 0)
          --capture             measure screen capture alone: frame rate, encoding, bytes, idle cost
          --output PATH         where to write the raw runs as JSON
                                (default bench-results/flyhigh-bench-<time>.json)
          --fixture PATH        the fixture app's executable (default: beside this one)
          --help                print this

        The bench moves the pointer and types into its own fixture window. Keep your hands
        off the keyboard and pointer while it runs.
        """

    struct UsageError: Error, Equatable, CustomStringConvertible {
        let description: String
    }

    static func parse(_ arguments: [String]) throws(UsageError) -> BenchOptions {
        var options = BenchOptions()
        var rest = arguments[...]
        while let flag = rest.popFirst() {
            func value() throws(UsageError) -> String {
                guard let value = rest.popFirst() else { throw UsageError(description: "\(flag) needs a value") }
                return value
            }
            func count() throws(UsageError) -> Int {
                let text = try value()
                guard let number = Int(text), number >= 0 else {
                    throw UsageError(description: "\(flag) needs a whole number, got \(text)")
                }
                return number
            }
            func milliseconds() throws(UsageError) -> Double {
                let text = try value()
                guard let number = Double(text), number >= 0, number.isFinite else {
                    throw UsageError(description: "\(flag) needs milliseconds, got \(text)")
                }
                return number
            }
            switch flag {
            case "--runs":
                options.runs = try count()
                guard options.runs > 0 else { throw UsageError(description: "--runs needs at least 1") }
            case "--warmups": options.warmups = try count()
            case "--first-token-ms": options.standInFirstTokenMs = try milliseconds()
            case "--command-gap-ms": options.standInCommandGapMs = try milliseconds()
            case "--output": options.output = try value()
            case "--fixture": options.fixture = try value()
            case "--capture": options.capture = true
            default: throw UsageError(description: "unknown option \(flag)")
            }
        }
        return options
    }
}
