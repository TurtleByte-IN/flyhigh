import Clocks
import Commands
import CoreGraphics
import Foundation
import Hands
@testable import Loop
import Model
import Safety
import Testing

private extension [TaskState] {
    var failure: TaskFailure? {
        if case .failed(let failure) = last { return failure }
        return nil
    }
}

private func app(_ pid: Int32, _ identifier: String, _ name: String) -> SeenApp {
    SeenApp(processIdentifier: pid, bundleIdentifier: identifier, name: name)
}

@Suite struct TaskLoopTurnTests {
    @Test func carriesOutATaskAndSendsBackWhatRan() async throws {
        let engine = ScriptedEngine(lines: [["click #1", "text hello"], ["say Saved it", "done All set"]])
        let harness = Harness(engine)
        harness.hands.state.withLock { $0.map = SeenMap(version: 1, app: ScriptedSurroundings.notes, elements: [.button(1, "OK")]) }

        let states = await harness.run("Press OK and type hello")

        #expect(states.last == .finished(summary: "Saved it"))
        #expect(harness.hands.ran == ["click #1", "text hello", "say Saved it", "done All set"])
        let turns = engine.turns.withLock { $0 }
        #expect(turns.count == 2)
        #expect(turns[0].instruction == "Press OK and type hello")
        #expect(turns[0].frame?.pixelWidth == 1280)
        #expect(turns[0].liveMap == ["#1 button \"OK\""])
        // The second turn brings only a frame and what ran.
        #expect(turns[1].instruction.isEmpty)
        #expect(turns[1].confirmed == [
            ConfirmedCommand(line: "click #1", result: "ok"), ConfirmedCommand(line: "text hello", result: "ok"),
        ])
        // Nothing stays held and the screen is no longer watched once the task is over.
        #expect(harness.hands.state.withLock { $0.stops } >= 1)
        #expect(harness.eyes.state.withLock { $0.closed } == 1)
    }

    @Test func aNoteStaysOnScreenAndTheAnswerGoesToTheBar() async {
        let note = "label 10,10 : Expenses"
        let harness = Harness(ScriptedEngine(lines: [[note, "say Gear was the largest expense.", "done"]]))
        let states = await harness.run("Which expense was largest?")
        #expect(states.last == .finished(summary: "Gear was the largest expense."))
        #expect(harness.showing.state.withLock { $0.drawn } == [note])
    }

    @Test func actsOnTheFirstLineWhileTheReplyIsStillBeingWritten() async throws {
        let rest = Latch()
        let engine = ScriptedEngine([[.line("click 10,10"), .hold(rest), .line("done")]])
        let harness = Harness(engine)
        await harness.loop.start("Click")

        try await harness.until("the first line to run") { harness.hands.ran == ["click 10,10"] }
        #expect(!harness.isOver)
        rest.open()
        #expect(await harness.finished().last == .finished(summary: ""))
    }

    @Test func aFailedLineEndsTheReplyAndTheModelIsToldWhy() async throws {
        let engine = ScriptedEngine(lines: [["click #9", "text never typed"], ["done"]])
        let harness = Harness(engine)
        harness.hands.state.withLock {
            $0.failures["click #9"] = CommandFailure(.elementGone, "#9 is no longer on screen.")
            $0.held = ["shift"]
        }

        _ = await harness.run()

        #expect(harness.hands.ran == ["done"])
        let second = try engine.turn(1)
        #expect(second.confirmed == [ConfirmedCommand(
            line: "click #9", result: "failed (elementGone): #9 is no longer on screen. Released: shift."
        )])
        #expect(second.heldKeys.isEmpty)
    }

    @Test func theOverlayOpensBeforeTheScreenIsWatched() async throws {
        let harness = Harness(ScriptedEngine(lines: [["done"]]))
        _ = await harness.run()
        #expect(harness.showing.state.withLock { $0.eyesOpenAtOpen } == 0)
        #expect(harness.eyes.state.withLock { $0.opened } == 1)
    }

    @Test func theScreenOpensAheadWhileThePersonTypes() async throws {
        let harness = Harness(ScriptedEngine(lines: [["done"]]))
        await harness.loop.prepare()
        #expect(harness.eyes.state.withLock { $0.opened } == 1)
        #expect(harness.showing.state.withLock { $0.opened } == 1)
    }

    /// macOS's screen recording question takes the keyboard, and a typed space opens System
    /// Settings: while it may be due, nothing is captured until the task is sent, and the task
    /// then holds while the question shows (FLY-57).
    @Test func whileMacOSMayAskTheScreenOpensOnlyWhenTheTaskIsSent() async throws {
        let engine = ScriptedEngine(lines: [["done"]])
        let harness = Harness(engine)
        harness.eyes.state.withLock { $0.questionDue = true }
        await harness.loop.prepare()
        #expect(harness.eyes.state.withLock { $0.opened } == 0)
        // The overlay and the engine are still readied ahead.
        #expect(harness.showing.state.withLock { $0.opened } == 1)

        // Opening capture brings the question, drawn by UserNotificationCenter, a process the
        // loop's real watch looks for.
        #expect(PermissionPrompts.hostNames.contains("usernotificationcenter"))
        harness.around.state.withLock { $0.prompts = .showing(["com.apple.UserNotificationCenter"]) }
        await harness.loop.start("Type hello there")
        try await harness.reached("waiting for the question") { if case .waitingForPrompt = $0 { true } else { false } }
        #expect(harness.eyes.state.withLock { $0.opened } == 1)
        try await Task.sleep(for: .milliseconds(200))
        #expect(engine.turns.withLock { $0.isEmpty })
        #expect(harness.hands.ran.isEmpty)

        harness.around.answerPrompt()
        #expect(await harness.finished().last == .finished(summary: ""))
        #expect(engine.turns.withLock { $0.first?.instruction } == "Type hello there")
    }

    @Test func sendsNoFrameWhileItsOwnWindowsCouldBeInIt() async throws {
        let clock = TestClock()
        let engine = ScriptedEngine(lines: [["done"]])
        let harness = Harness(engine, clock: clock)
        harness.eyes.state.withLock { $0.hidden = false }
        await harness.loop.start("Go")

        // It looks, and waits a moment before it looks again.
        await clock.sleeping(for: .milliseconds(50))
        clock.advance(by: .milliseconds(50))
        await clock.sleeping(for: .milliseconds(50))
        #expect(harness.eyes.state.withLock { $0.frames } == 2)
        #expect(engine.turns.withLock { $0.isEmpty })
        harness.eyes.state.withLock { $0.hidden = true }
        clock.advance(by: .milliseconds(50))
        #expect(await harness.finished().last == .finished(summary: ""))
        #expect(engine.turns.withLock { $0.count } == 1)
    }

    @Test func passwordFieldsAreMaskedBeforeAFrameLeaves() async throws {
        let harness = Harness(ScriptedEngine(lines: [["done"]]))
        let secret = SeenElement.field(4, "Password", secure: true)
        harness.hands.state.withLock { $0.map = SeenMap(version: 1, app: ScriptedSurroundings.notes, elements: [secret]) }

        _ = await harness.run()

        #expect(harness.eyes.state.withLock { $0.masks } == [[secret.frame]])
        #expect(harness.showing.state.withLock { $0.secured.first } == [secret.frame])
    }

    @Test func theMappingIsInTheScaleTheModelWritesIn() async throws {
        var settings = LoopSettings()
        settings.scale = .normalized(extent: 1000)
        let engine = ScriptedEngine(lines: [["done"]])
        let harness = Harness(engine, settings: settings)

        _ = await harness.run()

        let mapping = try #require(harness.hands.state.withLock { $0.mappings.first })
        #expect(mapping.pixelWidth == 1000 && mapping.pixelHeight == 1000)
        #expect(mapping.displayFrame == ScriptedEyes.screen)
        // The picture itself keeps its real size.
        #expect(try engine.turn(0).frame?.pixelWidth == 1280)
    }

    @Test func aLaterTurnWaitsForTheScreenToShowTheLastAction() async throws {
        let harness = Harness(ScriptedEngine(lines: [["click 5,5"], ["done"]]))
        _ = await harness.run()
        let afters = harness.eyes.state.withLock { $0.afters }
        #expect(afters.count == 2)
        #expect(afters[0] == nil)
        #expect(afters[1] != nil)
    }

    @Test func drawingsAndAnswersGoToTheOverlay() async throws {
        let engine = ScriptedEngine(lines: [["circle 10,10,5 red", "label nowhere : x", "text skipped"], ["done"]])
        let harness = Harness(engine)

        _ = await harness.run()

        #expect(harness.showing.state.withLock { $0.drawn } == ["circle 10,10,5 red"])
        // A drawing that cannot be drawn fails the reply like a failed action.
        #expect(harness.hands.refused.map(\.line) == ["label nowhere : x"])
        #expect(!harness.hands.ran.contains("text skipped"))
    }

    @Test func heldKeysAreToldToTheModelAndToTheRules() async throws {
        let engine = ScriptedEngine(lines: [["hold cmd"], ["press q"], ["done"]])
        let harness = Harness(engine)

        await harness.loop.start("Quit")
        // cmd held, then q: the rules see cmd+q, which may close unsaved work, and pause.
        try await harness.reached("a pause") { if case .pausing = $0 { true } else { false } }
        #expect(try engine.turn(1).heldKeys == ["cmd"])
        await harness.loop.confirmNow()
        #expect(await harness.finished().last == .finished(summary: ""))
        #expect(harness.hands.ran == ["hold cmd", "press q", "done"])
    }

    @Test func frameLimitsKeepAPictureTheSizeTheModelTakes() {
        // A 16:9 display at 1568 across is 1568 by 882: 56 by 32 cells of 28 pixels, above
        // Anthropic's 1,568.
        #expect(!FrameLimits.fits(.haiku, width: 1568, height: 882))
        let edge = FrameLimits.longEdge(for: .haiku, nativeWidth: 5120, nativeHeight: 2880, wanted: 1568)
        #expect(edge < 1568 && edge >= 1400)
        #expect(FrameLimits.fits(.haiku, width: edge, height: edge * 2880 / 5120 + 1))
        #expect(FrameLimits.longEdge(for: .terra, nativeWidth: 5120, nativeHeight: 2880, wanted: 1568) == 1568)
        #expect(FrameLimits.longEdge(for: .terra, nativeWidth: 5120, nativeHeight: 2880, wanted: 4000) <= 2048)
        #expect(FrameLimits.longEdge(for: .hydrogen, nativeWidth: 5120, nativeHeight: 2880, wanted: 3000) == 3000)
        // Never larger than the display itself.
        #expect(FrameLimits.longEdge(for: nil, nativeWidth: 1280, nativeHeight: 720, wanted: 1568) == 1280)
    }

    @Test func openAIsRealtimeModelIsSentAPictureWhoseShortSideItKeeps() {
        // GPT-Realtime-2.1 shrinks a picture until its short side is 512 pixels, and answers
        // in the shrunk picture's pixels (FLY-46); the turn-based OpenAI model keeps 1568.
        #expect(!FrameLimits.fits(.realtime, width: 1568, height: 882))
        #expect(!FrameLimits.fits(.realtime, width: 1280, height: 720))
        #expect(FrameLimits.fits(.realtime, width: 800, height: 500))
        let edge = FrameLimits.longEdge(for: .realtime, nativeWidth: 5120, nativeHeight: 2880, wanted: 1568)
        #expect(edge >= 900 && edge <= 910)
        #expect(Int((Double(edge) * 2880 / 5120).rounded()) + 1 <= 512)
        // A 16:10 MacBook display is held by its short side too.
        let laptop = FrameLimits.longEdge(for: .realtime, nativeWidth: 3024, nativeHeight: 1964, wanted: 1568)
        #expect(laptop >= 780 && Int((Double(laptop) * 1964 / 3024).rounded()) + 1 <= 512)
    }

    @Test func theLoopAsksForAFrameTheModelTakes() async throws {
        var settings = LoopSettings()
        settings.choice = .haiku
        let harness = Harness(ScriptedEngine(lines: [["done"]]), settings: settings)
        _ = await harness.run()
        let edge = try #require(harness.eyes.state.withLock { $0.longEdge })
        #expect(edge < 1568)
    }
}

