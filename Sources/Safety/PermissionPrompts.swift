/// A process whose windows are macOS asking the user for a permission, or may be.
public struct PermissionPromptHost: Sendable, Equatable {
    /// What a window of the process asks, as far as the process alone tells.
    public enum Asks: String, Sendable, CaseIterable {
        /// An alert a system service raised. It may ask for a permission or say something
        /// else; the process is the same for both, so every one counts as asking.
        case systemAlert
        /// Whether an app may use something private.
        case privacy
        /// Whether an app may control this Mac.
        case accessibility
        /// Whether an app may know where this Mac is.
        case location
        /// The user's password or Touch ID.
        case password
        /// Whether to open something macOS cannot vouch for.
        case firstOpen
    }

    public let bundleIdentifier: String
    /// The name of the process's executable, for a window owner reported without an identifier.
    public let processName: String
    public let asks: Asks
}

/// Which permission prompts are on screen, as Hands reports it
/// (`Hands.PermissionPromptWatch.showingNow(hosts:)`).
public enum PromptsShowing: Sendable, Equatable {
    /// No process of `PermissionPrompts.hosts` has a window on screen.
    case none
    /// These processes do, each named by bundle identifier or, without one, by the name of its
    /// executable.
    case showing([String])
    /// The windows on screen could not be read, or one's owner could not be told.
    case unknown
}

/// The processes that show macOS's permission prompts: the only place the list is written.
///
/// Decided by Tilak on 17 December 2026: FlyHigh never answers a macOS permission prompt, for
/// itself or for another app. It refuses and tells the user to answer it. Unlike the off-limits
/// apps this is no entry the user can allow: `SafetySettings` has nothing that lifts it.
///
/// A prompt is told by the process that owns its window, never by its words: the words are
/// translated and any app can write the same ones, and the process is neither. The cost is
/// that a process which shows other alerts too has all of them treated as prompts.
///
/// Read on 17 December 2026 on a Mac running macOS 27.2.1, from the files named. No prompt was
/// raised to see its window: raising one takes the keyboard, which is not done in the user's
/// own session, and the check that raises each one in the virtual Mac is not written yet
/// (FLY-26). So which window belongs to which process is read from the programs, not seen.
/// - `com.apple.UserNotificationCenter` (`/System/Library/CoreServices/UserNotificationCenter.app`)
///   draws every `CFUserNotification`, "a simple dialog on the screen" with "up to three
///   ordinary buttons" that a process without windows asks for
///   (https://developer.apple.com/documentation/corefoundation/cfusernotification). The privacy
///   service `tccd` (`/System/Library/PrivateFrameworks/TCC.framework/Support/tccd`) asks this
///   way: it holds `Failed CFUserNotificationCreate(): status %d; service %{public}@ and
///   subject %{public}@` and the names of every service it guards, camera, microphone, screen
///   and system audio capture, input monitoring, automation of another app (`AppleEvents`),
///   files and folders, contacts, calendars, reminders, photos and Bluetooth among them. So do
///   `sysextd` (system extensions), `bluetoothd`, `replayd` (screen recording), `locationd`
///   and `syspolicyd`: each holds `CFUserNotification` calls.
/// - `com.apple.tcc.AuthorizationPromptService`
///   (`/System/Library/CoreServices/AuthorizationPromptService.app`) is the window `tccd` asks
///   for through its `AuthorizationPromptServiceClient`; the app holds `ALLOW_BUTTON_TITLE` and
///   `#DisclosurePromptWindow Allow button clicked`.
/// - `com.apple.accessibility.universalAccessAuthWarn`
///   (`UniversalAccess.framework/…/universalAccessAuthWarn.app`, started by
///   `/System/Library/LaunchAgents/com.apple.universalaccessAuthWarn.plist`) shows "would like
///   to control this computer using accessibility features".
/// - `com.apple.CoreLocationAgent` (`/System/Library/CoreServices/CoreLocationAgent.app`) shows
///   the location prompt.
/// - `com.apple.SecurityAgent` (`Security.framework/…/MachServices/SecurityAgent.bundle`) asks
///   for an administrator's name and password, and for the keychain's.
/// - `com.apple.LocalAuthentication.UIAgent`
///   (`LocalAuthentication.framework/Support/coreautha.bundle`) asks for Touch ID or the
///   password. It was running, with a window that was not on screen.
/// - `com.apple.coreservices.uiagent` (`/System/Library/CoreServices/CoreServicesUIAgent.app`)
///   asks before an app from the internet is opened the first time.
///
/// What has no prompt of its own: Full Disk Access is only switched on in Privacy & Security,
/// which is off limits as a part of System Settings (`OffLimitsParts`). A login item is added
/// without a question; macOS tells of it afterwards in a notification, and it is switched in
/// System Settings.
public enum PermissionPrompts {
    public static let hosts: [PermissionPromptHost] = [
        host("com.apple.UserNotificationCenter", "UserNotificationCenter", .systemAlert),
        host("com.apple.tcc.AuthorizationPromptService", "AuthorizationPromptService", .privacy),
        host("com.apple.accessibility.universalAccessAuthWarn", "universalAccessAuthWarn", .accessibility),
        host("com.apple.CoreLocationAgent", "CoreLocationAgent", .location),
        host("com.apple.SecurityAgent", "SecurityAgent", .password),
        host("com.apple.LocalAuthentication.UIAgent", "coreautha", .password),
        host("com.apple.coreservices.uiagent", "CoreServicesUIAgent", .firstOpen),
    ]

