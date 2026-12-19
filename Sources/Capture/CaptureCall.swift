import Dispatch
import Synchronization

/// One call to ScreenCaptureKit, waited for no longer than a bound.
///
/// ScreenCaptureKit's calls are answered by a system service, which can stop answering: a task
/// then waited for ever on capture, the model never asked (FLY-84). None of those calls can be
/// cancelled, so a call not answered in time is given up on: its caller gets
/// `CaptureError.notAnswering`, and an answer that still comes is handed to `late`, which
/// undoes what it did (a stream that started late is stopped).
enum CaptureCall {
    /// How long ScreenCaptureKit is given to answer one call: setting up a stream asks for what
    /// can be shared and then starts the stream, each within this. The slowest normal answer
    /// measured in the virtual Mac took about 1 s, with screen recordings running beside it
    /// (AGENTS.md, "Seeing the screen").
    static let patience = Duration.seconds(5)

    static func answer<Value: Sendable>(
        within limit: Duration = patience,
        _ call: (@escaping @Sendable (Result<Value, any Error>) -> Void) -> Void,
        late: @escaping @Sendable (Value) -> Void = { _ in }
    ) async throws -> Value {
        let waiter = Waiter<Value>()
        return try await withCheckedThrowingContinuation { continuation in
            waiter.wait(continuation)
            call { result in
                guard !waiter.resume(with: result), case .success(let value) = result else { return }
                late(value)
            }
            // The bound fires whether or not the answer came first; after an answer it finds
            // the caller resumed and does nothing.
            let (seconds, attoseconds) = limit.components
            DispatchQueue.global(qos: .userInteractive).asyncAfter(
                deadline: .now() + Double(seconds) + Double(attoseconds) / 1e18
            ) { _ = waiter.resume(with: .failure(CaptureError.notAnswering)) }
        }
    }

    /// The caller's continuation, resumed by whichever comes first: the answer or the bound.
    private final class Waiter<Value: Sendable>: Sendable {
        private let continuation = Mutex<CheckedContinuation<Value, any Error>?>(nil)

        func wait(_ continuation: CheckedContinuation<Value, any Error>) {
            self.continuation.withLock { $0 = continuation }
        }

        /// Resumes the caller with `result`; `false` when the caller was resumed before.
        func resume(with result: Result<Value, any Error>) -> Bool {
            guard let continuation = continuation.withLock({ $0.take() }) else { return false }
            continuation.resume(with: result)
            return true
        }
    }
}
