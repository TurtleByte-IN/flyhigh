import Clocks
import Foundation

/// Says whether a chunk of audio is loud enough to be speech. It measures loudness against the
/// room's noise floor, taken as the quietest moment of the last two seconds: speech has gaps
/// that reach down to the room, a steady hum does not, so the hum stops counting within that time.
struct LoudnessGate {
    /// Louder than the floor by this much counts.
    static let marginDecibels = 12.0
    /// Nothing quieter than this counts, however quiet the room.
    static let quietestSpeechDecibels = -50.0
    static let floorWindowSeconds = 2.0

    private var recent: [(level: Double, seconds: Double)] = []
    private var recentSeconds = 0.0

    /// Loudness relative to full scale, in decibels: 0 is the loudest a sample can be.
    static func decibels(_ samples: [Int16]) -> Double {
        guard !samples.isEmpty else { return -.infinity }
        var sum = 0.0
        for sample in samples {
            let value = Double(sample) / 32768
            sum += value * value
        }
        return 10 * log10(sum / Double(samples.count))
    }

    mutating func isLoud(_ chunk: AudioChunk) -> Bool {
        let level = max(Self.decibels(chunk.samples), -90)
        recent.append((level, chunk.seconds))
        recentSeconds += chunk.seconds
        while let oldest = recent.first, recentSeconds - oldest.seconds >= Self.floorWindowSeconds {
            recentSeconds -= oldest.seconds
            recent.removeFirst()
        }
        // Until two seconds have been heard the room is taken to be quiet, so that speech which
        // starts together with the microphone still counts.
        let known = recentSeconds >= Self.floorWindowSeconds
        let floor = recent.reduce(known ? level : -.infinity) { min($0, $1.level) }
        return level > max(floor + Self.marginDecibels, Self.quietestSpeechDecibels)
    }
}

/// Finds where speech starts and where a pause ends it, from loud and quiet stretches of audio.
/// Times are the audio's own, so the result does not depend on how fast chunks are delivered.
struct Endpointer {
    enum Event: Equatable {
        /// Speech began at this instant.
        case began(Instant)
        /// The pause ran out. Speech ended at this instant.
        case ended(Instant)
    }

    /// Sound this long counts as speech, not a click.
    static let onsetSeconds = 0.06
    /// A gap this long before the onset is reached starts the count again.
    static let onsetGapSeconds = 0.04

    /// How much quiet ends the speech. `.infinity`: never, as in push to talk.
    var pause: Double

    private enum State {
        case quiet
        case rising(start: Instant, loud: Double, lastLoud: Instant)
        case speaking(start: Instant, lastLoud: Instant)
    }
    private var state = State.quiet

    init(pause: Double) {
        self.pause = pause
    }

    /// When the speech now being heard began; `nil` between utterances.
    var speechStart: Instant? {
        if case .speaking(let start, _) = state { start } else { nil }
    }

    /// The end of the last loud stretch of the speech now being heard.
    var lastLoud: Instant? {
        if case .speaking(_, let lastLoud) = state { lastLoud } else { nil }
    }

    mutating func reset() {
        state = .quiet
    }

    mutating func hear(loud: Bool, from: Instant, to: Instant) -> Event? {
        switch (state, loud) {
        case (.quiet, true):
            state = .rising(start: from, loud: 0, lastLoud: from)
            return hear(loud: true, from: from, to: to)
        case (.quiet, false):
            return nil
        case (.rising(let start, let soFar, _), true):
            let total = soFar + to.seconds(since: from)
            if total >= Self.onsetSeconds {
                state = .speaking(start: start, lastLoud: to)
                return .began(start)
            }
            state = .rising(start: start, loud: total, lastLoud: to)
            return nil
        case (.rising(_, _, let lastLoud), false):
            if to.seconds(since: lastLoud) > Self.onsetGapSeconds {
                state = .quiet
            }
            return nil
        case (.speaking(let start, _), true):
            state = .speaking(start: start, lastLoud: to)
            return nil
        case (.speaking(_, let lastLoud), false):
            guard to.seconds(since: lastLoud) >= pause else { return nil }
            state = .quiet
            return .ended(lastLoud)
        }
    }
}

/// Notices a microphone that delivers only digital silence. A live microphone always carries
/// some noise, so samples that stay at zero for seconds mean a muted or dead input.
struct SilenceWatch {
    static let limitSeconds = 3.0
    /// A sample this small is silence.
    static let quietest: Int16 = 1

    private var silentSeconds = 0.0
    private var reported = false

    /// `true` once each time the silence has lasted `limitSeconds`.
    mutating func hear(_ chunk: AudioChunk) -> Bool {
        guard chunk.samples.allSatisfy({ abs(Int32($0)) <= Int32(Self.quietest) }) else {
            silentSeconds = 0
            reported = false
            return false
        }
        silentSeconds += chunk.seconds
        guard silentSeconds >= Self.limitSeconds, !reported else { return false }
        reported = true
        return true
    }
}
