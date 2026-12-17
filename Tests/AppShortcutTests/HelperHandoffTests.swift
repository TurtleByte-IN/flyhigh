import Carbon.HIToolbox
import Testing

@testable import AppShortcut

/// A hot key that only one holder at a time can have, as the system's exclusive hot keys are.
/// `system` is shared between the "app" and the "helper" of a test.
@MainActor
final class FakeSystem {
    var holders: [ObjectIdentifier: Shortcut] = [:]
    /// A shortcut some other app holds: every request for it is refused.
    var heldElsewhere: Set<Shortcut> = []
    /// The most holders of one shortcut ever seen at once. More than one would be two listeners.
    var mostHoldersAtOnce = 0

    func free(_ shortcut: Shortcut, for asker: ObjectIdentifier) -> Bool {
        !heldElsewhere.contains(shortcut) && !holders.contains { $0.key != asker && $0.value == shortcut }
    }
}

@MainActor
final class FakeHotKey: HotKeyHolding {
    let system: FakeSystem
    private(set) var held: Shortcut?
    private var action: (@MainActor () -> Void)?

    init(system: FakeSystem) { self.system = system }

    func hold(_ shortcut: Shortcut, onPressed: @escaping @MainActor () -> Void) -> Bool {
        release()
        guard system.free(shortcut, for: ObjectIdentifier(self)) else { return false }
        system.holders[ObjectIdentifier(self)] = shortcut
        system.mostHoldersAtOnce = max(system.mostHoldersAtOnce, system.holders.values.count { $0 == shortcut })
        held = shortcut
        action = onPressed
        return true
    }

    func release() {
        system.holders[ObjectIdentifier(self)] = nil
        held = nil
        action = nil
    }

    func canHold(_ shortcut: Shortcut) -> Bool {
        shortcut == held || system.free(shortcut, for: ObjectIdentifier(self))
    }

    /// The user presses the keys: true when this holder heard it.
    @discardableResult
    func press() -> Bool {
        guard let action else { return false }
        action()
        return true
    }
}

@MainActor
final class FakeEnvironment: HelperEnvironment {
    var apps: Set<pid_t> = []
    var saved = Shortcut.default
    var opens = 0
    /// What opening FlyHigh gives: its process id, or nil when it cannot be opened.
    var nextApp: pid_t? = 500
    var pendingOpen: (@MainActor (pid_t?) -> Void)?
    var exitWatchers: [pid_t: @MainActor () -> Void] = [:]
    var published: [Bool] = []
    var delayed: [@MainActor () -> Void] = []

    func runningApp() -> pid_t? { apps.min() }
    func isApp(_ pid: pid_t) -> Bool { apps.contains(pid) }
    func savedShortcut() -> Shortcut { saved }
    func openApp(_ opened: @escaping @MainActor (pid_t?) -> Void) {
        opens += 1
        pendingOpen = opened
    }
    func watchExit(of pid: pid_t, _ exited: @escaping @MainActor () -> Void) { exitWatchers[pid] = exited }
    func publish(holding: Bool) { published.append(holding) }
    func after(_ seconds: Double, _ body: @escaping @MainActor () -> Void) { delayed.append(body) }

    /// FlyHigh finished starting (or failed to).
    func finishOpening() {
        if let nextApp { apps.insert(nextApp) }
        pendingOpen?(nextApp)
        pendingOpen = nil
    }

    /// FlyHigh quit or crashed: to the helper the two look the same.
    func end(_ pid: pid_t) {
        apps.remove(pid)
        exitWatchers.removeValue(forKey: pid)?()
    }

    func runDelayed() {
        let due = delayed
        delayed = []
        due.forEach { $0() }
    }
}

@MainActor
@Suite struct HelperHandoffTests {
    let system = FakeSystem()
    let environment = FakeEnvironment()
    let helperKey: FakeHotKey
    let appKey: FakeHotKey
    let handoff: HelperHandoff

    init() {
        helperKey = FakeHotKey(system: system)
        appKey = FakeHotKey(system: system)
        handoff = HelperHandoff(hotKey: helperKey, environment: environment)
    }

    /// The app starting: it claims, the helper hears the claim, the app takes the shortcut.
    private func startApp(_ pid: pid_t) -> Bool {
        environment.apps.insert(pid)
        let claim = ShortcutClaim(
            hold: { self.appKey.hold(self.environment.saved) {} },
            helperHolds: { self.environment.published.last == true },
            postClaim: { self.handoff.claimed(by: pid) },
            endHelper: { Issue.record("the helper answered, so it must not be ended") },
            pause: { _ in }
        )
        let taken = claim.take()
        if taken { handoff.claimed(by: pid) }
        return taken
    }

