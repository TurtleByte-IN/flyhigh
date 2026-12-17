import Darwin
import Foundation
import Testing

@testable import Clocks

@Suite struct InstantTests {
    @Test func convertsMachTicksWithTheTimebase() {
        // Apple silicon's timebase: one tick is 125/3 nanoseconds.
        let timebase = mach_timebase_info_data_t(numer: 125, denom: 3)
        #expect(Instant(machAbsoluteTime: 3, timebase: timebase).nanoseconds == 125)
        #expect(Instant(machAbsoluteTime: 24_000_000, timebase: timebase).nanoseconds == 1_000_000_000)
    }

    @Test func convertsTicksTooLargeToMultiplyIn64Bits() {
        let timebase = mach_timebase_info_data_t(numer: 125, denom: 3)
        let ticks = UInt64.max / 100
        #expect(Instant(machAbsoluteTime: ticks, timebase: timebase).nanoseconds == ticks / 3 * 125 + (ticks % 3) * 125 / 3)
    }

    @Test func agreesWithTheSystemClockForRawTicks() {
        let before = Instant.now
        let fromTicks = Instant(machAbsoluteTime: mach_absolute_time())
        let after = Instant.now
        #expect(before <= fromTicks && fromTicks <= after)
    }

    @Test func measuresMillisecondsInBothDirections() {
        let earlier = Instant(nanoseconds: 1_000_000)
        let later = Instant(nanoseconds: 3_500_000)
        #expect(later.milliseconds(since: earlier) == 2.5)
        #expect(earlier.milliseconds(since: later) == -2.5)
    }

    @Test func travelsAsABareNumber() throws {
        let data = try JSONEncoder().encode([Instant(nanoseconds: 42)])
        #expect(String(decoding: data, as: UTF8.self) == "[42]")
        #expect(try JSONDecoder().decode([Instant].self, from: data) == [Instant(nanoseconds: 42)])
    }
}

@Suite struct SummaryTests {
    @Test func takesNearestRankPercentiles() throws {
        let summary = try #require(Summary(of: (1...20).reversed().map(Double.init)))
        #expect(summary.count == 20)
        #expect(summary.min == 1)
        #expect(summary.p50 == 10)
        #expect(summary.p95 == 19)
        #expect(summary.max == 20)
        #expect(summary.mean == 10.5)
    }

    @Test func oneSampleIsEveryStatistic() throws {
        let summary = try #require(Summary(of: [7]))
        #expect(summary.p50 == 7)
        #expect(summary.p95 == 7)
    }

    @Test func p95OfAHundredIsTheNinetyFifth() throws {
        let summary = try #require(Summary(of: (1...100).map(Double.init)))
        #expect(summary.p50 == 50)
        #expect(summary.p95 == 95)
    }

    @Test func noSamplesNoSummary() {
        #expect(Summary(of: []) == nil)
    }
}