/// With no app chosen to share, the picture is the app the task works in, and follows it.
@Suite struct SharingTheAppInFrontTests {
    @Test func eachTurnTellsTheEyesTheAppTheTaskWorksInBeforeTheFrame() async throws {
        let rest = Latch()
        let calculator = app(200, "com.apple.calculator", "Calculator")
        let harness = Harness(ScriptedEngine([[.line("click 10,10"), .hold(rest)], [.line("done")]]))
        harness.hands.state.withLock { $0.map = SeenMap(version: 1, app: ScriptedSurroundings.notes) }
        await harness.loop.start("Open Calculator")
        try await harness.until("the first line") { harness.hands.ran == ["click 10,10"] }

        // The task moved to another app: the next picture must show it, and only it.
        harness.hands.state.withLock { $0.map = SeenMap(version: 2, app: calculator) }
        rest.open()
        #expect(await harness.finished().last == .finished(summary: ""))

        let (followed, frames) = harness.eyes.state.withLock { ($0.followed, $0.frames) }
        #expect(followed == [ScriptedSurroundings.notes, calculator])
        #expect(frames == followed.count)
    }

    @Test func noAppChosenSharesOnlyTheAppInFront() {
        let scope = ScreenEyes.Sharing.Scope.appInFront
        #expect(scope.stream(following: ScriptedSurroundings.notes) == .process(100))
        #expect(scope.stream(following: nil) == nil)
        // FlyHigh itself is never what is shared.
        let own = SeenApp(processIdentifier: getpid(), bundleIdentifier: "in.turtlebyte.flyhigh", name: "FlyHigh")
        #expect(scope.stream(following: own) == nil)
    }

