import Foundation

/// Switches the helper and opening at login from a terminal, and prints where they stand, for
/// `make shortcut-check` and for anyone without the settings screen. The system ties both to
/// the app that asks, so the app itself has to be the one asking:
///
///     open -n FlyHigh.app --args --shortcut-status
///     open -n FlyHigh.app --args --shortcut-helper on|off
///     open -n FlyHigh.app --args --start-at-login on|off
///
/// Run this way the app takes no shortcut and opens nothing.
enum ShortcutCommandLine {
    struct Status: Encodable {
        var helper: String
        var startsAtLogin: Bool
        var shortcut: Shortcut
        var error: String?
    }

    /// The exit status when `arguments` held one of the options above, else nil.
    static func run(_ arguments: [String]) -> Int32? {
        var error: String?
        var asked = arguments.contains("--shortcut-status")
        for (option, service) in [("--shortcut-helper", LoginItems.helper), ("--start-at-login", LoginItems.app)] {
            guard let at = arguments.firstIndex(of: option) else { continue }
            asked = true
            let value = arguments.indices.contains(at + 1) ? arguments[at + 1] : ""
            guard value == "on" || value == "off" else {
                error = "\(option) takes on or off"
                continue
            }
            do {
                try LoginItems.set(service, enabled: value == "on")
                if option == "--shortcut-helper", value == "on" { LoginItems.rememberHelperBuild() }
            } catch let failure {
                error = "\(option) \(value): \(failure.localizedDescription) (\((failure as NSError).domain) \((failure as NSError).code))"
            }
        }
        guard asked else { return nil }

        let status = Status(
            helper: String(describing: LoginItems.state(of: LoginItems.helper)),
            startsAtLogin: LoginItems.app.status == .enabled,
            shortcut: ShortcutStore.load(),
            error: error
        )
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(status) { print(String(decoding: data, as: UTF8.self)) }
        return error == nil ? 0 : 1
    }
}
