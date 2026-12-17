import Clocks

/// A stretch of microphone audio: 16 kHz, one channel, signed 16-bit samples.
public struct AudioChunk: Sendable, Equatable {
    public static let sampleRate = 16_000

    public var samples: [Int16]
    /// When the first sample reached the microphone, as near as the audio system reports it.
    public var start: Instant
    /// `true` on the first chunk after capture restarted because the device or its format changed.
    public var afterDeviceChange: Bool

    public init(samples: [Int16], start: Instant, afterDeviceChange: Bool = false) {
        self.samples = samples
        self.start = start
        self.afterDeviceChange = afterDeviceChange
    }

    public var seconds: Double {
        Double(samples.count) / Double(Self.sampleRate)
    }

    /// When the sample after the last one reaches the microphone.
    public var end: Instant {
        start.advanced(bySeconds: seconds)
    }
}

/// Where audio comes from: the microphone in the app, a file in tests and the bench.
public protocol AudioSource: Sendable {
    /// Does the slow one-time setup ahead of the first `chunks()`, so that one starts quickly.
    func prepare() async
    /// Starts capture. Capture stops when the stream's consumer stops reading it. Throws a
    /// `HearingError` when capture cannot start or cannot go on.
    func chunks() -> AsyncThrowingStream<AudioChunk, any Error>
}

extension Instant {
    func advanced(bySeconds seconds: Double) -> Instant {
        let shift = (seconds * 1_000_000_000).rounded()
        if shift >= 0 {
            return Instant(nanoseconds: nanoseconds &+ UInt64(shift))
        }
        let back = UInt64(-shift)
        return Instant(nanoseconds: nanoseconds > back ? nanoseconds - back : 0)
    }

    func seconds(since earlier: Instant) -> Double {
        milliseconds(since: earlier) / 1000
    }
}
