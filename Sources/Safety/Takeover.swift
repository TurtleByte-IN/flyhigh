import Clocks

/// One input event of the user's own, as Hands reports it. Events FlyHigh posted itself are
/// never reported.
public struct UserInput: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        /// The pointer moved by this much, in points.
        case pointerMoved(dx: Double, dy: Double)
        /// A button went down, which also starts a drag.
        case click
        case scroll
        /// A key or a modifier went down.
        case key
    }

    public var kind: Kind
    public var time: Instant

    public init(_ kind: Kind, at time: Instant) {
        self.kind = kind
        self.time = time
    }
}

/// How long FlyHigh keeps off after the user's input, in milliseconds. Skydive has the same
/// three (docs/research/skydive-study.md, 1.7). Whoever owns the settings supplies them.
public struct QuietPeriods: Sendable, Equatable {
    /// After the user moves the pointer: before FlyHigh uses the real pointer again.
    public var pointerMilliseconds: Double
    /// After a key: before FlyHigh uses the keyboard or the real pointer again.
    public var keyboardMilliseconds: Double
    /// After a click or a scroll: before FlyHigh does anything again.
    public var clickMilliseconds: Double

    public init(pointerMilliseconds: Double, keyboardMilliseconds: Double, clickMilliseconds: Double) {
        self.pointerMilliseconds = pointerMilliseconds
        self.keyboardMilliseconds = keyboardMilliseconds
        self.clickMilliseconds = clickMilliseconds
    }
}

/// What an action of FlyHigh's needs, which decides what of the user's input holds it back.
public enum InputUse: Sendable, Hashable, CaseIterable {
    /// The real pointer: moves, clicks, drags.
    case pointer
    /// Keys posted to the app with the keyboard.
    case keyboard
    /// Neither: an action done in the background, such as an accessibility action.
    case background
}

/// Decides, from the user's own input, when the user has taken over.
///
/// - A click, a scroll or a key always counts.
/// - Pointer movement counts once the pointer has travelled `deliberatePoints` away from where
///   it rested. A trembling hand or a jittering assistive pointer moves back and forth around
///   one spot and never gets that far, so it does not count. A slow deliberate move does.
/// - Pointer movement holds back only what uses the real pointer. Background actions and keys
///   carry on.
///
/// A plain value: whoever owns it feeds it events in order and asks before each action.
public struct TakeoverDetector: Sendable {
    public struct Sensitivity: Sendable, Equatable {
        /// How far from its resting place the pointer must get for the movement to count, in points.
        public var deliberatePoints: Double
        /// A pointer still for this long is resting: its place becomes the new starting point.
        public var restMilliseconds: Double

        public init(deliberatePoints: Double = 12, restMilliseconds: Double = 300) {
            self.deliberatePoints = deliberatePoints
            self.restMilliseconds = restMilliseconds
        }
    }

    public var quietPeriods: QuietPeriods
    public var sensitivity: Sensitivity

    private var pointerUntil = Instant(nanoseconds: 0)
    private var keyboardUntil = Instant(nanoseconds: 0)
    private var everythingUntil = Instant(nanoseconds: 0)
    /// Where the pointer is, measured from where it rested.
    private var offset = (x: 0.0, y: 0.0)
    private var lastMove: Instant?

    public init(quietPeriods: QuietPeriods, sensitivity: Sensitivity = Sensitivity()) {
        self.quietPeriods = quietPeriods
        self.sensitivity = sensitivity
    }

    /// Takes one event in. Returns what the user took over with it, which is what must be
    /// interrupted now: empty for movement that does not count.
    @discardableResult
    public mutating func record(_ input: UserInput) -> Set<InputUse> {
        switch input.kind {
        case .pointerMoved(let dx, let dy):
            if let lastMove, input.time.milliseconds(since: lastMove) > sensitivity.restMilliseconds {
                offset = (0, 0)
            }
            lastMove = input.time
            offset.x += dx
            offset.y += dy
            let limit = sensitivity.deliberatePoints
            guard offset.x * offset.x + offset.y * offset.y >= limit * limit else { return [] }
            offset = (0, 0)
            pointerUntil = max(pointerUntil, Self.instant(input.time, plus: quietPeriods.pointerMilliseconds))
            return [.pointer]
        case .key:
            keyboardUntil = max(keyboardUntil, Self.instant(input.time, plus: quietPeriods.keyboardMilliseconds))
            return [.pointer, .keyboard]
        case .click, .scroll:
            everythingUntil = max(everythingUntil, Self.instant(input.time, plus: quietPeriods.clickMilliseconds))
            return [.pointer, .keyboard, .background]
        }
    }

    /// When an action with this need may run again. In the past when nothing holds it back.
    public func resumes(_ use: InputUse) -> Instant {
        switch use {
        case .pointer: max(pointerUntil, keyboardUntil, everythingUntil)
        case .keyboard: max(keyboardUntil, everythingUntil)
        case .background: everythingUntil
        }
    }

    /// Whether the user's input still holds back an action with this need.
    public func userHolds(_ use: InputUse, at now: Instant) -> Bool {
        now < resumes(use)
    }

    private static func instant(_ time: Instant, plus milliseconds: Double) -> Instant {
        Instant(nanoseconds: time.nanoseconds + UInt64(max(milliseconds, 0) * 1_000_000))
    }
}
