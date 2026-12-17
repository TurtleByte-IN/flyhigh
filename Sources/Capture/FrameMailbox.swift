import Clocks
import Synchronization

/// How much of the screen changed between two frames.
public enum ScreenChange: Sendable, Equatable {
    /// Nothing: the earlier picture still shows the screen as it is.
    case nothing
    /// Everything that changed lies inside this rectangle of frame pixels.
    case within(PixelRect)
    /// All of it, or more frames have passed than are remembered.
    case everything
}

/// Holds the newest frame and hands it to whoever waits for a frame newer than some instant.
/// Also remembers where the last frames changed, so a reader that skipped frames can ask what
/// changed since the one it has.
final class FrameMailbox: Sendable {
    private struct Waiter {
        let id: UInt64
        let after: Instant
        let continuation: CheckedContinuation<CapturedFrame, any Error>
    }

    private struct Change {
        let sequence: UInt64
        /// `nil` when the frame changed nothing visible.
        let bounds: PixelRect?
        let everything: Bool
    }

    private struct State {
        var latest: CapturedFrame?
        var failure: CaptureError?
        var waiters: [Waiter] = []
        var lastID: UInt64 = 0
        /// Waits whose time ran out before they were registered.
        var expired: Set<UInt64> = []
        /// Oldest first.
        var changes: [Change] = []
        /// The sequence up to which everything counts as changed: the stream was set up anew.
        var resetAt: UInt64 = 0
    }

    /// How many frames' changes are remembered: four seconds at 60 frames a second.
    static let remembered = 240

    private let state = Mutex(State())

    var latest: CapturedFrame? {
        state.withLock { $0.latest }
    }

    func deliver(_ frame: CapturedFrame) {
        let served = state.withLock { state -> [Waiter] in
            state.latest = frame
            let whole = frame.changedBounds == PixelRect(x: 0, y: 0, width: frame.pixelWidth, height: frame.pixelHeight)
            state.changes.append(Change(sequence: frame.sequence, bounds: frame.changedBounds, everything: whole))
            if state.changes.count > Self.remembered {
                state.changes.removeFirst(state.changes.count - Self.remembered)
            }
            let served = state.waiters.filter { frame.arrived > $0.after }
            state.waiters.removeAll { frame.arrived > $0.after }
            return served
        }
        for waiter in served {
            waiter.continuation.resume(returning: frame)
        }
    }

    /// What changed on screen after `frame` was captured.
    func change(since frame: CapturedFrame) -> ScreenChange {
        state.withLock { state in
            guard let latest = state.latest else { return .everything }
            if frame.sequence < state.resetAt || frame.geometry != latest.geometry { return .everything }
            if latest.sequence <= frame.sequence { return .nothing }
            guard let oldest = state.changes.first, oldest.sequence <= frame.sequence + 1 else { return .everything }
            var bounds: PixelRect?
            for change in state.changes where change.sequence > frame.sequence {
                if change.everything { return .everything }
                if let changed = change.bounds {
                    bounds = bounds?.union(changed) ?? changed
                }
            }
            return bounds.map { .within($0) } ?? .nothing
        }
    }

    /// Forgets the newest frame: capture was set up anew and frames from before describe another
    /// picture. `sequence` is the last frame of the old setup.
    func reset(after sequence: UInt64) {
        state.withLock { state in
            state.latest = nil
            state.changes = []
            state.resetAt = sequence + 1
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