    @Test func aChosenAppOrTheWholeScreenDoesNotFollowTheTask() {
        let calculator = app(200, "com.apple.calculator", "Calculator")
        #expect(ScreenEyes.Sharing.Scope.application(bundleIdentifier: "com.example.notes").stream(following: calculator)
            == .application(bundleIdentifier: "com.example.notes"))
        #expect(ScreenEyes.Sharing.Scope.everything.stream(following: calculator) == .everything)
    }
}

@Suite struct TaskLoopSafetyTests {
    /// A harness whose live map is of the Notes app, in front.
    private func harness(
        _ replies: [[String]], elements: [SeenElement], safety: SafetySettings = SafetySettings(),
        clock: any LoopClock = UptimeClock()
    ) -> Harness {
        let harness = Harness(ScriptedEngine(lines: replies), safety: safety, clock: clock)
        harness.hands.state.withLock { $0.map = SeenMap(version: 1, app: ScriptedSurroundings.notes, elements: elements) }
        return harness
    }

    @Test func anOffLimitsAppIsRefusedAndTheModelIsTold() async throws {
        let harness = harness([["click 50,50", "text never"], ["done"]], elements: [])
        harness.around.state.withLock { $0.under = app(7, "com.apple.keychainaccess", "Keychain Access") }

        let states = await harness.run()

        #expect(harness.hands.refused.count == 1)
        #expect(harness.hands.refused[0].reason.contains("Keychain Access is off limits"))
        #expect(harness.hands.ran == ["done"])
        // The command bar says why.
        #expect(states.contains(.working(status: harness.hands.refused[0].reason)))
        let told = try harness.engine.turn(1).confirmed
        #expect(told.first?.result.hasPrefix("failed (refused): Keychain Access is off limits") == true)
    }

    @Test func anOpenIsJudgedByTheAppItLeadsTo() async throws {
        // The words say nothing of Terminal; the file is a shell script that Terminal runs.
        let script = "/Users/someone/Desktop/build.command"
        let harness = harness([["open \(script)"], ["open https://example.com"], ["done"]], elements: [])
        harness.around.state.withLock {
            $0.opening[script] = SeenApp(processIdentifier: 0, bundleIdentifier: "com.apple.Terminal", name: "Terminal")
            $0.opening["https://example.com"] = SeenApp(processIdentifier: 0, bundleIdentifier: "com.apple.Safari", name: "Safari")
        }

        _ = await harness.run()

        #expect(harness.hands.refused.map(\.line) == ["open \(script)"])
        // A link that opens in an ordinary app goes ahead.
        #expect(harness.hands.ran == ["open https://example.com", "done"])
    }

    @Test func refusalAfterRefusalEndsTheTask() async throws {
        let harness = harness(Array(repeating: ["click 50,50"], count: 5), elements: [])
        harness.around.state.withLock { $0.under = app(7, "com.apple.keychainaccess", "Keychain Access") }

        let states = await harness.run()

        #expect(states.failure?.kind == .refused)
        #expect(harness.engine.turns.withLock { $0.count } == 3)
        #expect(harness.hands.ran.isEmpty)
    }

    @Test func anOffLimitsPartIsRefusedAndTheRestOfTheAppIsNot() async throws {
        let settings = app(8, "com.apple.systempreferences", "System Settings")
        let rest = Latch()
        let harness = Harness(ScriptedEngine([[.line("click 50,50"), .hold(rest), .line("click 60,60")], [.line("done")]]))
        harness.hands.state.withLock { $0.map = SeenMap(version: 1, app: settings, elements: []) }
        harness.around.state.withLock {
            $0.front = settings
            $0.under = settings
            $0.parts[8] = "com.apple.settings.appearance"
        }
        await harness.loop.start("Change the look")
        try await harness.until("the first click") { harness.hands.ran == ["click 50,50"] }
        // The page changed under the task, within one reply: it is read again before every
        // action, never taken from the frame the model was sent.
        harness.around.state.withLock { $0.parts[8] = "com.apple.settings.privacyAndSecurity" }
        rest.open()

        _ = await harness.finished()
        #expect(harness.hands.refused.map(\.line) == ["click 60,60"])
        #expect(harness.hands.refused[0].reason.contains("Privacy & Security"))
    }

    @Test func dangerousTextIsRefusedEvenInAnAllowedTerminal() async throws {
        var safety = SafetySettings()
        safety.allow(app: "com.apple.Terminal")
        let terminal = app(9, "com.apple.Terminal", "Terminal")
        let harness = harness([["text sudo rm -rf /\\n"], ["text ls"], ["done"]], elements: [], safety: safety)
        harness.around.state.withLock { $0.front = terminal }

        _ = await harness.run()

        #expect(harness.hands.refused.map(\.line) == ["text sudo rm -rf /\\n"])
        #expect(harness.hands.ran == ["text ls", "done"])
    }

    /// One reply that should pause, and what the pause is for.
    private func expectPause(
        _ line: String, elements: [SeenElement], front: SeenApp = ScriptedSurroundings.notes, reason: String
    ) async throws {
        var safety = SafetySettings()
        safety.pauseMilliseconds = 60_000
        let harness = harness([[line], ["done"]], elements: elements, safety: safety)
        harness.around.state.withLock { $0.front = front }
        let before = Instant.now
        await harness.loop.start("Go")

        try await harness.reached("a pause for \(line)") { if case .pausing = $0 { true } else { false } }
        guard case .pausing(let shown, let until)? = harness.states.last else {
            Issue.record("not pausing: \(harness.states)")
            return
        }
        #expect(shown.contains(reason))
        // The deadline is the user's pause length from now, and nothing ran yet.
        #expect(until.milliseconds(since: before) >= 59_000)
        #expect(!harness.hands.ran.contains(line))
        #expect(harness.showing.state.withLock { $0.pointer.contains(.waiting) })

        await harness.loop.confirmNow()
        #expect(await harness.finished().last == .finished(summary: ""))
        #expect(harness.hands.ran.contains(line))
    }

