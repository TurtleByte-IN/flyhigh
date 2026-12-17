/// The FlyHigh command grammar, version 1: the action lines a model writes, as types.
///
/// Pure Swift with no system framework, so every module that reads, judges or runs a command can
/// depend on it. Drawing lines (`line`, `circle`, …) are not here; Overlay owns those.

/// A point of the frame the model was sent: whole pixels, origin at the top left.
public struct PixelPoint: Sendable, Hashable {
    public var x: Int
    public var y: Int

    public init(x: Int, y: Int) {
        self.x = x
        self.y = y
    }
}

/// The stable id of an element of the live map, written `#12`.
public struct ElementID: Sendable, Hashable, RawRepresentable, CustomStringConvertible {
    public let rawValue: UInt32

    public init(rawValue: UInt32) {
        self.rawValue = rawValue
    }

    public var description: String { "#\(rawValue)" }
}

/// Where a command points: a pixel of the frame, or an element of the live map.
public enum Target: Sendable, Hashable, CustomStringConvertible {
    case pixel(PixelPoint)
    case element(ElementID)

    public var description: String {
        switch self {
        case .pixel(let point): "\(point.x),\(point.y)"
        case .element(let id): id.description
        }
    }
}

public enum MouseButton: String, Sendable, Hashable, CaseIterable {
    case left, right, middle
}

/// The keys of one `press`: any number of modifiers and at most one other key.
public struct KeyChord: Sendable, Hashable, CustomStringConvertible {
    /// In the order written.
    public var modifiers: [Key]
    public var key: Key?

    public init(modifiers: [Key] = [], key: Key? = nil) {
        self.modifiers = modifiers
        self.key = key
    }

    public var description: String {
        (modifiers + (key.map { [$0] } ?? [])).map(\.name).joined(separator: "+")
    }
}

/// One action line.
public enum Command: Sendable, Hashable {
    /// `speed` is in desktop points per second; `nil` uses the user's cursor speed.
    case move(to: Target, speed: Double?)
    case click(at: Target, button: MouseButton, count: Int)
    case holdKey(Key)
    case holdMouse(MouseButton)
    /// Clears every hold.
    case release
    case press(KeyChord)
    /// A named system shortcut, read from the user's settings.
    case hotkey(String)
    /// Typed literally; the escapes are already resolved.
    case text(String)
    /// Whole pixels at the pointer. Positive `dy` shows what is further down, positive `dx`
    /// what is further right.
    case scroll(dy: Int, dx: Int)
    /// `nil` is the short default pause.
    case sleep(milliseconds: Double?)
    /// Seconds on the monotonic clock the model is given.
    case wait(until: Double)
    /// A pause before the next click at that point.
    case confirm(milliseconds: Double, at: Target)
    case confirmCancel
    /// An app by name, bundle identifier or path; or a link or a file's path, opened in its app.
    case open(String)
    /// A short answer shown on screen.
    case say(String)
    case done(summary: String?)

    /// The verb of a command.
    public enum Kind: String, Sendable, Hashable, CaseIterable {
        case move, click, hold, release, press, hotkey, text, scroll, sleep, wait, confirm, open, say, done
    }

    public var kind: Kind {
        switch self {
        case .move: .move
        case .click: .click
        case .holdKey, .holdMouse: .hold
        case .release: .release
        case .press: .press
        case .hotkey: .hotkey
        case .text: .text
        case .scroll: .scroll
        case .sleep: .sleep
        case .wait: .wait
        case .confirm, .confirmCancel: .confirm
        case .open: .open
        case .say: .say
        case .done: .done
        }
    }

    /// The command as one line of the grammar. `CommandParser.parse` reads it back.
    public var line: String {
        switch self {
        case .move(let target, let speed):
            "move \(target)" + (speed.map { " \(Self.number($0))" } ?? "")
        case .click(let target, let button, let count):
            "click \(target)" + (button == .left && count == 1 ? "" : " \(button.rawValue)")
                + (count == 1 ? "" : " \(count)")
        case .holdKey(let key): "hold \(key.name)"
        case .holdMouse(let button): "hold mouse \(button.rawValue)"
        case .release: "release"
        case .press(let chord): "press \(chord)"
        case .hotkey(let name): "hotkey \(name)"
        case .text(let text): "text \(Self.escaped(text))"
        case .scroll(let dy, let dx): dx == 0 ? "scroll \(dy)" : "scroll \(dy),\(dx)"
        case .sleep(let milliseconds): "sleep" + (milliseconds.map { " \(Self.number($0))" } ?? "")
        case .wait(let until): "wait \(Self.number(until))"
        case .confirm(let milliseconds, let target): "confirm \(Self.number(milliseconds)) \(target)"
        case .confirmCancel: "confirm cancel"
        case .open(let name): "open \(name)"
        case .say(let text): "say \(text)"
        case .done(let summary): "done" + (summary.map { " \($0)" } ?? "")
        }
    }

    private static func number(_ value: Double) -> String {
        value == value.rounded() && abs(value) < 1e15 ? String(Int64(value)) : String(value)
    }

    private static func escaped(_ text: String) -> String {
        var result = ""
        for character in text {
            switch character {
            case "\\": result += "\\\\"
            case "\n", "\r\n": result += "\\n"
            default: result.append(character)
            }
        }
        return result
    }
}
