import Capture
import Foundation
import Hands
import Hearing

/// The permissions FlyHigh needs, as granted to this app right now.
struct PermissionReport: Encodable {
    struct Entry: Encodable {
        let name: String
        let granted: Bool
        /// Opens the pane of System Settings where this permission is granted.
        let settingsUrl: URL
    }

    let screenRecording: Entry
    let accessibility: Entry
    let microphone: Entry

    static var current: PermissionReport {
        PermissionReport(
            screenRecording: Entry(
                name: "Screen Recording",
                granted: ScreenRecordingPermission.isGranted,
                settingsUrl: ScreenRecordingPermission.settingsURL
            ),
            accessibility: Entry(
                name: "Accessibility",
                granted: AccessibilityPermission.isGranted,
                settingsUrl: AccessibilityPermission.settingsURL
            ),
            microphone: Entry(
                name: "Microphone",
                granted: MicrophonePermission.isGranted,
                settingsUrl: MicrophonePermission.settingsURL
            )
        )
    }

    var entries: [Entry] { [screenRecording, accessibility, microphone] }

    var json: String {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(self) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }
}