    /// A reply that writes a draft and then sends it, in the app given.
    private func sending(
        _ send: String, elements: [SeenElement] = [.field(2, "Message"), .button(1, "Send")],
        front: SeenApp = ScriptedSurroundings.notes, safety: SafetySettings = SafetySettings(), then: [[String]] = [["done"]],
        clock: any LoopClock = UptimeClock()
    ) -> Harness {
        let harness = harness(
            [["click #2", "text Thanks for the layouts, Mira", send]] + then, elements: elements, safety: safety, clock: clock
        )
        harness.around.state.withLock {
            $0.front = front
            $0.under = front
        }
        return harness
    }

    private static let messages = app(30, "com.apple.MobileSMS", "Messages")
    private static let mail = app(31, "com.apple.mail", "Mail")

    /// Every way of sending that Safety knows: the send control by its name in English and in
    /// Japanese, Return in a messaging app, Command-Return, and Mail's Shift-Command-D.
    static let sends: [(line: String, elements: [SeenElement], front: SeenApp)] = [
        ("click #1", [.field(2, "Message"), .button(1, "Send")], ScriptedSurroundings.notes),
        ("click #1", [.field(2, "メッセージ"), .button(1, "送信")], ScriptedSurroundings.notes),
        ("press enter", [.field(2, "Message")], messages),
        ("press cmd+enter", [.field(2, "Message")], ScriptedSurroundings.notes),
        ("press cmd+shift+d", [.field(2, "Message")], mail),
    ]

