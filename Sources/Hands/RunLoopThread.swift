import Foundation

/// A thread of Hands' own with a run loop. Accessibility observers and event taps deliver on a
/// run loop, and their work (messages to other apps) must never hold up the app's main thread.
final class RunLoopThread: @unchecked Sendable {
    // @unchecked: `runLoop` is written once, before `init` returns.
    private var runLoop: CFRunLoop!

    init(name: String) {
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread { [unowned self] in
            runLoop = CFRunLoopGetCurrent()
            // A run loop with no source returns at once; this port keeps it alive.
            let keepAlive = NSMachPort()
            RunLoop.current.add(keepAlive, forMode: .default)
            ready.signal()
            CFRunLoopRun()
        }
        thread.name = name
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
    }

    var isCurrent: Bool {
        CFRunLoopGetCurrent() === runLoop
    }

    /// Runs `work` on the thread, soon.
    func perform(_ work: @escaping @Sendable () -> Void) {
        CFRunLoopPerformBlock(runLoop, CFRunLoopMode.defaultMode.rawValue, work)
        CFRunLoopWakeUp(runLoop)
    }

    /// Runs `work` on the thread and waits for its result.
    func sync<T: Sendable>(_ work: @escaping @Sendable () -> T) -> T {
        if isCurrent { return work() }
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var result: T?
        perform {
            result = work()
            done.signal()
        }
        done.wait()
        return result!
    }

    /// Runs `work` on the thread once, `seconds` from now.
    func schedule(after seconds: Double, _ work: @escaping @Sendable () -> Void) {
        let timer = CFRunLoopTimerCreateWithHandler(nil, CFAbsoluteTimeGetCurrent() + seconds, 0, 0, 0) { _ in work() }
        CFRunLoopAddTimer(runLoop, timer, .defaultMode)
    }

    func add(_ source: CFRunLoopSource) {
        CFRunLoopAddSource(runLoop, source, .defaultMode)
    }

    func remove(_ source: CFRunLoopSource) {
        CFRunLoopRemoveSource(runLoop, source, .defaultMode)
    }

    func stop() {
        CFRunLoopStop(runLoop)
    }
}
