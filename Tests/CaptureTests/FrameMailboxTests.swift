import Clocks
import CoreGraphics
import Testing

@testable import Capture

let testGeometry = FrameGeometry(
    displayID: 1,
    pixelWidth: 100,
    pixelHeight: 50,
    screenRect: CGRect(x: 0, y: 0, width: 200, height: 100),
    displayScale: 2
)

/// A frame that arrives at `nanoseconds` and, as real frames do, is displayed later than that.
func testFrame(
    arrivingAt nanoseconds: UInt64,
    sequence: UInt64 = 1,
    changed: [PixelRect] = [],
    geometry: FrameGeometry = testGeometry
) -> CapturedFrame {
    CapturedFrame(
        sequence: sequence,
        arrived: Instant(nanoseconds: nanoseconds),
        displayTime: Instant(nanoseconds: nanoseconds + 1_000),
        geometry: geometry,
        changed: changed
    )
}

@Suite struct FrameMailboxTests {
    @Test func handsOverAFrameThatIsAlreadyNewEnough() async throws {
        let mailbox = FrameMailbox()
        mailbox.deliver(testFrame(arrivingAt: 200))
        let got = try await mailbox.next(arrivingAfter: Instant(nanoseconds: 100), timeout: .seconds(5))
        #expect(got == testFrame(arrivingAt: 200))
    }

    @Test func aFrameThatArrivedEarlierIsStaleEvenIfDisplayedLater() async {
        let mailbox = FrameMailbox()
        mailbox.deliver(testFrame(arrivingAt: 50))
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
        mailbox.deliver(testFrame(arrivingAt: 90, sequence: 1))
        mailbox.deliver(testFrame(arrivingAt: 100, sequence: 2))
        mailbox.deliver(testFrame(arrivingAt: 150, sequence: 3))
        #expect(try await waiting.value == testFrame(arrivingAt: 150, sequence: 3))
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

@Suite struct ScreenChangeTests {
    private let whole = PixelRect(x: 0, y: 0, width: 100, height: 50)

    @Test func nothingChangedSinceTheNewestFrame() {
        let mailbox = FrameMailbox()
        let first = testFrame(arrivingAt: 10, sequence: 1, changed: [whole])
        mailbox.deliver(first)
        #expect(mailbox.change(since: first) == .nothing)
    }

    @Test func joinsWhatTheSkippedFramesChanged() {
        let mailbox = FrameMailbox()
        let first = testFrame(arrivingAt: 10, sequence: 1, changed: [whole])
        mailbox.deliver(first)
        mailbox.deliver(testFrame(arrivingAt: 20, sequence: 2, changed: [PixelRect(x: 10, y: 10, width: 5, height: 5)]))
        mailbox.deliver(testFrame(arrivingAt: 30, sequence: 3, changed: []))
        mailbox.deliver(testFrame(arrivingAt: 40, sequence: 4, changed: [PixelRect(x: 40, y: 20, width: 10, height: 10)]))
        #expect(mailbox.change(since: first) == .within(PixelRect(x: 10, y: 10, width: 40, height: 20)))
    }

    @Test func framesThatChangedNothingVisibleAreNoChange() {
        let mailbox = FrameMailbox()
        let first = testFrame(arrivingAt: 10, sequence: 1, changed: [whole])
        mailbox.deliver(first)
        mailbox.deliver(testFrame(arrivingAt: 20, sequence: 2, changed: []))
        #expect(mailbox.change(since: first) == .nothing)
    }

    @Test func everythingWhenMoreFramesPassedThanAreRemembered() {
        let mailbox = FrameMailbox()
        let first = testFrame(arrivingAt: 10, sequence: 1, changed: [whole])
        mailbox.deliver(first)
        let small = [PixelRect(x: 1, y: 1, width: 1, height: 1)]
        for sequence in 2...UInt64(FrameMailbox.remembered + 2) {
            mailbox.deliver(testFrame(arrivingAt: 10 * sequence, sequence: sequence, changed: small))
        }
        #expect(mailbox.change(since: first) == .everything)
    }

    @Test func everythingAfterCaptureWasSetUpAnew() {
        let mailbox = FrameMailbox()
        let first = testFrame(arrivingAt: 10, sequence: 1, changed: [whole])
        mailbox.deliver(first)
        mailbox.reset(after: 1)
        #expect(mailbox.latest == nil)
        #expect(mailbox.change(since: first) == .everything)
        mailbox.deliver(testFrame(arrivingAt: 20, sequence: 2, changed: [PixelRect(x: 1, y: 1, width: 1, height: 1)]))
        #expect(mailbox.change(since: first) == .everything)
    }
}