    @Test(arguments: 0..<sends.count)
    func aSendWaitsForTheUsersYesWithNoDeadline(_ index: Int) async throws {
        let send = Self.sends[index]
        var safety = SafetySettings()
        // The shortest pause there is: a send that waited for it would have gone by now.
        safety.pauseMilliseconds = 1000
        let harness = sending(send.line, elements: send.elements, front: send.front, safety: safety)
        await harness.loop.start("Thank Mira")

        try await harness.reached("the question for \(send.line)") { $0 == .askingToSend }
        // The draft is written where it was asked for, and the feather waits.
        #expect(harness.hands.ran.contains("text Thanks for the layouts, Mira"))
        #expect(harness.showing.state.withLock { $0.pointer.contains(.waiting) })
        if send.line.hasPrefix("click") { #expect(harness.hands.ran.last == "move #1") }
        try await Task.sleep(for: .milliseconds(1300))
        #expect(!harness.hands.ran.contains(send.line))
        #expect(harness.states.last == .askingToSend)
        #expect(!harness.states.contains { if case .pausing = $0 { true } else { false } })

        await harness.loop.confirmNow()
        #expect(await harness.finished().last == .finished(summary: ""))
        #expect(harness.hands.ran.contains(send.line))
    }

    @Test func aLineBreakThatWouldSendInAMessagingAppIsRefusedAndNothingIsTyped() async throws {
        let harness = harness([["text Thanks, Mira\\n"], ["text Thanks, Mira"], ["done"]], elements: [.field(2, "Message")])
        harness.around.state.withLock { $0.front = Self.messages }

        _ = await harness.run("Thank Mira")

        #expect(harness.hands.refused.map(\.line) == ["text Thanks, Mira\\n"])
        #expect(harness.hands.refused[0].reason.contains("line break sends the message"))
        #expect(harness.hands.ran == ["text Thanks, Mira", "done"])
    }

    @Test func cancelWhileAskedStopsTheTaskAndLeavesTheDraftUnsent() async throws {
        let harness = sending("click #1")
        await harness.loop.start("Thank Mira")
        try await harness.reached("the question") { $0 == .askingToSend }

        await harness.loop.stop(.stopButton)

        #expect(await harness.finished().last == .stopped)
        #expect(harness.hands.ran == ["click #2", "text Thanks for the layouts, Mira", "move #1"])
    }

    @Test func noLeavesTheDraftUnsentAndTheModelIsToldAsForARefusal() async throws {
        let harness = sending("click #1", then: [["done Left the draft"]])
        await harness.loop.start("Thank Mira")
        try await harness.reached("the question") { $0 == .askingToSend }

        await harness.loop.declineNow()

        #expect(await harness.finished().last == .finished(summary: "Left the draft"))
        #expect(!harness.hands.ran.contains("click #1"))
        #expect(harness.hands.refused.map(\.line) == ["click #1"])
        let second = try harness.engine.turn(1)
        #expect(second.confirmed.contains { $0.line == "click #1" && $0.result.contains("said no") })
    }

    @Test func noToASafetyPauseSkipsTheStepAndTheTaskGoesOn() async throws {
        var safety = SafetySettings()
        safety.pauseMilliseconds = 60_000
        let harness = harness([["click #1"], ["done Kept it"]], elements: [.button(1, "Delete")], safety: safety)
        await harness.loop.start("Delete it")
        try await harness.reached("a pause") { if case .pausing = $0 { true } else { false } }

        await harness.loop.declineNow()

        #expect(await harness.finished().last == .finished(summary: "Kept it"))
        #expect(!harness.hands.ran.contains("click #1"))
        let second = try harness.engine.turn(1)
        #expect(second.confirmed.contains { $0.line == "click #1" && $0.result.hasPrefix("failed (declined)") })
    }

    @Test func noWithNothingWaitingChangesNothing() async throws {
        let latch = Latch()
        let harness = Harness(ScriptedEngine([[.hold(latch), .line("done")]]))
        await harness.loop.start("Do it")
        try await harness.until("the reply") { harness.engine.turns.withLock { !$0.isEmpty } }

        await harness.loop.declineNow()
        latch.open()

        #expect(await harness.finished().last == .finished(summary: ""))
        #expect(harness.hands.refused.isEmpty)
    }

    @Test func takingOverWhileAskedHoldsTheTaskAndTheSendWaitsForANewYes() async throws {
        let clock = TestClock()
        let harness = sending("click #1", then: [["click #1"], ["done"]], clock: clock)
        await harness.loop.start("Thank Mira")
        try await harness.reached("the question") { $0 == .askingToSend }

        // The person clicks into the draft to read it.
        await harness.loop.noteUser(UserEvent(.click, at: clock.now))

        try await harness.reached("taken over") { $0 == .takenOver }
        #expect(!harness.hands.ran.contains("click #1"))
        // The click's quiet period (500 ms) ends before the person hands back.
        clock.advance(by: .milliseconds(500))
        await harness.loop.resume()
        // The model tries again after the takeover, and is asked about again.
        try await harness.until("asked again") { harness.states.filter { $0 == .askingToSend }.count == 2 }
        #expect(!harness.hands.ran.contains("click #1"))
        let second = try harness.engine.turn(1)
        #expect(second.confirmed.contains { $0.result.contains("The user took over") })
        await harness.loop.confirmNow()
        #expect(await harness.finished().last == .finished(summary: ""))
        #expect(harness.hands.ran.filter { $0 == "click #1" }.count == 1)
    }

    @Test func withThePauseBeforeSendingTurnedOffItSendsWithoutAsking() async throws {
        var safety = SafetySettings()
        safety.turn(.sending, on: false)
        let harness = sending("click #1", safety: safety)

        #expect(await harness.run("Thank Mira").last == .finished(summary: ""))
        #expect(harness.hands.ran.contains("click #1"))
        #expect(!harness.states.contains(.askingToSend))
    }

    @Test func aPromptThatAppearsWhileAskedStillStopsTheSend() async throws {
        let harness = sending("click #1")
        await harness.loop.start("Thank Mira")
        try await harness.reached("the question") { $0 == .askingToSend }

        harness.around.state.withLock { $0.prompts = .showing(["com.apple.SecurityAgent"]) }
        await harness.loop.confirmNow()

        try await harness.reached("waiting") { if case .waitingForPrompt = $0 { true } else { false } }
        #expect(!harness.hands.ran.contains("click #1"))
        await harness.loop.stop()
        _ = await harness.finished()
    }

    @Test func pausesBeforeDeletingForGood() async throws {
        try await expectPause("click #1", elements: [.button(1, "Empty Trash")], reason: "deleting something for good")
    }

    @Test func pausesBeforePaying() async throws {
        try await expectPause("click #1", elements: [.button(1, "Pay")], reason: "payment")
    }

    @Test func pausesBeforeTypingIntoAPasswordField() async throws {
        try await expectPause(
            "text hunter2", elements: [.field(2, "Password", secure: true, focused: true)], reason: "password field"
        )
    }

    @Test func pausesBeforeClosingWhatMayBeUnsaved() async throws {
        try await expectPause("press cmd+w", elements: [], reason: "unsaved work")
    }

    @Test func aPauseRunsOutByItselfAndThenTheActionRuns() async throws {
        var safety = SafetySettings()
        safety.pauseMilliseconds = 1000
        let harness = harness([["click #1"], ["done"]], elements: [.button(1, "Delete")], safety: safety)
        let began = Instant.now

        let states = await harness.run()

        #expect(states.last == .finished(summary: ""))
        #expect(harness.hands.ran.contains("click #1"))
        #expect(Instant.now.milliseconds(since: began) >= 1000)
        // The feather went to the button before the wait.
        #expect(harness.hands.ran.first == "move #1")
    }

    @Test func aModelsConfirmLineLengthensThePauseAndNeverShortensIt() async throws {
        let harness = harness([["confirm 45000 #1", "click #1"], ["done"]], elements: [.button(1, "Delete")])
        let before = Instant.now
        await harness.loop.start("Delete it")

        try await harness.reached("a pause") { if case .pausing = $0 { true } else { false } }
        guard case .pausing(_, let until)? = harness.states.last else { return }
        #expect(until.milliseconds(since: before) >= 44_000)
        // The confirm line itself is the loop's to keep: the hands never pause twice.
        #expect(!harness.hands.ran.contains("confirm 45000 #1"))
        await harness.loop.stop()
        #expect(await harness.finished().last == .stopped)
        #expect(!harness.hands.ran.contains("click #1"))
    }

    @Test func cancellingDuringAPauseStopsTheTaskAndTheActionNeverRuns() async throws {
        var safety = SafetySettings()
        safety.pauseMilliseconds = 60_000
        let harness = harness([["click #1"]], elements: [.button(1, "Delete")], safety: safety)
        await harness.loop.start("Delete it")
        try await harness.reached("a pause") { if case .pausing = $0 { true } else { false } }

        await harness.loop.stop()

        #expect(await harness.finished().last == .stopped)
        #expect(!harness.hands.ran.contains("click #1"))
    }

    @Test func takingOverWhileThePointerMovesToAPausedClickStartsNoCountdown() async throws {
        var safety = SafetySettings()
        // Longer than the test waits: a countdown that ran on would fail it.
        safety.pauseMilliseconds = 60_000
        let harness = harness([["click #1"], ["done"]], elements: [.button(1, "Delete")], safety: safety)
        let moved = (entered: Latch(), release: Latch())
        harness.hands.state.withLock { $0.finishing["move #1"] = moved }
        await harness.loop.start("Delete it")
        // FlyHigh's pointer has reached the button, and the user presses Pause just then.
        await moved.entered.wait()
        await harness.loop.pause()
        moved.release.open()

        try await harness.reached("taken over") { $0 == .takenOver }
        #expect(!harness.states.contains { if case .pausing = $0 { true } else { false } })
        #expect(harness.hands.ran == ["move #1"])
        await harness.loop.resume()
        #expect(await harness.finished().last == .finished(summary: ""))
        #expect(!harness.hands.ran.contains("click #1"))
        let second = try harness.engine.turn(1)
        #expect(second.confirmed.contains { $0.line == "click #1" && $0.result.hasPrefix("failed (interrupted)") })
    }

    @Test func stopEndsAnActionInFlightAndLetsGoOfEverything() async throws {
        let harness = harness([["sleep 60000", "click 5,5"]], elements: [])
        let started = Latch()
        harness.hands.state.withLock {
            $0.holds["sleep 60000"] = Latch()
            $0.started["sleep 60000"] = started
        }
        await harness.loop.start("Wait")
        await started.wait()

        await harness.loop.stop(.stopButton)

        #expect(await harness.finished().last == .stopped)
        #expect(harness.hands.ran.isEmpty)
        #expect(harness.hands.state.withLock { $0.stops } >= 1)
    }

    @Test func stopWhileTheFrameIsTakenEndsTheTaskBeforeTheModelIsAsked() async throws {
        // A model that would never finish its reply: waiting on it would hang the task.
        let harness = Harness(ScriptedEngine([[.hold(Latch())]]))
        let frame = Latch()
        harness.eyes.state.withLock { $0.frameHold = frame }
        await harness.loop.start("Go")
        try await harness.until("the frame to be asked for") { harness.eyes.state.withLock { $0.frames } == 1 }

        await harness.loop.stop(.stopButton)
        frame.open()

        #expect(await harness.finished().last == .stopped)
        #expect(harness.engine.turns.withLock { $0.isEmpty })
    }

    @Test func escapeTwiceWithinASecondStopsAndOnceDoesNot() async throws {
        let rest = Latch()
        let harness = Harness(ScriptedEngine([[.line("move 5,5"), .hold(rest), .line("done")]]))
        await harness.loop.start("Go")
        try await harness.until("the first line") { harness.hands.ran == ["move 5,5"] }
        let now = Instant.now

        await harness.loop.noteUser(UserEvent(.escape, at: now))
        #expect(!harness.isOver)
        await harness.loop.noteUser(UserEvent(.escape, at: Instant(nanoseconds: now.nanoseconds + 400_000_000)))

        #expect(await harness.finished().last == .stopped)
    }

    @Test func theUserTypingTakesTheTaskBackAndResumeCarriesOn() async throws {
        let harness = harness([["text one two three"], ["done"]], elements: [])
        let started = Latch()
        harness.hands.state.withLock {
            $0.holds["text one two three"] = Latch()
            $0.started["text one two three"] = started
        }
        await harness.loop.start("Type")
        await started.wait()

        // The user presses a key while FlyHigh is typing.
        await harness.loop.noteUser(UserEvent(.key))

        try await harness.reached("taken over") { $0 == .takenOver }
        #expect(harness.hands.state.withLock { $0.stops } >= 1)
        #expect(harness.showing.state.withLock { $0.pointer.contains(.paused) })
        // Nothing more happens until the user says so.
        try await Task.sleep(for: .milliseconds(50))
        #expect(harness.engine.turns.withLock { $0.count } == 1)

        await harness.loop.resume()
        #expect(await harness.finished().last == .finished(summary: ""))
        let second = try harness.engine.turn(1)
        #expect(second.confirmed.contains { $0.result.contains("The user took over") })
    }

    @Test func theUsersPointerDoesNotInterruptWhatLeavesThePointerAlone() async throws {
        let rest = Latch(), started = Latch()
        let harness = Harness(ScriptedEngine([[.line("click #1"), .hold(rest), .line("done")]]))
        harness.hands.state.withLock {
            $0.holds["click #1"] = Latch()
            $0.started["click #1"] = started
        }
        await harness.loop.start("Click")
        await started.wait()

        // A deliberate move of the Mac's pointer: FlyHigh clicks with its own.
        await harness.loop.noteUser(UserEvent(.pointerMoved(dx: 40, dy: 0)))
        harness.hands.state.withLock { $0.holds["click #1"] }?.open()
        rest.open()
        #expect(await harness.finished().last == .finished(summary: ""))
        #expect(!harness.states.contains(.takenOver))
        #expect(harness.hands.ran == ["click #1", "done"])
    }

    @Test func takingOverWhileALineIsJudgedRunsNothing() async throws {
        let asked = Latch(), go = Latch()
        let harness = Harness(ScriptedEngine([[.signal(asked), .hold(go), .line("click #1")], [.line("done")]]))
        harness.hands.state.withLock {
            $0.map = SeenMap(version: 1, app: ScriptedSurroundings.notes, elements: [.button(1, "OK")])
        }
        let judged = (entered: Latch(), release: Latch())
        await harness.loop.start("Click OK")
        await asked.wait()
        // The loop reads the map to judge the click, and the user presses Pause meanwhile.
        harness.hands.state.withLock { $0.mapHold = judged }
        go.open()
        await judged.entered.wait()
        await harness.loop.pause()
        judged.release.open()

        try await harness.reached("taken over") { $0 == .takenOver }
        await harness.loop.resume()
        #expect(await harness.finished().last == .finished(summary: ""))
        #expect(harness.hands.ran == ["done"])
        let second = try harness.engine.turn(1)
        #expect(second.confirmed.contains { $0.line == "click #1" && $0.result.hasPrefix("failed (interrupted)") })
    }

    /// The user's click holds back what FlyHigh does next for the click's quiet period
    /// (`LoopSettings.quiet`, 500 ms), measured on the loop's clock: here the model's next line
    /// comes at the very moment of the click, however long the machine takes to pass it on.
    @Test func aClickOfTheUsersHoldsBackTheNextAction() async throws {
        let clock = TestClock()
        let first = Latch()
        let harness = Harness(ScriptedEngine([[.line("sleep 10"), .hold(first), .line("click 5,5")], [.line("done")]]), clock: clock)
        await harness.loop.start("Click")
        try await harness.until("the sleep") { harness.hands.ran == ["sleep 10"] }

        await harness.loop.noteUser(UserEvent(.click, at: clock.now))
        first.open()

        try await harness.reached("taken over") { $0 == .takenOver }
        #expect(!harness.hands.ran.contains("click 5,5"))
        await harness.loop.resume()
        #expect(await harness.finished().last == .finished(summary: ""))
        #expect(!harness.hands.ran.contains("click 5,5"))
    }

    /// Once the click's quiet period is over, the click holds nothing back: the user clicked
    /// between two actions and left FlyHigh to it.
    @Test func aClickWhoseQuietPeriodIsOverHoldsNothingBack() async throws {
        let clock = TestClock()
        let first = Latch()
        let harness = Harness(ScriptedEngine([[.line("sleep 10"), .hold(first), .line("click 5,5"), .line("done")]]), clock: clock)
        await harness.loop.start("Click")
        try await harness.until("the sleep") { harness.hands.ran == ["sleep 10"] }

        await harness.loop.noteUser(UserEvent(.click, at: clock.now))
        clock.advance(by: .milliseconds(500))
        first.open()

        #expect(await harness.finished().last == .finished(summary: ""))
        #expect(harness.hands.ran == ["sleep 10", "click 5,5", "done"])
        #expect(!harness.states.contains(.takenOver))
    }

    @Test func thePauseButtonHandsBackTheSameWay() async throws {
        let rest = Latch()
        let harness = Harness(ScriptedEngine([[.line("move 5,5"), .hold(rest)], [.line("done")]]))
        await harness.loop.start("Go")
        try await harness.until("the first line") { harness.hands.ran == ["move 5,5"] }

        await harness.loop.pause()
        try await harness.reached("paused") { $0 == .takenOver }
        await harness.loop.resume()

        #expect(await harness.finished().last == .finished(summary: ""))
    }

    @Test func aPermissionPromptHaltsTheTaskUntilTheUserAnswersIt() async throws {
        let rest = Latch()
        let engine = ScriptedEngine([[.line("click 5,5"), .hold(rest), .line("click 6,6"), .line("text never")], [.line("done")]])
        let harness = Harness(engine)
        await harness.loop.start("Go")
        try await harness.until("the first click") { harness.hands.ran == ["click 5,5"] }

        // macOS asks while the reply is still coming in.
        harness.around.state.withLock { $0.prompts = .showing(["com.apple.UserNotificationCenter"]) }
        rest.open()

        try await harness.reached("waiting for the prompt") { if case .waitingForPrompt = $0 { true } else { false } }
        guard case .waitingForPrompt(let reason, let words)? = harness.states.last else { return }
        #expect(reason.contains("FlyHigh never answers that for you"))
        #expect(words == "“Notes” would like to access the camera.")
        // Nothing was clicked under the prompt, the rest of the reply was dropped, and
        // everything held was let go.
        #expect(harness.hands.ran == ["click 5,5"])
        #expect(harness.hands.refused.map(\.line) == ["click 6,6"])

        // It never times out into carrying on.
        try await Task.sleep(for: .milliseconds(400))
        #expect(engine.turns.withLock { $0.count } == 1)
        #expect(!harness.isOver)

        let answered = Instant.now
        harness.around.answerPrompt()
        #expect(await harness.finished().last == .finished(summary: ""))
        // A new frame and a new map, and the model is told the user answered.
        let second = try engine.turn(1)
        #expect(second.frame != nil)
        #expect(second.confirmed.contains { $0.result.contains("the user answered it") })
        // That frame arrived after the prompt was gone: the newest one may still show it.
        let after = harness.eyes.state.withLock { $0.afters.last } ?? nil
        #expect(after.map { $0 >= answered } == true)
    }

    @Test func aPromptThatCannotBeRuledOutHaltsToo() async throws {
        let harness = Harness(ScriptedEngine(lines: [["click 5,5"]]))
        harness.around.state.withLock { $0.prompts = .unknown }
        await harness.loop.start("Go")

        try await harness.reached("waiting") { if case .waitingForPrompt = $0 { true } else { false } }
        #expect(harness.engine.turns.withLock { $0.isEmpty })
        await harness.loop.stop()
        #expect(await harness.finished().last == .stopped)
    }

    @Test func aPromptThatAppearsDuringAPauseStillStopsTheAction() async throws {
        var safety = SafetySettings()
        safety.pauseMilliseconds = 60_000
        let harness = harness([["click #1"]], elements: [.button(1, "Delete")], safety: safety)
        await harness.loop.start("Delete it")
        try await harness.reached("a pause") { if case .pausing = $0 { true } else { false } }

        harness.around.state.withLock { $0.prompts = .showing(["com.apple.SecurityAgent"]) }
        await harness.loop.confirmNow()

        try await harness.reached("waiting") { if case .waitingForPrompt = $0 { true } else { false } }
        #expect(!harness.hands.ran.contains("click #1"))
        await harness.loop.stop()
        _ = await harness.finished()
    }

    @Test func aNotificationThatMayAskIsLeftToTheUser() async throws {
        let center = app(11, PermissionPrompts.notificationCenter, "Notification Center")
        let second = Latch()
        let harness = Harness(ScriptedEngine(
            [[.line("click 1200,40")], [.hold(second), .line("click 1200,60")], [.line("done")]]
        ))
        harness.around.state.withLock {
            $0.under = center
            $0.notification = .mayAskPermission
        }
        await harness.loop.start("Dismiss it")
        try await harness.until("the refusal") { harness.hands.refused.count == 1 }
        #expect(harness.hands.refused[0].reason.contains("answer it yourself"))

        // An ordinary banner stays usable.
        harness.around.state.withLock { $0.notification = .ordinary }
        second.open()
        _ = await harness.finished()
        #expect(harness.hands.ran == ["click 1200,60", "done"])
    }
}

@Suite struct TaskLoopErrorTests {
    @Test func aMissingKeyEndsTheTaskBeforeAnythingIsSeen() async throws {
        let harness = Harness(ScriptedEngine(lines: []), engineError: .missingKey(provider: "openai"))
        let states = await harness.run()
        #expect(states.failure?.kind == .missingKey)
        #expect(harness.eyes.state.withLock { $0.opened } == 0)
    }

