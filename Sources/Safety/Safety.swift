/// Rules about what FlyHigh may do, the stop control, and handing control back to the user.
///
/// Interface only: no rule is implemented yet.

/// An action FlyHigh is about to take, described for a rule to judge.
public struct ProposedAction: Sendable, Equatable {
    /// The command as the model wrote it.
    public var command: String
    /// The bundle identifier of the app the action lands in, when known.
    public var targetBundleIdentifier: String?

    public init(command: String, targetBundleIdentifier: String? = nil) {
        self.command = command
        self.targetBundleIdentifier = targetBundleIdentifier
    }
}

public enum Verdict: Sendable, Equatable {
    case allow
    /// Pause and let the user confirm first.
    case confirm(reason: String)
    case refuse(reason: String)
}

/// Decides whether an action may run.
public protocol SafetyRules: Sendable {
    func verdict(for action: ProposedAction) -> Verdict
}

/// Why FlyHigh stopped acting.
public enum StopReason: Sendable, Equatable {
    /// The user pressed stop.
    case userStopped
    /// The user moved the pointer or typed, taking over.
    case userTookOver
}

/// The single place that says whether FlyHigh may keep acting.
public protocol StopSwitch: Sendable {
    /// `nil` while FlyHigh may act.
    var stopped: StopReason? { get }
    func stop(_ reason: StopReason)
}
