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
        take()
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

    /// Takes the shortcut, from the helper if it has it.
    @discardableResult
    private func take() -> Bool {
        let claim = ShortcutClaim(
            hold: { self.hold() },
            helperHolds: { ShortcutHandoff.helperHolds.value == 1 && !Self.helpers.isEmpty },
            postClaim: { ShortcutHandoff.claim.post(UInt64(getpid())) },
            endHelper: { Self.helpers.forEach { $0.forceTerminate() } },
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
