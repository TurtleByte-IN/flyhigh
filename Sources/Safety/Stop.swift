import Clocks
import Synchronization

/// Why FlyHigh stopped everything.
public enum StopReason: Sendable, Equatable, CaseIterable {
    /// Escape was pressed twice within a second.
    case escapePressedTwice
    case stopShortcut
    case stopButton
    /// The user said "stop" while a task ran.
    case spoken
}

/// The single place that says whether FlyHigh may keep acting.
public protocol StopSwitch: Sendable {
    /// `nil` while FlyHigh may act.
    var stopped: StopReason? { get }
    func stop(_ reason: StopReason)
}

/// FlyHigh's stop switch. Once stopped it stays stopped, with the first reason, until `reset()`.
///
/// Whoever acts asks `stopped` before every input it posts. Whoever must react at once (release
/// held keys, cancel the model's reply) passes `onStop`.
public final class StopControl: StopSwitch {
    /// Two presses of Escape this close together stop everything.
    public static let escapeWindowMilliseconds = 1000.0

    private struct State {
        var reason: StopReason?
        var lastEscape: Instant?
    }

    private let state = Mutex(State())
    private let onStop: (@Sendable (StopReason) -> Void)?

    /// - Parameter onStop: called once per stop, on the thread that stopped, before `stop` returns.
    public init(onStop: (@Sendable (StopReason) -> Void)? = nil) {
        self.onStop = onStop
    }

    public var stopped: StopReason? {
        state.withLock { $0.reason }
    }

    public func stop(_ reason: StopReason) {
        let isFirst = state.withLock { state in
            guard state.reason == nil else { return false }
            state.reason = reason
            state.lastEscape = nil
            return true
        }
        if isFirst { onStop?(reason) }
    }

    /// Tells the switch the user pressed Escape. Returns `true` when this press was the second
    /// within `escapeWindowMilliseconds`, which stops everything. A press that comes later than
    /// that starts a new pair.
    @discardableResult
    public func escapePressed(at time: Instant) -> Bool {
        let isSecond = state.withLock { state in
            if let last = state.lastEscape, time >= last,
               time.milliseconds(since: last) <= Self.escapeWindowMilliseconds {
                state.lastEscape = nil
                return true
            }
            state.lastEscape = time
            return false
        }
        if isSecond { stop(.escapePressedTwice) }
        return isSecond
    }

    /// Lets FlyHigh act again: the user started a new task.
    public func reset() {
        state.withLock { $0 = State() }
    }
}
