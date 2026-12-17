import ApplicationServices
import Foundation

/// Whether this process may control the Mac: read other apps' interfaces and post input.
public enum AccessibilityPermission {
    /// Reads the current state without prompting.
    public static var isGranted: Bool {
        AXIsProcessTrusted()
    }

    /// Whether posted keyboard and pointer events will be delivered. Reads without prompting.
    public static var canPostEvents: Bool {
        CGPreflightPostEventAccess()
    }

    /// Opens the pane of System Settings where this permission is granted. Apple does not
    /// document the link; on macOS 27.2 it opens the list titled "Device Control and Data Access".
    public static let settingsURL = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
    )!
}
