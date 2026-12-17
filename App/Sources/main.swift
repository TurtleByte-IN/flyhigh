import AppKit

if CommandLine.arguments.contains("--permissions") {
    // Print what this app has been granted and leave. See `make permissions`.
    print(PermissionReport.current.json)
    exit(0)
}

let delegate = AppDelegate()
let application = NSApplication.shared
application.delegate = delegate
application.run()
