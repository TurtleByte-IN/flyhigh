import Clocks
import Foundation
import Safety
import Synchronization
import Testing

@Suite struct SafetySettingsTests {
    @Test func theDefaultsAreAThreeSecondPauseEveryPauseOnAndNoListsOfTheUsers() {
        let settings = SafetySettings()
        #expect(settings.pauseMilliseconds == 3000)
        #expect(settings.allowedApps.isEmpty && settings.blockedApps.isEmpty && settings.allowedParts.isEmpty)
        #expect(SafetySettings.Pause.allCases.allSatisfy(settings.isOn))
    }

    @Test func thePauseLengthStaysBetweenOneSecondAndOneMinute() {
        var settings = SafetySettings()
        settings.pauseMilliseconds = 0
        #expect(settings.pauseMilliseconds == 1000)
        settings.pauseMilliseconds = -5
        #expect(settings.pauseMilliseconds == 1000)
        settings.pauseMilliseconds = 10_000_000
        #expect(settings.pauseMilliseconds == 60_000)
        settings.pauseMilliseconds = 4500
        #expect(settings.pauseMilliseconds == 4500)
    }

    @Test func onlySendingAndClosingCanBeTurnedOff() {
        var settings = SafetySettings()
        let turnedOff = SafetySettings.Pause.allCases.filter { settings.turn($0, on: false) }
        #expect(turnedOff == [.sending, .closingUnsaved])
        #expect(settings.pausesTurnedOff == [.sending, .closingUnsaved])
        let turnedOn = settings.turn(.sending, on: true)
        #expect(turnedOn)
        #expect(settings.isOn(.sending))
    }

    @Test func settingsSurviveSavingAndLoading() throws {
        let suite = "flyhigh.safety.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        #expect(SafetySettings.load(from: defaults) == SafetySettings())
        var settings = SafetySettings()
        settings.pauseMilliseconds = 7000
        settings.allow(app: "com.apple.Terminal")
        settings.block(app: "com.example.Bank")
        settings.turn(.sending, on: false)
        try settings.save(to: defaults)

        #expect(SafetySettings.storageKey == "flyhigh.safety.settings")
        #expect(defaults.data(forKey: "flyhigh.safety.settings") != nil)
        let loaded = SafetySettings.load(from: defaults)
        #expect(loaded == settings)
        #expect(loaded.allowedApps == ["com.apple.terminal"])
        #expect(loaded.blockedApps == ["com.example.bank"])
    }

    @Test func aStoredValueCannotDoWhatTheSettingsCannot() throws {
        let stored = """
            {"pauseMilliseconds": 0, "pausesTurnedOff": ["deleting", "paying", "passwordField", "sending"],
             "allowedApps": ["COM.APPLE.TERMINAL", "com.example.Bank"], "blockedApps": ["com.example.bank"]}
            """
        let settings = try JSONDecoder().decode(SafetySettings.self, from: Data(stored.utf8))
        #expect(settings.pauseMilliseconds == 1000)
        #expect(settings.pausesTurnedOff == [.sending])
        #expect(settings.allowedApps == ["com.apple.terminal"])
        #expect(settings.blockedApps == ["com.example.bank"])
    }

    @Test func aStoredValueWithFieldsMissingTakesTheDefaults() throws {
        #expect(try JSONDecoder().decode(SafetySettings.self, from: Data("{}".utf8)) == SafetySettings())
    }
}

private func at(_ milliseconds: Double) -> Instant {
    Instant(nanoseconds: UInt64(milliseconds * 1_000_000))
}

@Suite struct StopTests {
    @Test(arguments: StopReason.allCases)
    func everyWayOfStoppingStopsAtOnceAndKeepsItsReason(reason: StopReason) {
        let control = StopControl()
        let stopSwitch: any StopSwitch = control
        #expect(stopSwitch.stopped == nil)
        if reason == .escapePressedTwice {
            control.escapePressed(at: at(100))
            control.escapePressed(at: at(400))
        } else {
            stopSwitch.stop(reason)
        }
        #expect(stopSwitch.stopped == reason)
    }

    @Test func theFirstReasonIsKept() {
        let control = StopControl()
        control.stop(.stopButton)
        control.stop(.stopShortcut)
        control.escapePressed(at: at(0))
        control.escapePressed(at: at(10))
        #expect(control.stopped == .stopButton)
    }

