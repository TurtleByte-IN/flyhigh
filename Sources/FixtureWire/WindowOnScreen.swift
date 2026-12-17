import CoreGraphics
import Foundation

/// Whether the window server has put a window on screen. AppKit returns from ordering a window
/// in before the window server has done it, and a click posted in that gap lands on whatever
/// is underneath. Bench tooling, never linked into the app.
public enum WindowOnScreen {
    /// The window never showed up in the window server's list.
    public struct TimedOut: Error, Equatable, CustomStringConvertible {
        public let timeout: Duration

        public var description: String {
            let seconds = Double(timeout.components.seconds) + Double(timeout.components.attoseconds) / 1e18
            return "the window server did not put the fixture's window on screen within \(seconds) seconds; "
                + "it needs a logged-in session with a display"
        }
    }

    /// The numbers of the windows of process `pid` that the window server lists as on screen.
    /// A window covered by others is still on screen. Empty outside a window server session
    /// (CGWindow.h: `CGWindowListCopyWindowInfo` "returns NULL if the caller is not running
    /// within a Quartz GUI session"). Needs no permission: only the number and the owner's
    /// process id are read.
    public static func windowNumbers(ownedBy pid: pid_t) -> Set<Int> {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        var numbers: Set<Int> = []
        for window in list where (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid {
            if let number = window[kCGWindowNumber as String] as? NSNumber { numbers.insert(number.intValue) }
        }
        return numbers
    }

    /// Returns once `isListed` says yes, asking again every `interval`. Throws `TimedOut` when
    /// it has not said yes by `timeout`; it is always asked at least once.
    public static func wait(
        timeout: Duration,
        every interval: Duration = .milliseconds(5),
        isolation: isolated (any Actor)? = #isolation,
        isListed: () -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while !isListed() {
            guard clock.now < deadline else { throw TimedOut(timeout: timeout) }
            try await clock.sleep(for: interval)
        }
    }
}
