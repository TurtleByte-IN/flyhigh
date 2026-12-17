import FixtureWire
import Foundation

/// The fixture app, running as a child of the bench.
@MainActor
final class FixtureProcess {
    typealias Events = AsyncThrowingStream<FixtureEvent, any Error>

    let events: Events
    private let continuation: Events.Continuation
    private let process = Process()
    private let standardInput = Pipe()

    /// - Parameter behind: open the window behind every other, without taking the keyboard.
    init(executable: URL, focusField: Bool = false, behind: Bool = false) throws {
        let output = Pipe()
        process.executableURL = executable
        process.arguments = ["--exit-with-parent"] + (focusField ? ["--focus-field"] : []) + (behind ? ["--behind"] : [])
        process.standardOutput = output
        process.standardInput = standardInput
        (events, continuation) = Events.makeStream()
        do {
            try process.run()
        } catch {
            throw BenchError("could not start the fixture app at \(executable.path): \(error.localizedDescription)")
        }

        let handle = output.fileHandleForReading
        let continuation = continuation
        let reader = Task.detached {
            do {
                let decoder = JSONDecoder()
                for try await line in handle.bytes.lines {
                    continuation.yield(try decoder.decode(FixtureEvent.self, from: Data(line.utf8)))
                }
                continuation.finish(throwing: BenchError("the fixture app exited"))
            } catch {
                continuation.finish(throwing: error)
            }
        }
        continuation.onTermination = { _ in reader.cancel() }
    }

    /// Whether the fixture's window takes the keyboard, as of the last event read.
    private(set) var isActive = false

    var processID: Int32 { process.processIdentifier }

    /// The next event `matches` accepts, skipping the others. Throws when another app takes the
    /// keyboard from the fixture: what the bench types next would land in that app.
    func next(
        from iterator: inout Events.Iterator,
        within timeout: Duration,
        expecting what: String,
        where matches: (FixtureEvent) -> Bool
    ) async throws -> FixtureEvent {
        let continuation = continuation
        let watchdog = Task {
            try await Task.sleep(for: timeout)
            continuation.finish(throwing: BenchError("the fixture app did not report \(what) within \(timeout)"))
        }
        defer { watchdog.cancel() }
        while let event = try await iterator.next(isolation: MainActor.shared) {
            if case .active(let active, _) = event {
                if isActive, !active {
                    throw BenchError("another app took the keyboard from the fixture; keep your hands off and run again")
                }
                isActive = active
            }
            if matches(event) { return event }
        }
        throw BenchError("the fixture app stopped reporting before \(what)")
    }

    var processIdentifier: Int32 { process.processIdentifier }

    func terminate() {
        process.terminate()
    }
}

struct BenchError: Error, CustomStringConvertible {
    let description: String

    init(_ description: String) {
        self.description = description
    }
}
