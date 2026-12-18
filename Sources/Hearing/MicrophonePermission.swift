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

    /// Reads the current state without prompting. `AVAudioApplication` asks macOS each time;
    /// `AVCaptureDevice.authorizationStatus` kept saying granted after the permission was
    /// removed, for as long as the process ran (virtual Mac, macOS 26.6.2, 18 December 2026).
    public static var state: State {
        switch AVAudioApplication.shared.recordPermission {
        case .granted: .granted
        case .undetermined: .undecided
        default: .denied
        }
    }

    public static var isGranted: Bool {
        state == .granted
    }

    /// Shows the system's prompt when the user has not been asked yet; otherwise answers at once.
    public static func request() async -> Bool {
        await AVAudioApplication.requestRecordPermission()
    }

    /// Opens the pane of System Settings where this permission is granted. Apple does not
    /// document the link; on macOS 27.2 it opens "Microphone" under Privacy & Security.
    public static let settingsURL = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
    )!
}
