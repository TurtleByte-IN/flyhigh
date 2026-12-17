import Carbon.HIToolbox
import Commands
import Foundation
import Synchronization

/// A key and the modifiers that give one character in a keyboard layout.
struct KeyStroke: Sendable, Equatable {
    var keyCode: UInt16
    var shift = false
    var option = false
}

/// Which key types which character in the user's current keyboard layout.
///
/// Text is typed as the keys the user would press, so an app sees ordinary typing: its own
/// shortcuts, auto-completion and input validation behave as they do for a person. A character
/// the layout cannot type with one key press is sent as a literal character instead.
struct KeyboardLayout: Sendable, Equatable {
    /// The layout's identifier, such as `com.apple.keylayout.US`.
    var identifier: String
    private var strokes: [Character: KeyStroke]

    init(identifier: String, strokes: [Character: KeyStroke]) {
        self.identifier = identifier
        self.strokes = strokes
    }

    func stroke(for character: Character) -> KeyStroke? {
        strokes[character]
    }

    /// The key for a `press` or `hold`. A character the layout lacks falls back to its place
    /// on a US keyboard: that is how shortcuts work for a person on a non-Latin layout.
    func stroke(for key: Key) -> KeyStroke? {
        switch key {
        case .character(let character):
            strokes[character] ?? Self.us.strokes[character]
        default:
            Self.fixedKeyCodes[key].map { KeyStroke(keyCode: $0) }
        }
    }

    /// Keys that sit in the same place in every layout.
    static let fixedKeyCodes: [Key: UInt16] = {
        var codes: [Key: Int] = [
            .command: kVK_Command, .shift: kVK_Shift, .option: kVK_Option, .control: kVK_Control,
            .rightCommand: kVK_RightCommand, .rightShift: kVK_RightShift, .rightOption: kVK_RightOption,
            .rightControl: kVK_RightControl,
            .enter: kVK_Return, .tab: kVK_Tab, .space: kVK_Space, .escape: kVK_Escape, .delete: kVK_Delete,
            .home: kVK_Home, .end: kVK_End, .pageUp: kVK_PageUp, .pageDown: kVK_PageDown,
            .left: kVK_LeftArrow, .right: kVK_RightArrow, .up: kVK_UpArrow, .down: kVK_DownArrow,
        ]
        let functionKeys = [
            kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12,
        ]
        for (index, code) in functionKeys.enumerated() {
            codes[.function(index + 1)] = code
        }
        return codes.mapValues(UInt16.init)
    }()

    /// The US layout, written out: the fallback for shortcuts, and what tests use.
    static let us: KeyboardLayout = {
        let plain: [(Character, Int)] = [
            ("a", kVK_ANSI_A), ("b", kVK_ANSI_B), ("c", kVK_ANSI_C), ("d", kVK_ANSI_D), ("e", kVK_ANSI_E),
            ("f", kVK_ANSI_F), ("g", kVK_ANSI_G), ("h", kVK_ANSI_H), ("i", kVK_ANSI_I), ("j", kVK_ANSI_J),
            ("k", kVK_ANSI_K), ("l", kVK_ANSI_L), ("m", kVK_ANSI_M), ("n", kVK_ANSI_N), ("o", kVK_ANSI_O),
            ("p", kVK_ANSI_P), ("q", kVK_ANSI_Q), ("r", kVK_ANSI_R), ("s", kVK_ANSI_S), ("t", kVK_ANSI_T),
            ("u", kVK_ANSI_U), ("v", kVK_ANSI_V), ("w", kVK_ANSI_W), ("x", kVK_ANSI_X), ("y", kVK_ANSI_Y),
            ("z", kVK_ANSI_Z),
            ("1", kVK_ANSI_1), ("2", kVK_ANSI_2), ("3", kVK_ANSI_3), ("4", kVK_ANSI_4), ("5", kVK_ANSI_5),
            ("6", kVK_ANSI_6), ("7", kVK_ANSI_7), ("8", kVK_ANSI_8), ("9", kVK_ANSI_9), ("0", kVK_ANSI_0),
            ("=", kVK_ANSI_Equal), ("-", kVK_ANSI_Minus), ("[", kVK_ANSI_LeftBracket), ("]", kVK_ANSI_RightBracket),
            ("'", kVK_ANSI_Quote), (";", kVK_ANSI_Semicolon), ("\\", kVK_ANSI_Backslash), (",", kVK_ANSI_Comma),
            ("/", kVK_ANSI_Slash), (".", kVK_ANSI_Period), ("`", kVK_ANSI_Grave),
            (" ", kVK_Space), ("\n", kVK_Return), ("\t", kVK_Tab),
        ]
        let shifted: [(Character, Character)] = [
            ("!", "1"), ("@", "2"), ("#", "3"), ("$", "4"), ("%", "5"), ("^", "6"), ("&", "7"), ("*", "8"),
            ("(", "9"), (")", "0"), ("+", "="), ("_", "-"), ("{", "["), ("}", "]"), ("\"", "'"), (":", ";"),
            ("|", "\\"), ("<", ","), ("?", "/"), (">", "."), ("~", "`"),
        ]
        var strokes: [Character: KeyStroke] = [:]
        for (character, code) in plain {
            strokes[character] = KeyStroke(keyCode: UInt16(code))
            if character.isLetter {
                strokes[Character(character.uppercased())] = KeyStroke(keyCode: UInt16(code), shift: true)
            }
        }
        for (character, base) in shifted {
            strokes[character] = KeyStroke(keyCode: strokes[base]!.keyCode, shift: true)
        }
        return KeyboardLayout(identifier: "com.apple.keylayout.US", strokes: strokes)
    }()

