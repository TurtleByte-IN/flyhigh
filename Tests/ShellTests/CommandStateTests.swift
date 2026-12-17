import CoreGraphics
import Testing
@testable import ShellState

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