    @Test func escapeTwiceWithinASecondStops() {
        let control = StopControl()
        #expect(!control.escapePressed(at: at(5000)))
        #expect(control.stopped == nil)
        #expect(control.escapePressed(at: at(6000)))
        #expect(control.stopped == .escapePressedTwice)
    }

    @Test func escapeTwiceOnePointOneSecondsApartDoesNotStopAndTheSecondPressStartsANewPair() {
        let control = StopControl()
        #expect(!control.escapePressed(at: at(5000)))
        #expect(!control.escapePressed(at: at(6100)))
        #expect(control.stopped == nil)
        #expect(control.escapePressed(at: at(6900)))
        #expect(control.stopped == .escapePressedTwice)
    }

    @Test func oneEscapeDoesNotStop() {
        let control = StopControl()
        control.escapePressed(at: at(5000))
        #expect(control.stopped == nil)
    }

    @Test func whoeverMustReactIsToldOncePerStop() {
        let told = Mutex<[StopReason]>([])
        let control = StopControl { reason in told.withLock { $0.append(reason) } }
        control.stop(.stopShortcut)
        control.stop(.stopButton)
        #expect(told.withLock { $0 } == [.stopShortcut])
    }

    @Test func aNewTaskStartsClean() {
        let control = StopControl()
        control.escapePressed(at: at(0))
        control.stop(.stopButton)
        control.reset()
        #expect(control.stopped == nil)
        // An Escape from before the reset does not pair with one after it.
        #expect(!control.escapePressed(at: at(500)))
        #expect(control.stopped == nil)
    }
}

@Suite struct TakeoverTests {
    private let quiet = QuietPeriods(pointerMilliseconds: 400, keyboardMilliseconds: 600, clickMilliseconds: 800)

    private func nothingHeld(_ detector: TakeoverDetector, at time: Instant) -> Bool {
        InputUse.allCases.allSatisfy { !detector.userHolds($0, at: time) }
    }

    @Test func nothingIsHeldBeforeAnyInput() {
        #expect(nothingHeld(TakeoverDetector(quietPeriods: quiet), at: at(0)))
    }

    @Test func aDeliberateMoveTakesTheRealPointerOnly() {
        var detector = TakeoverDetector(quietPeriods: quiet)
        var taken: Set<InputUse> = []
        for step in 0..<5 {
            taken = detector.record(UserInput(.pointerMoved(dx: 6, dy: 2), at: at(1000 + Double(step) * 8)))
            if !taken.isEmpty { break }
        }
        #expect(taken == [.pointer])
        #expect(detector.userHolds(.pointer, at: at(1100)))
        // Background actions and keys are not interrupted by pointer movement.
        #expect(!detector.userHolds(.background, at: at(1100)))
        #expect(!detector.userHolds(.keyboard, at: at(1100)))
    }

    @Test func thePointerIsFreeAgainAfterItsQuietPeriod() {
        var detector = TakeoverDetector(quietPeriods: quiet)
        let taken = detector.record(UserInput(.pointerMoved(dx: 40, dy: 0), at: at(1000)))
        #expect(taken == [.pointer])
        #expect(detector.userHolds(.pointer, at: at(1399)))
        #expect(!detector.userHolds(.pointer, at: at(1400)))
        #expect(detector.resumes(.pointer) == at(1400))
    }

    @Test func aTremblingPointerDoesNotCount() {
        var detector = TakeoverDetector(quietPeriods: quiet)
        // Ten seconds of a 4-point tremor at 100 events a second, drawn as a small circle.
        for step in 0..<1000 {
            let angle = Double(step) * 0.9
            let next = Double(step + 1) * 0.9
            let move = UserInput.Kind.pointerMoved(dx: 4 * (cos(next) - cos(angle)), dy: 4 * (sin(next) - sin(angle)))
            let taken = detector.record(UserInput(move, at: at(Double(step) * 10)))
            #expect(taken.isEmpty)
        }
        #expect(nothingHeld(detector, at: at(10_000)))
    }

    @Test func anAssistivePointerThatJittersBackAndForthDoesNotCount() {
        var detector = TakeoverDetector(quietPeriods: quiet)
        for step in 0..<2000 {
            let move = UserInput.Kind.pointerMoved(dx: step.isMultiple(of: 2) ? 9 : -9, dy: step.isMultiple(of: 3) ? 3 : -1.5)
            let taken = detector.record(UserInput(move, at: at(Double(step) * 5)))
            #expect(taken.isEmpty)
        }
    }

