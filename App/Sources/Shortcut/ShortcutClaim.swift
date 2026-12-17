/// How the app takes the shortcut when it starts, as steps over things that can be faked in a
/// test. See `ShortcutHandoff` for the agreement with the helper.
@MainActor
struct ShortcutClaim {
    /// Tries to register the shortcut. False when the system refuses.
    var hold: () -> Bool
    /// Whether the helper is running and says it holds the shortcut.
    var helperHolds: () -> Bool
    /// Tells the helper this app is taking the shortcut.
    var postClaim: () -> Void
    /// Ends a helper that does not answer. launchd starts it again, and it then finds the app
    /// running and holds nothing.
    var endHelper: () -> Void
    var pause: (_ seconds: Double) -> Void

    /// A helper lets go within a few milliseconds. One that has not after a second is stuck.
    static let step = 0.005
    static let stepsToWait = 200
    static let stepsAfterEnding = 100

    /// True when this app now holds the shortcut. False means another app holds it.
    func take() -> Bool {
        if hold() { return true }
        // Refused. Only our own helper is asked to let go; any other holder keeps it.
        guard helperHolds() else { return false }
        for step in 0..<Self.stepsToWait {
            // Said again every 100 ms, for a helper that was only just starting.
            if step % 20 == 0 { postClaim() }
            pause(Self.step)
            if hold() { return true }
            if !helperHolds() { return hold() }
        }
        endHelper()
        for _ in 0..<Self.stepsAfterEnding {
            pause(Self.step)
            if hold() { return true }
        }
        return false
    }
}