    @Test func listensWhenFlyHighIsNotRunning() {
        handoff.start()
        #expect(handoff.state == .listening)
        #expect(helperKey.held == .default)
        #expect(environment.published.last == true)
    }

    @Test func holdsNothingWhenFlyHighAlreadyRuns() {
        environment.apps = [42]
        handoff.start()
        #expect(handoff.state == .yielded(to: 42))
        #expect(helperKey.held == nil)
        #expect(environment.published.last == false)
    }

    @Test func aPressOpensFlyHighOnceAndTheAppTakesOver() {
        handoff.start()
        helperKey.press()
        #expect(handoff.state == .launching)
        // Impatient presses while FlyHigh starts are swallowed, not passed on and not acted on.
        #expect(helperKey.press())
        #expect(helperKey.press())
        #expect(environment.opens == 1)

        environment.finishOpening()
        #expect(handoff.state == .launching)
        #expect(startApp(500))
        #expect(handoff.state == .yielded(to: 500))
        #expect(helperKey.held == nil)
        #expect(appKey.held == .default)
        #expect(system.mostHoldersAtOnce == 1)
    }

    @Test func theAppStartedByHandTakesTheShortcutFromTheHelper() {
        handoff.start()
        #expect(startApp(7))
        #expect(appKey.held == .default)
        #expect(handoff.state == .yielded(to: 7))
        #expect(!helperKey.press())
        #expect(system.mostHoldersAtOnce == 1)
    }

    @Test func takesTheShortcutBackWhenFlyHighQuitsOrCrashes() {
        handoff.start()
        #expect(startApp(7))
        // The process is gone; the system dropped its hot key with it.
        appKey.release()
        environment.end(7)
        #expect(handoff.state == .listening)
        #expect(helperKey.held == .default)
        #expect(system.mostHoldersAtOnce == 1)
    }

    @Test func asksAgainWhenTheSystemIsSlowToFreeADeadAppsShortcut() {
        handoff.start()
        #expect(startApp(7))
        environment.end(7)
        #expect(handoff.state == .refused)
        #expect(environment.published.last == false)
        appKey.release()
        environment.runDelayed()
        #expect(handoff.state == .listening)
    }

    @Test func usesTheShortcutSavedWhileFlyHighRan() {
        handoff.start()
        #expect(startApp(7))
        let changed = Shortcut(keyCode: UInt32(kVK_ANSI_K), modifiers: UInt32(cmdKey | shiftKey))
        environment.saved = changed
        appKey.release()
        environment.end(7)
        #expect(helperKey.held == changed)
    }

    @Test func goesBackToListeningWhenFlyHighCannotBeOpened() {
        handoff.start()
        environment.nextApp = nil
        helperKey.press()
        environment.finishOpening()
        #expect(handoff.state == .listening)
        helperKey.press()
        #expect(environment.opens == 2)
    }

    @Test func goesBackToListeningWhenFlyHighDiesBeforeClaiming() {
        handoff.start()
        helperKey.press()
        environment.finishOpening()
        environment.end(500)
        #expect(handoff.state == .listening)
        #expect(helperKey.held == .default)
    }

    @Test func aPressWhileFlyHighStartsByHandIsSwallowed() {
        handoff.start()
        // FlyHigh is up but has not claimed yet.
        environment.apps = [9]
        #expect(helperKey.press())
        #expect(environment.opens == 0)
        #expect(handoff.state == .listening)
    }

    @Test func ignoresAClaimFromAProcessThatIsNotFlyHigh() {
        handoff.start()
        handoff.claimed(by: 1234)
        #expect(handoff.state == .listening)
    }

    @Test func staysWithASecondFlyHighWhenTheFirstQuits() {
        handoff.start()
        #expect(startApp(7))
        environment.apps.insert(8)
        handoff.claimed(by: 8)
        environment.end(8)
        #expect(handoff.state == .yielded(to: 7))
        appKey.release()
        environment.end(7)
        #expect(handoff.state == .listening)
    }

    @Test func waitsWhenAnotherAppHoldsTheShortcutAndTakesItOnceFreed() {
        system.heldElsewhere = [.default]
        handoff.start()
        #expect(handoff.state == .refused)
        #expect(environment.published.last == false)
        system.heldElsewhere = []
        handoff.retry()
        #expect(handoff.state == .listening)
    }
}

extension HelperHandoffTests {
    @Test func takesTheShortcutBackWhileTheSystemStillListsTheFlyHighThatQuit() {
        handoff.start()
        #expect(startApp(7))
        appKey.release()
        // The process is gone; the system's list of running apps has not caught up.
        environment.exitWatchers.removeValue(forKey: 7)?()
        #expect(handoff.state == .listening)
        #expect(helperKey.held == .default)
        #expect(environment.published.last == true)
    }
}
