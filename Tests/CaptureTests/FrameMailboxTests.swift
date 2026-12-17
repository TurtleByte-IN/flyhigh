import Clocks
import Testing

@testable import Capture

@Suite struct FrameMailboxTests {
    /// A frame that arrives at `nanoseconds` and, as real frames do, is displayed later than that.
    private func frame(arrivingAt nanoseconds: UInt64) -> CapturedFrame {
        CapturedFrame(
            arrived: Instant(nanoseconds: nanoseconds),
            ready: Instant(nanoseconds: nanoseconds + 1),
            displayTime: Instant(nanoseconds: nanoseconds + 1_000),
            pixelWidth: 2,
            pixelHeight: 2
        )
    }

    @Test func handsOverAFrameThatIsAlreadyNewEnough() async throws {
        let mailbox = FrameMailbox()
        mailbox.deliver(frame(arrivingAt: 200))
        let got = try await mailbox.next(arrivingAfter: Instant(nanoseconds: 100), timeout: .seconds(5))
        #expect(got == frame(arrivingAt: 200))
    }

    @Test func aFrameThatArrivedEarlierIsStaleEvenIfDisplayedLater() async {
        let mailbox = FrameMailbox()
        mailbox.deliver(frame(arrivingAt: 50))
        await #expect(throws: CaptureError.timedOut) {
            try await mailbox.next(arrivingAfter: Instant(nanoseconds: 100), timeout: .milliseconds(20))
        }
    }

    @Test func waitsPastFramesThatAreTooOld() async throws {
        let mailbox = FrameMailbox()
        let waiting = Task {
            try await mailbox.next(arrivingAfter: Instant(nanoseconds: 100), timeout: .seconds(5))
        }
        // Give the wait time to register, then deliver a stale frame, one at the threshold, and a fresh one.
        try await Task.sleep(for: .milliseconds(50))
        mailbox.deliver(frame(arrivingAt: 90))
        mailbox.deliver(frame(arrivingAt: 100))
        mailbox.deliver(frame(arrivingAt: 150))
        #expect(try await waiting.value == frame(arrivingAt: 150))
    }

    @Test func aStoppedStreamEndsWaitsNowAndLater() async {
        let mailbox = FrameMailbox()
        let stopped = CaptureError.stopped(reason: "display went away")
        let waiting = Task {
            try await mailbox.next(arrivingAfter: Instant(nanoseconds: 100), timeout: .seconds(5))
        }
        try? await Task.sleep(for: .milliseconds(50))
        mailbox.fail(stopped)
        await #expect(throws: stopped) { try await waiting.value }
        await #expect(throws: stopped) {
            try await mailbox.next(arrivingAfter: Instant(nanoseconds: 0), timeout: .seconds(5))
        }
    }
}
