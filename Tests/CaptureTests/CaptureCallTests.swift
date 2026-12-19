import Clocks
import Dispatch
import Synchronization
import Testing

@testable import Capture

/// A scripted ScreenCaptureKit call: answers after `delay`, or never.
private final class ScriptedCall: Sendable {
    let late = Mutex<[Int]>([])

    func answer(_ value: Int, after delay: Duration?) -> (@escaping @Sendable (Result<Int, any Error>) -> Void) -> Void {
        { answer in
            guard let delay else { return }
            let (seconds, attoseconds) = delay.components
            DispatchQueue.global().asyncAfter(deadline: .now() + Double(seconds) + Double(attoseconds) / 1e18) {
                answer(.success(value))
            }
        }
    }
}

@Suite struct CaptureCallTests {
    @Test func aCallThatNeverAnswersIsGivenUpOnAtTheBound() async throws {
        let call = ScriptedCall()
        let asked = Instant.now
        await #expect(throws: CaptureError.notAnswering) {
            try await CaptureCall.answer(within: .milliseconds(100), call.answer(1, after: nil))
        }
        let waited = Instant.now.milliseconds(since: asked)
        #expect(waited >= 100 && waited < 1000)
    }

    @Test func aCallAnsweredInTimeGivesItsAnswerAtOnce() async throws {
        let call = ScriptedCall()
        let asked = Instant.now
        let value = try await CaptureCall.answer(within: .seconds(5), call.answer(7, after: .milliseconds(10)))
        #expect(value == 7)
        #expect(Instant.now.milliseconds(since: asked) < 1000)
    }

    @Test func anAnswerAfterTheBoundIsHandedToLateAndNotToTheCaller() async throws {
        let call = ScriptedCall()
        await #expect(throws: CaptureError.notAnswering) {
            try await CaptureCall.answer(within: .milliseconds(50), call.answer(3, after: .milliseconds(200))) { value in
                call.late.withLock { $0.append(value) }
            }
        }
        #expect(call.late.withLock { $0 }.isEmpty)
        let deadline = Instant.now
        while call.late.withLock({ $0 }).isEmpty, Instant.now.milliseconds(since: deadline) < 2000 {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(call.late.withLock { $0 } == [3])
    }
}
