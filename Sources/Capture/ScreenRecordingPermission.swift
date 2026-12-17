import CoreGraphics
import Foundation

/// Whether this process may read the screen.
public enum ScreenRecordingPermission {
    /// Reads the current state without prompting.
    public static var isGranted: Bool {
        CGPreflightScreenCaptureAccess()
    }

    /// Opens the pane of System Settings where this permission is granted. Apple does not
    /// document the link; on macOS 27.2 it opens "Screen & System Audio Recording".
    public static let settingsURL = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
    )!
}
