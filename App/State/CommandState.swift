enum CommandState: Equatable {
    case hidden, idle, typing, listening(String)
    case working(String, compact: Bool), paused(String)
    case confirm(String, ContinuousClock.Instant)
    case finished(String), error(String), missingKey

    mutating func updateStatus(_ status: String) {
        if case .working(_, let compact) = self { self = .working(status, compact: compact) }
    }

    mutating func shrink() {
        if case .working(let status, let compact) = self { self = .working(status, compact: !compact) }
    }

    mutating func pause() {
        if case .working(let status, _) = self { self = .paused(status) }
    }

    mutating func resume() {
        if case .paused(let status) = self { self = .working(status, compact: false) }
    }

    func seconds(at now: ContinuousClock.Instant) -> Int {
        guard case .confirm(_, let deadline) = self, deadline > now else { return 0 }
        let remaining = now.duration(to: deadline).components
        return Int(remaining.seconds) + (remaining.attoseconds == 0 ? 0 : 1)
    }
}

struct SetupAccess {
    let recordingAtLaunch: Bool
    let recording: Bool
    let accessibility: Bool
    var requiresRestart: Bool { recording && !recordingAtLaunch }
    var ready: Bool { recording && accessibility && !requiresRestart }
}
