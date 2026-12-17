import AppKit

if CommandLine.arguments.contains("--permissions") {
    // Print what this app has been granted and leave. See `make permissions`.
    print(PermissionReport.current.json)
    exit(0)
}
if let status = ShortcutCommandLine.run(CommandLine.arguments) {
    // Switch the shortcut helper or opening at login, print where they stand, and leave.
    exit(status)
}

let delegate = AppDelegate()
let application = NSApplication.shared
application.delegate = delegate
application.run()