    /// Reads the layout the user is typing with. On the main thread: Text Input Sources is part
    /// of HIToolbox, which has stopped processes that called it from elsewhere on some macOS
    /// versions. A call from another thread did work in a test tool on macOS 27.2; the caution
    /// costs one hop.
    @MainActor
    static func current() -> KeyboardLayout {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue() else { return us }
        let identifier = TISGetInputSourceProperty(source, kTISPropertyInputSourceID).map {
            Unmanaged<CFString>.fromOpaque($0).takeUnretainedValue() as String
        } ?? ""
        if let cached = cache.withLock({ $0 }), cached.identifier == identifier { return cached }
        guard let data = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return us }
        let layoutData = Unmanaged<CFData>.fromOpaque(data).takeUnretainedValue() as Data

        var strokes: [Character: KeyStroke] = [:]
        let keyboardType = UInt32(LMGetKbdType())
        layoutData.withUnsafeBytes { bytes in
            guard let layout = bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return }
            // Plain first, so a character keeps its simplest key press.
            for (shift, option) in [(false, false), (true, false), (false, true), (true, true)] {
                let modifiers = UInt32((shift ? shiftKey : 0) | (option ? optionKey : 0)) >> 8
                for keyCode in UInt16(0)..<128 {
                    var deadKeys: UInt32 = 0
                    var length = 0
                    var units = [UniChar](repeating: 0, count: 4)
                    let status = UCKeyTranslate(
                        layout, keyCode, UInt16(kUCKeyActionDown), modifiers, keyboardType,
                        0, &deadKeys, units.count, &length, &units
                    )
                    guard status == noErr, length > 0, deadKeys == 0 else { continue }
                    let text = String(utf16CodeUnits: units, count: length)
                    guard text.count == 1, let character = text.first, strokes[character] == nil,
                          !isControl(character) else { continue }
                    strokes[character] = KeyStroke(keyCode: keyCode, shift: shift, option: option)
                }
            }
        }
        strokes["\n"] = KeyStroke(keyCode: UInt16(kVK_Return))
        strokes["\t"] = KeyStroke(keyCode: UInt16(kVK_Tab))
        strokes[" "] = KeyStroke(keyCode: UInt16(kVK_Space))
        let layout = KeyboardLayout(identifier: identifier, strokes: strokes)
        cache.withLock { $0 = layout }
        return layout
    }

    private static let cache = Mutex<KeyboardLayout?>(nil)

    private static func isControl(_ character: Character) -> Bool {
        character.unicodeScalars.allSatisfy { $0.value < 0x20 || $0.value == 0x7F || (0xF700...0xF8FF).contains($0.value) }
    }
}
