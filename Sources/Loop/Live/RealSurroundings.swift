import AppKit
import Capture
import CoreGraphics
import Hands
import Safety

/// What is around an action on the real Mac, each read at the moment it is asked.
public struct RealSurroundings: Surroundings {
    public init() {}

    private static func seen(_ app: NSRunningApplication) -> SeenApp {
        SeenApp(processIdentifier: app.processIdentifier, bundleIdentifier: app.bundleIdentifier, name: app.localizedName)
    }

    public func frontApp() -> SeenApp? {
        NSWorkspace.shared.frontmostApplication.map(Self.seen)
    }

    public func app(at point: CGPoint) -> SeenApp? {
        guard let pid = WindowServer.owner(at: point, own: .leftOut) else { return nil }
        guard let app = NSRunningApplication(processIdentifier: pid) else {
            return SeenApp(processIdentifier: pid, bundleIdentifier: nil, name: nil)
        }
        return Self.seen(app)
    }

    public func part(of app: SeenApp) -> String? {
        AppParts.showing(processIdentifier: app.processIdentifier, bundleIdentifier: app.bundleIdentifier).identifier
    }

    public func isRunning(_ app: SeenApp) -> Bool {
        NSRunningApplication(processIdentifier: app.processIdentifier).map { !$0.isTerminated } ?? false
    }

    private func promptWindows() -> PromptWindows {
        PermissionPromptWatch.showingNow(hosts: PermissionPrompts.hostNames)
    }

    public func prompts() -> PromptsShowing {
        switch promptWindows() {
        case .none: .none
        case .unknown: .unknown
        case .showing(let windows): .showing(windows.map(\.host))
        }
    }

    public func promptWords() -> String? {
        guard case .showing(let windows) = promptWindows(), let first = windows.first else { return nil }
        return PermissionPromptWatch.words(of: first)
    }

    public func whenPromptsClear() async throws {
        try await PermissionPromptWatch.whenClear(hosts: PermissionPrompts.hostNames)
    }

    public func notification(at point: CGPoint?) -> NotificationLanding {
        let showing = NotificationWatch.showingNow(center: PermissionPrompts.notificationCenter)
        return switch point.map(showing.landing(at:)) ?? showing.mostDoubtful {
        case .noNotification: .noNotification
        case .ordinary: .ordinary
        case .mayAskPermission: .mayAskPermission
        case .unknown: .unknown
        }
    }

    public func hotkeyChord(named name: String) -> [String]? {
        Hotkeys.chord(named: name)
    }

    public func appOpening(_ target: String) async -> SeenApp? {
        await MainActor.run {
            AppOpener.application(opening: target).map {
                SeenApp(processIdentifier: 0, bundleIdentifier: $0.bundleIdentifier, name: $0.name)
            }
        }
    }

    /// Both permissions, read each turn while the frame is taken. Screen Recording from the
    /// window list (about 1 ms): its loss stops no stream, the frames just stop coming, and the
    /// last picture would otherwise go on being sent. Accessibility as this process sees it,
    /// which follows System Settings once macOS tells the process of the change.
    public func missingPermissions() -> [Permission] {
        var missing: [Permission] = []
        if !ScreenRecordingPermission.isGranted { missing.append(.screenRecording) }
        if !AccessibilityPermission.isGranted { missing.append(.accessibility) }
        return missing
    }
}
