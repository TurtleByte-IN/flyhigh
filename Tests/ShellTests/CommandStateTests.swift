import CoreGraphics
import Testing
@testable import ShellState

@Test func barMovesQuicklyIntoViewAndAcceleratesOut() {
    for hiding in [false, true] {
        #expect(BarMotion.progress(0, hiding: hiding) == 0)
        #expect(BarMotion.progress(1, hiding: hiding) == 1)
    }
    #expect(abs(BarMotion.progress(0.5, hiding: false) - 0.946) < 0.002)
    #expect(abs(BarMotion.progress(0.5, hiding: true) - 0.315) < 0.002)
}

@Test func composerGrowsBeforeItWrapsAndScrollsAfterEightLines() {
    #expect(ComposerLayout(textWidth: 143, lineBreak: false).width == 240)
    #expect(ComposerLayout(textWidth: 144, lineBreak: false).width == 429)
    #expect(!ComposerLayout(textWidth: 343, lineBreak: false).multiline)
    let wrapped = ComposerLayout(textWidth: 344, lineBreak: false)
    #expect(wrapped.multiline)
    #expect(wrapped.editorHeight(lines: 3) == 60)
    #expect(wrapped.editorHeight(lines: 12) == 160)
    let explicit = ComposerLayout(textWidth: 20, lineBreak: true)
    #expect(explicit.width == 429 && explicit.multiline)
    #expect(explicit.editorHeight(lines: 1) == 40)
}

@Test func barGoesWhenNothingIsLeftInItButKeepsWhatWasTyped() {
    #expect(BarPresence.escape(draft: "open notes") == .clear)
    #expect(BarPresence.escape(draft: "") == .hide)
    #expect(BarPresence.hidesWhenLeft(.typing))
    let busy: [CommandState] = [
        .working("", compact: false), .paused(""), .confirm("Send?", .now), .listening(""),
        .finished("Done"), .error("No network"), .missingKey,
    ]
    for state in busy { #expect(!BarPresence.hidesWhenLeft(state)) }
}

@Test func settingsVisitOutlivesTheDragCardButNotTheSettingsWindow() {
    var visit = SettingsVisit()
    let samples = [(false, 0.5), (true, 1.0), (true, 20.0), (false, 21.0)]
    let results = samples.map { visit.finished(windowVisible: $0.0, elapsed: $0.1) }
    #expect(results == [false, false, false, true])
    var failedLaunch = SettingsVisit()
    let expired = failedLaunch.finished(windowVisible: false, elapsed: 5)
    #expect(expired)
}

@Test func onlyANewGrantCanCloseTheSettingsWindowSetupOpened() {
    let visit = SettingsVisit()
    #expect(visit.onGrant(requested: true, granted: false, launchedHere: true, windows: 1) == .wait)
    #expect(visit.onGrant(requested: false, granted: true, launchedHere: true, windows: 1) == .wait)
    #expect(visit.onGrant(requested: true, granted: true, launchedHere: false, windows: 1) == .returnToSetup)
    #expect(visit.onGrant(requested: true, granted: true, launchedHere: true, windows: 2) == .returnToSetup)
    #expect(visit.onGrant(requested: true, granted: true, launchedHere: true, windows: 1) == .closeAndReturn)
}

@Test func helperFollowsSettingsWithoutCoveringItsList() {
    let desktop = CGRect(x: -1440, y: 24, width: 1440, height: 850)
    let window = CGRect(x: -1200, y: 100, width: 750, height: 620)
    let right = HelperPlacement.frame(beside: window, in: desktop)
    #expect(right.minX == window.maxX + 16)
    #expect(right.maxY == window.maxY)
    let moved = window.offsetBy(dx: 380, dy: 300)
    let left = HelperPlacement.frame(beside: moved, in: desktop)
    #expect(left.maxX == moved.minX - 16)
    #expect(desktop.contains(left))
    #expect(desktop.contains(HelperPlacement.frame(beside: desktop, in: desktop)))
}

@Test func takeoverRestoresLatestStatus() {
    var state = CommandState.working("Reading", compact: false)
    state.shrink()
    state.updateStatus("Writing")
    #expect(state == .working("Writing", compact: true))
    state.pause()
    #expect(state == .paused("Writing"))
    state.resume()
    #expect(state == .working("Writing", compact: false))
}

@Test func confirmationCannotBeHiddenByLateProgressOrResumed() {
    let deadline = ContinuousClock.now.advanced(by: .milliseconds(2400))
    var state = CommandState.confirm("Send?", deadline)
    state.updateStatus("Stale")
    state.shrink()
    state.resume()
    #expect(state == .confirm("Send?", deadline))
    #expect(state.seconds(at: deadline.advanced(by: .milliseconds(-2400))) == 3)
    #expect(state.seconds(at: deadline) == 0)
    #expect(state.seconds(at: deadline.advanced(by: .seconds(1))) == 0)
}

@Test func voiceReceiptsDistinguishRepeatedTasksFromCorrectionsAndPromotion() {
    var queue = VoiceQueue()
    queue.update(current: "Open Mail", waiting: ["Read"], corrected: false)
    #expect(queue.receipt == .queued)
    queue.update(current: "Open Mail", waiting: ["Read", "Read"], corrected: false)
    #expect(queue.waiting == ["Read", "Read"])
    queue.update(current: "Open Notes", waiting: queue.waiting, corrected: true)
    #expect(queue.receipt == .updated)
    queue.update(current: nil, waiting: queue.waiting, corrected: false)
    #expect(queue.lastCommand == "Open Notes")
    #expect(queue.receipt == nil)
    queue.update(current: "Read", waiting: ["Read"], corrected: false)
    #expect(queue.receipt == nil)
    queue.update(current: nil, waiting: [], corrected: false)
    #expect(queue.isQuiet)
}

@Test func sendingCannotTurnIntoATimedConfirmation() {
    var state = CommandState.confirmSend(to: nil)
    state.updateStatus("Working")
    state.resume()
    state.shrink()
    #expect(state == .confirmSend(to: nil))
    #expect(!BarPresence.hidesWhenLeft(state))
}

@Test func restartOnlyAfterRecordingGrant() {
    #expect(SetupAccess(recordingAtLaunch: false, recording: true, accessibility: true).requiresRestart)
    #expect(!SetupAccess(recordingAtLaunch: false, recording: true, accessibility: true).ready)
    #expect(!SetupAccess(recordingAtLaunch: true, recording: false, accessibility: true).ready)
    #expect(!SetupAccess(recordingAtLaunch: true, recording: true, accessibility: false).ready)
    #expect(SetupAccess(recordingAtLaunch: true, recording: true, accessibility: true).ready)
}

@Test func welcomeReversesFromItsVisibleFrame() {
    let start = CGRect(x: 80, y: 150, width: 640, height: 470)
    let expand = ShellResize(from: start, to: ShellResize.steps, reduced: false)
    #expect(expand.duration == 0.72)
    let middle = expand.frame(at: 0.36)
    #expect(abs(middle.height - 587) < 0.01)
    #expect(middle.midX == start.midX && middle.midY == start.midY)
    let reverse = ShellResize(from: middle, to: start.size, reduced: false)
    #expect(reverse.frame(at: 0) == middle)
    #expect(reverse.frame(at: 0.36) == start)
    let reduced = ShellResize(from: start, to: ShellResize.steps, reduced: true)
    #expect(reduced.frame(at: 0) == expand.frame(at: 0.72))
}
