import Foundation

/// The file format of a still picture made for a model.
public enum StillFormat: String, Sendable, Codable, CaseIterable {
    /// Accepted by every provider FlyHigh talks to. The default.
    case jpeg
    /// About half the bytes of JPEG and many times slower to make. Of the providers read on
    /// 17 December 2026 only Gemini accepts it.
    case heic

    public var mimeType: String {
        switch self {
        case .jpeg: "image/jpeg"
        case .heic: "image/heic"
        }
    }
}

/// How one still is made from a frame.
public struct StillOptions: Sendable, Hashable, Codable {
    public var format: StillFormat
    /// 0 (smallest file) to 1 (best picture).
    public var quality: Double

    public init(format: StillFormat = .jpeg, quality: Double = 0.7) {
        self.format = format
        self.quality = min(max(quality, 0), 1)
    }
}

/// The Capture module's settings. Stored in `UserDefaults`, one value per key, every key starting
/// `flyhigh.capture.`.
public struct CaptureSettings: Sendable, Equatable, Codable {
    /// The long edge, in pixels, of the picture a model is sent. 1568 is the largest picture
    /// every Claude model takes without shrinking it again; the newer ones take 2576.
    /// (https://platform.claude.com/docs/en/build-with-claude/vision, "Resolution and token cost")
    public var longEdge = 1568
    public var format = StillFormat.jpeg
    /// 0 (smallest file) to 1 (best picture).
    public var quality = 0.7
    /// The most frames a second to take. `nil` is the display's own refresh rate. A still screen
    /// yields no frames at any setting.
    public var maximumFramesPerSecond: Int?
    /// Whether the pointer is drawn into frames.
    public var showsPointer = true
    /// The long edge, in pixels, of the small picture of a display that is not the main view.
    public var thumbnailLongEdge = 320

    public init() {}

    public var stillOptions: StillOptions {
        StillOptions(format: format, quality: quality)
    }

    public static let keyPrefix = "flyhigh.capture."

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case longEdge, format, quality, maximumFramesPerSecond, showsPointer, thumbnailLongEdge

        var defaultsKey: String { CaptureSettings.keyPrefix + rawValue }
    }

    /// Reads the stored settings. A value that is missing or out of range keeps its default.
    public init(defaults: UserDefaults) {
        func whole(_ key: CodingKeys, atLeast minimum: Int) -> Int? {
            guard defaults.object(forKey: key.defaultsKey) != nil else { return nil }
            let value = defaults.integer(forKey: key.defaultsKey)
            return value >= minimum ? value : nil
        }
        longEdge = whole(.longEdge, atLeast: 64) ?? longEdge
        thumbnailLongEdge = whole(.thumbnailLongEdge, atLeast: 16) ?? thumbnailLongEdge
        maximumFramesPerSecond = whole(.maximumFramesPerSecond, atLeast: 1)
        if let name = defaults.string(forKey: CodingKeys.format.defaultsKey), let stored = StillFormat(rawValue: name) {
            format = stored
        }
        if defaults.object(forKey: CodingKeys.quality.defaultsKey) != nil {
            quality = min(max(defaults.double(forKey: CodingKeys.quality.defaultsKey), 0), 1)
        }
        if defaults.object(forKey: CodingKeys.showsPointer.defaultsKey) != nil {
            showsPointer = defaults.bool(forKey: CodingKeys.showsPointer.defaultsKey)
        }
    }

    public func save(to defaults: UserDefaults) {
        defaults.set(longEdge, forKey: CodingKeys.longEdge.defaultsKey)
        defaults.set(format.rawValue, forKey: CodingKeys.format.defaultsKey)
        defaults.set(quality, forKey: CodingKeys.quality.defaultsKey)
        defaults.set(showsPointer, forKey: CodingKeys.showsPointer.defaultsKey)
        defaults.set(thumbnailLongEdge, forKey: CodingKeys.thumbnailLongEdge.defaultsKey)
        if let maximumFramesPerSecond {
            defaults.set(maximumFramesPerSecond, forKey: CodingKeys.maximumFramesPerSecond.defaultsKey)
        } else {
            defaults.removeObject(forKey: CodingKeys.maximumFramesPerSecond.defaultsKey)
        }
    }
}
