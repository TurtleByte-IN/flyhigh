import Commands
import Foundation

/// The keys behind a named system shortcut, for whoever has to judge a `hotkey` line before
/// it runs.
public enum Hotkeys {
    /// The chord the user has set for a `hotkey` name, by the grammar's key names, modifiers
    /// first. A key that has no name in every layout is written `keycode_N`. `nil` when the
    /// name is unknown or the shortcut is switched off: the line then fails in the runner.
    public static func chord(named name: String) -> [String]? {
        guard case .shortcut(let shortcut) = SymbolicHotkeys.lookup(name, in: SymbolicHotkeys.userSettings())
        else { return nil }
        let key = KeyboardLayout.fixedKeyCodes.first { $0.value == shortcut.keyCode && !$0.key.isModifier }?.key
        return shortcut.modifiers.map(\.name) + [key?.name ?? "keycode_\(shortcut.keyCode)"]
    }
}

/// The system shortcuts the `hotkey` command can name, and the keys the user has set for them.
///
/// macOS keeps these in the preference domain `com.apple.symbolichotkeys`, under
/// `AppleSymbolicHotKeys`: a number per shortcut, with whether it is on and its key code and
/// modifiers. Apple documents neither the numbers nor the file; both are as observed on macOS 27
/// and as widely recorded for earlier versions. A shortcut the user never changed has no entry,
/// so the system's own default for it is written here.
enum SymbolicHotkeys {
    struct Shortcut: Equatable {
        var keyCode: UInt16
        /// Left-hand modifiers, in the order they are pressed.
        var modifiers: [Key]
    }

    enum Lookup: Equatable {
        case shortcut(Shortcut)
        /// The user has switched the shortcut off, or macOS ships it off.
        case disabled
        case unknown
    }

    static var names: [String] { table.keys.sorted() }

    /// The user's own settings, read fresh: they can change while FlyHigh runs.
    static func userSettings() -> [String: Any] {
        CFPreferencesAppSynchronize("com.apple.symbolichotkeys" as CFString)
        return CFPreferencesCopyAppValue("AppleSymbolicHotKeys" as CFString, "com.apple.symbolichotkeys" as CFString)
            as? [String: Any] ?? [:]
    }

    static func lookup(_ name: String, in settings: [String: Any]) -> Lookup {
        guard let entry = table[name] else { return .unknown }
        guard let stored = settings[String(entry.number)] as? [String: Any] else {
            return entry.enabled ? .shortcut(Shortcut(keyCode: entry.keyCode, modifiers: keys(entry.modifiers))) : .disabled
        }
        guard (stored["enabled"] as? NSNumber)?.boolValue ?? false else { return .disabled }
        guard let value = stored["value"] as? [String: Any], let parameters = value["parameters"] as? [NSNumber],
              parameters.count >= 3, parameters[1].intValue != 0xFFFF else {
            // On, with no key of its own recorded: the default key.
            return .shortcut(Shortcut(keyCode: entry.keyCode, modifiers: keys(entry.modifiers)))
        }
        return .shortcut(Shortcut(keyCode: parameters[1].uint16Value, modifiers: keys(parameters[2].uintValue)))
    }

    // The modifier bits of the stored value, which are AppKit's.
    private static let shift: UInt = 1 << 17
    private static let control: UInt = 1 << 18
    private static let option: UInt = 1 << 19
    private static let command: UInt = 1 << 20

    private static func keys(_ mask: UInt) -> [Key] {
        var keys: [Key] = []
        if mask & control != 0 { keys.append(.control) }
        if mask & option != 0 { keys.append(.option) }
        if mask & shift != 0 { keys.append(.shift) }
        if mask & command != 0 { keys.append(.command) }
        return keys
    }

    private struct Entry {
        var number: Int
        var keyCode: UInt16
        var modifiers: UInt
        var enabled = true
    }

    // Key codes: 49 space, 126 up, 125 down, 123 left, 124 right, 103 F11, 20 "3", 21 "4",
    // 122 F1, 120 F2, 99 F3, 118 F4, 96 F5, 97 F6, 98 F7, 100 F8, 50 grave, 2 "d", 28 "8",
    // 24 equal, 27 minus, 42 backslash, 47 period, 43 comma.
    private static let table: [String: Entry] = [
        "spotlight": Entry(number: 64, keyCode: 49, modifiers: command),
        "spotlight_window": Entry(number: 65, keyCode: 49, modifiers: command | option),
        "mission_control": Entry(number: 32, keyCode: 126, modifiers: control),
        "application_windows": Entry(number: 33, keyCode: 125, modifiers: control),
        "show_desktop": Entry(number: 36, keyCode: 103, modifiers: 0),
        "space_left": Entry(number: 79, keyCode: 123, modifiers: control),
        "space_right": Entry(number: 81, keyCode: 124, modifiers: control),
        "screenshot": Entry(number: 28, keyCode: 20, modifiers: command | shift),
        "screenshot_to_clipboard": Entry(number: 29, keyCode: 20, modifiers: command | control | shift),
        "screenshot_region": Entry(number: 30, keyCode: 21, modifiers: command | shift),
        "screenshot_region_to_clipboard": Entry(number: 31, keyCode: 21, modifiers: command | control | shift),
        "previous_input_source": Entry(number: 60, keyCode: 49, modifiers: control),
        "next_input_source": Entry(number: 61, keyCode: 49, modifiers: control | option),
        "toggle_full_keyboard_access": Entry(number: 12, keyCode: 122, modifiers: control),
        "focus_menu_bar": Entry(number: 7, keyCode: 120, modifiers: control),
        "focus_dock": Entry(number: 8, keyCode: 99, modifiers: control),
        "focus_next_window": Entry(number: 9, keyCode: 118, modifiers: control),
        "focus_toolbar": Entry(number: 10, keyCode: 96, modifiers: control),
        "focus_floating_window": Entry(number: 11, keyCode: 97, modifiers: control),
        "focus_next_control": Entry(number: 13, keyCode: 98, modifiers: control),
        "focus_status_items": Entry(number: 57, keyCode: 100, modifiers: control),
        "focus_application_window": Entry(number: 27, keyCode: 50, modifiers: command),
        "toggle_dock_autohide": Entry(number: 52, keyCode: 2, modifiers: command | option),
        "look_up_word": Entry(number: 70, keyCode: 2, modifiers: command | control),
        "toggle_voice_over": Entry(number: 59, keyCode: 96, modifiers: command),
        "toggle_zoom": Entry(number: 15, keyCode: 28, modifiers: command | option, enabled: false),
        "zoom_in": Entry(number: 17, keyCode: 24, modifiers: command | option, enabled: false),
        "zoom_out": Entry(number: 19, keyCode: 27, modifiers: command | option, enabled: false),
        "toggle_zoom_smoothing": Entry(number: 23, keyCode: 42, modifiers: command | option, enabled: false),
        "invert_screen": Entry(number: 21, keyCode: 28, modifiers: command | control | option, enabled: false),
        "increase_contrast": Entry(number: 25, keyCode: 47, modifiers: command | control | option, enabled: false),
        "decrease_contrast": Entry(number: 26, keyCode: 43, modifiers: command | control | option, enabled: false),
    ]
}