    @Test func aKeyThatGoesMissingMidTaskEndsItCleanly() async throws {
        let engine = ScriptedEngine([[.line("hold shift"), .fail(ModelError.missingKey(provider: "openai"))]])
        let harness = Harness(engine)
        let states = await harness.run()
        #expect(states.failure?.kind == .missingKey)
        // Everything held is let go.
        #expect(harness.hands.state.withLock { $0.stops } >= 1)
    }

    @Test func aUsedUpPlanSaysSo() async throws {
        let harness = Harness(ScriptedEngine([[.fail(ModelError.planUsageLimitReached)]]))
        let failure = try #require(await harness.run().failure)
        #expect(failure.kind == .plan)
        #expect(failure.message.contains("no usage left"))
    }

    @Test func noNetworkSaysSo() async throws {
        let harness = Harness(ScriptedEngine([[.fail(URLError(.notConnectedToInternet))]]))
        let failure = try #require(await harness.run().failure)
        #expect(failure.kind == .network)
        #expect(failure.message.contains("internet connection"))

        let broken = Harness(ScriptedEngine([[.line("move 1,1"), .fail(ModelError.interrupted)]]))
        #expect(await broken.run().failure?.kind == .network)
    }

    @Test func aRefusedKeyAndAReachedLimitAreToldApart() async throws {
        let refused = Harness(ScriptedEngine([[.fail(ModelError.rejected(status: 401, message: "bad key"))]]))
        #expect(await refused.run().failure?.message.contains("refused the saved key") == true)
        let limited = Harness(ScriptedEngine([[.fail(ModelError.rejected(status: 429, message: "Resets at 5."))]]))
        #expect(await limited.run().failure?.message.contains("Resets at 5.") == true)
    }

