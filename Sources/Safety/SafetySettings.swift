import Foundation

/// The Safety module's settings. Stored as one JSON value in `UserDefaults` under
/// `flyhigh.safety.settings`. A field missing from a stored value takes its default.
///
/// Only the user's own choices in FlyHigh's settings change these. Nothing in `LocalRules` or
/// in a `ProposedAction` can: text read from the screen is never a setting.
public struct SafetySettings: Sendable, Equatable, Codable {
    /// The five kinds of action FlyHigh waits before.
    public enum Pause: String, Sendable, Codable, CaseIterable {
        case sending
        case deleting
        case paying
        case passwordField
        case closingUnsaved

        /// Only the pauses before sending and before closing can be turned off. Deleting for
        /// good, paying and password fields always pause.
        public var canBeTurnedOff: Bool {
            self == .sending || self == .closingUnsaved
        }
    }

    public static let defaultPauseMilliseconds = 3000
    /// A pause shorter than this is no pause: the user could not react.
    public static let shortestPauseMilliseconds = 1000
    public static let longestPauseMilliseconds = 60_000

    /// How long FlyHigh waits. Kept between the shortest and the longest pause.
    public var pauseMilliseconds: Int {
        didSet { pauseMilliseconds = Self.clamped(pauseMilliseconds) }
    }
    /// Bundle identifiers of off-limits apps the user allowed, lowercased.
    public private(set) var allowedApps: Set<String>
    /// Bundle identifiers the user blocked, lowercased. A block wins over an allow.
    public private(set) var blockedApps: Set<String>
    /// Identifiers of off-limits parts of apps the user allowed (`OffLimitsPart.identifier`),
    /// lowercased. Allowing the app a part belongs to does not allow the part.
    public private(set) var allowedParts: Set<String>
    public private(set) var pausesTurnedOff: Set<Pause>

    public init() {
        pauseMilliseconds = Self.defaultPauseMilliseconds
        allowedApps = []
        blockedApps = []
        allowedParts = []
        pausesTurnedOff = []
    }

    public func isOn(_ pause: Pause) -> Bool {
        !pausesTurnedOff.contains(pause)
    }

    /// Turns a pause on or off. Returns `false`, and changes nothing, for a pause that cannot
    /// be turned off.
    @discardableResult
    public mutating func turn(_ pause: Pause, on: Bool) -> Bool {
        if on {
            pausesTurnedOff.remove(pause)
            return true
        }
        guard pause.canBeTurnedOff else { return false }
        pausesTurnedOff.insert(pause)
        return true
    }

    /// Lets FlyHigh work in an app, lifting an off-limits rule or a block of the user's own.
    public mutating func allow(app bundleIdentifier: String) {
        let identifier = bundleIdentifier.lowercased()
        blockedApps.remove(identifier)
        allowedApps.insert(identifier)
    }

    /// Keeps FlyHigh out of an app, whether or not it is on the starting list.
    public mutating func block(app bundleIdentifier: String) {
        let identifier = bundleIdentifier.lowercased()
        allowedApps.remove(identifier)
        blockedApps.insert(identifier)
    }

    /// Forgets the user's choice for an app: the starting list decides again.
    public mutating func forget(app bundleIdentifier: String) {
        let identifier = bundleIdentifier.lowercased()
        allowedApps.remove(identifier)
        blockedApps.remove(identifier)
    }

    /// Lets FlyHigh work in an off-limits part of an app, such as Privacy & Security in System
    /// Settings. A block of the whole app still wins.
    public mutating func allow(part identifier: String) {
        allowedParts.insert(identifier.lowercased())
    }

    /// Forgets that the user allowed a part: it is off limits again.
    public mutating func forget(part identifier: String) {
        allowedParts.remove(identifier.lowercased())
    }

    private static func clamped(_ milliseconds: Int) -> Int {
        min(max(milliseconds, shortestPauseMilliseconds), longestPauseMilliseconds)
    }

    // MARK: Storage

    private enum CodingKeys: String, CodingKey {
        case pauseMilliseconds, allowedApps, blockedApps, allowedParts, pausesTurnedOff
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let lowercased = { (apps: Set<String>?) in Set((apps ?? []).map { $0.lowercased() }) }
        pauseMilliseconds = Self.clamped(
            try values.decodeIfPresent(Int.self, forKey: .pauseMilliseconds) ?? Self.defaultPauseMilliseconds
        )
        blockedApps = lowercased(try values.decodeIfPresent(Set<String>.self, forKey: .blockedApps))
        var allowed = lowercased(try values.decodeIfPresent(Set<String>.self, forKey: .allowedApps))
            .subtracting(blockedApps)
        // A value saved before parts existed has no `allowedParts`. Then all of System Settings
        // was one off-limits app, and allowing it also opened Privacy & Security. That
        // allowance is dropped: the rest of the app needs none now, and the part is allowed
        // only by itself.
        if !values.contains(.allowedParts) { allowed.subtract(OffLimitsParts.formerWholeAppIdentifiers) }
        allowedApps = allowed
        allowedParts = lowercased(try values.decodeIfPresent(Set<String>.self, forKey: .allowedParts))
        // A stored value cannot turn off a pause the settings cannot.
        pausesTurnedOff = (try values.decodeIfPresent(Set<Pause>.self, forKey: .pausesTurnedOff) ?? [])
            .filter(\.canBeTurnedOff)
    }

    public static let storageKey = "flyhigh.safety.settings"

    /// The saved settings, or the defaults when none are saved or the saved value cannot be read.
    public static func load(from defaults: UserDefaults = .standard) -> SafetySettings {
        guard let data = defaults.data(forKey: storageKey),
              let settings = try? JSONDecoder().decode(SafetySettings.self, from: data)
        else { return SafetySettings() }
        return settings
    }

    public func save(to defaults: UserDefaults = .standard) throws {
        defaults.set(try JSONEncoder().encode(self), forKey: Self.storageKey)
    }
}
