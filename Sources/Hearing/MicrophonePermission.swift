import AVFoundation
import Foundation

/// Whether this process may use the microphone.
public enum MicrophonePermission {
    public enum State: String, Sendable {
        case granted
        case denied
        /// The user has not been asked yet.
        case undecided
    }

    /// Reads the current state without prompting.
    public static var state: State {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: .granted
        case .notDetermined: .undecided
        default: .denied
        }
    }

    public static var isGranted: Bool {
        state == .granted
    }

    /// Shows the system's prompt when the user has not been asked yet; otherwise answers at once.
    public static func request() async -> Bool {
        await AVCaptureDevice.requestAccess(for: .audio)
    }

    /// Opens the pane of System Settings where this permission is granted. Apple does not
    /// document the link; on macOS 27.2 it opens "Microphone" under Privacy & Security.
    public static let settingsURL = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
    )!
}
