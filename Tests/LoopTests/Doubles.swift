import Clocks
import Commands
import CoreGraphics
import Foundation
import Hands
@testable import Loop
import Model
import Safety
import Synchronization
import Testing

/// Opens once; whoever waits goes on then.
final class Latch: Sendable {
    private let state = Mutex<(open: Bool, waiters: [CheckedContinuation<Void, Never>])>((false, []))

    func open() {
        let waiters = state.withLock { state -> [CheckedContinuation<Void, Never>] in
            state.open = true
            defer { state.waiters = [] }
            return state.waiters
        }
        waiters.forEach { $0.resume() }
    }

    func wait() async {
        await withCheckedContinuation { continuation in
            let isOpen = state.withLock { state -> Bool in
                if !state.open { state.waiters.append(continuation) }
                return state.open
            }
            if isOpen { continuation.resume() }
        }
    }
}

extension Instant {
    func advanced(by duration: Duration) -> Instant {
        let (seconds, attoseconds) = duration.components
        return Instant(nanoseconds: nanoseconds + UInt64(seconds) * 1_000_000_000 + UInt64(attoseconds / 1_000_000_000))
    }
}

/// Time that moves only when the test moves it. The loop judges the user's input and its own
/// deadlines by it and its timers wait on it, so no quiet period, pause or patience runs out
/// by itself while a slow machine is busy elsewhere.
final class TestClock: LoopClock {
    private struct Sleeper {
        let id: Int
        let duration: Duration
        let until: Instant
        let continuation: CheckedContinuation<Void, any Error>
    }

    private struct State {
        var now: Instant
        var nextID = 0
        var sleepers: [Sleeper] = []
        /// Sleeps cancelled before they were registered.
        var cancelled: Set<Int> = []
        var watchers: [(duration: Duration, continuation: CheckedContinuation<Void, Never>)] = []
    }

    private let state: Mutex<State>

    init(at start: Instant = .now) {
        state = Mutex(State(now: start))
    }

    var now: Instant { state.withLock { $0.now } }

    func sleep(for duration: Duration) async throws {
        let id = state.withLock { state in
            defer { state.nextID += 1 }
            return state.nextID
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let (cancelled, watchers) = state.withLock { state -> (Bool, [CheckedContinuation<Void, Never>]) in
                    if state.cancelled.remove(id) != nil { return (true, []) }
                    state.sleepers.append(Sleeper(
                        id: id, duration: duration, until: state.now.advanced(by: duration), continuation: continuation
                    ))
                    let watching = state.watchers.filter { $0.duration == duration }.map(\.continuation)
                    state.watchers.removeAll { $0.duration == duration }
                    return (false, watching)
                }
                if cancelled { continuation.resume(throwing: CancellationError()) }
                watchers.forEach { $0.resume() }
            }
        } onCancel: {
            let sleeper = state.withLock { state -> Sleeper? in
                guard let index = state.sleepers.firstIndex(where: { $0.id == id }) else {
                    state.cancelled.insert(id)
                    return nil
                }
                return state.sleepers.remove(at: index)
            }
            sleeper?.continuation.resume(throwing: CancellationError())
        }
    }

    /// Whether something waits on the clock for this long now.
    func isSleeping(for duration: Duration) -> Bool {
        state.withLock { $0.sleepers.contains { $0.duration == duration } }
    }

    /// Returns once something waits on the clock for this long: the loop started that timer.
    func sleeping(for duration: Duration) async {
        await withCheckedContinuation { continuation in
            let already = state.withLock { state -> Bool in
                if state.sleepers.contains(where: { $0.duration == duration }) { return true }
                state.watchers.append((duration, continuation))
                return false
            }
            if already { continuation.resume() }
        }
    }

    /// Moves the time on, and wakes every sleep that has run out, the earliest first.
    func advance(by duration: Duration) {
        let due = state.withLock { state -> [Sleeper] in
            state.now = state.now.advanced(by: duration)
            let now = state.now
            let due = state.sleepers.filter { $0.until <= now }.sorted { $0.until < $1.until }
            state.sleepers.removeAll { $0.until <= now }
            return due
        }
        due.forEach { $0.continuation.resume() }
    }
}

/// A stream the test feeds and the loop reads, such as what the ears hear. The loop asks for
/// the next element only once it is done with the last, so `settled()` tells the test that the
/// loop has dealt with everything fed so far: what happens next is decided by that, however
/// slow the machine. Each `open()` starts a new stream; the one before ends.
final class Feed<Element: Sendable>: Sendable {
    private enum Entry {
        case element(Element)
        case failed(any Error)
    }

