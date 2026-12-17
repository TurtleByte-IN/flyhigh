import AppKit
import Capture
import Hands
import Safety

/// Brings macOS's screen recording question on when nobody is typing into FlyHigh, so that it
/// never comes in the middle of a task (FLY-53).
///
/// macOS asks the first time FlyHigh records the screen, and again every 30 days, in an alert
/// that takes the keyboard (`ScreenRecordingPermission.takeTrialPicture()`). The command bar
/// opens capture as a person starts typing a task, so a question due then took the rest of
/// the typing: a space pressed the alert's Open System Settings, and System Settings got
/// the letters after it.
///
/// So FlyHigh takes a trial picture itself at moments of its choosing:
/// - in setup, on the Screen Recording step, as soon as the grant can be used, whether or not
///   a question is due, and brings setup back to the front once the question is answered;
/// - when FlyHigh starts, and when the screens wake or the user's session becomes active
///   again, if the question may be due (`ScreenRecordingReminder`) and no task is under way.
@MainActor final class ScreenRecordingCheck {
    /// The window brought back to the front once macOS's question is answered.
    weak var setupWindow: ShellWindow?
    /// Whether a moment is free of tasks: a trial picture is taken only then, unless forced.
    var idle: () -> Bool = { true }
    private var running: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []

    /// The process that draws the question, from Safety's list of the processes that ask.
    private static let hosts: Set<String> = Set(PermissionPrompts.hosts.filter { $0.asks == .systemAlert }
        .flatMap { [$0.bundleIdentifier.lowercased(), $0.processName.lowercased()] })

    /// Takes a trial picture now if one is due, and again whenever the screens wake or the
    /// session becomes active.
    func start() {
        run()
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.screensDidWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.run() }
            })
        }
    }

    /// `force`: setup takes a picture whatever FlyHigh knows of macOS's date.
    func run(force: Bool = false) {
        guard running == nil, ScreenRecordingPermission.isGranted else { return }
        guard force || (idle() && ScreenRecordingReminder(defaults: .standard).isDue(at: Date())) else { return }
        running = Task { [weak self] in
            await self?.ask()
            self?.running = nil
        }
    }

    private func ask() async {
        let before = Self.alerts()
        let taken = Date()
        do { try await ScreenRecordingPermission.takeTrialPicture() } catch { return }
        // The alert was listed within a second of the picture in the virtual Mac.
        var asked = false
        for _ in 0..<30 {
            if !Self.alerts().subtracting(before).isEmpty {
                asked = true
                break
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        var reminder = ScreenRecordingReminder(defaults: .standard)
        if asked { reminder.asked(at: taken) } else { reminder.checked(at: taken) }
        reminder.save(to: .standard)
        guard asked else { return }
        try? await PermissionPromptWatch.whenClear(hosts: Self.hosts)
        await bringSetupBack()
    }

    /// When the alert closes, macOS gives the keyboard back to the app that had it before,
    /// which may come after setup was brought forward; so setup is brought forward until it
    /// holds the keyboard, for at most a second and a half. A person who chose Open System
    /// Settings is left there.
    private func bringSetupBack() async {
        for _ in 0..<10 {
            guard let window = setupWindow, window.isVisible,
                  NSWorkspace.shared.frontmostApplication?.bundleIdentifier != "com.apple.systempreferences"
            else { return }
            if NSApp.isActive, window.isKeyWindow { return }
            window.bringForward()
            try? await Task.sleep(for: .milliseconds(150))
        }
    }

    /// The alerts on screen now, told by their process and frame.
    private static func alerts() -> Set<String> {
        guard case .showing(let windows) = PermissionPromptWatch.showingNow(hosts: hosts) else { return [] }
        return Set(windows.map { "\($0.processIdentifier) \($0.frame)" })
    }
}
