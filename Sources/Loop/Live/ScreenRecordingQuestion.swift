import Capture
import Foundation
import Hands
import Safety

/// macOS's screen recording question ("… is requesting to bypass the system private window
/// picker"), as seen after a capture of FlyHigh's own: whether it came, and what FlyHigh then
/// knows of when macOS asks next (`ScreenRecordingReminder`). Used by setup's trial picture
/// and by the screen stream the loop opens while the question may be due (FLY-53, FLY-57).
public enum ScreenRecordingQuestion {
    /// The processes that draw the question, from Safety's list of the processes that ask.
    public static let hosts: Set<String> = Set(PermissionPrompts.hosts.filter { $0.asks == .systemAlert }
        .flatMap { [$0.bundleIdentifier.lowercased(), $0.processName.lowercased()] })

    /// The alerts on screen now, told by their process and frame.
    public static func alerts() -> Set<String> {
        guard case .showing(let windows) = PermissionPromptWatch.showingNow(hosts: hosts) else { return [] }
        return Set(windows.map { "\($0.processIdentifier) \($0.frame)" })
    }

    /// After a capture begun at `taken`, while `before` were the alerts on screen: waits until
    /// a new alert shows, for at most three seconds (it was listed within a second of the
    /// capture in the virtual Mac), and notes in the reminder whether macOS asked. Returns
    /// whether it did.
    public static func learn(before: Set<String>, taken: Date) async -> Bool {
        var asked = false
        for _ in 0..<30 {
            if !alerts().subtracting(before).isEmpty {
                asked = true
                break
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        var reminder = ScreenRecordingReminder(defaults: .standard)
        if asked { reminder.asked(at: taken) } else { reminder.checked(at: taken) }
        reminder.save(to: .standard)
        return asked
    }
}
