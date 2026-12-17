import Foundation

/// A program FlyHigh started and talks to over its standard input and output, one line at a
/// time. Only the Claude Code route uses one; every other provider is an HTTPS request.
protocol RunningProgram: Sendable {
    /// What the program printed, line by line, without the line breaks. Ends when the program
    /// closes its output, which is when it exits.
    var output: AsyncStream<String> { get }
    /// What the program wrote to its error output so far, at most a few thousand characters.
    var errorOutput: String { get }
    /// Sends one line. Throws when the program is gone.
    func write(_ line: Data) throws
    /// Stops the program now. Safe to call twice, and after it has exited.
    func stop()
}

/// Starts programs. The engine sees only this, so tests replay recorded output and start nothing.
protocol ProgramLauncher: Sendable {
    /// Starts a program that stays open for lines.
    func launch(_ executable: URL, arguments: [String], environment: [String: String], directory: URL) throws
        -> any RunningProgram
    /// Runs a program to its end and returns its exit status and what it printed.
    func run(_ executable: URL, arguments: [String]) async throws -> (status: Int32, output: String)
    /// Whether a file at this path can be run.
    func isExecutable(_ path: String) -> Bool
}

/// The real launcher: `Process`, with pipes.
///
/// A program started here cannot outlive FlyHigh. Its input is a pipe whose only writing end
/// FlyHigh holds, so when FlyHigh ends for any reason, a crash included, the program reads the
/// end of its input and exits. Claude Code 2.1.351 exits about half a second after its input
/// closes (measured on a Mac17,8, 17 December 2026).
struct SystemLauncher: ProgramLauncher {
    func launch(_ executable: URL, arguments: [String], environment: [String: String], directory: URL) throws
        -> any RunningProgram
    {
        try SystemProgram(executable, arguments: arguments, environment: environment, directory: directory)
    }

    func run(_ executable: URL, arguments: [String]) async throws -> (status: Int32, output: String) {
        let process = Process()
        let output = Pipe()
        process.executableURL = executable
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                // What these commands print is far smaller than a pipe holds, so reading after
                // the program has ended cannot leave it blocked on a full pipe.
                process.terminationHandler = { process in
                    let data = (try? output.fileHandleForReading.readToEnd()) ?? Data()
                    continuation.resume(returning: (process.terminationStatus, String(decoding: data, as: UTF8.self)))
                }
                do {
                    try process.run()
                } catch {
                    process.terminationHandler = nil
                    continuation.resume(throwing: error)
                }
            }
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
    }

    func isExecutable(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && !isDirectory.boolValue
            && FileManager.default.isExecutableFile(atPath: path)
    }
}

final class SystemProgram: RunningProgram, Sendable {
    let output: AsyncStream<String>
    /// The program's process id, for tests that check nothing is left running.
    let processID: Int32

    private let process: SendableProcess
    private let input: Shared<FileHandle?>
    private let errors: Shared<Data>

    init(_ executable: URL, arguments: [String], environment: [String: String], directory: URL) throws {
        let process = Process()
        let (stdin, stdout, stderr) = (Pipe(), Pipe(), Pipe())
        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment
        process.currentDirectoryURL = directory
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr

        // Writing to a program that has gone must fail with an error, not end FlyHigh with
        // SIGPIPE. `F_SETNOSIGPIPE` says so for this one pipe (fcntl(2)).
        _ = fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)

        let (lines, continuation) = AsyncStream.makeStream(of: String.self)
        let pending = Shared(Data())
        stdout.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                // The end: the program closed its output.
                handle.readabilityHandler = nil
                continuation.finish()
                return
            }
            let whole: [Data] = pending.withLock { buffer in
                buffer.append(data)
                var found: [Data] = []
                while let end = buffer.firstIndex(of: 0x0A) {
                    found.append(Data(buffer[buffer.startIndex..<end]))
                    buffer = Data(buffer[(end + 1)...])
                }
                return found
            }
            for line in whole where !line.isEmpty { continuation.yield(String(decoding: line, as: UTF8.self)) }
        }
        let errors = Shared(Data())
        stderr.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            errors.withLock { if $0.count < 4096 { $0.append(data.prefix(4096 - $0.count)) } }
        }

        do {
            try process.run()
        } catch {
            stdout.fileHandleForReading.readabilityHandler = nil
            stderr.fileHandleForReading.readabilityHandler = nil
            continuation.finish()
            throw error
        }
        self.process = SendableProcess(process)
        self.processID = process.processIdentifier
        self.output = lines
        self.input = Shared(stdin.fileHandleForWriting)
        self.errors = errors
    }

    var errorOutput: String { errors.withLock { String(decoding: $0, as: UTF8.self) } }

    func write(_ line: Data) throws {
        try input.withLock { handle in
            guard let handle else { throw CocoaError(.fileWriteUnknown) }
            try handle.write(contentsOf: line + [0x0A])
        }
    }

    func stop() {
        // Closing the input is the polite end; the signal is the prompt one. A program that
        // ignores both for a second is killed.
        input.withLock { handle in
            try? handle?.close()
            handle = nil
        }
        guard process.value.isRunning else { return }
        process.value.terminate()
        let (id, process) = (processID, process)
        Task.detached {
            try? await Task.sleep(for: .seconds(1))
            if process.value.isRunning { kill(id, SIGKILL) }
        }
    }

    deinit { stop() }
}

/// `Process` is not marked Sendable in every SDK this builds with. It is used here only through
/// `terminate` and `isRunning`, which are safe from any thread.
private struct SendableProcess: @unchecked Sendable {
    let value: Process
    init(_ value: Process) { self.value = value }
}

/// A value behind a lock that closures can share. `Mutex` itself cannot be captured.
final class Shared<Value>: @unchecked Sendable {
    private var value: Value
    private let lock = NSLock()

    init(_ value: Value) { self.value = value }

    func withLock<Result>(_ body: (inout Value) throws -> Result) rethrows -> Result {
        lock.lock()
        defer { lock.unlock() }
        return try body(&value)
    }
}
