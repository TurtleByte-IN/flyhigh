import CoreGraphics

enum BarMotion {
    /// Invert the time component of the design's (.2,.8,.2,1) or exit (.42,0,1,1) curve.
    static func progress(_ time: Double, hiding: Bool) -> Double {
        if time <= 0 || time >= 1 { return time }
        var low = 0.0, high = 1.0
        for _ in 0..<16 {
            let t = (low + high) / 2
            let x = hiding ? t * (1.26 + t * (0.48 - 0.74 * t)) : t * (0.6 + t * (-0.6 + t))
            if x < time { low = t } else { high = t }
        }
        let t = (low + high) / 2
        return hiding ? t * t * (3 - 2 * t) : t * (2.4 + t * (-1.8 + 0.4 * t))
    }
}

struct ComposerLayout: Equatable {
    static let narrow: CGFloat = 240
    static let wide: CGFloat = 429
    let width: CGFloat
    let multiline: Bool

    init(textWidth: CGFloat, lineBreak: Bool) {
        // Include the editor's two-point inset on each side.
        let content = textWidth + 4
        width = lineBreak || content >= 148 ? Self.wide : Self.narrow
        multiline = lineBreak || content > Self.wide - 82
    }

    func editorHeight(lines: Int) -> CGFloat {
        multiline ? CGFloat(min(8, max(2, lines))) * 20 : 20
    }
}

/// Labels only, never the body of a draft. A result can arrive after the running
/// command leaves the snapshot, so keep its label until the next command.
struct VoiceQueue {
    enum Receipt { case queued, updated }
    private(set) var current: String?
    private(set) var lastCommand: String?
    private(set) var waiting: [String] = []
    var receipt: Receipt?
    var isQuiet: Bool { current == nil && waiting.isEmpty && lastCommand != nil }

    mutating func update(current: String?, waiting: [String], corrected: Bool) {
        if corrected, current != nil {
            receipt = .updated
        } else if waiting.count > self.waiting.count {
            receipt = .queued
        } else if current != self.current || waiting != self.waiting {
            receipt = nil
        }
        self.current = current
        if let current { lastCommand = current }
        self.waiting = waiting
    }
}

enum CommandState: Equatable {
    case hidden, typing, listening(String)
    case working(String, compact: Bool), paused(String)
    case confirm(String, ContinuousClock.Instant)
    case confirmSend(to: String?)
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

/// When the command bar is on screen (FLY-60). It shows only while it is in use: typing,
/// listening, and a task working, pausing or taken over. Nothing rests in it.
enum BarPresence {
    /// How long a result stays before the bar goes by itself: Done, or a failure the person
    /// cannot act on. Five seconds, as long as macOS shows a notification banner.
    static let readingTime: Duration = .seconds(5)

    enum Escape: Equatable { case clear, hide }

    /// Escape in the field empties it first, so typed text goes only when the person sees it
    /// go. Escape in an empty field hides the bar.
    static func escape(draft: String) -> Escape {
        draft.isEmpty ? .hide : .clear
    }

    /// Whether the bar goes when the person clicks elsewhere. Only an open field goes: what is
    /// typed stays in it for the next time. A task and a result stay where they are.
    static func hidesWhenLeft(_ state: CommandState) -> Bool {
        state == .typing
    }
}

struct SetupAccess {
    let recordingAtLaunch: Bool
    let recording: Bool
    let accessibility: Bool
    var requiresRestart: Bool { recording && !recordingAtLaunch }
    var ready: Bool { recording && accessibility && !requiresRestart }
}