    private static func host(_ identifier: String, _ name: String, _ asks: PermissionPromptHost.Asks) -> PermissionPromptHost {
        PermissionPromptHost(bundleIdentifier: identifier, processName: name, asks: asks)
    }

    /// Lowercased bundle identifier or process name → the host.
    static let byName: [String: PermissionPromptHost] = {
        var table: [String: PermissionPromptHost] = [:]
        for host in hosts {
            table[host.bundleIdentifier.lowercased()] = host
            table[host.processName.lowercased()] = host
        }
        return table
    }()

    /// What Hands is told to look for: every host's bundle identifier and process name,
    /// lowercased.
    public static let hostNames: Set<String> = Set(byName.keys)

    // MARK: What the user is told

    static let answerItYourself = " FlyHigh never answers that for you: answer it yourself, and FlyHigh carries on once it is gone."

    static let unknownReason = "FlyHigh cannot tell whether macOS is asking for a permission, so it acts as if it were."
        + " FlyHigh never answers that for you: look at the screen, answer what is asked, and FlyHigh carries on."

    static func reason(for asks: PermissionPromptHost.Asks) -> String {
        let what = switch asks {
        case .systemAlert:
            "macOS is showing an alert that wants a decision, such as whether an app may use the camera, "
                + "the microphone, the screen or your files."
        case .privacy: "macOS is asking whether an app may use something private of yours."
        case .accessibility: "macOS is asking whether an app may control this Mac."
        case .location: "macOS is asking whether an app may know where this Mac is."
        case .password: "macOS is asking for your password or Touch ID."
        case .firstOpen: "macOS is asking whether to open something it cannot vouch for."
        }
        return what + answerItYourself
    }

    /// The sentence for the user while these prompts are showing, or `nil` when none is: what
    /// the loop shows when it stops for a prompt, and the reason of every refusal meanwhile.
    /// It names what is asked as far as the process tells, and never quotes the prompt.
    public static func reason(for showing: PromptsShowing) -> String? {
        switch showing {
        case .none: return nil
        case .unknown: return unknownReason
        case .showing(let names):
            for name in names {
                if let host = byName[name.lowercased()] { return reason(for: host.asks) }
            }
            // Told that a prompt shows, by a name that is not on the list.
            return unknownReason
        }
    }

    /// Why an action may not run because of a permission prompt, or `nil`.
    ///
    /// Every action is refused while a prompt is showing or cannot be ruled out: nothing is
    /// clicked underneath it and no key reaches it. An action aimed at a process that shows
    /// prompts, or made while one has the keyboard, is refused even when no prompt was reported.
    static func reason(blocking action: ProposedAction) -> String? {
        if let reason = reason(for: action.prompts) { return reason }
        for name in [action.targetBundleIdentifier, action.frontBundleIdentifier] {
            if let host = name.flatMap({ byName[$0.lowercased()] }) { return reason(for: host.asks) }
        }
        if let name = action.targetAppName, let host = byName[Wording.appName(name)] { return reason(for: host.asks) }
        return nil
    }
}
