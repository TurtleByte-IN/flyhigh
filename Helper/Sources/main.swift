import AppKit
import os

// FlyHigh's shortcut helper. It keeps the keyboard shortcut alive while FlyHigh is not running:
// a press opens FlyHigh with its command bar. It does nothing else. It asks for no permission,
// reads one saved value (the shortcut), and talks to nothing but the system.
//
// launchd runs it (Helper/in.turtlebyte.flyhigh.helper.plist) once the app has registered it
// with SMAppService, and starts it again if it crashes. What it does is `HelperHandoff`.

let log = Logger(subsystem: ShortcutHandoff.logSubsystem, category: "helper")

/// FlyHigh.app, three folders up from FlyHigh.app/Contents/Helpers/FlyHighHelper.app.
var appURL = Bundle.main.bundleURL
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

/// Deleting FlyHigh must leave nothing running. A FlyHigh in the Trash, or gone, is deleted.
func isDeleted(_ app: URL) -> Bool {
    app.pathComponents.contains(".Trash") || !FileManager.default.fileExists(atPath: app.path)
}

@MainActor
final class Environment: HelperEnvironment {
    private var exitSources: [pid_t: any DispatchSourceProcess] = [:]

    func runningApp() -> pid_t? {
        NSRunningApplication.runningApplications(withBundleIdentifier: ShortcutHandoff.appBundleID)
            .first { !$0.isTerminated }?.processIdentifier
    }

    func isApp(_ pid: pid_t) -> Bool {
        NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == ShortcutHandoff.appBundleID
    }

    func savedShortcut() -> Shortcut {
        let shortcut = ShortcutStore.load()
        log.info("the saved shortcut is key \(shortcut.keyCode), modifiers \(shortcut.modifiers)")
        return shortcut
    }

    func openApp(_ opened: @escaping @MainActor (pid_t?) -> Void) {
        guard !isDeleted(appURL) else { exit(0) }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.arguments = [ShortcutHandoff.launchArgument]
        log.info("pressed: opening FlyHigh")
        NSWorkspace.shared.openApplication(at: appURL, configuration: configuration) { app, error in
            let pid = app?.processIdentifier
            if let error { log.error("could not open FlyHigh: \(error.localizedDescription, privacy: .public)") }
            Task { @MainActor in opened(pid) }
        }
    }

    func watchExit(of pid: pid_t, _ exited: @escaping @MainActor () -> Void) {
        let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
        let finish = { @MainActor [weak self] in
            guard let self, self.exitSources.removeValue(forKey: pid) != nil else { return }
            source.cancel()
            exited()
        }
        exitSources[pid] = source
        source.setEventHandler { MainActor.assumeIsolated { finish() } }
        source.resume()
        // A process that was gone before the source existed sends no event.
        if kill(pid, 0) != 0, errno == ESRCH { finish() }
    }

    func publish(holding: Bool) {
        ShortcutHandoff.helperHolds.post(holding ? 1 : 0)
        log.info("\(holding ? "holding the shortcut" : "not holding the shortcut", privacy: .public)")
    }

    func after(_ seconds: Double, _ body: @escaping @MainActor () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { MainActor.assumeIsolated { body() } }
    }
}

if isDeleted(appURL) { exit(0) }

let application = NSApplication.shared
let environment = Environment()
let handoff = HelperHandoff(hotKey: GlobalHotKey(), environment: environment)

ShortcutHandoff.claim.observe { pid in
    handoff.claimed(by: pid_t(truncatingIfNeeded: pid))
}

// Another app quitting may have freed a shortcut the system refused before.
let quitObserver = NSWorkspace.shared.notificationCenter.addObserver(
    forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main
) { _ in
    MainActor.assumeIsolated { handoff.retry() }
}

// Leave when FlyHigh is moved to the Trash or deleted. launchd starts the helper again only
// after a crash, never after it left by itself.
let appFolder = open(appURL.path, O_EVTONLY)
let deletionSource = DispatchSource.makeFileSystemObjectSource(
    fileDescriptor: appFolder, eventMask: [.delete, .rename, .revoke], queue: .main
)
deletionSource.setEventHandler {
    MainActor.assumeIsolated {
        // The folder may only have been moved: ask where it is now.
        var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        if fcntl(appFolder, F_GETPATH, &path) == 0 {
            appURL = URL(fileURLWithFileSystemRepresentation: path, isDirectory: true, relativeTo: nil)
        }
        if isDeleted(appURL) {
            environment.publish(holding: false)
            exit(0)
        }
    }
}
if appFolder >= 0 { deletionSource.resume() }

handoff.start()
// Switched off (the app unregistered it) or logging out: launchd asks it to leave. Say that
// nothing is held on the way out.
signal(SIGTERM, SIG_IGN)
let termination = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
termination.setEventHandler {
    MainActor.assumeIsolated {
        environment.publish(holding: false)
        exit(0)
    }
}
termination.resume()

application.run()
