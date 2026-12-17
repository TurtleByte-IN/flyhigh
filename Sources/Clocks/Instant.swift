import Darwin

/// A point on the Mac's uptime clock, in nanoseconds since boot.
///
/// This is the clock behind `mach_absolute_time`: it is the same in every process, never goes
/// backwards and does not advance while the Mac sleeps. ScreenCaptureKit stamps frames and
/// Core Graphics stamps events on it, so instants taken in different processes can be subtracted.
public struct Instant: Sendable, Hashable, Comparable, Codable {
    public let nanoseconds: UInt64

    public init(nanoseconds: UInt64) {
        self.nanoseconds = nanoseconds
    }

    /// Converts a raw `mach_absolute_time` value. Its unit is not nanoseconds on Apple silicon.
    public init(machAbsoluteTime ticks: UInt64) {
        self.init(machAbsoluteTime: ticks, timebase: Self.timebase)
    }

    init(machAbsoluteTime ticks: UInt64, timebase: mach_timebase_info_data_t) {
        let scaled = ticks.multipliedFullWidth(by: UInt64(timebase.numer))
        nanoseconds = UInt64(timebase.denom).dividingFullWidth(scaled).quotient
    }

    public static var now: Instant {
        Instant(nanoseconds: clock_gettime_nsec_np(CLOCK_UPTIME_RAW))
    }

    /// Milliseconds from `earlier` to this instant; negative when this instant is the earlier one.
    public func milliseconds(since earlier: Instant) -> Double {
        if self >= earlier {
            return Double(nanoseconds - earlier.nanoseconds) / 1_000_000
        }
        return -Double(earlier.nanoseconds - nanoseconds) / 1_000_000
    }

    public static func < (lhs: Instant, rhs: Instant) -> Bool {
        lhs.nanoseconds < rhs.nanoseconds
    }

    public init(from decoder: any Decoder) throws {
        nanoseconds = try decoder.singleValueContainer().decode(UInt64.self)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(nanoseconds)
    }

    private static let timebase: mach_timebase_info_data_t = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return info
    }()
}
