import Carbon.HIToolbox
import Clocks
import Commands
import CoreGraphics
import Foundation
import Synchronization
import Testing

@testable import Hands

/// What a runner under test would have posted, and the Mac's pointer as the system would move
/// it: posted pointer events take it along, a warp puts it somewhere. No test reads or moves
/// the real pointer, so a person using the Mac cannot change a result (FLY-74).
private final class Recorder: Sendable {
    struct Event: Equatable {
        var type: CGEventType
        var keyCode: Int
        var location: CGPoint
    }

    private let recorded = Mutex<[Event]>([])
    private let warped = Mutex<[CGPoint]>([])
    private let place: Mutex<CGPoint>

    /// `pointer`: where the user left the Mac's pointer.
    init(pointer: CGPoint = CGPoint(x: 700, y: 420)) {
        place = Mutex(pointer)
    }

    /// Where the Mac's pointer is now.
    var pointer: CGPoint {
        get { place.withLock { $0 } }
        set { place.withLock { $0 = newValue } }
    }

    /// Where the pointer was put back to.
    var warps: [CGPoint] { warped.withLock { $0 } }
    func warp(_ point: CGPoint) {
        warped.withLock { $0.append(point) }
        pointer = point
    }

    var events: [Event] { recorded.withLock { $0 } }
    var types: [CGEventType] { events.map(\.type) }

    /// Each posted scroll, in points: positive `down` shows what is further down.
    var scrolls: [(down: Int64, right: Int64)] { scrolled.withLock { $0 } }
    private let scrolled = Mutex<[(down: Int64, right: Int64)]>([])

    func record(_ event: CGEvent) {
        let entry = Event(
            type: event.type, keyCode: Int(event.getIntegerValueField(.keyboardEventKeycode)), location: event.location
        )
        recorded.withLock { $0.append(entry) }
        if event.type == .scrollWheel {
            let down = -event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1)
            let right = -event.getIntegerValueField(.scrollWheelEventPointDeltaAxis2)
            scrolled.withLock { $0.append((down, right)) }
        }
        if Self.movesPointer.contains(event.type) { pointer = event.location }
    }

    private static let movesPointer: Set<CGEventType> = [
        .mouseMoved, .leftMouseDown, .leftMouseUp, .leftMouseDragged, .rightMouseDown, .rightMouseUp,
        .rightMouseDragged, .otherMouseDown, .otherMouseUp, .otherMouseDragged,
    ]

    func clear() { recorded.withLock { $0 = [] } }
}

private let mapping = FrameMapping(
    pixelWidth: 2000, pixelHeight: 1000, displayFrame: CGRect(x: 0, y: 0, width: 1000, height: 500),
    capturedAt: .now
)

private func runner(
    activity: UserActivity? = nil, settings: HandsSettings = HandsSettings()
) async -> (CommandRunner, Recorder) {
    let recorder = Recorder()
    let runner = CommandRunner(
        sendingEventsTo: { recorder.record($0) }, warpingWith: { recorder.warp($0) },
        locatingPointerWith: { recorder.pointer }, activity: activity, settings: settings
    )
    await runner.beginReply(CommandContext(mapping: mapping))
    return (runner, recorder)
}

@Suite struct CommandRunnerTests {
    private var takeover: HandsSettings {
        var settings = HandsSettings()
        settings.takesOverPointer = true
        return settings
    }

    @Test func aClickLandsAtThePointThePixelShows() async {
        let (runner, recorder) = await runner()
        let outcome = await runner.run(line: "click 400,300 right")
        #expect(outcome.succeeded)
        #expect(outcome.route == .events)
        #expect(outcome.started != nil)
        #expect(recorder.types == [.rightMouseDown, .rightMouseUp])
        #expect(recorder.events[0].location == CGPoint(x: 200.25, y: 150.25))
    }

