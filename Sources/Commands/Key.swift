/// A key the grammar can name.
public enum Key: Sendable, Hashable {
    case command, shift, option, control
    case rightCommand, rightShift, rightOption, rightControl
    case enter, tab, space, escape, delete
    case home, end, pageUp, pageDown
    case left, right, up, down
    /// `f1` to `f12`.
    case function(Int)
    /// A single character, lower case for letters. The punctuation names (`comma`, `slash`, …)
    /// are read as their characters.
    case character(Character)

    public var isModifier: Bool {
        switch self {
        case .command, .shift, .option, .control, .rightCommand, .rightShift, .rightOption, .rightControl: true
        default: false
        }
    }

    /// The name the grammar gives the key.
    public var name: String {
        switch self {
        case .command: "cmd"
        case .shift: "shift"
        case .option: "option"
        case .control: "ctrl"
        case .rightCommand: "right_cmd"
        case .rightShift: "right_shift"
        case .rightOption: "right_option"
        case .rightControl: "right_ctrl"
        case .enter: "enter"
        case .tab: "tab"
        case .space: "space"
        case .escape: "escape"
        case .delete: "delete"
        case .home: "home"
        case .end: "end"
        case .pageUp: "pageup"
        case .pageDown: "pagedown"
        case .left: "left"
        case .right: "right"
        case .up: "up"
        case .down: "down"
        case .function(let number): "f\(number)"
        case .character(let character): Self.punctuationNames[character] ?? String(character)
        }
    }

    /// Reads a key name, in any letter case. Beside the grammar's names, the spellings models
    /// commonly use for the same key are read: `command`, `control`, `alt`, `return`, `esc`.
    public init?(name: some StringProtocol) {
        let lowered = name.lowercased()
        if let named = Self.named[lowered] {
            self = named
        } else if lowered.count == 1, let character = lowered.first, !character.isWhitespace {
            self = .character(character)
        } else if lowered.first == "f", let number = Int(lowered.dropFirst()), (1...12).contains(number),
                  String(number) == lowered.dropFirst() {
            self = .function(number)
        } else {
            return nil
        }
    }

    private static let punctuation: [(name: String, character: Character)] = [
        ("equal", "="), ("minus", "-"), ("left_bracket", "["), ("right_bracket", "]"),
        ("apostrophe", "'"), ("semicolon", ";"), ("backslash", "\\"), ("comma", ","),
        ("slash", "/"), ("period", "."), ("grave", "`"),
    ]

    private static let punctuationNames = Dictionary(
        uniqueKeysWithValues: punctuation.map { ($0.character, $0.name) }
    )

    private static let named: [String: Key] = {
        var keys: [String: Key] = [
            "cmd": .command, "command": .command,
            "shift": .shift,
            "option": .option, "alt": .option,
            "ctrl": .control, "control": .control,
            "right_cmd": .rightCommand, "right_command": .rightCommand,
            "right_shift": .rightShift,
            "right_option": .rightOption, "right_alt": .rightOption,
            "right_ctrl": .rightControl, "right_control": .rightControl,
            "enter": .enter, "return": .enter,
            "tab": .tab, "space": .space,
            "escape": .escape, "esc": .escape,
            "delete": .delete,
            "home": .home, "end": .end, "pageup": .pageUp, "pagedown": .pageDown,
            "left": .left, "right": .right, "up": .up, "down": .down,
        ]
        for entry in punctuation {
            keys[entry.name] = .character(entry.character)
        }
        return keys
    }()
}
