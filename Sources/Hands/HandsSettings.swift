import Foundation

/// How fast FlyHigh moves the pointer when a `move` names no speed.
public enum CursorSpeed: String, Sendable, Codable, CaseIterable {
    case deliberate, balanced, fast

    /// Desktop points per second, calibrated for a move of 600 points. `nil` for `fast`, which
    /// moves at once.
    public var pointsPerSecond: Double? {
        switch self {
        case .deliberate: 1200
        case .balanced: 3000
        case .fast: nil
        }
    }

    /// How long a move of `distance` points takes: `speed` points per second when the command
    /// names one, else this preset's rate. The rate holds for a move of 600 points; a longer
    /// move is faster and a shorter one slower, as a hand's is.
    public func seconds(toMove distance: Double, speed: Double? = nil) -> Double {
        if let speed { return distance / speed }
        guard let rate = pointsPerSecond else { return 0 }
        return 600 / rate * log2(1 + distance / 600)
    }
}

/// The settings Hands owns. Stored in `UserDefaults` under keys starting `flyhigh.hands.`.
public struct HandsSettings: Sendable, Equatable, Codable {
    /// FlyHigh takes over the Mac's own pointer and moves it wherever it acts. Off: the
    /// user's pointer stays where the user left it. FlyHigh then acts through accessibility,
    /// and where an app can only be driven with the real pointer it borrows it for that one
    /// action and puts it back.
    public var takesOverPointer = false
    public var cursorSpeed = CursorSpeed.fast
    /// Extra time before clicks and drag starts resume after the user moves the pointer.
    public var pointerQuietMilliseconds = 250.0
    /// Extra time before keyboard commands, clicks and drag starts resume after the user
    /// presses a key.
    public var keyboardQuietMilliseconds = 600.0
    /// Extra time before any command resumes after the user clicks, drags or scrolls.
    public var clickQuietMilliseconds = 500.0

    public init() {}

    private enum Keys {
        static let cursorSpeed = "flyhigh.hands.cursorSpeed"
        static let pointerQuiet = "flyhigh.hands.pointerQuietMilliseconds"
        static let keyboardQuiet = "flyhigh.hands.keyboardQuietMilliseconds"
        static let clickQuiet = "flyhigh.hands.clickQuietMilliseconds"
        static let takesOverPointer = "flyhigh.hands.takesOverPointer"
    }

    /// Reads the stored settings; what is missing or unreadable keeps its default.
    public init(defaults: UserDefaults) {
        if let speed = defaults.string(forKey: Keys.cursorSpeed).flatMap(CursorSpeed.init(rawValue:)) {
            cursorSpeed = speed
        }
        func milliseconds(_ key: String, _ fallback: Double) -> Double {
            guard let value = defaults.object(forKey: key) as? Double, value.isFinite, value >= 0 else {
                return fallback
            }
            return value
        }
        pointerQuietMilliseconds = milliseconds(Keys.pointerQuiet, pointerQuietMilliseconds)
        keyboardQuietMilliseconds = milliseconds(Keys.keyboardQuiet, keyboardQuietMilliseconds)
        clickQuietMilliseconds = milliseconds(Keys.clickQuiet, clickQuietMilliseconds)
        takesOverPointer = defaults.object(forKey: Keys.takesOverPointer) as? Bool ?? takesOverPointer
    }

    public func save(to defaults: UserDefaults) {
        defaults.set(cursorSpeed.rawValue, forKey: Keys.cursorSpeed)
        defaults.set(pointerQuietMilliseconds, forKey: Keys.pointerQuiet)
        defaults.set(keyboardQuietMilliseconds, forKey: Keys.keyboardQuiet)
        defaults.set(clickQuietMilliseconds, forKey: Keys.clickQuiet)
        defaults.set(takesOverPointer, forKey: Keys.takesOverPointer)
    }
}
