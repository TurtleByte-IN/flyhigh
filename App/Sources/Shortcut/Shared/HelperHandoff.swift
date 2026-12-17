import Darwin

/// What the helper's handoff needs from the outside world. The helper gives the real thing;
/// tests give a script.
@MainActor
protocol HelperEnvironment: AnyObject {
    /// The process id of a running FlyHigh, if there is one.
    func runningApp() -> pid_t?
    /// Whether `pid` is a running FlyHigh.
    func isApp(_ pid: pid_t) -> Bool
    /// The shortcut as saved now.
    func savedShortcut() -> Shortcut
    /// Opens FlyHigh, telling it the shortcut was pressed. Answers with its process id, or nil
    /// when it could not be opened.
    func openApp(_ opened: @escaping @MainActor (pid_t?) -> Void)
    /// Calls `exited` once `pid` is gone, however it ended. At once if it is gone already.
    func watchExit(of pid: pid_t, _ exited: @escaping @MainActor () -> Void)
    /// Tells the app whether the helper holds the shortcut (`ShortcutHandoff.helperHolds`).
    func publish(holding: Bool)
    func after(_ seconds: Double, _ body: @escaping @MainActor () -> Void)
}

/// The helper's whole behaviour: hold the shortcut only while FlyHigh is not running, open
/// FlyHigh when it is pressed, and let go the moment FlyHigh claims it.
@MainActor
final class HelperHandoff {
    enum State: Equatable {
        /// Holding the shortcut; a press opens FlyHigh.
        case listening
        /// Holding the shortcut while FlyHigh starts. Further presses are swallowed, so they
        /// neither open FlyHigh twice nor reach the app in front as stray keys.
        case launching
        /// FlyHigh runs and holds the shortcut itself. The helper holds nothing.
        case yielded(to: pid_t)
        /// FlyHigh is not running, and the system refused the shortcut: another app holds it.
        case refused
    }

    private(set) var state: State = .refused
    private let hotKey: any HotKeyHolding
    private let environment: any HelperEnvironment
    private var watched: Set<pid_t> = []

    /// How often, and how far apart, to ask again after a refusal. The system frees a dead
    /// app's hot key a moment after the app is gone.
    static let retries = 5
    static let retryGap = 0.2

    init(hotKey: any HotKeyHolding, environment: any HelperEnvironment) {
        self.hotKey = hotKey
        self.environment = environment
    }

    func start() {
        settle(retriesLeft: Self.retries)
    }

    /// FlyHigh with process id `pid` says it is taking the shortcut.
    func claimed(by pid: pid_t) {
        guard environment.isApp(pid) else { return }
        yield(to: pid)
    }

    /// Something changed that may have freed the shortcut, such as another app quitting.
    func retry() {
        if state == .refused { settle(retriesLeft: 0) }
    }

    /// `justExited`: a FlyHigh whose exit set this off. The system can list it as running for
    /// a moment longer; yielding to it again would be undone by its exit at once, over and
    /// over until the system caught up.
    private func settle(retriesLeft: Int, justExited: pid_t? = nil) {
        if let pid = environment.runningApp(), pid != justExited {
            yield(to: pid)
            return
        }
        environment.publish(holding: true)
        if hotKey.hold(environment.savedShortcut(), onPressed: { [weak self] in self?.pressed() }) {
            state = .listening
            return
        }
        environment.publish(holding: false)
        state = .refused
        guard retriesLeft > 0 else { return }
        environment.after(Self.retryGap) { [weak self] in
            guard let self, self.state == .refused else { return }
            self.settle(retriesLeft: retriesLeft - 1)
        }
    }

    private func yield(to pid: pid_t) {
        hotKey.release()
        environment.publish(holding: false)
        state = .yielded(to: pid)
        watch(pid)
    }

    private func pressed() {
        // While FlyHigh starts, or runs without having claimed yet, the press is swallowed.
        guard state == .listening, environment.runningApp() == nil else { return }
        state = .launching
        environment.openApp { [weak self] pid in
            guard let self, self.state == .launching else { return }
            if let pid {
                // Still holding: FlyHigh claims the shortcut as it starts. Should it die
                // before it does, its exit puts the helper back to listening.
                self.watch(pid)
            } else {
                self.state = .listening
            }
        }
    }

    private func watch(_ pid: pid_t) {
        guard watched.insert(pid).inserted else { return }
        environment.watchExit(of: pid) { [weak self] in self?.exited(pid) }
    }

    private func exited(_ pid: pid_t) {
        watched.remove(pid)
        switch state {
        case .yielded(to: pid):
            settle(retriesLeft: Self.retries, justExited: pid)
        case .launching:
            state = .listening
        default:
            break
        }
    }
}
