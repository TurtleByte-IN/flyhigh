import Foundation

/// The user's choices for hearing. Each field is stored in `UserDefaults` under
/// `flyhigh.hearing.<field>`.
public struct HearingSettings: Codable, Sendable, Equatable {
    public enum Mode: String, Codable, Sendable {
        /// Listening only while the talk key is held; the request ends on release.
        case pushToTalk
        /// Listening all the time; the request ends on a short pause.
        case open
    }

    /// Which of Apple's on-device transcribers reads the speech. Both run on this Mac only.
    public enum Engine: String, Codable, Sendable {
        /// `SpeechTranscriber`: the newer model. First words arrive later, in steps of about a
        /// second, but it is more accurate and stays quiet on noise.
        case speech
        /// `DictationTranscriber`: the model behind system dictation. Words arrive one by one and
        /// sooner, but it can turn a noise into a word.
        case dictation
    }

    /// Open by default: a spoken command ends on a pause and starts at once, with no click
    /// (FLY-67, Tilak, 18 December 2026: "it should auto detect the command").
    public var mode = Mode.open
    /// Open listening: how long a pause ends the request, in seconds.
    public var pauseSeconds = 0.6
    /// Open listening: speech that starts within this many seconds after a request ended carries
    /// that request on, instead of starting a new one.
    public var carryOnSeconds = 2.0
    /// A BCP 47 tag such as `en-GB` to pin the language. `nil` follows the system language.
    public var language: String?
    public var engine = Engine.speech
    /// Push to talk: keep the microphone running between holds, so the first word is not cut
    /// off while the microphone starts. Audio captured between holds is thrown away. Mute still
    /// stops the microphone.
    public var keepsMicrophoneOpen = true

    public init() {}

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = HearingSettings()
        mode = try values.decodeIfPresent(Mode.self, forKey: .mode) ?? defaults.mode
        pauseSeconds = try values.decodeIfPresent(Double.self, forKey: .pauseSeconds) ?? defaults.pauseSeconds
        carryOnSeconds = try values.decodeIfPresent(Double.self, forKey: .carryOnSeconds) ?? defaults.carryOnSeconds
        language = try values.decodeIfPresent(String.self, forKey: .language)
        engine = try values.decodeIfPresent(Engine.self, forKey: .engine) ?? defaults.engine
        keepsMicrophoneOpen =
            try values.decodeIfPresent(Bool.self, forKey: .keepsMicrophoneOpen) ?? defaults.keepsMicrophoneOpen
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case mode, pauseSeconds, carryOnSeconds, language, engine, keepsMicrophoneOpen
    }

    static let keyPrefix = "flyhigh.hearing."

    /// The pause in use: the setting, kept between 0.2 and 5 seconds.
    var pause: Double {
        min(max(pauseSeconds, 0.2), 5)
    }

    /// Reads the stored settings. A field that is missing or unreadable takes its default.
    public static func load(from store: UserDefaults = .standard) -> HearingSettings {
        var stored: [String: Any] = [:]
        for key in CodingKeys.allCases {
            stored[key.rawValue] = store.object(forKey: keyPrefix + key.rawValue)
        }
        guard JSONSerialization.isValidJSONObject(stored),
            let data = try? JSONSerialization.data(withJSONObject: stored),
            let settings = try? JSONDecoder().decode(HearingSettings.self, from: data)
        else { return HearingSettings() }
        return settings
    }

    public func save(to store: UserDefaults = .standard) {
        let fields = (try? JSONEncoder().encode(self))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        for key in CodingKeys.allCases {
            if let value = fields[key.rawValue] {
                store.set(value, forKey: Self.keyPrefix + key.rawValue)
            } else {
                store.removeObject(forKey: Self.keyPrefix + key.rawValue)
            }
        }
    }
}
