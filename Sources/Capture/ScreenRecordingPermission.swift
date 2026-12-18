import CoreGraphics
import Foundation
import ScreenCaptureKit

/// Whether this process may read the screen.
///
/// `CGPreflightScreenCaptureAccess` answers once per process and keeps that answer: on macOS
/// 26.6.2 it stayed true after the permission was removed, and false after it was granted, for
/// as long as the process ran. A running screen stream does not stop either: its frames just
/// stop coming. What follows the permission at once is the window list: without it the window
/// server leaves out the names of other apps' windows, and it shows them again when the
/// permission comes back, also to a process that started without it. Measured in the virtual
/// Mac, 18 December 2026 (AGENTS.md, "Permissions").
public enum ScreenRecordingPermission {
    /// Reads the current state without prompting, from the window list: about 1 ms. Only when
    /// the list holds no window that could tell does it ask macOS, whose answer may be stale.
    public static var isGranted: Bool {
        let windows = CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [[String: Any]] ?? []
        return namesVisible(in: windows, ownProcess: ProcessInfo.processInfo.processIdentifier)
            ?? CGPreflightScreenCaptureAccess()
    }

    /// The processes whose window names the window server shows without the permission.
    /// Read in the virtual Mac (macOS 26.6.2) with the permission removed: the Dock's and the
    /// window server's own. Their names prove nothing.
    static let namedAnyway: Set<String> = ["Dock", "Window Server"]

    /// Whether the window list shows the names of other processes' windows: true when one of
    /// them has a name (an empty one counts), false when none has, and nil when the list holds
    /// no window of another process that could tell. With the permission, Finder's and every
    /// app's windows carry the name key, untitled ones an empty string; without it, none does.
    static func namesVisible(in windows: [[String: Any]], ownProcess: pid_t) -> Bool? {
        var seen = false
        for window in windows {
            guard (window[kCGWindowOwnerPID as String] as? pid_t) != ownProcess,
                  !namedAnyway.contains(window[kCGWindowOwnerName as String] as? String ?? "") else { continue }
            if window[kCGWindowName as String] != nil { return true }
            seen = true
        }
        return seen ? false : nil
    }

    /// Opens the pane of System Settings where this permission is granted. Apple does not
    /// document the link; on macOS 27.2 it opens "Screen & System Audio Recording".
    public static let settingsURL = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
    )!

    /// Takes one picture of the main display, 16 by 16 pixels, and throws it away: so that
    /// macOS asks its screen recording question now, at a moment the caller chose, and not at
    /// the next capture (FLY-53).
    ///
    /// The grant alone is not all. The first time an app records the screen, and again once
    /// macOS's reminder for it falls due 30 days later, macOS shows an alert drawn by
    /// `UserNotificationCenter`: "… is requesting to bypass the system private window picker
    /// and directly access your screen and audio", with Allow and Open System Settings. The
    /// alert takes the keyboard, and its focused button is Open System Settings, so a space
    /// typed into it opens System Settings. Seen in the virtual Mac, macOS 26.6.2,
    /// 18 December 2026: listing what can be shared (`SCShareableContent`) brings no alert; a
    /// picture does, and so does a stream. A second capture while the alert still shows
    /// brings no second one.
    public static func takeTrialPicture() async throws {
        guard isGranted else { throw CaptureError.screenRecordingNotGranted }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let main = CGMainDisplayID()
        guard let display = content.displays.first(where: { $0.displayID == main }) ?? content.displays.first
        else { throw CaptureError.displayNotFound(main) }
        let filter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
        let configuration = SCStreamConfiguration()
        configuration.width = 16
        configuration.height = 16
        configuration.showsCursor = false
        _ = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
    }
}

/// When macOS will next ask whether FlyHigh may go on recording the screen, as far as FlyHigh
/// knows. macOS keeps its own record of this and does not publish it, so FlyHigh keeps its
/// own: when it last saw macOS ask after a trial picture, and when a trial picture last went
/// by without a question.
///
/// macOS's record for an app is kept under the app's file URL and carries the reminder's
/// period, 2,592,000 seconds (30 days), and the next date, 30 days after it last asked
/// (`kScreenCapturePrivacyHintPolicy` and `kScreenCapturePrivacyHintDate` in replayd's
/// `ScreenCaptureApprovals.plist`, read in the virtual Mac, macOS 26.6.2, 18 December 2026).
/// A capture before that date asks nothing. The same app at another place is another record,
/// so what FlyHigh knows holds only for the place it was learnt at.
///
/// Stored in `UserDefaults` under `flyhigh.capture.screenRecordingAskedAt`,
/// `flyhigh.capture.screenRecordingCheckedAt` and `flyhigh.capture.screenRecordingApp`.
public struct ScreenRecordingReminder: Sendable, Equatable {
    /// How long macOS stays quiet after it asked.
    public static let period: TimeInterval = 30 * 24 * 60 * 60
    /// How often to take a trial picture while FlyHigh does not know when macOS last asked.
    public static let recheck: TimeInterval = 24 * 60 * 60

    /// When FlyHigh last saw macOS ask, after a trial picture of its own.
    public var askedAt: Date?
    /// When a trial picture last went by without a question.
    public var checkedAt: Date?
    /// The path of the app the two dates were learnt for.
    public var app: String?

    public init(askedAt: Date? = nil, checkedAt: Date? = nil, app: String? = nil) {
        self.askedAt = askedAt
        self.checkedAt = checkedAt
        self.app = app
    }

    /// This app's path, the way macOS tells its record apart.
    public static var thisApp: String { Bundle.main.bundleURL.standardizedFileURL.path }

    /// Whether the next capture by `app` may bring macOS's question, so a trial picture should
    /// be taken at a moment nobody is typing.
    ///
    /// Not due within 30 days of a question FlyHigh saw. Otherwise FlyHigh does not know
    /// macOS's date: the record was made before FlyHigh watched, was reset, fell due, or is
    /// for the app at another place. It is then due unless a trial picture taken since went
    /// by quietly less than a day ago.
    public func isDue(at now: Date, app: String = Self.thisApp) -> Bool {
        guard app == self.app else { return true }
        if let askedAt, now < askedAt + Self.period { return false }
        let since = askedAt.map { $0 + Self.period } ?? .distantPast
        guard let checkedAt, checkedAt >= since else { return true }
        return now >= checkedAt + Self.recheck
    }

    /// macOS asked, after a trial picture `app` took at `date`.
    public mutating func asked(at date: Date, app: String = Self.thisApp) {
        if app != self.app { self = Self(app: app) }
        askedAt = date
        checkedAt = date
    }

    /// A trial picture `app` took at `date` went by without a question.
    public mutating func checked(at date: Date, app: String = Self.thisApp) {
        if app != self.app { self = Self(app: app) }
        checkedAt = date
    }

    static let askedKey = "flyhigh.capture.screenRecordingAskedAt"
    static let checkedKey = "flyhigh.capture.screenRecordingCheckedAt"
    static let appKey = "flyhigh.capture.screenRecordingApp"

    public init(defaults: UserDefaults) {
        askedAt = defaults.object(forKey: Self.askedKey) as? Date
        checkedAt = defaults.object(forKey: Self.checkedKey) as? Date
        app = defaults.string(forKey: Self.appKey)
    }

    public func save(to defaults: UserDefaults) {
        defaults.set(askedAt, forKey: Self.askedKey)
        defaults.set(checkedAt, forKey: Self.checkedKey)
        defaults.set(app, forKey: Self.appKey)
    }
}
