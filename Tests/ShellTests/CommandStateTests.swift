import Testing
@testable import ShellState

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
