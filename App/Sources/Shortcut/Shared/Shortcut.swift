import Carbon.HIToolbox
import Foundation

/// FlyHigh's keyboard shortcut: a Carbon virtual key code and a Carbon modifier mask
/// (`controlKey`, `optionKey`, `cmdKey`, `shiftKey`).
struct Shortcut: Codable, Equatable, Sendable {
    var keyCode: UInt32
    var modifiers: UInt32
}

extension Shortcut: Hashable {
    /// Control+Space.
    static let `default` = Shortcut(keyCode: UInt32(kVK_Space), modifiers: UInt32(controlKey))
}

/// Where the shortcut is saved. The app writes it; the helper, a different program with a
/// different bundle identifier, reads the app's preferences by name each time it starts to
/// listen. The helper listens only while the app is not running and only the app changes the
/// shortcut, so what the helper reads is always the current one.
enum ShortcutStore {
    static let key = "flyhigh.shortcut"

    static func load(domain: String = ShortcutHandoff.appBundleID) -> Shortcut {
        CFPreferencesAppSynchronize(domain as CFString)
        guard
            let saved = CFPreferencesCopyAppValue(key as CFString, domain as CFString) as? [String: Any],
            let keyCode = (saved["keyCode"] as? NSNumber)?.uint32Value,
            let modifiers = (saved["modifiers"] as? NSNumber)?.uint32Value
        else { return .default }
        return Shortcut(keyCode: keyCode, modifiers: modifiers)
    }

    static func save(_ shortcut: Shortcut, domain: String = ShortcutHandoff.appBundleID) {
        let value: [String: Any] = ["keyCode": Int(shortcut.keyCode), "modifiers": Int(shortcut.modifiers)]
        CFPreferencesSetAppValue(key as CFString, value as CFDictionary, domain as CFString)
        CFPreferencesAppSynchronize(domain as CFString)
    }
}
