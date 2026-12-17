import Capture
import Foundation
import Hands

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
            )
        )
    }

    var entries: [Entry] { [screenRecording, accessibility] }

    var json: String {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(self) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }
}
