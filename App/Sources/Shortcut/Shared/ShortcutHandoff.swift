import Foundation
import notify

/// What the app and its helper agree on. Both programs compile this file.
///
/// Only one of them holds the shortcut at any moment: the app while it runs, the helper only
/// while the app does not.
///
/// - The system is the referee. Both register the hot key exclusive, and the system refuses a
///   second exclusive registration of the same keys, so the two can never both listen.
/// - The app claims the shortcut when it starts: it posts `claim` with its process id. The
///   helper lets go at once and watches that process. When it exits, by quitting or by
///   crashing, the helper takes the shortcut again.
/// - The helper publishes whether it holds the shortcut (`helperHolds`), so the app can tell
///   "my helper has it, wait a moment" from "another app has it".
/// - The helper opens the app with `launchArgument`, so the app knows a press started it.
///
/// Claims and the helper's state travel as Darwin notifications (`notify(3)`): they carry one
/// number, need no run loop to send or read, and involve no file and no connection.
enum ShortcutHandoff {
    static let appBundleID = "in.turtlebyte.flyhigh"
    static let helperBundleID = "in.turtlebyte.flyhigh.helper"
    /// The launchd job in `Contents/Library/LaunchAgents` that runs the helper.
    static let helperPlistName = "in.turtlebyte.flyhigh.helper.plist"
    /// Passed to the app when the helper opens it because the shortcut was pressed.
    static let launchArgument = "--opened-by-shortcut"
    static let logSubsystem = "in.turtlebyte.flyhigh.shortcut"

    /// The app's claim. Its state is the claiming app's process id.
    static let claim = Signal(name: "in.turtlebyte.flyhigh.shortcut.claim")
    /// 1 while the helper holds, or is about to take, the shortcut; 0 otherwise.
    static let helperHolds = Signal(name: "in.turtlebyte.flyhigh.shortcut.helper-holds")

    /// A named number every process of this user can read, and be told about when it changes.
    ///
    /// The system keeps the number only while some process has the name registered, so each
    /// process registers once and never lets go. That is also what makes it safe: when the
    /// helper dies, however it dies, the number it set is gone and reads as 0.
    final class Signal: Sendable {
        let name: String
        private let token: Int32

        init(name: String) {
            self.name = name
            var token: Int32 = 0
            let status = notify_register_check(name, &token)
            self.token = status == UInt32(NOTIFY_STATUS_OK) ? token : NOTIFY_TOKEN_INVALID
        }

        var value: UInt64 {
            var state: UInt64 = 0
            notify_get_state(token, &state)
            return state
        }

        func post(_ value: UInt64) {
            notify_set_state(token, value)
            notify_post(name)
        }

        /// Calls `body` on the main thread with the value, each time one is posted.
        func observe(_ body: @escaping @MainActor (UInt64) -> Void) {
            var observer: Int32 = 0
            notify_register_dispatch(name, &observer, DispatchQueue.main) { observer in
                var state: UInt64 = 0
                notify_get_state(observer, &state)
                MainActor.assumeIsolated { body(state) }
            }
        }
    }
}