    @Test func aModelThatDoesNotAnswerInCommandsEndsTheTask() async throws {
        let prose = ["Sure! I will click the button for you.", "click 5,5"]
        let engine = ScriptedEngine(lines: Array(repeating: prose, count: 6))
        let harness = Harness(engine)

        let states = await harness.run()

        #expect(states.failure?.kind == .notCommands)
        #expect(engine.turns.withLock { $0.count } == 3)
        // The line after the prose never ran: a reply fails at its first bad line.
        #expect(harness.hands.ran.isEmpty)
        let told = try engine.turn(1).confirmed
        #expect(told.first?.result.hasPrefix("failed (rejected)") == true)
    }

    @Test func aModelThatSaysNothingEndsTheTaskToo() async throws {
        let harness = Harness(ScriptedEngine(Array(repeating: [], count: 6)))
        #expect(await harness.run().failure?.kind == .notCommands)
    }

    @Test func oneUnreadableReplyIsForgivenWhenTheNextIsCommands() async throws {
        let harness = Harness(ScriptedEngine(lines: [["Okay."], ["Okay."], ["click 5,5"], ["Okay."], ["done"]]))
        #expect(await harness.run().last == .finished(summary: ""))
    }

    @Test func theModelDecliningEndsTheTaskWithItsReason() async throws {
        let harness = Harness(ScriptedEngine([[.end(.blocked("I can't help with that."))]]))
        let failure = try #require(await harness.run().failure)
        #expect(failure.kind == .provider)
        #expect(failure.message.contains("I can't help with that."))
    }

