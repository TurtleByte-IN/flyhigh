/// What the rules say about one action. A reason is a short plain sentence for the user to read
/// on screen; it never quotes text read from the screen.
public enum Verdict: Sendable, Equatable {
    case allow
    /// Wait this long first, so the user can stop it.
    case confirm(reason: String, milliseconds: Int)
    /// Sending a message: wait for the user's explicit yes, however long that takes. It never
    /// runs by itself, and the user's no leaves what was written unsent.
    case askToSend(reason: String)
    case refuse(reason: String)

    /// The longest pause a model's `confirm` line can ask for.
    public static let longestModelPauseMilliseconds = 60_000

    static let modelAskedReason = "FlyHigh asked for a pause before this step."

    /// This verdict after a model-written `confirm MILLISECONDS` line. The line can add a pause
    /// or lengthen one. It can never shorten or remove a pause, never lifts a refusal and never
    /// puts a deadline on a question before sending; `confirm cancel` changes nothing here.
    public func lengthened(byModelPause milliseconds: Int?) -> Verdict {
        guard let milliseconds, milliseconds > 0 else { return self }
        let asked = min(milliseconds, Self.longestModelPauseMilliseconds)
        switch self {
        case .allow: return .confirm(reason: Self.modelAskedReason, milliseconds: asked)
        case .confirm(let reason, let own): return .confirm(reason: reason, milliseconds: max(own, asked))
        case .askToSend, .refuse: return self
        }
    }
}

/// Decides whether an action may run.
public protocol SafetyRules: Sendable {
    func verdict(for action: ProposedAction) -> Verdict
}

extension SafetyRules {
    /// The verdict for an action the model guarded with a `confirm` line of that length.
    public func verdict(for action: ProposedAction, modelPauseMilliseconds: Int?) -> Verdict {
        verdict(for: action).lengthened(byModelPause: modelPauseMilliseconds)
    }
}