    private enum Outcome {
        case wait
        case end
        case give(Entry)
    }

    private struct State {
        /// The stream being read, numbered from 1.
        var session = 0
        var entries: [Entry] = []
        var handedOut = 0
        /// How many entries the reader is done with.
        var taken = 0
        var waiter: CheckedContinuation<Element?, any Error>?
        var cancelled = false
        var closed: Set<Int> = []
        var settling: [(upTo: Int, continuation: CheckedContinuation<Void, Never>)] = []
    }

    private let state = Mutex(State())

    /// Whether the newest stream is still read.
    var isOpen: Bool { state.withLock { $0.closed.count < $0.session } }

    func open() -> AsyncThrowingStream<Element, any Error> {
        let (session, earlier) = state.withLock { state -> (Int, (session: Int, waiter: CheckedContinuation<Element?, any Error>?)) in
            let earlier = (state.session, state.waiter)
            state.session += 1
            state.entries = []
            state.handedOut = 0
            state.taken = 0
            state.waiter = nil
            state.cancelled = false
            return (state.session, earlier)
        }
        if earlier.session > 0 { close(earlier.session) }
        earlier.waiter?.resume(returning: nil)
        // However the reader lets go of the stream, it counts as closed then.
        let closing = Closing { [self] in close(session) }
        return AsyncThrowingStream { [self] in
            _ = closing
            return try await next(in: session)
        }
    }

    func yield(_ element: Element) {
        add(.element(element))
    }

    func fail(_ error: any Error) {
        add(.failed(error))
    }

    /// Returns once the reader has dealt with everything fed so far, or has stopped reading.
    func settled() async {
        await withCheckedContinuation { continuation in
            let done = state.withLock { state -> Bool in
                let upTo = state.entries.count
                if state.taken >= upTo || state.closed.contains(state.session) { return true }
                state.settling.append((upTo, continuation))
                return false
            }
            if done { continuation.resume() }
        }
    }

    private func next(in session: Int) async throws -> Element? {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Element?, any Error>) in
                var settled: [CheckedContinuation<Void, Never>] = []
                let outcome = state.withLock { state -> Outcome in
                    guard state.session == session, !state.cancelled else { return .end }
                    // Asked for the next: everything handed out before is dealt with.
                    state.taken = state.handedOut
                    let taken = state.taken
                    settled = state.settling.filter { $0.upTo <= taken }.map(\.continuation)
                    state.settling.removeAll { $0.upTo <= taken }
                    guard state.handedOut < state.entries.count else {
                        state.waiter = continuation
                        return .wait
                    }
                    defer { state.handedOut += 1 }
                    return .give(state.entries[state.handedOut])
                }
                settled.forEach { $0.resume() }
                hand(outcome, to: continuation, session: session)
            }
        } onCancel: {
            let waiter = state.withLock { state -> CheckedContinuation<Element?, any Error>? in
                guard state.session == session else { return nil }
                state.cancelled = true
                defer { state.waiter = nil }
                return state.waiter
            }
            close(session)
            waiter?.resume(returning: nil)
        }
    }

    private func hand(_ outcome: Outcome, to continuation: CheckedContinuation<Element?, any Error>, session: Int) {
        switch outcome {
        case .wait: break
        case .end:
            close(session)
            continuation.resume(returning: nil)
        case .give(.element(let element)): continuation.resume(returning: element)
        case .give(.failed(let error)):
            close(session)
            continuation.resume(throwing: error)
        }
    }

    private func add(_ entry: Entry) {
        let (waiter, session, outcome) = state.withLock { state -> (CheckedContinuation<Element?, any Error>?, Int, Outcome) in
            state.entries.append(entry)
            guard let waiter = state.waiter else { return (nil, state.session, .wait) }
            state.waiter = nil
            defer { state.handedOut += 1 }
            return (waiter, state.session, .give(state.entries[state.handedOut]))
        }
        if let waiter { hand(outcome, to: waiter, session: session) }
    }

    /// That stream is no longer read: whoever waits for it to take something in waits no longer.
    private func close(_ session: Int) {
        let settling = state.withLock { state -> [CheckedContinuation<Void, Never>] in
            guard state.closed.insert(session).inserted, state.session == session else { return [] }
            defer { state.settling = [] }
            return state.settling.map(\.continuation)
        }
        settling.forEach { $0.resume() }
    }
}

/// Does something when the last reference to it goes.
private final class Closing: Sendable {
    let action: @Sendable () -> Void

    init(_ action: @escaping @Sendable () -> Void) {
        self.action = action
    }

    deinit { action() }
}

