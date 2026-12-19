import ApplicationServices
import Foundation

/// Whether this process may control the Mac: read other apps' interfaces and post input.
public enum AccessibilityPermission {
    /// Reads the current state without prompting. The answer is this process's own, and it is
    /// what its accessibility calls get. macOS keeps it until the distributed notification
    /// `com.apple.accessibility.api` reaches the process, which System Settings posts when
    /// FlyHigh's switch changes; `tccutil` posts nothing. In the virtual Mac (macOS 26.6.2) the
    /// answer followed the switch both ways within a second, and calls into other apps failed
    /// and worked with it.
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
