import Clocks
import Synchronization

/// Holds the newest frame and hands it to whoever waits for a frame newer than some instant.
final class FrameMailbox: Sendable {
    private struct Waiter {
        let id: UInt64
        let after: Instant
        let continuation: CheckedContinuation<CapturedFrame, any Error>
    }

    private struct State {
        var latest: CapturedFrame?
        var failure: CaptureError?
        var waiters: [Waiter] = []
        var lastID: UInt64 = 0
        /// Waits whose time ran out before they were registered.
        var expired: Set<UInt64> = []
    }

    private let state = Mutex(State())

    var latest: CapturedFrame? {
        state.withLock { $0.latest }
    }

    func deliver(_ frame: CapturedFrame) {
        let served = state.withLock { state -> [Waiter] in
            state.latest = frame
            let served = state.waiters.filter { frame.arrived > $0.after }
            state.waiters.removeAll { frame.arrived > $0.after }
            return served
        }
        for waiter in served {
            waiter.continuation.resume(returning: frame)
        }
    }

    /// Ends every wait, now and later, with `error`.
    func fail(_ error: CaptureError) {
        let waiters = state.withLock { state -> [Waiter] in
            state.failure = error
            defer { state.waiters = [] }
            return state.waiters
        }
        for waiter in waiters {
            waiter.continuation.resume(throwing: error)
        }
    }

    func next(arrivingAfter after: Instant, timeout: Duration) async throws -> CapturedFrame {
        let id = state.withLock { state -> UInt64 in
            state.lastID += 1
            return state.lastID
        }
        let timer = Task {
            try await Task.sleep(for: timeout)
            self.expire(id)
        }
        defer { timer.cancel() }

        return try await withCheckedThrowingContinuation { continuation in
            let settled = state.withLock { state -> Result<CapturedFrame, any Error>? in
                if let failure = state.failure {
                    return .failure(failure)
                }
                if let latest = state.latest, latest.arrived > after {
                    return .success(latest)
                }
                if state.expired.remove(id) != nil {
                    return .failure(CaptureError.timedOut)
                }
                state.waiters.append(Waiter(id: id, after: after, continuation: continuation))
                return nil
            }
            if let settled {
                continuation.resume(with: settled)
            }
        }
    }

    private func expire(_ id: UInt64) {
        let waiter = state.withLock { state -> Waiter? in
            guard let index = state.waiters.firstIndex(where: { $0.id == id }) else {
                state.expired.insert(id)
                return nil
            }
            return state.waiters.remove(at: index)
        }
        waiter?.continuation.resume(throwing: CaptureError.timedOut)
    }
}
