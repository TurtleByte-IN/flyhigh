import Carbon.HIToolbox
import Foundation

/// The user's own system shortcuts that FlyHigh's must not collide with: Spotlight and the
/// input-source switch, as set under Keyboard > Keyboard Shortcuts in System Settings.
///
/// Two sources are read and both must agree before a conflict is reported:
/// - The preferences `com.apple.symbolichotkeys`, key `AppleSymbolicHotKeys`, say which system
///   shortcut has which keys. The entries are numbered; the numbers are not documented by Apple
///   and were read from this file on macOS 27.2: 60 and 61 select the previous and next input
///   source, 64 shows Spotlight search, 65 shows the Finder search window. An entry the user
///   never touched is missing, or has no keys, and then the system's defaults hold.
/// - Carbon's `CopySymbolicHotKeys` lists the keys of every system shortcut and whether each is
///   on, but not what each is for. It is the system's own answer, so a guess about a default
///   that this Mac does not confirm is never reported.
struct SystemShortcuts {
    /// `AppleSymbolicHotKeys` as saved.
    var symbolicHotKeys: [String: Any]
    /// The keys of every system shortcut that is switched on.
    var enabled: Set<Shortcut>

    /// What the system says now.
    static func read() -> SystemShortcuts {
        let domain = "com.apple.symbolichotkeys" as CFString
        CFPreferencesAppSynchronize(domain)
        let saved = CFPreferencesCopyAppValue("AppleSymbolicHotKeys" as CFString, domain) as? [String: Any]

        var enabled: Set<Shortcut> = []
        var list: Unmanaged<CFArray>?
        if CopySymbolicHotKeys(&list) == noErr, let entries = list?.takeRetainedValue() as? [[String: Any]] {
            for entry in entries where entry[kHISymbolicHotKeyEnabled as String] as? Bool == true {
                guard
                    let code = (entry[kHISymbolicHotKeyCode as String] as? NSNumber)?.uint32Value,
                    let modifiers = (entry[kHISymbolicHotKeyModifiers as String] as? NSNumber)?.uint32Value
                else { continue }
                enabled.insert(Shortcut(keyCode: code, modifiers: modifiers))
            }
        }
        return SystemShortcuts(symbolicHotKeys: saved ?? [:], enabled: enabled)
    }

    func conflicts(for candidate: Shortcut) -> [ShortcutConflict] {
        guard enabled.contains(candidate) else { return [] }
        var found: [ShortcutConflict] = []
        for (conflict, entries) in Self.watched where entries.contains(where: { uses($0, candidate) }) {
            found.append(conflict)
        }
        return found
    }

    private struct Entry {
        let number: String
        /// The keys the system gives this shortcut until the user changes them.
        let standard: Shortcut
    }

    private static let space = UInt32(kVK_Space)
    private static let watched: [(ShortcutConflict, [Entry])] = [
        (.spotlight, [
            Entry(number: "64", standard: Shortcut(keyCode: space, modifiers: UInt32(cmdKey))),
            Entry(number: "65", standard: Shortcut(keyCode: space, modifiers: UInt32(cmdKey | optionKey))),
        ]),
        (.inputSourceSwitch, [
            Entry(number: "60", standard: Shortcut(keyCode: space, modifiers: UInt32(controlKey))),
            Entry(number: "61", standard: Shortcut(keyCode: space, modifiers: UInt32(controlKey | optionKey))),
        ]),
    ]

    private func uses(_ entry: Entry, _ candidate: Shortcut) -> Bool {
        guard let saved = symbolicHotKeys[entry.number] as? [String: Any] else {
            return entry.standard == candidate
        }
        if let on = saved["enabled"] as? Bool, !on { return false }
        // parameters: the character, the virtual key code, AppKit's modifier flags.
        guard
            let value = saved["value"] as? [String: Any],
            let parameters = value["parameters"] as? [NSNumber], parameters.count >= 3
        else { return entry.standard == candidate }
        let keys = Shortcut(
            keyCode: parameters[1].uint32Value, modifiers: Self.carbonModifiers(appKit: parameters[2].uintValue)
        )
        return keys == candidate
    }

    /// AppKit's device-independent modifier flags as a Carbon modifier mask.
    static func carbonModifiers(appKit flags: UInt) -> UInt32 {
        var carbon = 0
        if flags & (1 << 17) != 0 { carbon |= shiftKey }
        if flags & (1 << 18) != 0 { carbon |= controlKey }
        if flags & (1 << 19) != 0 { carbon |= optionKey }
        if flags & (1 << 20) != 0 { carbon |= cmdKey }
        return UInt32(carbon)
    }
}
