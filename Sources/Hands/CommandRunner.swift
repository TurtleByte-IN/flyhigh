import AppKit
import ApplicationServices
import Clocks
import Commands
import Foundation

/// What one reply of the model is tied to.
public struct CommandContext: Sendable {
    /// The frame the model was sent. Without it, a command with pixel coordinates cannot run.
    public var mapping: FrameMapping?
    /// The live map the model was sent with that frame. An element addressed by `#ID` is
    /// compared with it just before acting.
    public var shownMap: MapSnapshot?

    public init(mapping: FrameMapping? = nil, shownMap: MapSnapshot? = nil) {
        self.mapping = mapping
        self.shownMap = shownMap
    }
}

/// A pause before a click, for whoever shows it to the user.
public enum ConfirmationEvent: Sendable, Equatable {
    /// The click at `point` (global display coordinates) happens at `until`, unless cancelled.
    case started(point: CGPoint, until: Instant)
    case ended(clicked: Bool)
}

/// What FlyHigh's own pointer just did. FlyHigh acts with a pointer of its own and leaves the
/// Mac's pointer where the user has it; this is where that pointer is, for Overlay to draw.
public struct AgentPointerEvent: Sendable, Equatable {
    public enum Phase: Sendable, Equatable {
        case moved
        case pressed
        case released
        /// Moved with a button held.
        case dragging
    }

    public let phase: Phase
    /// In global display coordinates: points, origin at the top left of the main display.
    public let location: CGPoint
    /// The button, for `pressed` and `released`.
    public let button: MouseButton?
    public let at: Instant
}

