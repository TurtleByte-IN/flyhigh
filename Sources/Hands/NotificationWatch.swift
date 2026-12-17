import AppKit
import ApplicationServices

/// One notification on screen.
public struct ShownNotification: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        /// It passes by itself: what apps post once they are allowed to.
        case ordinary
        /// It stays until it is answered, or is of a kind not seen before. macOS asks this way
        /// whether an app may send notifications.
        case mayAskPermission
    }

    public let kind: Kind
    /// In global display coordinates: points, origin at the top left of the main display.
    public let frame: CGRect
}

/// The notifications on screen. Safety refuses an action that lands on one which may ask for a
/// permission, and every action in Notification Center while this is `unknown`.
public enum NotificationsShowing: Sendable, Equatable {
    case none
    case showing([ShownNotification])
    /// Notification Center did not answer, or showed more than could be read.
    case unknown

    /// What a point lands on: what `Safety.ProposedAction.notification` takes.
    public enum Landing: Sendable, Equatable {
        case noNotification
        case ordinary
        case mayAskPermission
        case unknown
    }

    /// What an action at `point` lands on. Where two notifications overlap, the doubtful one
    /// counts.
    public func landing(at point: CGPoint) -> Landing {
        switch self {
        case .none: return .noNotification
        case .unknown: return .unknown
        case .showing(let notifications):
            let under = notifications.filter { $0.frame.contains(point) }
            if under.contains(where: { $0.kind == .mayAskPermission }) { return .mayAskPermission }
            return under.isEmpty ? .noNotification : .ordinary
        }
    }

    /// What keys land on while Notification Center has the keyboard: the most doubtful of the
    /// notifications showing.
    public var mostDoubtful: Landing {
        switch self {
        case .none: .noNotification
        case .unknown: .unknown
        case .showing(let notifications):
            notifications.contains { $0.kind == .mayAskPermission } ? .mayAskPermission : .ordinary
        }
    }
}

/// Tells which notifications are on screen and which of them may be macOS asking for a
/// permission. It reads; it never acts.
///
/// Notification Center draws every notification, and the desktop widgets, in windows of its
/// own, so the process that owns a window says nothing here (`PermissionPromptWatch`). What
/// tells is the notification's accessibility subrole, which is not translated
/// (https://developer.apple.com/documentation/appkit/nsaccessibility/subrole).
///
/// Read through accessibility on 18 December 2026 in the virtual Mac, macOS 26.6.2
/// (`Scripts/vm-checks/permission-notifications`). Each notification is an `AXGroup` in the
/// window titled "Notification Center", four levels down (window, hosting view, group, scroll
/// area), holding static texts with the identifiers `title` and `body`:
/// - the question whether an app may send notifications: subrole `AXNotificationCenterAlert`,
///   with the actions Allow and Don't Allow;
/// - the notice that an app can run in the background: `AXNotificationCenterAlert`;
/// - a notification posted by an app (`display notification` of AppleScript):
///   `AXNotificationCenterBanner`.
/// The identifier of each was a random UUID and the names of the actions are translated, so
/// neither tells. A widget is an `AXGroup` whose identifier starts with `widget-`, with no
/// subrole, in a window of its own.
///
/// So a banner is ordinary and everything else that is a notification may ask: an alert, and
/// any subrole of Notification Center's not seen here. An app whose notifications the user set
/// to stay ("Alerts" in System Settings) is an alert too and cannot be told from the question.
/// Not read on macOS 27.
public enum NotificationWatch {
    /// The notifications on screen now: for the moment just before an action that lands in
    /// Notification Center is judged.
    ///
    /// - Parameter bundleIdentifier: Notification Center's, which is Safety's to name
    ///   (`Safety.PermissionPrompts.notificationCenter`).
    public static func showingNow(center bundleIdentifier: String) -> NotificationsShowing {
        // Notification Center not running draws no notification.
        guard let center = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).first
        else { return .none }
        guard let windows = AXElement.application(center.processIdentifier).elements(kAXWindowsAttribute)
        else { return .unknown }
        return notifications(in: windows)
    }

    // MARK: - Reading Notification Center's windows

    static let subrolePrefix = "AXNotificationCenter"
    static let ordinarySubrole = "AXNotificationCenterBanner"
    /// Notifications sat four levels below their window; twice that is read.
    static let deepest = 8
    /// A limit, so that a tree which does not end is given up as `unknown`.
    static let mostElements = 600

    static func notifications<Node: NotificationNode>(in windows: [Node]) -> NotificationsShowing {
        var found: [ShownNotification] = []
        var budget = mostElements
        for window in windows {
            guard collect(from: window, depth: 0, into: &found, budget: &budget) else { return .unknown }
        }
        return found.isEmpty ? .none : .showing(found)
    }

    /// `false` when the tree could not be read to its end: an element did not answer, a
    /// notification has no frame, or there was more than `mostElements`.
    private static func collect<Node: NotificationNode>(
        from node: Node, depth: Int, into found: inout [ShownNotification], budget: inout Int
    ) -> Bool {
        guard budget > 0 else { return false }
        budget -= 1
        guard let (subrole, frame, children) = node.notificationFacts else { return false }
        if let subrole, subrole.hasPrefix(subrolePrefix) {
            guard let frame else { return false }
            found.append(ShownNotification(kind: subrole == ordinarySubrole ? .ordinary : .mayAskPermission, frame: frame))
            return true
        }
        guard depth < deepest else { return true }
        for child in children {
            guard collect(from: child, depth: depth + 1, into: &found, budget: &budget) else { return false }
        }
        return true
    }
}

/// What reading notifications needs of an accessibility element, so the reading can be tested
/// against a tree that is not an app.
protocol NotificationNode {
    /// `nil` when the app did not answer. One message to the app.
    var notificationFacts: (subrole: String?, frame: CGRect?, children: [Self])? { get }
}

extension AXElement: NotificationNode {
    var notificationFacts: (subrole: String?, frame: CGRect?, children: [AXElement])? {
        let (values, error) = values([
            kAXSubroleAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXChildrenAttribute,
        ])
        guard error == .success else { return nil }
        let frame: CGRect? =
            if let origin = AXElement.point(values[1]), let size = AXElement.size(values[2]) {
                CGRect(origin: origin, size: size)
            } else {
                nil
            }
        return (values[0] as? String, frame, AXElement.elements(values[3]) ?? [])
    }
}
