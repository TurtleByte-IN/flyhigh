/// An action FlyHigh is about to take, described for the rules to judge.
///
/// Safety parses nothing: the loop builds this from a parsed command and from what Hands knows
/// about the element and the apps. Every field but `kind` may be missing; a missing field never
/// makes an action safer than a known one (see `LocalRules`).
public struct ProposedAction: Sendable, Equatable {
    public enum Kind: String, Sendable, CaseIterable {
        case pointerClick
        case pointerMove
        case pointerHold
        case keyPress
        case hotkey
        case typeText
        case scroll
        case openApp
        case other
    }

    public var kind: Kind
    /// The bundle identifier of the app the action is aimed at: the app under the point, the app
    /// that owns the element, or the app to open.
    public var targetBundleIdentifier: String?
    /// That app's name. For `openApp` this may be the name, bundle identifier or path the model
    /// wrote, when nothing resolved it.
    public var targetAppName: String?
    /// The accessibility role of the control the action lands on, as the live map gives it.
    public var targetRole: String?
    /// The control's name, in the user's language. Read from the screen, so untrusted.
    public var targetName: String?
    /// Whether the control is a password field. `nil` when not known.
    public var targetIsSecureField: Bool?
    /// Whether the window the action lands in has unsaved changes. `nil` when not known.
    public var windowHasUnsavedChanges: Bool?
    /// The text to type, with real line breaks.
    public var text: String?
    /// The chord as key names of the command grammar, modifiers that are being held included.
    public var keys: [String]?
    /// The bundle identifier of the app that has the keyboard.
    public var frontBundleIdentifier: String?
    /// Which part of the target app is showing, as Hands reports it (`ShowingPart.identifier`):
    /// for System Settings, the identifier of the selected page. `nil` when it could not be
    /// told; the app is then treated as showing its off-limits part.
    public var targetPart: String?
    /// The same for the app that has the keyboard.
    public var frontPart: String?
    /// The part the control acted on opens, as the live map gives it (`MapElement.opensPart`).
    /// `nil` when the control is not known to open one.
    public var opensPart: String?
    /// Which macOS permission prompts are on screen, as Hands reports it just before the action
    /// is judged. While one shows, or cannot be ruled out, every action is refused. Only Hands
    /// can know this, so an action that was never told counts as `none`; Hands itself answers
    /// `unknown`, never `none`, when it could not read the screen's windows.
    public var prompts: PromptsShowing
    /// What the action lands on in Notification Center, as Hands reports it: for a pointer
    /// action the notification under its point; for keys while Notification Center has the
    /// keyboard, the most doubtful of the notifications showing. `nil` when it was never told:
    /// an action in Notification Center is then refused.
    public var notification: NotificationLanding?

    public init(
        kind: Kind,
        targetBundleIdentifier: String? = nil,
        targetAppName: String? = nil,
        targetRole: String? = nil,
        targetName: String? = nil,
        targetIsSecureField: Bool? = nil,
        windowHasUnsavedChanges: Bool? = nil,
        text: String? = nil,
        keys: [String]? = nil,
        frontBundleIdentifier: String? = nil,
        targetPart: String? = nil,
        frontPart: String? = nil,
        opensPart: String? = nil,
        prompts: PromptsShowing = .none,
        notification: NotificationLanding? = nil
    ) {
        self.kind = kind
        self.targetBundleIdentifier = targetBundleIdentifier
        self.targetAppName = targetAppName
        self.targetRole = targetRole
        self.targetName = targetName
        self.targetIsSecureField = targetIsSecureField
        self.windowHasUnsavedChanges = windowHasUnsavedChanges
        self.text = text
        self.keys = keys
        self.frontBundleIdentifier = frontBundleIdentifier
        self.targetPart = targetPart
        self.frontPart = frontPart
        self.opensPart = opensPart
        self.prompts = prompts
        self.notification = notification
    }
}
