import Safety
import Synchronization
import Testing

@Suite struct SafetyInterfaceTests {
    private struct RefuseTerminal: SafetyRules {
        func verdict(for action: ProposedAction) -> Verdict {
            action.targetBundleIdentifier == "com.apple.Terminal" ? .refuse(reason: "Terminal is off limits") : .allow
        }
    }

    private final class Switch: StopSwitch {
        private let reason = Mutex<StopReason?>(nil)
        var stopped: StopReason? { reason.withLock { $0 } }
        func stop(_ reason: StopReason) { self.reason.withLock { $0 = $0 ?? reason } }
    }

    @Test func aRuleJudgesAnActionByWhereItLands() {
        let rules: any SafetyRules = RefuseTerminal()
        #expect(rules.verdict(for: ProposedAction(command: "click")) == .allow)
        #expect(
            rules.verdict(for: ProposedAction(command: "text rm -rf ~", targetBundleIdentifier: "com.apple.Terminal"))
                == .refuse(reason: "Terminal is off limits")
        )
    }

    @Test func aStopSwitchReportsWhyItStopped() {
        let stopSwitch: any StopSwitch = Switch()
        #expect(stopSwitch.stopped == nil)
        stopSwitch.stop(.userTookOver)
        #expect(stopSwitch.stopped == .userTookOver)
    }
}