    @Test func aSlowDeliberateMoveCounts() {
        var detector = TakeoverDetector(quietPeriods: quiet)
        var counted = false
        // 20 points a second, in half-point steps.
        for step in 0..<60 where !counted {
            counted = !detector.record(UserInput(.pointerMoved(dx: 0.5, dy: 0), at: at(Double(step) * 25))).isEmpty
        }
        #expect(counted)
    }

    @Test func smallNudgesWithRestsBetweenThemDoNotAddUp() {
        var detector = TakeoverDetector(quietPeriods: quiet)
        for step in 0..<50 {
            let taken = detector.record(UserInput(.pointerMoved(dx: 5, dy: 0), at: at(Double(step) * 1000)))
            #expect(taken.isEmpty)
        }
    }

    @Test func aMoveThatGoesOnKeepsThePointerTaken() {
        var detector = TakeoverDetector(quietPeriods: quiet)
        for step in 0..<100 {
            detector.record(UserInput(.pointerMoved(dx: 10, dy: 0), at: at(Double(step) * 10)))
        }
        #expect(detector.userHolds(.pointer, at: at(1380)))
        #expect(!detector.userHolds(.pointer, at: at(1400)))
    }

    @Test func aKeyTakesTheKeyboardAndThePointerButNotBackgroundActions() {
        var detector = TakeoverDetector(quietPeriods: quiet)
        let taken = detector.record(UserInput(.key, at: at(1000)))
        #expect(taken == [.pointer, .keyboard])
        #expect(detector.userHolds(.keyboard, at: at(1599)))
        #expect(detector.userHolds(.pointer, at: at(1599)))
        #expect(!detector.userHolds(.background, at: at(1001)))
        #expect(nothingHeld(detector, at: at(1600)))
    }

    @Test(arguments: [UserInput.Kind.click, .scroll])
    func aClickOrAScrollTakesEverything(kind: UserInput.Kind) {
        var detector = TakeoverDetector(quietPeriods: quiet)
        let taken = detector.record(UserInput(kind, at: at(1000)))
        #expect(taken == [.pointer, .keyboard, .background])
        #expect(InputUse.allCases.allSatisfy { detector.userHolds($0, at: at(1799)) })
        #expect(nothingHeld(detector, at: at(1800)))
    }

    @Test func aLaterShorterQuietPeriodDoesNotCutAnEarlierLongerOne() {
        var detector = TakeoverDetector(quietPeriods: quiet)
        detector.record(UserInput(.click, at: at(1000)))
        detector.record(UserInput(.pointerMoved(dx: 50, dy: 0), at: at(1100)))
        #expect(detector.userHolds(.pointer, at: at(1700)))
        #expect(detector.userHolds(.keyboard, at: at(1700)))
    }

    @Test func theQuietPeriodsAreInputs() {
        var detector = TakeoverDetector(quietPeriods: QuietPeriods(pointerMilliseconds: 0, keyboardMilliseconds: 50, clickMilliseconds: 2000))
        // With no quiet period the move still interrupts, and holds nothing afterwards.
        let taken = detector.record(UserInput(.pointerMoved(dx: 30, dy: 0), at: at(1000)))
        #expect(taken == [.pointer])
        #expect(!detector.userHolds(.pointer, at: at(1000)))
        detector.record(UserInput(.key, at: at(2000)))
        #expect(!detector.userHolds(.keyboard, at: at(2050)))
        detector.record(UserInput(.click, at: at(3000)))
        #expect(detector.userHolds(.background, at: at(4999)))
    }

    @Test func howFarCountsAsDeliberateIsAnInput() {
        var detector = TakeoverDetector(
            quietPeriods: quiet, sensitivity: TakeoverDetector.Sensitivity(deliberatePoints: 100, restMilliseconds: 300)
        )
        let first = detector.record(UserInput(.pointerMoved(dx: 60, dy: 0), at: at(0)))
        let second = detector.record(UserInput(.pointerMoved(dx: 60, dy: 0), at: at(10)))
        #expect(first.isEmpty)
        #expect(second == [.pointer])
    }
}