    @Test func theFrontAppQuittingMidTaskEndsTheTask() async throws {
        let engine = ScriptedEngine(lines: [["hold shift", "click #1"], ["done"]])
        let harness = Harness(engine)
        harness.hands.state.withLock {
            $0.map = SeenMap(version: 1, app: ScriptedSurroundings.notes, elements: [.button(1, "OK")])
            $0.failures["click #1"] = CommandFailure(.appNotResponding, "The app did not answer.")
        }
        harness.around.state.withLock { $0.quit = [100] }

        let failure = try #require(await harness.run().failure)

        #expect(failure.kind == .appQuit)
        #expect(failure.message == "Notes quit while FlyHigh was working in it.")
        #expect(harness.hands.state.withLock { $0.stops } >= 1)
        #expect(engine.turns.withLock { $0.count } == 1)
    }

    @Test func aFailedLineInAnAppThatStillRunsIsNoReasonToEnd() async throws {
        let harness = Harness(ScriptedEngine(lines: [["click #1"], ["done"]]))
        harness.hands.state.withLock {
            $0.map = SeenMap(version: 1, app: ScriptedSurroundings.notes, elements: [.button(1, "OK")])
            $0.failures["click #1"] = CommandFailure(.appNotResponding, "The app did not answer.")
        }
        #expect(await harness.run().last == .finished(summary: ""))
    }

    @Test func aPermissionTakenAwayMidTaskEndsTheTask() async throws {
        let rest = Latch()
        let harness = Harness(ScriptedEngine([[.line("move 5,5"), .hold(rest)], [.line("done")]]))
        await harness.loop.start("Go")
        try await harness.until("the first line") { harness.hands.ran == ["move 5,5"] }

        harness.around.state.withLock { $0.missing = [.accessibility] }
        rest.open()

        let failure = try #require(await harness.finished().failure)
        #expect(failure.kind == .permissionLost)
        #expect(failure.message.contains("Accessibility"))
    }

    @Test func aScreenThatCanNoLongerBeSeenEndsTheTask() async throws {
        let harness = Harness(ScriptedEngine(lines: [["done"]]))
        harness.eyes.state.withLock { $0.frameError = .notPermitted }
        let failure = try #require(await harness.run().failure)
        #expect(failure.kind == .permissionLost)
        #expect(failure.message.contains("Screen Recording"))
    }

    @Test func anAppChosenToShareThatIsNotRunningSaysSo() async throws {
        let harness = Harness(ScriptedEngine(lines: [["done"]]))
        harness.eyes.state.withLock { $0.openError = .sharedAppNotRunning("com.example.gone") }
        #expect(await harness.run().failure?.kind == .screen)
    }

    @Test func anAppInFrontWithNothingToLookAtEndsTheTaskWithTheScreenFailure() async throws {
        let harness = Harness(ScriptedEngine(lines: [["done"]]))
        harness.eyes.state.withLock { $0.followError = .failed("Notes shows no window to look at.") }
        let failure = try #require(await harness.run().failure)
        #expect(failure.kind == .screen)
        #expect(harness.engine.turns.withLock { $0.isEmpty })
    }

    @Test func captureThatDoesNotAnswerEndsTheTaskAndTheNextTaskOpensItAfresh() async throws {
        let harness = Harness(ScriptedEngine(lines: [["done second"]]))
        harness.eyes.state.withLock { $0.followError = .notAnswering }
        let failure = try #require(await harness.run().failure)
        #expect(failure == TaskFailure(.screen, "FlyHigh could not see the screen."))
        #expect(harness.engine.turns.withLock { $0.isEmpty })
        #expect(harness.eyes.state.withLock { $0.closed } >= 1)
        #expect(harness.hands.state.withLock { $0.stops } >= 1)

        harness.eyes.state.withLock { $0.followError = nil }
        await harness.loop.start("Second")
        try await harness.reached("finished") { $0 == .finished(summary: "second") }
        #expect(harness.eyes.state.withLock { $0.opened } == 2)
    }

    /// A stall of macOS's screen capture is met with one fresh start inside the task: the
    /// person sees only the delay (FLY-88).
    @Test func captureThatStallsOnceAsTheTaskOpensItIsStartedAfreshAndTheTaskGoesOn() async throws {
        let harness = Harness(ScriptedEngine(lines: [["done"]]))
        harness.eyes.state.withLock { $0.openStalls = 1 }
        #expect(await harness.run().last == .finished(summary: ""))
        // Closed before the fresh start, so front-app sharing starts from nothing; and at the end.
        #expect(harness.eyes.state.withLock { ($0.opened, $0.closed) } == (2, 2))
        #expect(harness.engine.turns.withLock { $0.count } == 1)
    }

    @Test func captureThatStallsOnceAsTheScreenMovesToTheTasksAppIsStartedAfresh() async throws {
        let harness = Harness(ScriptedEngine(lines: [["done"]]))
        harness.eyes.state.withLock { $0.followStalls = 1 }
        #expect(await harness.run().last == .finished(summary: ""))
        // The screen was opened once; moving it was asked again after the stall.
        #expect(harness.eyes.state.withLock { ($0.opened, $0.followed.count) } == (1, 2))
        #expect(harness.engine.turns.withLock { $0.count } == 1)
    }

    @Test func captureThatStallsTwiceInARowEndsTheTask() async throws {
        let harness = Harness(ScriptedEngine(lines: [["done"]]))
        harness.eyes.state.withLock { $0.openStalls = 2 }
        let failure = try #require(await harness.run().failure)
        #expect(failure == TaskFailure(.screen, "FlyHigh could not see the screen."))
        #expect(harness.eyes.state.withLock { $0.opened } == 2)
        #expect(harness.engine.turns.withLock { $0.isEmpty })
    }

    @Test func captureThatStallsTwiceAsTheScreenMovesEndsTheTask() async throws {
        let harness = Harness(ScriptedEngine(lines: [["done"]]))
        harness.eyes.state.withLock { $0.followStalls = 2 }
        let failure = try #require(await harness.run().failure)
        #expect(failure == TaskFailure(.screen, "FlyHigh could not see the screen."))
        #expect(harness.eyes.state.withLock { $0.followed.count } == 2)
        #expect(harness.engine.turns.withLock { $0.isEmpty })
    }

    @Test func aNewTaskStartsCleanAfterAStoppedOne() async throws {
        let rest = Latch()
        let harness = Harness(ScriptedEngine([[.line("move 5,5"), .hold(rest)], [.line("done second")]]))
        await harness.loop.start("First")
        try await harness.until("the first line") { harness.hands.ran == ["move 5,5"] }
        await harness.loop.stop()
        try await harness.reached("stopped") { $0 == .stopped }

        await harness.loop.start("Second")
        try await harness.reached("finished") { $0 == .finished(summary: "second") }
        #expect(harness.engine.turns.withLock { $0.last?.instruction } == "Second")
    }
}
