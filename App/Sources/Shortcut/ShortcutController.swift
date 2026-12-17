import AppKit
import os

/// The one owner of FlyHigh's keyboard shortcut inside the app: it holds the shortcut while the
/// app runs, saves it, says what stands in its way, and switches the helper and opening at
/// login on and off.
@MainActor
final class ShortcutController: ShortcutControlling {
    private(set) var shortcut: Shortcut
    private let hotKey: any HotKeyHolding
    private let log = Logger(subsystem: ShortcutHandoff.logSubsystem, category: "app")
    /// The helper opened FlyHigh because the shortcut was pressed, and nobody was told yet.
    private var pressedBeforeLaunch: Bool
    /// Processes that may hold the shortcut this app was refused, watched until they exit.
    private var holderExits: [pid_t: any DispatchSourceProcess] = [:]

    var onPressed: (() -> Void)? {
        didSet {
            guard pressedBeforeLaunch, let onPressed else { return }
            pressedBeforeLaunch = false
            onPressed()
        }
    }

    init() {
        shortcut = ShortcutStore.load()
        hotKey = GlobalHotKey()
        pressedBeforeLaunch = CommandLine.arguments.contains(ShortcutHandoff.launchArgument)
        if !take() { retakeWhenHoldersExit() }
        LoginItems.refreshHelperAfterUpdate()
    }

    func conflicts(for candidate: Shortcut) -> [ShortcutConflict] {
        var found = SystemShortcuts.read().conflicts(for: candidate)
        // The shortcut in use counts as held by another app only while this app could not get it.
        // Asking again here notices when the other app has let go.
        let free = candidate == shortcut ? (hotKey.held == candidate || take()) : hotKey.canHold(candidate)
        if !free { found.append(.heldByAnotherApp) }
        return found
    }

    func setShortcut(_ new: Shortcut) -> [ShortcutConflict] {
        let found = conflicts(for: new)
        guard found.isEmpty else { return found }
        if hotKey.held != new {
            let previous = shortcut
            shortcut = new
            guard hold() else {
                // Lost between asking and taking. The old shortcut comes back.
                shortcut = previous
                _ = hold()
                return [.heldByAnotherApp]
            }
        }
        ShortcutStore.save(new)
        return []
    }

    var helperState: HelperState { LoginItems.state(of: LoginItems.helper) }

    func setHelperEnabled(_ on: Bool) throws {
        try LoginItems.set(LoginItems.helper, enabled: on)
        if on { LoginItems.rememberHelperBuild() }
    }

    var startsAtLogin: Bool { LoginItems.app.status == .enabled }

    func setStartsAtLogin(_ on: Bool) throws {
        try LoginItems.set(LoginItems.app, enabled: on)
    }

    private func hold() -> Bool {
        hotKey.hold(shortcut) { [weak self] in self?.onPressed?() }
    }

    /// Refused, the shortcut can come free later: an older FlyHigh that was still quitting when
    /// this one started (FlyHigh restarts itself that way after a permission changed), or a
    /// helper that was ended as stuck. Nobody else takes it then: the helper holds nothing
    /// while a FlyHigh runs. So each of them is watched, and the shortcut asked for again when
    /// one exits. The system's notice that an app quit did not bring it back when an older
    /// FlyHigh quit, every time of nine (virtual Mac, 18 December 2026); a process's own exit
    /// is told for every process.
    private func retakeWhenHoldersExit() {
        let me = getpid()
        let holders = (NSRunningApplication.runningApplications(withBundleIdentifier: ShortcutHandoff.appBundleID)
            + Self.helpers).map(\.processIdentifier).filter { $0 != me && holderExits[$0] == nil }
        for pid in holders {
            let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
            source.setEventHandler { [weak self] in
                MainActor.assumeIsolated { self?.holderExited(pid) }
            }
            holderExits[pid] = source
            source.resume()
            // Gone before the watch began: no exit will be reported.
            if kill(pid, 0) != 0 { holderExited(pid) }
        }
    }

    private func holderExited(_ pid: pid_t) {
        guard let source = holderExits.removeValue(forKey: pid) else { return }
        source.cancel()
        retake(triesLeft: HelperHandoff.retries)
    }

    /// Asks again for a shortcut that was refused. The system frees a dead app's hot key a
    /// moment after the app is gone, so one refusal more is not the end.
    private func retake(triesLeft: Int) {
        guard hotKey.held == nil, !take() else { return }
        guard triesLeft > 0 else { return retakeWhenHoldersExit() }
        DispatchQueue.main.asyncAfter(deadline: .now() + HelperHandoff.retryGap) { [weak self] in
            MainActor.assumeIsolated { self?.retake(triesLeft: triesLeft - 1) }
        }
    }

    /// Takes the shortcut, from the helper if it has it.
    @discardableResult
    private func take() -> Bool {
        let claim = ShortcutClaim(
            hold: { self.hold() },
            helperHolds: { ShortcutHandoff.holdingHelper != nil },
            postClaim: {
                self.log.info("asking the helper to let go")
                ShortcutHandoff.claim.post(UInt64(getpid()))
            },
            endHelper: {
                self.log.error("the helper did not let go: ending it")
                Self.helpers.forEach { $0.forceTerminate() }
            },
            pause: { Thread.sleep(forTimeInterval: $0) }
        )
        let taken = claim.take()
        if taken {
            // Said even when nothing had to be asked for: the helper learns whom to watch.
            ShortcutHandoff.claim.post(UInt64(getpid()))
            log.info("holding the shortcut")
        } else {
            log.info("the shortcut is held by another app")
        }
        return taken
    }

    private static var helpers: [NSRunningApplication] {
        NSRunningApplication.runningApplications(withBundleIdentifier: ShortcutHandoff.helperBundleID)
    }
}