    @Test func aBorrowedPointerIsPutBackWhereTheUserHadIt() async {
        let (runner, recorder) = await runner()
        let users = recorder.pointer
        let click = await runner.run(line: "click 400,300 2")
        #expect(click.usedRealPointer)
        #expect(recorder.events.allSatisfy { $0.location == CGPoint(x: 200.25, y: 150.25) })
        #expect(recorder.warps == [users])
        #expect(recorder.pointer == users)

        // The user moved the pointer between two replies: it goes back to the new place.
        let moved = CGPoint(x: 40, y: 380)
        recorder.pointer = moved
        let scroll = await runner.run(line: "scroll 40")
        #expect(scroll.usedRealPointer)
        #expect(recorder.warps == [users, moved])
        #expect(recorder.pointer == moved)
    }

    @Test func aDragKeepsThePointerUntilTheButtonIsLetGo() async {
        let (runner, recorder) = await runner()
        await runner.run(line: "move 100,100")
        #expect(await runner.run(line: "hold mouse").usedRealPointer)
        await runner.run(line: "move 300,100")
        #expect(recorder.warps.isEmpty)
        #expect(await runner.run(line: "release").usedRealPointer)
        #expect(recorder.warps.count == 1)
        #expect(recorder.types == [.leftMouseDown, .leftMouseDragged, .leftMouseUp])
        #expect(recorder.events.map(\.location.x) == [50.25, 150.25, 150.25])
    }

    @Test func aFailedLineGivesABorrowedPointerBack() async {
        let (runner, recorder) = await runner()
        await runner.run(line: "hold mouse")
        await runner.run(line: "bogus")
        #expect(recorder.types == [.leftMouseDown, .leftMouseUp])
        #expect(recorder.warps.count == 1)
    }

    @Test func movingMovesFlyHighsOwnPointerAndNotTheMacs() async {
        let (runner, recorder) = await runner()
        var pointer = runner.pointer.makeAsyncIterator()
        let outcome = await runner.run(line: "move 400,300")
        #expect(outcome.succeeded && !outcome.usedRealPointer)
        #expect(recorder.events.isEmpty)
        let moved = await pointer.next()
        #expect(moved?.phase == .moved)
        #expect(moved?.location == CGPoint(x: 200.25, y: 150.25))

        await runner.run(line: "click 600,300")
        #expect(await pointer.next()?.location == CGPoint(x: 300.25, y: 150.25))
        #expect(await pointer.next()?.phase == .pressed)
        #expect(await pointer.next()?.phase == .released)
    }

    @Test func takingThePointerOverMovesItForRealAndLeavesItThere() async {
        let (runner, recorder) = await runner(settings: takeover)
        await runner.run(line: "move 400,300")
        let click = await runner.run(line: "click 600,300 2")
        await runner.run(line: "scroll 10")
        #expect(!click.usedRealPointer)
        #expect(recorder.types == [.mouseMoved, .leftMouseDown, .leftMouseUp, .leftMouseDown, .leftMouseUp, .scrollWheel])
        #expect(recorder.warps.isEmpty)
    }

