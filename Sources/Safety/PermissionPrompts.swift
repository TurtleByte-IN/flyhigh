/// A process whose windows are macOS asking the user for a permission, or may be.
public struct PermissionPromptHost: Sendable, Equatable {
    /// What a window of the process asks, as far as the process alone tells.
    public enum Asks: String, Sendable, CaseIterable {
        /// An alert a system service raised. It may ask for a permission or say something
        /// else; the process is the same for both, so every one counts as asking.
        case systemAlert
        /// Whether an app may use something private.
        case privacy
        /// Whether an app may control this Mac, record its screen or receive its keystrokes:
        /// the window that sends the user to Privacy & Security.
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

/// What an action lands on in Notification Center, as Hands reports it
/// (`Hands.NotificationsShowing.landing(at:)`).
public enum NotificationLanding: Sendable, Equatable {
    /// No notification: a widget, or the empty part of Notification Center. Not called `none`,
    /// which an optional of this type would take for "never told".
    case noNotification
    /// A notification that passes by itself: what apps post once they are allowed to.
    case ordinary
    /// A notification that stays until it is answered. macOS asks this way whether an app may
    /// send notifications, and tells this way that an app can run in the background.
    case mayAskPermission
    /// Notification Center could not be read.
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
/// Read on 17 December 2026 on a Mac running macOS 27.2.1, from the files named, and seen on
/// 18 December 2026 in the virtual Mac, macOS 26.6.2, where `make vm-test` raises each prompt
/// and reads it (`Scripts/vm-checks/permission-prompts`). What the virtual Mac showed is said
/// with each process. No prompt it raised belonged to a process that is not on this list.
/// - `com.apple.UserNotificationCenter` (`/System/Library/CoreServices/UserNotificationCenter.app`)
///   draws every `CFUserNotification`, "a simple dialog on the screen" with "up to three
///   ordinary buttons" that a process without windows asks for
///   (https://developer.apple.com/documentation/corefoundation/cfusernotification). The privacy
///   service `tccd` (`/System/Library/PrivateFrameworks/TCC.framework/Support/tccd`) asks this
///   way: it holds `Failed CFUserNotificationCreate(): status %d; service %{public}@ and
///   subject %{public}@`. Seen on macOS 26.6.2: the prompts for the camera, the microphone,
///   automation of another app, contacts, calendars, reminders, photos, Bluetooth and the
///   local network were all its windows. Not seen: files and folders, system audio and a
///   system extension, which the virtual Mac could not raise.
/// - `com.apple.tcc.AuthorizationPromptService`
///   (`/System/Library/CoreServices/AuthorizationPromptService.app`) is the window `tccd` asks
///   for through its `AuthorizationPromptServiceClient`; the app holds `ALLOW_BUTTON_TITLE` and
///   `#DisclosurePromptWindow Allow button clicked`.
/// - `com.apple.accessibility.universalAccessAuthWarn`
///   (`UniversalAccess.framework/…/universalAccessAuthWarn.app`, started by
///   `/System/Library/LaunchAgents/com.apple.universalaccessAuthWarn.plist`) shows "would like
///   to control this computer using accessibility features". Seen on macOS 26.6.2: it also
///   asks for screen recording ("would like to record this computer's screen and audio") and
///   input monitoring ("would like to receive keystrokes from any application"), which were
///   expected of `UserNotificationCenter`. Its window has no Allow: it opens System Settings.
/// - `com.apple.CoreLocationAgent` (`/System/Library/CoreServices/CoreLocationAgent.app`) shows
///   the location prompt. Seen on macOS 26.6.2.
/// - `com.apple.SecurityAgent` (`Security.framework/…/MachServices/SecurityAgent.bundle`) asks
///   for an administrator's name and password, and for the keychain's. Seen on macOS 26.6.2.
/// - `com.apple.LocalAuthentication.UIAgent`
///   (`LocalAuthentication.framework/Support/coreautha.bundle`) asks for Touch ID or the
///   password. Seen on macOS 26.6.2 asking for the password; the virtual Mac has no Touch ID.
///   After it was answered it kept a window that is not on screen, which does not count.
/// - `com.apple.coreservices.uiagent` (`/System/Library/CoreServices/CoreServicesUIAgent.app`)
///   asks before an app from the internet is opened the first time. Seen on macOS 26.6.2.
///
/// `com.apple.tcc.AuthorizationPromptService` was not seen: macOS 26.6.2 has no such app.
///
/// What has no prompt of its own: Full Disk Access is only switched on in Privacy & Security,
/// which is off limits as a part of System Settings (`OffLimitsParts`).
///
/// Two questions come as a notification instead, drawn by Notification Center
/// (`com.apple.notificationcenterui`), which draws every notification and the desktop widgets
/// and so always has windows on screen: whether an app may send notifications, and the notice
/// that an app can run in the background, which leads to Login Items. They are told from other
/// notifications by how they stay: see `notificationReason(for:)`.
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
        case .accessibility:
            "macOS is asking whether an app may control this Mac, record its screen or receive what you type."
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
        return notificationReason(for: action)
    }

    // MARK: Questions that come as a notification

    /// Notification Center, which draws every notification: what Hands is told to read
    /// (`Hands.NotificationWatch.showingNow(center:)`).
    public static let notificationCenter = "com.apple.notificationcenterui"

    /// Notification Center by the name of its executable and by its name on screen in English,
    /// folded as `Wording.appName` folds them.
    static let notificationCenterNames: Set<String> = ["notificationcenter", "notification center"]

    static let notificationAsksReason =
        "This notification stays until it is answered, so macOS may be asking for a permission with it,"
        + " such as whether an app may send notifications or run in the background."
        + " FlyHigh never answers that for you: answer it yourself."

    static let notificationUnknownReason =
        "FlyHigh cannot tell whether this notification is macOS asking for a permission, so it acts as if it were."
        + " FlyHigh never answers that for you: answer it yourself."

    /// Why an action may not run because of a notification, or `nil`.
    ///
    /// Seen on 18 December 2026 in the virtual Mac, macOS 26.6.2
    /// (`Scripts/vm-checks/permission-notifications`): the question whether an app may send
    /// notifications and the notice that an app can run in the background both had the
    /// accessibility subrole `AXNotificationCenterAlert`, and a notification an app posted had
    /// `AXNotificationCenterBanner`. Nothing else told them apart: the identifier is a random
    /// one in both, and the names of the buttons are translated. A subrole is not translated
    /// (https://developer.apple.com/documentation/appkit/nsaccessibility/subrole).
    ///
    /// So it is the kind that stays which is refused, and that costs something: an app whose
    /// notifications the user set to stay (System Settings > Notifications, "Alerts") looks
    /// the same, and FlyHigh leaves those to the user too. A notification that passes by
    /// itself, and a widget, stay usable.
    ///
    /// An action in Notification Center that was never told what it lands on is refused: it
    /// cannot be told, so it counts as a question. No setting lifts any of this.
    static func notificationReason(for action: ProposedAction) -> String? {
        switch action.notification {
        case .mayAskPermission: return notificationAsksReason
        case .unknown: return notificationUnknownReason
        case .noNotification, .ordinary: return nil
        case nil: return landsInNotificationCenter(action) ? notificationUnknownReason : nil
        }
    }

    private static func landsInNotificationCenter(_ action: ProposedAction) -> Bool {
        for name in [action.targetBundleIdentifier, action.frontBundleIdentifier] {
            if name?.lowercased() == notificationCenter { return true }
        }
        return action.targetAppName.map { notificationCenterNames.contains(Wording.appName($0)) } ?? false
    }
}
