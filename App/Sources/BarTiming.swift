import Clocks
import Foundation

/// The moments of each opening of the command bar by the shortcut, for the bar bench
/// (docs/speed-bench.md, "The bar bench"). Nothing is noted unless
/// `flyhigh.app.barTimingLog` names a file. One JSON line per opening, written off the main
/// thread once the bar is fully drawn, so writing it is not part of what it measures.
@MainActor enum BarTiming {
    private static let log = UserDefaults.standard.string(forKey: "flyhigh.app.barTimingLog")
    private static var marks: [BarMark: Instant] = [:]

    /// The shortcut was pressed with the bar hidden: an opening starts.
    static func pressed() {
        guard log != nil else { return }
        marks = [.hotKey: .now]
    }

    /// A Core Animation time (`CACurrentMediaTime`, a display link's timestamps): seconds on
    /// the uptime clock.
    static func instant(mediaTime: Double) -> Instant {
        Instant(nanoseconds: UInt64(max(0, mediaTime) * 1_000_000_000))
    }

    /// Notes `mark` once per opening. `takesKeys` counts only after `shown`: until `show`
    /// returns the main thread hands no key to the field.
    static func note(_ mark: BarMark, at instant: Instant = .now) {
        guard !marks.isEmpty, marks[mark] == nil, mark != .takesKeys || marks[.shown] != nil else { return }
        marks[mark] = instant
    }

    /// The bar was hidden before it was fully drawn: that opening is not written.
    static func abandon() {
        marks.removeAll()
    }

    /// The opening motion's last frame: writes the line.
    static func drawn(at instant: Instant) {
        guard let log, !marks.isEmpty else { return }
        marks[.drawn] = instant
        let line = Dictionary(uniqueKeysWithValues: marks.map { ($0.key.rawValue, $0.value.nanoseconds) })
        marks.removeAll()
        writer.async {
            guard var data = try? JSONSerialization.data(withJSONObject: line, options: .sortedKeys) else { return }
            data.append(0x0A)
            if !FileManager.default.fileExists(atPath: log) { FileManager.default.createFile(atPath: log, contents: nil) }
            guard let file = FileHandle(forWritingAtPath: log) else { return }
            defer { try? file.close() }
            _ = try? file.seekToEnd()
            try? file.write(contentsOf: data)
        }
    }

    /// One at a time, in order of the openings.
    private static let writer = DispatchQueue(label: "in.turtlebyte.flyhigh.bar-timing", qos: .userInitiated)
}