/// Carries out commands, one line at a time.
///
/// FlyHigh does not take the user's pointer. A click goes to the app as an accessibility action
/// where the app takes one: the Mac's pointer does not move and the app need not be in front.
/// `move` moves FlyHigh's own pointer, which `pointer` publishes. Keys go to the app that has
/// the keyboard. Where an app can only be driven with the real pointer (a click on something
/// with no accessibility element, a double or middle click, a drag, the wheel), the pointer is
/// borrowed for that one action and put back where the user had it; the outcome says so in
/// `usedRealPointer`. `HandsSettings.takesOverPointer` makes FlyHigh use the real pointer for
/// everything instead. No command waits for an animation.
///
/// One line at a time: wait for `run` to return before calling it again. `stop`,
/// `approveConfirmation` and `cancelConfirmation` may be called at any moment.
public actor CommandRunner {
    /// The length of a `sleep` that names none, in milliseconds.
    public static let defaultSleepMilliseconds = 200.0
    /// The furthest ahead a `wait` may point, in seconds.
    public static let longestWaitSeconds = 60.0
    /// How long a command waits for the user's hands to be still before it gives up.
    static let longestQuietWaitMilliseconds = 10_000.0

    public nonisolated let confirmations: AsyncStream<ConfirmationEvent>
    /// Where FlyHigh's own pointer goes and what it does, for whoever draws it.
    public nonisolated let pointer: AsyncStream<AgentPointerEvent>

    private let pointerEvents: AsyncStream<AgentPointerEvent>.Continuation

    private let confirmationEvents: AsyncStream<ConfirmationEvent>.Continuation
    private let poster: InputPoster
    private let map: LiveMap?
    private let activity: UserActivity?
    private var settings: HandsSettings

    private var context = CommandContext()
    private var report = ReplyReport()
    private var replyFailed = false
    private var pendingConfirm: (target: Target, milliseconds: Double)?
    private var lastFinished: Instant?
    /// Input events were posted in this reply, other than pointer moves.
    private var eventsInReply = false
    /// When the events posted last can be taken as handled by the app.
    private var eventsSettled: Instant?
    /// The element an action of this reply gave the keyboard, while nothing can have moved it.
    private var focusedByAction: AXElement?
    /// The app the keys of this reply are for: the one the model was shown, until an action of
    /// the reply says another. `nil` when that is not known; keys then go out as they are, to
    /// whichever app has the keyboard. `mayBringForward` is `false` for an app that a real
    /// click is expected to bring forward by itself.
    private var keysGoTo: (app: pid_t, mayBringForward: Bool)?
    /// The password field a click of this reply gave the keyboard, while no key has gone out
    /// since. Text typed next goes out only while this very field has the keyboard.
    private var secretField: AXElement?
    private let keyboard: KeyboardOwner
    /// Where FlyHigh's own pointer is. `nil` until it first acts; it then starts where the
    /// Mac's pointer is.
    private var agentPointer: CGPoint?
    /// Where the user's pointer was when FlyHigh borrowed it for a drag.
    private var parkedAt: CGPoint?

    private var sleeper: Task<Void, Never>?
    private var stops = 0
    private var confirmDecision: Bool?
    private let usesAccessibility: Bool

    /// - Parameters:
    ///   - map: the live map. Without one, `#ID` targets fail and every click is real input.
    ///   - activity: the user's own input, from an `InputMonitor`. Without it there are no
    ///     quiet periods.
    public init(
        map: LiveMap? = nil, activity: UserActivity? = nil, settings: HandsSettings = HandsSettings()
    ) throws(HandsError) {
        poster = try InputPoster()
        usesAccessibility = true
        keyboard = .system
        self.map = map
        self.activity = activity
        self.settings = settings
        (confirmations, confirmationEvents) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(8))
        (pointer, pointerEvents) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(512))
    }

    /// A runner whose input goes to `sink` instead of the system and which sends no
    /// accessibility action, for tests. `locate` answers for the Mac's pointer and `warp` moves
    /// it, so a test never reads or moves the real one. `keyboard` answers for the system about
    /// who has the keyboard.
    init(
        sendingEventsTo sink: @escaping @Sendable (CGEvent) -> Void,
        warpingWith warp: @escaping @Sendable (CGPoint) -> Void,
        locatingPointerWith locate: @escaping @Sendable () -> CGPoint, activity: UserActivity? = nil,
        settings: HandsSettings = HandsSettings(), keyboard: KeyboardOwner = .none
    ) {
        self.keyboard = keyboard
        poster = InputPoster(sendingTo: sink, warpingWith: warp, locatingPointerWith: locate)
        usesAccessibility = false
        map = nil
        self.activity = activity
        self.settings = settings
        (confirmations, confirmationEvents) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(8))
        (pointer, pointerEvents) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(512))
    }

    public func use(_ settings: HandsSettings) {
        self.settings = settings
    }

    // MARK: - A reply

    /// The user's pointer, to be given back after a drag that borrowed it: where it was, and
    /// where FlyHigh left it.
    private var owed: (users: CGPoint, target: CGPoint)?

    /// The user's pointer, borrowed to open a menu of the menu bar, not given back while that
    /// menu is open: moved along the bar under an open menu, the pointer opens the menu it
    /// lands on, and moved while the app still tracks the click, it closed the menu (FLY-44).
    /// `target` is where FlyHigh last left the pointer; `item` is the menu bar item.
    private var menuHold: (users: CGPoint, target: CGPoint, item: AXElement)?

    /// Starts a new reply. Keys and buttons held by the last reply stay held: a drag may span
    /// two pictures.
    public func beginReply(_ context: CommandContext) {
        self.context = context
        report = ReplyReport()
        replyFailed = false
        pendingConfirm = nil
        lastFinished = nil
        eventsInReply = false
        focusedByAction = nil
        secretField = nil
        keysGoTo = (context.shownMap?.app ?? map?.snapshot.app).map { ($0.processIdentifier, true) }
    }

    /// Reads and runs one line. After a line of the reply has failed, the rest are skipped.
    @discardableResult
    public func run(line: String) async -> CommandOutcome {
        switch CommandParser.parse(line) {
        case .command(let command):
            return await run(command, line: line)
        case .rejected(let rejection):
            let outcome = fail(line: line, CommandFailure(.rejected, rejection.message))
            await settleOwed()
            return outcome
        case .blank:
            let now = Instant.now
            return CommandOutcome(
                line: line, command: nil, received: now, started: nil, finished: now, route: .none,
                isUnconfirmed: false, failure: nil
            )
        }
    }

    /// Runs a command that was read already.
    @discardableResult
    public func run(_ command: Command, line: String? = nil) async -> CommandOutcome {
        let received = Instant.now
        let line = line ?? command.line
        guard !replyFailed else {
            report.lines.append(ReplyReport.Line(text: line, status: .skipped))
            return CommandOutcome(
                line: line, command: command, received: received, started: nil, finished: received, route: .none,
                isUnconfirmed: false,
                failure: CommandFailure(.interrupted, "Skipped: an earlier line of this reply failed.")
            )
        }
        var progress = Progress()
        var failure: CommandFailure?
        do {
            try await execute(command, &progress)
        } catch {
            failure = error
        }
        let finished = Instant.now
        lastFinished = finished
        if let failure {
            noteFailure(line: line, failure)
        } else {
            report.lines.append(ReplyReport.Line(
                text: line, status: .ran(progress.route, unconfirmed: progress.isUnconfirmed)
            ))
        }
        await settleOwed()
        var outcome = CommandOutcome(
            line: line, command: command, received: received, started: progress.started, finished: finished,
            route: progress.route, isUnconfirmed: progress.isUnconfirmed, failure: failure
        )
        outcome.usedRealPointer = progress.usedRealPointer
        return outcome
    }

    /// Records that a line must not run, for a reason outside Hands, and fails the reply the
    /// way a failed line does: the rest is skipped and everything held is let go.
    @discardableResult
    public func refuse(line: String, reason: String) -> CommandOutcome {
        let outcome = fail(line: line, CommandFailure(.refused, reason))
        Task { await settleOwed() }
        return outcome
    }

    /// Ends the reply and returns what ran and what did not.
    public func finishReply() -> ReplyReport {
        pendingConfirm = nil
        return report
    }

    // MARK: - From outside, at any moment

    /// Stops what is running, fails the reply and lets go of everything held.
    @discardableResult
    public func stop() -> [String] {
        stops += 1
        sleeper?.cancel()
        replyFailed = true
        pendingConfirm = nil
        var progress = Progress()
        let released = letGoOfEverything(&progress).released
        Task { await settleOwed() }
        report.released += released
        return released
    }

    /// Ends a confirmation pause now; the click goes ahead.
    public func approveConfirmation() {
        confirmDecision = true
        sleeper?.cancel()
    }

    /// Ends a confirmation pause; the click does not happen and the reply fails.
    public func cancelConfirmation() {
        confirmDecision = false
        sleeper?.cancel()
    }

    // MARK: - Running one command

    private struct Progress {
        var route = CommandOutcome.Route.none
        var started: Instant?
        var isUnconfirmed = false
        var usedRealPointer = false

        mutating func posted(_ input: PostedInput) {
            route = .events
            if started == nil { started = input.first }
        }
    }

    private func fail(line: String, _ failure: CommandFailure) -> CommandOutcome {
        let now = Instant.now
        if replyFailed {
            report.lines.append(ReplyReport.Line(text: line, status: .skipped))
        } else {
            noteFailure(line: line, failure)
        }
        return CommandOutcome(
            line: line, command: nil, received: now, started: nil, finished: now, route: .none,
            isUnconfirmed: false, failure: failure
        )
    }

    private func noteFailure(line: String, _ failure: CommandFailure) {
        report.lines.append(ReplyReport.Line(text: line, status: .failed(failure)))
        replyFailed = true
        pendingConfirm = nil
        var progress = Progress()
        report.released += letGoOfEverything(&progress).released
    }

    private func execute(_ command: Command, _ progress: inout Progress) async throws(CommandFailure) {
        switch command {
        case .move(let target, let speed):
            let place = try resolve(target)
            try await move(to: place.point, speed: speed, &progress)

        case .click(let target, let button, let count):
            try await click(target, button, count, command, &progress)

        case .holdKey(let key):
            guard !poster.heldKeys.contains(key) else {
                throw CommandFailure(.alreadyHeld, "\(key.name) is already held. Use release before tapping it.")
            }
            let layout = await KeyboardLayout.current()
            guard let stroke = layout.stroke(for: key) else { throw Self.unavailable(key) }
            try await waitForQuiet(before: command)
            try await requireKeyboard()
            progress.posted(try events { () throws(HandsError) in try poster.hold(key, stroke: stroke) })

        case .holdMouse(let button):
            guard !poster.heldButtons.contains(button) else {
                throw CommandFailure(.alreadyHeld, "Mouse button is already held.")
            }
            try await waitForQuiet(before: command)
            let place = pointerPlace
            if !settings.takesOverPointer {
                // A drag needs the real pointer for as long as the button is down. It goes
                // back to where the user had it when the button is let go.
                parkedAt = parkedAt ?? usersPointer
                progress.usedRealPointer = true
            }
            progress.posted(try events { () throws(HandsError) in try poster.hold(button, at: place) })
            agentPointer = place
            emit(.pressed, button)

        case .release:
            if let posted = letGoOfEverything(&progress).posted {
                noteEvents(posted)
                progress.posted(posted)
            }

        case .press(let chord):
            try await press(chord, command, &progress)

        case .hotkey(let name):
            try requireNothingHeld("Use release before a hotkey when keys or mouse buttons are held.")
            switch SymbolicHotkeys.lookup(name, in: SymbolicHotkeys.userSettings()) {
            case .unknown:
                throw CommandFailure(
                    .unknownHotkey,
                    "Unsupported FlyHigh hotkey \"\(name)\". The names are: \(SymbolicHotkeys.names.joined(separator: ", "))."
                )
            case .disabled:
                throw CommandFailure(
                    .hotkeyDisabled,
                    "The \(name) shortcut is switched off in System Settings, Keyboard, Keyboard Shortcuts."
                )
            case .shortcut(let shortcut):
                try await waitForQuiet(before: command)
                let strokes = shortcut.modifiers.compactMap { KeyboardLayout.fixedKeyCodes[$0].map { KeyStroke(keyCode: $0) } }
                progress.posted(try events { () throws(HandsError) in
                    try poster.press(strokes, key: KeyStroke(keyCode: shortcut.keyCode), modifiers: shortcut.modifiers)
                })
                // A system shortcut can hand the keyboard to anything: Spotlight, another app.
                keysGoTo = nil
                secretField = nil
            }

        case .text(let text):
            try await type(text, command, &progress)

        // A scroll is read per axis: DY on the scale down the frame, DX on the scale across it.
        // On a normalised scale (Gemini Live 1, FLY-47) the two differ by the frame's shape.
        case .scroll(let dy, let dx) where !settings.takesOverPointer && poster.heldButtons.isEmpty:
            // The wheel goes to whatever is under the Mac's pointer, so the pointer is borrowed
            // for the scroll and put back.
            try await waitForQuiet(before: command)
            let scale = context.mapping?.pointsPerPixel ?? CGSize(width: 1, height: 1)
            let down = Int((Double(dy) * scale.height).rounded())
            let right = Int((Double(dx) * scale.width).rounded())
            let place = pointerPlace
            let users = usersPointer
            progress.posted(try events(ordered: false) { () throws(HandsError) in try poster.move(to: place) })
            progress.posted(try events { () throws(HandsError) in try poster.scroll(down: down, right: right, at: place) })
            await returnPointer(users, from: place)
            progress.usedRealPointer = true
            map?.invalidate()

        case .scroll(let dy, let dx):
            try await waitForQuiet(before: command)
            let scale = context.mapping?.pointsPerPixel ?? CGSize(width: 1, height: 1)
            let down = Int((Double(dy) * scale.height).rounded())
            let right = Int((Double(dx) * scale.width).rounded())
            progress.posted(try events { () throws(HandsError) in try poster.scroll(down: down, right: right) })
            // Apps announce a scroll poorly; what is where has changed all the same.
            map?.invalidate()

        case .sleep(let milliseconds):
            // Time already spent since the last command counts: the model asked for the app to
            // have this long, not for this long on top of its own thinking.
            let from = lastFinished ?? .now
            let wanted = milliseconds ?? Self.defaultSleepMilliseconds
            try await pause(until: Instant(nanoseconds: from.nanoseconds + UInt64(wanted * 1_000_000)))

        case .wait(let seconds):
            let now = Instant.now
            guard seconds <= Double(now.nanoseconds) / 1e9 + Self.longestWaitSeconds else {
                throw CommandFailure(.waitTooLong, "The wait timestamp is too large.")
            }
            try await pause(until: Instant(nanoseconds: UInt64(seconds * 1e9)))

        case .confirm(let milliseconds, let target):
            try requireNothingHeld("Use release before confirm.")
            _ = try resolve(target)
            pendingConfirm = (target, milliseconds)

        case .confirmCancel:
            pendingConfirm = nil

        case .open(let name):
            focusedByAction = nil
            secretField = nil
            progress.started = .now
            progress.route = .system
            let opened: pid_t
            do {
                opened = try await AppOpener.open(name)
            } catch {
                switch error {
                case .notFound:
                    throw CommandFailure(
                        .appNotFound,
                        "No app or file named \"\(name)\" was found. Use an app's name, bundle identifier or full path, or a link or a file's full path."
                    )
                case .noAppOpens:
                    throw CommandFailure(.appNotFound, "No app on this Mac opens \"\(name)\".")
                case .ambiguous(let paths):
                    throw CommandFailure(
                        .appAmbiguous,
                        "Ambiguous app \"\(name)\". Several apps match: \(paths.joined(separator: ", ")). Use a full app path instead."
                    )
                case .didNotOpen(let reason):
                    throw CommandFailure(.appDidNotOpen, "Could not open \"\(name)\": \(reason)")
                }
            }
            keysGoTo = (opened, true)
            // The next turn sees the app that was opened, once it answers (FLY-68). Stop ends
            // the wait at once.
            if let map {
                let wait = Task { await map.followOpened(processIdentifier: opened) }
                sleeper = wait
                await wait.value
                sleeper = nil
            }

        case .say:
            break

        case .done:
            if let posted = letGoOfEverything(&progress).posted {
                noteEvents(posted)
                progress.posted(posted)
            }
        }
    }

    // MARK: - Targets

    private struct Place {
        var point: CGPoint
        /// The live-map element, when the target named one.
        var element: (element: MapElement, handle: AXElement)?
    }

    private func resolve(_ target: Target) throws(CommandFailure) -> Place {
        switch target {
        case .pixel(let pixel):
            guard let mapping = context.mapping else {
                throw CommandFailure(.noPicture, "Skipped command without a current display picture.")
            }
            guard mapping.contains(pixel: (pixel.x, pixel.y)) else {
                throw CommandFailure(
                    .outsidePicture,
                    "Coordinates must be within the picture, which is \(mapping.pixelWidth) by \(mapping.pixelHeight) pixels."
                )
            }
            return Place(point: mapping.point(forPixel: (pixel.x, pixel.y)))

        case .element(let id):
            guard let map else {
                throw CommandFailure(.noLiveMap, "No live map is available. Use picture coordinates.")
            }
            // Read from the app this moment, not from what the map last heard.
            let read: (element: MapElement, handle: AXElement)?
            do {
                read = try map.current(id)
            } catch {
                throw CommandFailure(.appNotResponding, "The app did not answer. Look at the new picture and try again.")
            }
            guard let current = read, current.element.frame.width >= 1, current.element.frame.height >= 1 else {
                throw CommandFailure(.elementGone, "\(id) is no longer on screen. Use the new picture and map.")
            }
            if let shown = context.shownMap?.element(id), !shown.looksLike(current.element) {
                throw CommandFailure(.elementChanged, "\(id) changed after the picture was taken. Use the new picture and map.")
            }
            return Place(point: current.element.frame.center, element: current)
        }
    }

    /// Fails when what is at a picture point changed after the picture was taken.
    private func requireFresh(_ point: CGPoint, since: Instant?) throws(CommandFailure) {
        guard let map, let since, let changed = map.snapshot.lastChange(at: point), changed > since else { return }
        throw CommandFailure(.stale, "Skipped command: what is at that point changed after the picture was taken. Use the new picture.")
    }

    // MARK: - Pointer

    private func move(to point: CGPoint, speed: Double?, _ progress: inout Progress) async throws(CommandFailure) {
        let from = pointerPlace
        // The Mac's pointer moves only when FlyHigh has taken it over, or is dragging with it.
        let real = settings.takesOverPointer || !poster.heldButtons.isEmpty
        let phase: AgentPointerEvent.Phase = poster.heldButtons.isEmpty ? .moved : .dragging
        let distance = hypot(point.x - from.x, point.y - from.y)
        let seconds = settings.cursorSpeed.seconds(toMove: distance, speed: speed)
        let stepSeconds = 1.0 / 120
        let steps = Int(min(seconds, 5) / stepSeconds)
        let began = Instant.now
        if !real { progress.started = began }
        if steps > 1 {
            for step in 1..<steps {
                let fraction = Double(step) / Double(steps)
                let between = CGPoint(x: from.x + (point.x - from.x) * fraction, y: from.y + (point.y - from.y) * fraction)
                if real {
                    progress.posted(try events(ordered: false) { () throws(HandsError) in try poster.move(to: between) })
                }
                agentPointer = between
                emit(phase)
                try await pause(until: Instant(nanoseconds: began.nanoseconds + UInt64(Double(step) * stepSeconds * 1e9)))
            }
        }
        if real {
            progress.posted(try events(ordered: false) { () throws(HandsError) in try poster.move(to: point) })
        }
        agentPointer = point
        emit(phase)
    }

    /// Where FlyHigh's own pointer is.
    private var pointerPlace: CGPoint {
        agentPointer ?? poster.pointerLocation
    }

    /// Where the user's own pointer is to go back to: where it is now, unless FlyHigh still
    /// holds it for an open menu.
    private var usersPointer: CGPoint {
        menuHold?.users ?? poster.pointerLocation
    }

    private func emit(_ phase: AgentPointerEvent.Phase, _ button: MouseButton? = nil) {
        pointerEvents.yield(AgentPointerEvent(phase: phase, location: pointerPlace, button: button, at: .now))
    }

    /// Lets go of every key and button, and gives the user's pointer back when it was borrowed
    /// for a drag.
    private func letGoOfEverything(_ progress: inout Progress) -> (released: [String], posted: PostedInput?) {
        let buttons = poster.heldButtons
        let result = poster.releaseAll(at: buttons.isEmpty ? nil : pointerPlace)
        buttons.reversed().forEach { emit(.released, $0) }
        if let parkedAt {
            owed = (parkedAt, pointerPlace)
            self.parkedAt = nil
            progress.usedRealPointer = true
        }
        return result
    }

    /// Puts the user's pointer back after a borrowed drag, when one has just ended, and after a
    /// borrowed menu of the menu bar, once that menu has closed.
    private func settleOwed() async {
        if let hold = menuHold {
            if Self.menuIsOpen(hold.item) { return }
            menuHold = nil
            // A pointer that is no longer where FlyHigh left it was moved by the user.
            let now = poster.pointerLocation
            if owed == nil, hypot(now.x - hold.target.x, now.y - hold.target.y) <= 1.5 {
                await giveBack(hold.users, from: hold.target)
            }
        }
        guard let owed else { return }
        self.owed = nil
        await giveBack(owed.users, from: owed.target)
    }

    /// Gives the user's pointer back after one borrowed action, unless it is held for an open
    /// menu: then it goes back when the menu closes.
    private func returnPointer(_ users: CGPoint, from target: CGPoint) async {
        if menuHold != nil {
            menuHold?.target = target
        } else {
            await giveBack(users, from: target)
        }
    }

    /// Whether the menu of a menu bar item is open: the item is then selected. An item that
    /// does not answer counts as closed.
    private static func menuIsOpen(_ item: AXElement) -> Bool {
        let (values, error) = item.values([kAXSelectedAttribute])
        return error == .success && values[0] as? Bool == true
    }

    /// Puts the Mac's pointer back where the user had it, once the window server has routed
    /// the events that needed it at `target`. Checked afterwards: a late event of ours can pull
    /// the pointer to `target` again. A pointer that is somewhere else is the user's own doing
    /// and is left alone.
    private func giveBack(_ users: CGPoint, from target: CGPoint) async {
        if let echo = poster.echo {
            let expected = poster.pointerEventsPosted
            let began = Instant.now
            while echo.count < expected, Instant.now.milliseconds(since: began) < 100 {
                try? await Task.sleep(for: .microseconds(500))
            }
        }
        for _ in 0..<5 {
            poster.putPointerBack(to: users)
            guard poster.echo != nil else { return }
            try? await Task.sleep(for: .milliseconds(2))
            let now = poster.pointerLocation
            if hypot(now.x - target.x, now.y - target.y) > 1.5 { return }
        }
    }

    private func click(
        _ target: Target, _ button: MouseButton, _ count: Int, _ command: Command, _ progress: inout Progress
    ) async throws(CommandFailure) {
        var place = try resolve(target)
        if case .pixel = target { try requireFresh(place.point, since: context.mapping?.capturedAt) }

        if let pending = pendingConfirm, pending.target == target {
            pendingConfirm = nil
            let began = Instant.now
            let until = Instant(nanoseconds: began.nanoseconds + UInt64(pending.milliseconds * 1_000_000))
            confirmDecision = nil
            confirmationEvents.yield(.started(point: place.point, until: until))
            let stopsBefore = stops
            await sleep(until: until)
            let decision = confirmDecision
            confirmDecision = nil
            confirmationEvents.yield(.ended(clicked: stops == stopsBefore && decision != false))
            guard stops == stopsBefore else { throw CommandFailure(.interrupted, "Stopped.") }
            guard decision != false else {
                throw CommandFailure(.confirmCancelled, "The user cancelled the paused click.")
            }
            // The screen had time to change under the pause.
            do {
                place = try resolve(target)
                if case .pixel = target { try requireFresh(place.point, since: began) }
            } catch {
                throw CommandFailure(error.kind, "The paused click target is no longer available. " + error.message)
            }
        }

        if let element = place.element?.element, element.isDisabled {
            throw CommandFailure(.elementDisabled, "\(element.id) is disabled.")
        }
        try await waitForQuiet(before: command)

        focusedByAction = nil
        secretField = nil
        agentPointer = place.point
        emit(.moved)
        defer {
            emit(.pressed, button)
            emit(.released, button)
        }

        // A plain click can go to the app as an action: the left one as a press, the right one
        // as "show the menu". With something held, or a double or middle click, the app must
        // see the real thing.
        if count == 1, !poster.isHoldingAnything, mayUseAccessibility, let map,
           let hit = place.element ?? map.element(atScreenPoint: place.point), !hit.element.isDisabled {
            let action: ElementAction? = switch button {
            case .left: Self.action(for: hit.element.role, addressedByID: place.element != nil)
            case .right: .showMenu
            case .middle: nil
            }
            if let action {
                let mapped = map.snapshot.app?.processIdentifier
                // Where the menu of a menu item hangs is read before the press: afterwards the
                // app is busy closing it.
                let menu = action == .press && hit.element.role == "menuitem" ? Self.menu(holding: hit.handle) : nil
                let began = Instant.now
                // A menu item pressed in an open menu does its action only after the press has
                // returned, once the menu has closed; the next line would get there first. So
                // an open menu of the menu bar is closed first, and its item pressed closed.
                var pressedInOpenMenu = menu != nil
                if case .underTitle(let title, let open?)? = menu, Self.isOpen(title) == true,
                   await close(open, under: title) {
                    pressedInOpenMenu = false
                }
                let error: AXError = switch action {
                case .press: hit.handle.perform(kAXPressAction)
                case .focus: hit.handle.set(kAXFocusedAttribute, to: kCFBooleanTrue)
                case .select: hit.handle.set(kAXSelectedAttribute, to: kCFBooleanTrue)
                case .showMenu: hit.handle.perform(kAXShowMenuAction)
                }
                // An app that goes on to track a menu or a dialog inside the action answers late.
                if error == .success || (error == .cannotComplete && (action == .press || action == .showMenu)) {
                    progress.route = .accessibility
                    progress.started = began
                    progress.isUnconfirmed = error != .success
                    if action == .focus {
                        focusedByAction = hit.handle
                        if hit.element.isSecure { secretField = hit.handle }
                    }
                    if let mapped { keysGoTo = (mapped, true) }
                    if let hold = menuHold, hit.element.role == "menuitem" {
                        _ = await menuBarMenu(of: hold.item, becomesOpen: false)
                    }
                    // A context menu cannot be closed and its item still pressed: the next line
                    // waits until it has closed and the app answers again.
                    if pressedInOpenMenu, let menu, let mapped, await !menuHasClosed(menu, of: mapped) {
                        progress.isUnconfirmed = true
                    }
                    return
                }
            }
        }

        // A real click lands in what the screen shows at that point. An element named by its
        // id belongs to the mapped app, so that app is brought forward first: behind another
        // app, the click would land in that one. A click by picture coordinates is meant for
        // what the picture shows there, and the keys that follow it for the app it lands in.
        if place.element != nil, let mapped = map?.snapshot.app?.processIdentifier {
            keysGoTo = (mapped, true)
            try await requireKeyboard()
        } else if let owner = keyboard.appWithWindow(place.point) {
            if keysGoTo?.app != owner { keysGoTo = (owner, false) }
        } else {
            keysGoTo = nil
        }

        // The app takes this click only from the real pointer. Unless FlyHigh has taken the
        // pointer over, it is borrowed for the click and put back where the user had it.
        let borrowed = !settings.takesOverPointer && poster.heldButtons.isEmpty
        let users = usersPointer
        progress.posted(try events { () throws(HandsError) in try poster.click(at: place.point, button: button, count: count) })
        guard borrowed else { return }
        progress.usedRealPointer = true
        // A menu of the menu bar: the pointer stays while the menu is open.
        if button == .left, count == 1,
           let item = place.element ?? map?.element(atScreenPoint: place.point), item.element.role == "menu",
           await menuBarMenu(of: item.handle, becomesOpen: true) {
            menuHold = (users, place.point, item.handle)
            return
        }
        // A click while the pointer is held for an open menu, most often on one of its items,
        // closes the menu a moment later; the pointer then goes back once this line is over.
        if let hold = menuHold { _ = await menuBarMenu(of: hold.item, becomesOpen: false) }
        await returnPointer(users, from: place.point)
    }

    /// Waits for the menu of a menu bar item to open, or to close: an app opens a menu it
    /// opens for the first time, and closes one after its item was chosen, some time after the
    /// click. `false` when that has not happened within 300 ms.
    private func menuBarMenu(of item: AXElement, becomesOpen open: Bool) async -> Bool {
        let began = Instant.now
        while Instant.now.milliseconds(since: began) < 300 {
            if Self.menuIsOpen(item) == open { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return false
    }

    private enum ElementAction {
        case press, focus, select, showMenu
    }

    /// The accessibility action that does what a click on this kind of element does. `nil`
    /// where a click means more than one action can say: where in a text the caret lands,
    /// which end of a slider. Pop-up buttons and menu buttons are left to real clicks: an app
    /// tracks an open menu inside the press, and Apple warns that such an action can outlast
    /// the messaging timeout (AXUIElement.h, `AXUIElementPerformAction`). Not measured here.
    /// A menu of the menu bar is pressed: in TextEdit in the virtual Mac (macOS 26.6.2) the
    /// press returned at once, confirmed, and opened the menu every time, where the borrowed
    /// real pointer opened the wrong menu or none (FLY-44).
    private static func action(for role: String, addressedByID: Bool) -> ElementAction? {
        switch role {
        case "button", "checkbox", "switch", "radio", "tab", "link", "menuitem", "menu", "disclosure": .press
        case "field", "textarea", "combobox": addressedByID ? .focus : nil
        case "row": addressedByID ? .select : nil
        default: nil
        }
    }

    // MARK: - Keyboard

    private func press(_ chord: KeyChord, _ command: Command, _ progress: inout Progress) async throws(CommandFailure) {
        for key in chord.modifiers + (chord.key.map { [$0] } ?? []) where poster.heldKeys.contains(key) {
            throw CommandFailure(.alreadyHeld, "\(key.name) is already held. Use release before tapping it.")
        }
        let layout = await KeyboardLayout.current()
        var modifierStrokes: [KeyStroke] = []
        for modifier in chord.modifiers {
            guard let stroke = layout.stroke(for: modifier) else { throw Self.unavailable(modifier) }
            modifierStrokes.append(stroke)
        }
        var keyStroke: KeyStroke?
        if let key = chord.key {
            guard let stroke = layout.stroke(for: key) else { throw Self.unavailable(key) }
            keyStroke = stroke
        }
        try await waitForQuiet(before: command)

        // Enter and Escape alone have accessibility actions of their own: "Simulate pressing
        // Return" and "Simulate a Cancel action" (AXActionConstants.h). An element without
        // the action says so, and the key is posted instead.
        if mayUseAccessibility, chord.modifiers.isEmpty, !poster.isHoldingAnything,
           chord.key == .enter || chord.key == .escape, let focused = keyboardTarget() {
            focusedByAction = nil
            let began = Instant.now
            let error = focused.perform(chord.key == .enter ? kAXConfirmAction : kAXCancelAction)
            if error == .success || error == .cannotComplete {
                progress.route = .accessibility
                progress.started = began
                progress.isUnconfirmed = error != .success
                return
            }
        }
        try await requireKeyboard()
        progress.posted(try events { () throws(HandsError) in
            try poster.press(modifierStrokes, key: keyStroke, modifiers: chord.modifiers)
        })
        // Any key can move the focus inside the app. A shortcut can hand the keyboard to
        // another app (cmd+tab, cmd+space, a function key), and FlyHigh cannot tell which.
        secretField = nil
        let movesKeyboard = (chord.modifiers + poster.heldKeys + (chord.key.map { [$0] } ?? [])).contains { key in
            switch key {
            case .command, .rightCommand, .control, .rightControl, .option, .rightOption, .function: true
            default: false
            }
        }
        if movesKeyboard { keysGoTo = nil }
    }

    private func type(_ text: String, _ command: Command, _ progress: inout Progress) async throws(CommandFailure) {
        try requireNothingHeld("Use release before text when any keys or modifiers are held.")
        try await waitForQuiet(before: command)
        if insertByAccessibility(text, &progress) { return }
        let layout = await KeyboardLayout.current()
        // Nothing may wait between this and the posting: the keys go to whoever has the
        // keyboard when they are posted.
        try await requireKeyboard()
        progress.posted(try events { () throws(HandsError) in try poster.type(text, layout: layout) })
    }

    /// How long an app is given to come forward before keys for it are given up, counted from
    /// when it was first asked.
    static let longestFrontWaitMilliseconds = 1_500.0
    /// How often an app that is not in front yet is asked again.
    static let askAgainMilliseconds = 250.0
    /// How long an app that answers nothing is waited for before keys for it are given up:
    /// twice the longest such silence seen in the virtual Mac (FLY-83).
    static let longestSilenceMilliseconds = 10_000.0

    /// Returns once the app the keys are for has the keyboard, read from the system that
    /// moment; the caller posts at once, without waiting on anything. An app that is behind
    /// is asked forward, and asked again while it is not in front: another app may have taken
    /// the front back meanwhile. When it does not come, or a password field that was clicked no
    /// longer has the keyboard, this throws and nothing is posted: keys never go to another app
    /// than the one they are for. Without a known app there is nothing to ask.
    ///
    /// An app that answers nothing is busy: it is waited for, and asked forward only once it
    /// answers, with its whole time to come from then. The fixture in the virtual Mac answered
    /// nothing for about five seconds after its field was given the focus; asked forward
    /// meanwhile, it came forward only after the line had failed (FLY-83).
    private func requireKeyboard() async throws(CommandFailure) {
        guard let target = keysGoTo else { return }
        var since = Instant.now
        var asked: Instant?
        var silentSince: Instant?
        while true {
            let read = Instant.now
            let answer = keyboard.holds(target.app, secretField)
            if answer == .has { return }
            var now = Instant.now
            if answer == .noAnswer {
                let silent = silentSince ?? read
                silentSince = silent
                guard now.milliseconds(since: silent) < Self.longestSilenceMilliseconds else {
                    throw CommandFailure(
                        .appNotResponding,
                        "The app these keys are for does not answer. Nothing was typed. Look at the new picture and try again."
                    )
                }
                try await pause(until: Instant(nanoseconds: now.nanoseconds + 5_000_000))
                continue
            }
            if silentSince != nil {
                silentSince = nil
                since = now
                asked = nil
            }
            if answer == .notInFront, target.mayBringForward,
               asked.map({ now.milliseconds(since: $0) >= Self.askAgainMilliseconds }) ?? true {
                keyboard.bringForward(target.app)
                now = Instant.now
                if asked == nil { since = now }
                asked = now
            }
            guard now.milliseconds(since: since) < Self.longestFrontWaitMilliseconds else {
                throw answer == .focusElsewhere
                    ? CommandFailure(
                        .keyboardElsewhere,
                        "The password field no longer has the keyboard. Nothing was typed. Click the field again."
                    )
                    : CommandFailure(
                        .appNotInFront,
                        "The app these keys are for is not in front and did not come forward. Nothing was typed."
                            + " Use the new picture."
                    )
            }
            try await pause(until: Instant(nanoseconds: now.nanoseconds + 5_000_000))
        }
    }

    // MARK: - Menus

    /// How long a pressed menu item's menu is given to close.
    static let longestMenuWaitMilliseconds = 1_000.0

    /// The menu a menu item is in. One that hangs from a title in the menu bar is known by
    /// that title, which is selected for as long as the menu is open; one that hangs from no
    /// menu bar (a context menu) by the menu itself, which is gone once it has closed.
    private enum ItemMenu {
        case underTitle(AXElement, menu: AXElement?)
        case free(AXElement)
    }

    private static func menu(holding item: AXElement) -> ItemMenu? {
        var outermost: AXElement?
        var at = item
        for _ in 0..<8 {
            guard let parent = at.element(kAXParentAttribute), let role = parent.string(kAXRoleAttribute) else { break }
            if role == kAXMenuBarItemRole { return .underTitle(parent, menu: outermost) }
            if role == kAXMenuRole {
                outermost = parent
            } else if role != kAXMenuItemRole {
                break
            }
            at = parent
        }
        return outermost.map { .free($0) }
    }

    /// Whether the menu bar title is selected: its menu is open. `nil` when the app does not say.
    private static func isOpen(_ title: AXElement) -> Bool? {
        let (value, error) = title.value(kAXSelectedAttribute)
        return error == .success ? value as? Bool : nil
    }

    /// Closes the open menu of a menu bar title and waits until it is closed. A menu item of a
    /// closed menu does its action inside the press, so the next line comes after it; pressed
    /// in an open menu, it does so only after the press has returned (FLY-37). `false` when the
    /// menu could not be closed.
    private func close(_ menu: AXElement, under title: AXElement) async -> Bool {
        let began = Instant.now
        let cancelled = menu.perform(kAXCancelAction)
        guard cancelled == .success || cancelled == .cannotComplete else { return false }
        let stopsBefore = stops
        while stops == stopsBefore, Instant.now.milliseconds(since: began) < Self.longestMenuWaitMilliseconds {
            let open = Self.isOpen(title)
            if open == false { return true }
            await sleep(until: Instant(nanoseconds: Instant.now.nanoseconds + 4_000_000))
        }
        return false
    }

    /// Waits until a menu whose item was pressed while it was open has closed and the app
    /// answers again: its action is then carried out, or under way. `false` when the menu was
    /// still open at the timeout.
    private func menuHasClosed(_ menu: ItemMenu, of app: pid_t) async -> Bool {
        let began = Instant.now
        let stopsBefore = stops
        while stops == stopsBefore, Instant.now.milliseconds(since: began) < Self.longestMenuWaitMilliseconds {
            let closed: Bool
            switch menu {
            case .underTitle(let title, _):
                let (value, error) = title.value(kAXSelectedAttribute)
                closed = error == .success ? (value as? Bool) == false : !error.isUnresponsive
            case .free(let element):
                let error = element.value(kAXRoleAttribute).error
                closed = error != .success && !error.isUnresponsive
            }
            if closed, AXElement.application(app).value(kAXRoleAttribute).error == .success { return true }
            await sleep(until: Instant(nanoseconds: Instant.now.nanoseconds + 4_000_000))
        }
        return false
    }

    /// The element that has the keyboard: where a posted key would go. The front app is asked
    /// itself; the system-wide element answers the same question about ten milliseconds slower
    /// (measured on macOS 27.2).
    private static func focusedElement() -> AXElement? {
        guard let front = NSWorkspace.shared.frontmostApplication?.processIdentifier else {
            return AXElement.systemWide.element(kAXFocusedUIElementAttribute)
        }
        return AXElement.application(front).element(kAXFocusedUIElementAttribute)
    }

    /// The element just focused by an action of this reply, when nothing has happened since
    /// that could have moved the focus; else the element that has the keyboard in the app the
    /// keys are for, in front or not; and only when no such app is known, in the front app.
    private func keyboardTarget() -> AXElement? {
        if let focusedByAction { return focusedByAction }
        if let target = keysGoTo { return AXElement.application(target.app).element(kAXFocusedUIElementAttribute) }
        return Self.focusedElement()
    }

    /// Puts text in at the caret of the focused text element through accessibility, in one
    /// step, replacing the selection as typing would, and checks that it arrived. Left to the
    /// keyboard: a password field, and a line break, which a field takes as Return.
    ///
    /// Each call here is a round trip to the app, and an app that is busy drawing answers one
    /// per frame, so there are three and no more: read, set, read.
    private func insertByAccessibility(_ text: String, _ progress: inout Progress) -> Bool {
        guard mayUseAccessibility, !text.isEmpty, !text.contains(where: { $0.isNewline || $0 == "\t" }),
              let focused = keyboardTarget() else { return false }
        let state = [kAXNumberOfCharactersAttribute, kAXSelectedTextRangeAttribute]
        func range(_ value: CFTypeRef?) -> CFRange? {
            guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
            var range = CFRange()
            return AXValueGetValue(value as! AXValue, .cfRange, &range) ? range : nil
        }
        let (values, error) = focused.values([kAXRoleAttribute, kAXSubroleAttribute] + state)
        guard error == .success, let role = values[0] as? String,
              [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole].contains(role),
              values[1] as? String != kAXSecureTextFieldSubrole,
              let before = values[2] as? Int, let selection = range(values[3]) else { return false }

        let began = Instant.now
        guard focused.set(kAXSelectedTextAttribute, to: text as CFString) == .success else { return false }
        // Some apps accept the call and do nothing. The text arrived when the element changed
        // length, or, where the text replaced a selection as long as itself, when the caret
        // now stands after it.
        let after = focused.values(state).values
        let caretMoved = range(after[1]).map { $0.location != selection.location || $0.length != selection.length } ?? false
        guard let count = after[0] as? Int, count != before || caretMoved else { return false }
        progress.route = .accessibility
        progress.started = began
        return true
    }

    private func requireNothingHeld(_ message: String) throws(CommandFailure) {
        guard !poster.isHoldingAnything else { throw CommandFailure(.keysHeld, message) }
    }

    private static func unavailable(_ key: Key) -> CommandFailure {
        CommandFailure(
            .keyUnavailable,
            "\(key.name) is unavailable in the current keyboard layout. Use text for literal text."
        )
    }

    // MARK: - Time

    /// Waits until the user's hands have been still for the quiet period this command needs.
    private func waitForQuiet(before command: Command) async throws(CommandFailure) {
        guard let activity else { return }
        let began = Instant.now
        while true {
            let now = Instant.now
            let remaining = activity.quietRemaining(before: command, settings: settings, now: now)
            guard remaining > 0 else { return }
            guard now.milliseconds(since: began) < Self.longestQuietWaitMilliseconds else {
                throw CommandFailure(.interrupted, "Blocked or interrupted by user input.")
            }
            try await pause(until: Instant(nanoseconds: now.nanoseconds + UInt64(remaining * 1_000_000)))
        }
    }

    /// Sleeps until `deadline`. Throws when `stop` arrives meanwhile.
    private func pause(until deadline: Instant) async throws(CommandFailure) {
        let stopsBefore = stops
        await sleep(until: deadline)
        guard stops == stopsBefore else { throw CommandFailure(.interrupted, "Stopped.") }
    }

    private func sleep(until deadline: Instant) async {
        let now = Instant.now
        guard deadline > now else { return }
        let nanoseconds = deadline.nanoseconds - now.nanoseconds
        let task = Task { _ = try? await Task.sleep(nanoseconds: nanoseconds) }
        sleeper = task
        await task.value
        sleeper = nil
    }

    /// Posts input events. `ordered` is `false` only for pointer moves, which nothing can
    /// overtake to any effect.
    private func events(
        ordered: Bool = true, _ post: () throws(HandsError) -> PostedInput
    ) throws(CommandFailure) -> PostedInput {
        do {
            let posted = try post()
            if ordered { noteEvents(posted) }
            return posted
        } catch {
            throw CommandFailure(.eventFailed, "macOS could not create an input event.")
        }
    }

    private func noteEvents(_ posted: PostedInput) {
        eventsInReply = true
        focusedByAction = nil
        let spent = posted.last.nanoseconds - posted.first.nanoseconds
        let settled = Instant(nanoseconds: posted.last.nanoseconds + max(100_000_000, 2 * spent))
        eventsSettled = max(eventsSettled ?? settled, settled)
    }

    /// Whether an accessibility action may be sent now.
    ///
    /// Posted events and accessibility actions reach an app by different roads, and an action
    /// overtakes events that were posted just before it. Measured on macOS 27.2: 27 characters
    /// typed as events and then a button pressed by action, and the button was pressed before
    /// any of the text had arrived (the bench's order check). So once a reply has posted
    /// events, the rest of that reply goes by events too, in the one queue; and a new reply
    /// uses actions again only when the last events have had time to be handled.
    private var mayUseAccessibility: Bool {
        usesAccessibility && !eventsInReply && (eventsSettled.map { Instant.now >= $0 } ?? true)
    }
}