    @Test func aFailedLineSkipsTheRestAndLetsGoOfEverythingHeld() async {
        let (runner, recorder) = await runner()
        #expect(await runner.run(line: "hold shift").succeeded)
        #expect(await runner.run(line: "hold mouse").succeeded)
        recorder.clear()

        let failed = await runner.run(line: "text hello")
        #expect(failed.failure?.kind == .keysHeld)
        // Newest first: the button, then the key.
        #expect(recorder.types == [.leftMouseUp, .keyUp] || recorder.types == [.leftMouseUp, .flagsChanged])
        #expect(recorder.events.last?.keyCode == kVK_Shift)
        recorder.clear()

        let skipped = await runner.run(line: "click 10,10")
        #expect(!skipped.succeeded)
        #expect(recorder.events.isEmpty)

        let report = await runner.finishReply()
        #expect(report.failed)
        #expect(report.released == ["mouse left", "shift"])
        #expect(report.lines.map(\.text) == ["hold shift", "hold mouse", "text hello", "click 10,10"])
        #expect(report.lines[0].status == .ran(.events, unconfirmed: false))
        #expect(report.lines[3].status == .skipped)
        #expect(report.feedback == """
            Command results:
            ok: hold shift
            ok: hold mouse
            failed: text hello (keysHeld: Use release before text when any keys or modifiers are held.)
            skipped: click 10,10
            The rest of the reply was skipped. Released: mouse left, shift. Earlier commands may already have \
            taken effect. Use the new picture to decide what to do next. Do not repeat those actions blindly.
            """)
    }

    @Test func aLineThatCannotBeReadFailsTheReplyWithTheFormToUse() async {
        let (runner, recorder) = await runner()
        let outcome = await runner.run(line: "scroll down")
        #expect(outcome.failure == CommandFailure(.rejected, "Use scroll DY or scroll DY,DX with integer pixels."))
        #expect(!(await runner.run(line: "click 1,1")).succeeded)
        #expect(recorder.events.isEmpty)
    }

    @Test func aRefusalFromOutsideFailsTheReplyTheSameWay() async {
        let (runner, recorder) = await runner()
        await runner.run(line: "hold cmd")
        recorder.clear()
        let outcome = await runner.refuse(line: "click 5,5", reason: "Keychain Access is off limits.")
        #expect(outcome.failure?.kind == .refused)
        #expect(recorder.events.map(\.keyCode) == [kVK_Command])
        #expect(await runner.finishReply().released == ["cmd"])
    }

    @Test func theNextReplyStartsClean() async {
        let (runner, _) = await runner()
        await runner.run(line: "bogus")
        await runner.beginReply(CommandContext(mapping: mapping))
        #expect(await runner.run(line: "click 1,1").succeeded)
        #expect(await runner.finishReply().lines.count == 1)
    }

    @Test(arguments: [
        ("click 2000,10", CommandFailure.Kind.outsidePicture),
        ("move 10,1000", .outsidePicture),
        ("click #3", .noLiveMap),
        ("hotkey no_such_shortcut", .unknownHotkey),
        ("wait 99999999999", .waitTooLong),
    ])
    func namesTheFailure(line: String, kind: CommandFailure.Kind) async {
        let (runner, recorder) = await runner()
        #expect(await runner.run(line: line).failure?.kind == kind)
        #expect(recorder.events.isEmpty)
    }

    @Test func aCommandWithPixelsNeedsAPicture() async {
        let (runner, _) = await runner()
        await runner.beginReply(CommandContext())
        #expect(await runner.run(line: "click 1,1").failure?.kind == .noPicture)
    }

    @Test func holdingTwiceIsNamed() async {
        let (runner, _) = await runner()
        await runner.run(line: "hold shift")
        #expect(await runner.run(line: "hold shift").failure?.kind == .alreadyHeld)
    }

    @Test func aPressedKeyThatIsHeldIsNamed() async {
        let (runner, _) = await runner()
        await runner.run(line: "hold cmd")
        #expect(await runner.run(line: "press cmd+a").failure?.kind == .alreadyHeld)
    }

    @Test func aPressGoesDownAndUpInOrder() async {
        let (runner, recorder) = await runner()
        #expect(await runner.run(line: "press cmd+shift+enter").succeeded)
        #expect(recorder.events.map(\.keyCode) == [kVK_Command, kVK_Shift, kVK_Return, kVK_Return, kVK_Shift, kVK_Command])
    }

    @Test func scrollGoesToWhereFlyHighsPointerIs() async {
        let (runner, recorder) = await runner()
        await runner.run(line: "move 400,300")
        #expect(await runner.run(line: "scroll 200").succeeded)
        #expect(recorder.types == [.mouseMoved, .scrollWheel])
        #expect(recorder.events.map(\.location) == [CGPoint(x: 200.25, y: 150.25), CGPoint(x: 200.25, y: 150.25)])
    }

    /// Gemini Live 1 writes on 0 to 1000 across and down (FLY-47): a scroll's DY is read down
    /// the frame and its DX across it, so on a 16:9 screen the same number goes further across.
    @Test func aScrollOnANormalisedScaleIsReadDownAndAcrossTheFrame() async {
        let (runner, recorder) = await runner()
        await runner.beginReply(CommandContext(mapping: FrameMapping(
            pixelWidth: 1000, pixelHeight: 1000, displayFrame: CGRect(x: 0, y: 0, width: 1280, height: 720),
            capturedAt: .now
        )))
        #expect(await runner.run(line: "scroll 250,100").succeeded)
        #expect(recorder.scrolls.map { [$0.down, $0.right] } == [[180, 128]])
    }

    @Test func aSpeedTakesItsTimeAndFastMovesAtOnce() async {
        let (runner, recorder) = await runner(settings: takeover)
        await runner.run(line: "move 0,0")
        recorder.clear()
        #expect(await runner.run(line: "move 1000,0").succeeded)
        #expect(recorder.types == [.mouseMoved])
        recorder.clear()

        let began = Instant.now
        #expect(await runner.run(line: "move 0,0 5000").succeeded)
        #expect(Instant.now.milliseconds(since: began) >= 80)
        #expect(recorder.types.count > 5)
    }

    @Test func sleepCountsTheTimeAlreadySpent() async throws {
        let (runner, _) = await runner()
        await runner.run(line: "click 1,1")
        try await Task.sleep(for: .milliseconds(120))
        let began = Instant.now
        #expect(await runner.run(line: "sleep 100").succeeded)
        #expect(Instant.now.milliseconds(since: began) < 60)

        let again = Instant.now
        #expect(await runner.run(line: "sleep 80").succeeded)
        #expect(Instant.now.milliseconds(since: again) >= 70)
    }

    @Test func waitRunsUntilTheMomentNamed() async {
        let (runner, _) = await runner()
        let began = Instant.now
        let target = Double(began.nanoseconds) / 1e9 + 0.08
        #expect(await runner.run(.wait(until: target)).succeeded)
        #expect(Instant.now.milliseconds(since: began) >= 75)
        // A moment already past does not wait.
        #expect(await runner.run(.wait(until: 1)).succeeded)
    }

    @Test func confirmPausesTheClickAtThatPointOnly() async {
        let (runner, recorder) = await runner()
        #expect(await runner.run(line: "confirm 120 400,300").succeeded)
        #expect(await runner.run(line: "click 10,10").succeeded)

        let began = Instant.now
        #expect(await runner.run(line: "click 400,300").succeeded)
        #expect(Instant.now.milliseconds(since: began) >= 110)
        #expect(recorder.types.count == 4)

        // Used up: the same click again does not pause.
        let again = Instant.now
        await runner.run(line: "click 400,300")
        #expect(Instant.now.milliseconds(since: again) < 60)
    }

    @Test func confirmCancelAsALineDropsThePause() async {
        let (runner, _) = await runner()
        await runner.run(line: "confirm 5000 400,300")
        await runner.run(line: "confirm cancel")
        let began = Instant.now
        #expect(await runner.run(line: "click 400,300").succeeded)
        #expect(Instant.now.milliseconds(since: began) < 500)
    }

    @Test func theUserCanApproveAPausedClickAtOnceOrCancelIt() async throws {
        let (runner, recorder) = await runner()
        await runner.run(line: "confirm 5000 400,300")
        async let approved = runner.run(line: "click 400,300")
        var events = runner.confirmations.makeAsyncIterator()
        guard case .started(let point, _) = await events.next() else {
            Issue.record("no confirmation started")
            return
        }
        #expect(point == CGPoint(x: 200.25, y: 150.25))
        await runner.approveConfirmation()
        #expect(await approved.succeeded)
        #expect(await events.next() == .ended(clicked: true))
        #expect(recorder.types == [.leftMouseDown, .leftMouseUp])
        recorder.clear()

        await runner.run(line: "confirm 5000 400,300")
        async let cancelled = runner.run(line: "click 400,300")
        _ = await events.next()
        await runner.cancelConfirmation()
        #expect(await cancelled.failure?.kind == .confirmCancelled)
        #expect(recorder.events.isEmpty)
        #expect(await runner.finishReply().failed)
    }

    @Test func stopInterruptsAWaitAndLetsGo() async throws {
        let (runner, recorder) = await runner()
        await runner.run(line: "hold shift")
        recorder.clear()
        async let sleeping = runner.run(line: "sleep 5000")
        try await Task.sleep(for: .milliseconds(50))
        let released = await runner.stop()
        #expect(released == ["shift"])
        #expect(await sleeping.failure?.kind == .interrupted)
        #expect(recorder.events.map(\.keyCode) == [kVK_Shift])
        #expect(!(await runner.run(line: "click 1,1")).succeeded)
    }

    @Test func aCommandWaitsOutTheQuietPeriodAfterTheUsersInput() async {
        let activity = UserActivity()
        var settings = HandsSettings()
        settings.clickQuietMilliseconds = 120
        let (runner, recorder) = await runner(activity: activity, settings: settings)
        activity.note(UserInput(kind: .click, location: .zero, at: .now))
        let began = Instant.now
        #expect(await runner.run(line: "click 1,1").succeeded)
        #expect(Instant.now.milliseconds(since: began) >= 100)
        #expect(recorder.types == [.leftMouseDown, .leftMouseUp])
    }

    @Test func doneLetsGoOfWhatIsHeldAndSayNeedsNothing() async {
        let (runner, recorder) = await runner()
        await runner.run(line: "hold option")
        recorder.clear()
        let said = await runner.run(line: "say Saved it.")
        #expect(said.succeeded && said.route == .none)
        #expect(await runner.run(line: "done Saved").succeeded)
        #expect(recorder.events.map(\.keyCode) == [kVK_Option])
        #expect(await runner.finishReply().failed == false)
    }
}

/// Who has the keyboard, for a runner under test: the system's answers, set by hand.
private final class Desk: Sendable {
    struct State {
        var front: pid_t
        /// Whether an app that is asked forward comes.
        var comes = true
        /// The ask that brings the app forward: a later one when something takes the front
        /// back after the first.
        var comesOnAsk = 1
        /// The first read of who has the keyboard takes this long: an app that answers nothing
        /// for a while.
        var firstReadTakes: TimeInterval?
        /// The app answers nothing until then: it is busy.
        var silentUntil: Date?
        var focusElsewhere = false
        var askedForward: [pid_t] = []
        var windowOwner: pid_t?
        /// The app a posted mouse click brings forward.
        var clickBringsForward: pid_t?
        /// The app that was in front as each key event was posted.
        var keysWentTo: [pid_t] = []
    }

    let state: Mutex<State>
    let recorder = Recorder()

    init(front: pid_t) {
        state = Mutex(State(front: front))
    }

    var keyboard: KeyboardOwner {
        KeyboardOwner(
            holds: { [self] app, _ in
                if let delay = state.withLock({ state in defer { state.firstReadTakes = nil }; return state.firstReadTakes }) {
                    Thread.sleep(forTimeInterval: delay)
                }
                return state.withLock {
                    if let until = $0.silentUntil, Date() < until { return .noAnswer }
                    return $0.front != app ? .notInFront : $0.focusElsewhere ? .focusElsewhere : .has
                }
            },
            bringForward: { [self] app in
                state.withLock {
                    // A busy app takes the ask only once it answers again, too late to count.
                    if let until = $0.silentUntil, Date() < until { return }
                    $0.askedForward.append(app)
                    if $0.comes, $0.askedForward.count >= $0.comesOnAsk { $0.front = app }
                }
            },
            appWithWindow: { [self] _ in state.withLock { $0.windowOwner } }
        )
    }

    /// A runner whose reply was shown the map of the app `shown`.
    func runner(shown: pid_t?) async -> CommandRunner {
        let runner = CommandRunner(
            sendingEventsTo: { [self] event in
                recorder.record(event)
                state.withLock {
                    if event.type == .keyDown { $0.keysWentTo.append($0.front) }
                    if event.type == .leftMouseUp, let app = $0.clickBringsForward { $0.front = app }
                }
            },
            warpingWith: { [recorder] in recorder.warp($0) }, locatingPointerWith: { [recorder] in recorder.pointer },
            keyboard: keyboard
        )
        let map = shown.map {
            MapSnapshot(
                app: MappedApp(processIdentifier: $0, bundleIdentifier: nil, name: nil), elements: [], version: 1,
                isPartial: false, part: .wholeApp, removals: [], since: Instant(nanoseconds: 0)
            )
        }
        await runner.beginReply(CommandContext(mapping: mapping, shownMap: map))
        return runner
    }

    var keyEvents: [Recorder.Event] {
        recorder.events.filter { $0.type == .keyDown || $0.type == .keyUp || $0.type == .flagsChanged }
    }
}

/// Keys go to whichever app has the keyboard when they are posted, so none is posted until
/// that is the app they are for (FLY-34).
@Suite struct KeysReachOnlyTheirAppTests {
    @Test(arguments: ["text hunter2", "press enter", "press cmd+v", "hold shift"])
    func keysForAnAppBehindAnotherArePostedOnlyOnceItIsInFront(line: String) async {
        let desk = Desk(front: 3)
        let runner = await desk.runner(shown: 7)
        let outcome = await runner.run(line: line)
        #expect(outcome.succeeded)
        #expect(desk.state.withLock { $0.askedForward } == [7])
        #expect(!desk.keyEvents.isEmpty)
        #expect(desk.state.withLock { $0.keysWentTo }.allSatisfy { $0 == 7 })
    }

    @Test(arguments: ["text hunter2", "press enter", "press cmd+v", "hold shift"])
    func whenTheAppDoesNotComeForwardTheLineFailsAndNothingIsPosted(line: String) async {
        let desk = Desk(front: 3)
        desk.state.withLock { $0.comes = false }
        let runner = await desk.runner(shown: 7)
        let outcome = await runner.run(line: line)
        #expect(outcome.failure?.kind == .appNotInFront)
        #expect(outcome.failure?.message.contains("hunter2") == false)
        #expect(desk.recorder.events.isEmpty)
        #expect(await runner.finishReply().failed)
    }

    @Test func aPasswordIsNotTypedWhenItsFieldLostTheKeyboard() async {
        let desk = Desk(front: 7)
        desk.state.withLock { $0.focusElsewhere = true }
        let runner = await desk.runner(shown: 7)
        let outcome = await runner.run(line: "text hunter2")
        #expect(outcome.failure?.kind == .keyboardElsewhere)
        #expect(desk.recorder.events.isEmpty)
    }

    @Test func anAppInFrontIsNotAskedForward() async {
        let desk = Desk(front: 7)
        let runner = await desk.runner(shown: 7)
        #expect(await runner.run(line: "text a").succeeded)
        #expect(desk.state.withLock { $0.askedForward }.isEmpty)
    }

    @Test func anAppThatDoesNotComeAtOnceIsAskedAgain() async {
        let desk = Desk(front: 3)
        desk.state.withLock { $0.comesOnAsk = 2 }
        let runner = await desk.runner(shown: 7)
        #expect(await runner.run(line: "text a").succeeded)
        #expect(desk.state.withLock { $0.askedForward } == [7, 7])
        #expect(desk.state.withLock { $0.keysWentTo } == [7])
    }

    /// The app's time to come counts from when it was asked: a read that took longer than that
    /// whole time, as of an app busy for seconds after taking the keyboard focus, does not fail
    /// the line before the app was given any (FLY-83).
    @Test func anAppIsGivenItsWholeTimeAfterASlowRead() async {
        let desk = Desk(front: 3)
        desk.state.withLock { $0.firstReadTakes = CommandRunner.longestFrontWaitMilliseconds / 1000 + 0.1 }
        let runner = await desk.runner(shown: 7)
        #expect(await runner.run(line: "text a").succeeded)
        #expect(desk.state.withLock { $0.keysWentTo } == [7])
    }

    /// An app that answers nothing for longer than the time to come forward is waited for, and
    /// asked forward once it answers, as the fixture did for five seconds after its field was
    /// given the focus (FLY-83).
    @Test func aBusyAppIsWaitedForThenBroughtForward() async {
        let desk = Desk(front: 3)
        desk.state.withLock {
            $0.silentUntil = Date(timeIntervalSinceNow: CommandRunner.longestFrontWaitMilliseconds / 1000 + 0.5)
        }
        let runner = await desk.runner(shown: 7)
        #expect(await runner.run(line: "text a").succeeded)
        #expect(desk.state.withLock { $0.askedForward } == [7])
        #expect(desk.state.withLock { $0.keysWentTo } == [7])
    }

    @Test func keysAfterARealClickWaitForTheAppItLandsIn() async {
        let desk = Desk(front: 3)
        desk.state.withLock {
            $0.windowOwner = 9
            $0.clickBringsForward = 9
        }
        let runner = await desk.runner(shown: 3)
        #expect(await runner.run(line: "click 400,300").succeeded)
        #expect(await runner.run(line: "text a").succeeded)
        #expect(desk.state.withLock { $0.keysWentTo } == [9])
        #expect(desk.state.withLock { $0.askedForward }.isEmpty)
    }

    @Test func keysAfterARealClickAreNotPostedWhenItsAppDidNotComeForward() async {
        let desk = Desk(front: 3)
        desk.state.withLock { $0.windowOwner = 9 }
        let runner = await desk.runner(shown: 3)
        #expect(await runner.run(line: "click 400,300").succeeded)
        let outcome = await runner.run(line: "text a")
        #expect(outcome.failure?.kind == .appNotInFront)
        #expect(desk.keyEvents.isEmpty)
        // A click that was only expected to bring the app forward does not force it.
        #expect(desk.state.withLock { $0.askedForward }.isEmpty)
    }

    @Test func afterAShortcutThatCanMoveTheKeyboardNoAppIsForcedForward() async {
        let desk = Desk(front: 7)
        let runner = await desk.runner(shown: 7)
        #expect(await runner.run(line: "press cmd+tab").succeeded)
        desk.state.withLock { $0.front = 3 }
        #expect(await runner.run(line: "text a").succeeded)
        #expect(desk.state.withLock { $0.askedForward }.isEmpty)
    }

    @Test func withNoAppKnownKeysGoOutAsTheyAre() async {
        let desk = Desk(front: 3)
        let runner = await desk.runner(shown: nil)
        #expect(await runner.run(line: "text a").succeeded)
        #expect(desk.state.withLock { $0.askedForward }.isEmpty)
    }
}

@Suite struct QuietPeriodTests {
    private let settings: HandsSettings = {
        var settings = HandsSettings()
        settings.pointerQuietMilliseconds = 100
        settings.keyboardQuietMilliseconds = 300
        settings.clickQuietMilliseconds = 200
        return settings
    }()

    private let click = Command.click(at: .pixel(PixelPoint(x: 1, y: 1)), button: .left, count: 1)
    private let text = Command.text("a")
    private let move = Command.move(to: .pixel(PixelPoint(x: 1, y: 1)), speed: nil)

    private func remaining(after kind: UserInput.Kind, before command: Command, elapsed: UInt64) -> Double {
        let activity = UserActivity()
        activity.note(UserInput(kind: kind, location: .zero, at: Instant(nanoseconds: 1_000_000_000)))
        return activity.quietRemaining(
            before: command, settings: settings, now: Instant(nanoseconds: 1_000_000_000 + elapsed * 1_000_000)
        )
    }

    @Test func afterThePointerMovesOnlyClicksWait() {
        #expect(remaining(after: .pointerMoved, before: click, elapsed: 40) == 60)
        #expect(remaining(after: .pointerMoved, before: text, elapsed: 40) == 0)
        #expect(remaining(after: .pointerMoved, before: move, elapsed: 40) == 0)
        #expect(remaining(after: .pointerMoved, before: click, elapsed: 100) == 0)
    }

    @Test func afterAKeyKeyboardCommandsAndClicksWait() {
        #expect(remaining(after: .key, before: text, elapsed: 100) == 200)
        #expect(remaining(after: .escape, before: click, elapsed: 100) == 200)
        #expect(remaining(after: .key, before: move, elapsed: 100) == 0)
    }

    @Test func afterAClickOrScrollEverythingThatActsWaits() {
        #expect(remaining(after: .click, before: move, elapsed: 50) == 150)
        #expect(remaining(after: .scroll, before: text, elapsed: 50) == 150)
        #expect(remaining(after: .click, before: .sleep(milliseconds: nil), elapsed: 50) == 0)
        #expect(remaining(after: .click, before: .release, elapsed: 50) == 0)
    }

    @Test func withNoInputNothingWaits() {
        #expect(UserActivity().quietRemaining(before: click, settings: settings) == 0)
    }
}

@Suite struct HandsSettingsTests {
    @Test func startsWithItsDefaultsAndKeepsWhatIsSaved() throws {
        let suite = "flyhigh.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        #expect(HandsSettings(defaults: defaults) == HandsSettings())
        #expect(!HandsSettings().takesOverPointer)

        var settings = HandsSettings()
        settings.cursorSpeed = .deliberate
        settings.pointerQuietMilliseconds = 10
        settings.keyboardQuietMilliseconds = 20
        settings.clickQuietMilliseconds = 30
        settings.takesOverPointer = true
        settings.save(to: defaults)
        #expect(HandsSettings(defaults: defaults) == settings)
        #expect(defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix("flyhigh.hands.") }.count == 5)

        defaults.set("warp", forKey: "flyhigh.hands.cursorSpeed")
        defaults.set(-5.0, forKey: "flyhigh.hands.clickQuietMilliseconds")
        let read = HandsSettings(defaults: defaults)
        #expect(read.cursorSpeed == HandsSettings().cursorSpeed)
        #expect(read.clickQuietMilliseconds == HandsSettings().clickQuietMilliseconds)
    }

    @Test func onlyFastMovesAtOnce() {
        #expect(CursorSpeed.fast.pointsPerSecond == nil)
        #expect(CursorSpeed.balanced.pointsPerSecond! > CursorSpeed.deliberate.pointsPerSecond!)
    }
}

@Suite struct SymbolicHotkeysTests {
    @Test func usesTheSystemsDefaultWhenTheUserChangedNothing() {
        #expect(SymbolicHotkeys.lookup("spotlight", in: [:])
            == .shortcut(.init(keyCode: UInt16(kVK_Space), modifiers: [.command])))
        #expect(SymbolicHotkeys.lookup("mission_control", in: [:])
            == .shortcut(.init(keyCode: UInt16(kVK_UpArrow), modifiers: [.control])))
        #expect(SymbolicHotkeys.lookup("zoom_in", in: [:]) == .disabled)
        #expect(SymbolicHotkeys.lookup("warp_drive", in: [:]) == .unknown)
    }

    @Test func readsTheUsersOwnKey() {
        let settings: [String: Any] = [
            // Spotlight moved to control+option+shift+K (key code 40).
            "64": ["enabled": true, "value": ["parameters": [107, 40, 917_504], "type": "standard"]],
            "32": ["enabled": false, "value": ["parameters": [65535, 126, 262_144], "type": "standard"]],
        ]
        #expect(SymbolicHotkeys.lookup("spotlight", in: settings)
            == .shortcut(.init(keyCode: 40, modifiers: [.control, .option, .shift])))
        #expect(SymbolicHotkeys.lookup("mission_control", in: settings) == .disabled)
    }
}
