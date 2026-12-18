import Testing
@testable import Loop
import Model

/// A failure the person can fix stays on the command bar; one they can only read goes (FLY-60).
@Test func onlyFailuresThePersonCanFixAskThemToAct() {
    #expect(TaskFailure(ModelError.missingKey(provider: "openai")).kind.needsPerson)
    #expect(TaskFailure(ModelError.planSignInNeeded).kind.needsPerson)
    #expect(TaskFailure(ModelError.rejected(status: 401, message: "")).kind.needsPerson)
    #expect(TaskFailure.Kind.permissionLost.needsPerson)
    #expect(TaskFailure.Kind.setting.needsPerson)

    #expect(!TaskFailure(ModelError.interrupted).kind.needsPerson)
    #expect(!TaskFailure.Kind.notCommands.needsPerson)
    #expect(!TaskFailure.Kind.appQuit.needsPerson)
    #expect(!TaskFailure.Kind.tooLong.needsPerson)

    // An unreachable model is a network failure, which goes; a refusal from the provider stays.
    let unreachable = TaskFailure(ModelError.unreachable("Could not connect to the server."))
    #expect(unreachable.kind == .network)
    #expect(!unreachable.kind.needsPerson)
    #expect(TaskFailure(ModelError.failed("overloaded")).kind.needsPerson)
}