/// A model that answers from a script: one reply per turn.
final class ScriptedEngine: ModelEngine {
    enum Step: Sendable {
        case line(String)
        /// The reply goes no further until the latch opens.
        case hold(Latch)
        /// Opens the latch: the reply has got this far, and the loop is waiting on it.
        case signal(Latch)
        case fail(any Error)
        case end(ReplyEnd)
    }

    private let replies: Mutex<[[Step]]>
    let turns = Mutex<[TurnInput]>([])

    /// The turn of that number, counted from 0. A turn that was never asked fails the test it
    /// is read in, instead of ending every test of the run with an index out of range.
    func turn(_ index: Int) throws -> TurnInput {
        try #require(turns.withLock { $0.indices.contains(index) ? $0[index] : nil }, "turn \(index) was never asked")
    }

    /// What a turn beyond the script is answered with.
    let afterwards: [Step]

    init(_ replies: [[Step]], afterwards: [Step] = [.line("done")]) {
        self.replies = Mutex(replies)
        self.afterwards = afterwards
    }

    convenience init(lines replies: [[String]]) {
        self.init(replies.map { $0.map(Step.line) })
    }

    func respond(to turn: TurnInput) -> AsyncThrowingStream<ModelEvent, any Error> {
        turns.withLock { $0.append(turn) }
        let steps = replies.withLock { $0.isEmpty ? afterwards : $0.removeFirst() }
        return AsyncThrowingStream { continuation in
            let task = Task {
                for step in steps {
                    if Task.isCancelled { break }
                    switch step {
                    case .line(let line): continuation.yield(.commandLine(line))
                    case .hold(let latch): await latch.wait()
                    case .signal(let latch): latch.open()
                    case .fail(let error):
                        continuation.finish(throwing: error)
                        return
                    case .end(let end):
                        continuation.yield(.replyEnded(end))
                        continuation.finish()
                        return
                    }
                }
                continuation.yield(.replyEnded(Task.isCancelled ? .cancelled : .completed))
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// Hands that record what they were asked and do nothing.
final class ScriptedHands: HandsPort {
    struct State {
        var map = SeenMap()
        var ran: [String] = []
        var refused: [(line: String, reason: String)] = []
        var failures: [String: CommandFailure] = [:]
        var holds: [String: Latch] = [:]
        /// Opened when the line reaches the hands, before any hold.
        var started: [String: Latch] = [:]
        /// The next read of the map opens `entered` and waits for `release`, as a slow app would.
        var mapHold: (entered: Latch, release: Latch)?
        /// The line is done, and the hands open `entered` and wait for `release` before they
        /// return: what the loop does after an action can be met at its very start.
        var finishing: [String: (entered: Latch, release: Latch)] = [:]
        var stops = 0
        var replies = 0
        var mappings: [FrameMapping] = []
        var held: [String] = []
        var stopped = Latch()
    }

    let state = Mutex(State())

    var ran: [String] { state.withLock { $0.ran } }
    var refused: [(line: String, reason: String)] { state.withLock { $0.refused } }

    func map() async -> SeenMap {
        let (map, hold) = state.withLock { state in
            defer { state.mapHold = nil }
            return (state.map, state.mapHold)
        }
        guard let hold else { return map }
        hold.entered.open()
        await hold.release.wait()
        return state.withLock { $0.map }
    }

    func lines(of map: SeenMap, in mapping: FrameMapping) async -> [String] {
        map.elements.map { "\($0.id) \($0.role) \"\($0.name)\"" }
    }

    func beginReply(mapping: FrameMapping, shown: SeenMap) async {
        state.withLock {
            $0.replies += 1
            $0.mappings.append(mapping)
        }
    }

    func run(line: String, command: Command?) async -> ActionResult {
        let (hold, stopsBefore, started) = state.withLock { ($0.holds[line], $0.stops, $0.started[line]) }
        started?.open()
        if let hold {
            // Blocks like a long action, until the test lets it go or the loop stops the hands.
            await hold.wait()
            if state.withLock({ $0.stops }) != stopsBefore {
                return ActionResult(failure: CommandFailure(.interrupted, "Stopped."))
            }
        }
        let (result, finishing) = state.withLock { state -> (ActionResult, (entered: Latch, release: Latch)?) in
            guard command != nil else {
                return (ActionResult(failure: CommandFailure(.rejected, "Not a command.")), nil)
            }
            if let failure = state.failures[line] { return (ActionResult(failure: failure), nil) }
            state.ran.append(line)
            return (ActionResult(started: .now), state.finishing[line])
        }
        if let finishing {
            finishing.entered.open()
            await finishing.release.wait()
        }
        return result
    }

    func refuse(line: String, reason: String) async {
        state.withLock { $0.refused.append((line, reason)) }
    }

    func finishReply() async -> [String] {
        state.withLock { state in
            defer { state.held = [] }
            return state.held
        }
    }

    func stop() async {
        let holds = state.withLock { state -> [Latch] in
            state.stops += 1
            return Array(state.holds.values)
        }
        holds.forEach { $0.open() }
    }
}

final class ScriptedEyes: Eyes {
    struct State {
        var hidden = true
        var opened = 0
        var closed = 0
        var frames = 0
        var masks: [[CGRect]] = []
        var afters: [Instant?] = []
        var openError: EyesError?
        var frameError: EyesError?
        var size = (width: 1280, height: 720)
        var longEdge: Int?
        /// The next frame is held until this opens, as a slow screen would.
        var frameHold: Latch?
        var questionDue = false
        /// The apps the loop said it works in, one per turn.
        var followed: [SeenApp?] = []
        var followError: EyesError?
        /// The next this many calls to open, or to follow, are not answered, as macOS's
        /// screen capture that stalls.
        var openStalls = 0
        var followStalls = 0
    }

    let state = Mutex(State())
    static let screen = CGRect(x: 0, y: 0, width: 1280, height: 720)

    var ownWindowsHidden: Bool { state.withLock { $0.hidden } }
    var questionMayBeDue: Bool { state.withLock { $0.questionDue } }

    func open(longEdge: @Sendable (Int, Int, Int) -> Int) async throws(EyesError) {
        let error = state.withLock { state -> EyesError? in
            state.opened += 1
            state.longEdge = longEdge(5120, 2880, 1568)
            if state.openStalls > 0 {
                state.openStalls -= 1
                return .notAnswering
            }
            return state.openError
        }
        if let error { throw error }
    }

    func follow(_ app: SeenApp?) async throws(EyesError) {
        let error = state.withLock { state -> EyesError? in
            state.followed.append(app)
            if state.followStalls > 0 {
                state.followStalls -= 1
                return .notAnswering
            }
            return state.followError
        }
        if let error { throw error }
    }

    func frame(after: Instant?, patience: Duration, masking: [CGRect]) async throws(EyesError) -> SeenFrame {
        let (error, size, hold) = state.withLock { state -> (EyesError?, (width: Int, height: Int), Latch?) in
            state.frames += 1
            state.masks.append(masking)
            state.afters.append(after)
            defer { state.frameHold = nil }
            return (state.frameError, state.size, state.frameHold)
        }
        await hold?.wait()
        if let error { throw error }
        return SeenFrame(
            data: Data([1, 2, 3]), mediaType: "image/jpeg", pixelWidth: size.width, pixelHeight: size.height,
            screenRect: Self.screen, captured: .now, ready: .now
        )
    }

    func close() async {
        state.withLock { $0.closed += 1 }
    }
}

final class ScriptedSurroundings: Surroundings {
    struct State {
        var front: SeenApp? = ScriptedSurroundings.notes
        var under: SeenApp? = ScriptedSurroundings.notes
        var parts: [Int32: String] = [:]
        var quit: Set<Int32> = []
        var prompts = PromptsShowing.none
        var promptsAsked = 0
        var clear = Latch()
        var notification = NotificationLanding.noNotification
        var missing: [Permission] = []
        var hotkeys: [String: [String]] = [:]
        /// What `open` leads to, by what the model wrote.
        var opening: [String: SeenApp] = [:]
    }

    static let notes = SeenApp(processIdentifier: 100, bundleIdentifier: "com.example.notes", name: "Notes")
    let state = Mutex(State())

    func frontApp() -> SeenApp? { state.withLock { $0.front } }
    func app(at point: CGPoint) -> SeenApp? { state.withLock { $0.under } }
    func part(of app: SeenApp) -> String? { state.withLock { $0.parts[app.processIdentifier] } }
    func isRunning(_ app: SeenApp) -> Bool { state.withLock { !$0.quit.contains(app.processIdentifier) } }
    func prompts() -> PromptsShowing {
        state.withLock {
            $0.promptsAsked += 1
            return $0.prompts
        }
    }
    func promptWords() -> String? { "“Notes” would like to access the camera." }
    func whenPromptsClear() async throws {
        // Asks again and again, as the real watch does, so cancelling ends it.
        while state.withLock({ $0.prompts }) != .none {
            try await Task.sleep(for: .milliseconds(2))
        }
    }
    func notification(at point: CGPoint?) -> NotificationLanding { state.withLock { $0.notification } }
    func hotkeyChord(named name: String) -> [String]? { state.withLock { $0.hotkeys[name] } }
    func appOpening(_ target: String) async -> SeenApp? { state.withLock { $0.opening[target] } }
    func missingPermissions() -> [Permission] { state.withLock { $0.missing } }

    /// The user answered the prompt.
    func answerPrompt() {
        state.withLock { $0.prompts = .none }
    }
}

final class ScriptedShowing: Showing {
    struct State {
        var opened = 0
        var drawn: [String] = []
        var pointer: [PointerState] = []
        var secured: [[CGRect]?] = []
        /// What was open when the overlay opened: the screen must not be, yet.
        var eyesOpenAtOpen: Int?
    }

    let state = Mutex(State())
    let eyes: ScriptedEyes?

    init(eyes: ScriptedEyes? = nil) {
        self.eyes = eyes
    }

    func open() async {
        let eyesOpen = eyes?.state.withLock { $0.opened }
        state.withLock {
            $0.opened += 1
            if $0.eyesOpenAtOpen == nil { $0.eyesOpenAtOpen = eyesOpen }
        }
    }
    func secure(_ fields: [CGRect]?) async { state.withLock { $0.secured.append(fields) } }
    func draw(line: String, mapping: FrameMapping, elements: [SeenElement]) async throws {
        if line.contains("nowhere") { throw DrawingRefusal("A drawing coordinate is missing or outside the frame.") }
        state.withLock { $0.drawn.append(line) }
    }
    func pointer(_ pointerState: PointerState) async { state.withLock { $0.pointer.append(pointerState) } }
    func close() async {}
}

final class StateLog: Sendable {
    let states = Mutex<[TaskState]>([])
}

/// A loop with every part scripted.
struct Harness {
    let engine: ScriptedEngine
    let hands = ScriptedHands()
    let eyes = ScriptedEyes()
    let around = ScriptedSurroundings()
    let showing: ScriptedShowing
    let loop: TaskLoop
    private let seen = StateLog()
    private let collector: Task<Void, Never>
    private let final = Latch()

    init(
        _ engine: ScriptedEngine, safety: SafetySettings = SafetySettings(), settings: LoopSettings = LoopSettings(),
        engineError: ModelError? = nil, clock: any LoopClock = UptimeClock()
    ) {
        self.engine = engine
        let eyes = eyes, hands = hands, around = around
        let showing = ScriptedShowing(eyes: eyes)
        self.showing = showing
        let loop = TaskLoop(parts: LoopParts(
            eyes: eyes, hands: hands, surroundings: around, showing: showing,
            rules: { LocalRules(settings: safety) },
            model: {
                if let engineError { throw engineError }
                return LoopModel(engine: engine, settings: settings)
            },
            clock: clock
        ))
        self.loop = loop
        let seen = seen, final = final
        collector = Task {
            for await state in loop.states {
                seen.states.withLock { $0.append(state) }
                if state.isFinal { final.open() }
            }
        }
    }

    var states: [TaskState] { seen.states.withLock { $0 } }
    var isOver: Bool { states.contains(where: \.isFinal) }

    /// Runs a task to its end and returns every state it went through.
    func run(_ instruction: String = "Do the thing") async -> [TaskState] {
        await loop.start(instruction)
        return await finished()
    }

    func finished() async -> [TaskState] {
        await final.wait()
        return states
    }

    /// Waits until a state the test asks for was reached.
    func reached(_ what: String = "the state", _ matches: @Sendable (TaskState) -> Bool) async throws {
        for _ in 0..<2000 {
            if states.contains(where: matches) { return }
            try await Task.sleep(for: .milliseconds(2))
        }
        throw Missing(what: "\(what); states were \(states)")
    }

    func until(_ what: String, _ holds: @Sendable () -> Bool) async throws {
        for _ in 0..<2000 {
            if holds() { return }
            try await Task.sleep(for: .milliseconds(2))
        }
        throw Missing(what: what)
    }

    struct Missing: Error {
        let what: String
    }
}

extension SeenElement {
    static func button(_ id: UInt32, _ name: String, x: CGFloat = 100) -> SeenElement {
        SeenElement(id: ElementID(rawValue: id), role: "button", name: name, frame: CGRect(x: x, y: 100, width: 80, height: 30))
    }

    static func field(_ id: UInt32, _ name: String, secure: Bool = false, focused: Bool = false) -> SeenElement {
        SeenElement(
            id: ElementID(rawValue: id), role: "field", name: name, frame: CGRect(x: 100, y: 200, width: 200, height: 24),
            isSecure: secure, isFocused: focused
        )
    }
}
