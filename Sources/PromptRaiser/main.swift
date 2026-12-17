// Makes macOS ask for a permission, so that `make vm-test` can read the real prompt
// (Scripts/vm-checks/permission-prompts, permission-notifications). It asks and waits; it never
// answers. Test tooling only: never linked into the app, and the one place outside the modules
// that may use their frameworks (Scripts/check-boundaries), because asking for every permission
// is its whole purpose.
//
// macOS asks on behalf of the app that is responsible for a process, so this runs as an app of
// its own: `--make-app` writes the bundle, with the usage texts macOS wants before it asks, and
// the check opens it with `open`.
//
// Run only inside the virtual Mac: a prompt takes the keyboard of the Mac it is raised on.

import AVFoundation
import AppKit
import Contacts
import CoreBluetooth
import CoreLocation
import EventKit
import IOKit.hid
import LocalAuthentication
import Network
import Photos
import UserNotifications

let bundleIdentifier = "in.turtlebyte.flyhigh.prompt-raiser"

/// What can be asked for, with the Info.plist text macOS wants before it asks, where it wants one.
let kinds: [(name: String, usageKeys: [String])] = [
    ("camera", ["NSCameraUsageDescription"]),
    ("microphone", ["NSMicrophoneUsageDescription"]),
    ("screen", []),
    ("input", []),
    ("automation", ["NSAppleEventsUsageDescription"]),
    ("contacts", ["NSContactsUsageDescription"]),
    ("calendars", ["NSCalendarsFullAccessUsageDescription"]),
    ("reminders", ["NSRemindersFullAccessUsageDescription"]),
    ("photos", ["NSPhotoLibraryUsageDescription"]),
    ("bluetooth", ["NSBluetoothAlwaysUsageDescription"]),
    ("localnetwork", ["NSLocalNetworkUsageDescription"]),
    ("accessibility", []),
    ("postevents", []),
    ("location", ["NSLocationWhenInUseUsageDescription", "NSLocationUsageDescription"]),
    ("password", []),
    ("touchid", []),
    ("notifications", []),
]

let bonjourService = "_flyhigh-check._tcp"

let usage = """
    usage: flyhigh-prompt-raiser --make-app <path>
           flyhigh-prompt-raiser <kind>

    --make-app writes an app bundle around this tool at <path>, to be signed and opened with
    `open -n <path> --args <kind>`. With a kind, makes macOS ask for that permission and stays
    until it is killed. It prints "asking <kind>" and, if somebody answers, "answered <kind>".
    Kinds: \(kinds.map(\.name).joined(separator: ", ")).
    """

func say(_ text: String) {
    FileHandle.standardOutput.write(Data((text + "\n").utf8))
}

func makeApp(at path: String) throws {
    guard let executable = Bundle.main.executableURL else { throw CocoaError(.fileNoSuchFile) }
    let app = URL(fileURLWithPath: path)
    let contents = app.appendingPathComponent("Contents")
    let files = FileManager.default
    try? files.removeItem(at: app)
    try files.createDirectory(at: contents.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
    try files.copyItem(at: executable, to: contents.appendingPathComponent("MacOS/PromptRaiser"))
    var info: [String: Any] = [
        "CFBundleIdentifier": bundleIdentifier,
        "CFBundleName": "PromptRaiser",
        "CFBundleExecutable": "PromptRaiser",
        "CFBundlePackageType": "APPL",
        "CFBundleVersion": "1",
        "CFBundleShortVersionString": "1",
        // No Dock icon and no menu bar: only the prompt shows.
        "LSUIElement": true,
        "NSBonjourServices": [bonjourService],
    ]
    for key in kinds.flatMap(\.usageKeys) { info[key] = "A check of FlyHigh raises this prompt and never answers it." }
    let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
    try data.write(to: contents.appendingPathComponent("Info.plist"))
}

final class Listener: NSObject, CBCentralManagerDelegate, CLLocationManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        say("bluetooth state \(central.state.rawValue)")
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        say("location authorization \(manager.authorizationStatus.rawValue)")
    }
}

/// Kept alive for as long as the prompt shows.
var kept: [Any] = []
let listener = Listener()

@MainActor
func ask(_ kind: String) -> Bool {
    switch kind {
    case "camera":
        AVCaptureDevice.requestAccess(for: .video) { say("answered camera \($0)") }
    case "microphone":
        AVCaptureDevice.requestAccess(for: .audio) { say("answered microphone \($0)") }
    case "screen":
        say("screen granted \(CGRequestScreenCaptureAccess())")
    case "input":
        say("input granted \(IOHIDRequestAccess(kIOHIDRequestTypeListenEvent))")
    case "postevents":
        say("postevents granted \(IOHIDRequestAccess(kIOHIDRequestTypePostEvent))")
    case "accessibility":
        // The value of `kAXTrustedCheckOptionPrompt` (AXUIElement.h), which is not safe to read
        // from concurrent code as the global it is.
        say("accessibility granted \(AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary))")
    case "automation":
        DispatchQueue.global().async {
            let finder = NSAppleEventDescriptor(bundleIdentifier: "com.apple.finder")
            let status = AEDeterminePermissionToAutomateTarget(finder.aeDesc, typeWildCard, typeWildCard, true)
            say("answered automation \(status)")
        }
    case "contacts":
        let store = CNContactStore()
        kept.append(store)
        store.requestAccess(for: .contacts) { granted, _ in say("answered contacts \(granted)") }
    case "calendars":
        let store = EKEventStore()
        kept.append(store)
        store.requestFullAccessToEvents { granted, _ in say("answered calendars \(granted)") }
    case "reminders":
        let store = EKEventStore()
        kept.append(store)
        store.requestFullAccessToReminders { granted, _ in say("answered reminders \(granted)") }
    case "photos":
        PHPhotoLibrary.requestAuthorization(for: .readWrite) { say("answered photos \($0.rawValue)") }
    case "bluetooth":
        kept.append(CBCentralManager(delegate: listener, queue: nil))
    case "localnetwork":
        // Looking for a service on the local network is what makes macOS ask.
        let browser = NWBrowser(for: .bonjour(type: bonjourService, domain: nil), using: .tcp)
        browser.start(queue: .main)
        kept.append(browser)
    case "location":
        let manager = CLLocationManager()
        manager.delegate = listener
        kept.append(manager)
        manager.requestWhenInUseAuthorization()
    case "password":
        // An administrator's password, asked by the system's own tool.
        let script = Process()
        script.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        script.arguments = ["-e", "do shell script \"true\" with administrator privileges"]
        script.terminationHandler = { say("answered password \($0.terminationStatus)") }
        do { try script.run() } catch { return false }
        kept.append(script)
    case "touchid":
        let context = LAContext()
        kept.append(context)
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "check FlyHigh") { passed, _ in
            say("answered touchid \(passed)")
        }
    case "notifications":
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, _ in
            say("answered notifications \(granted)")
        }
    default:
        return false
    }
    return true
}

let arguments = Array(CommandLine.arguments.dropFirst())
if arguments.first == "--make-app", arguments.count == 2 {
    do {
        try makeApp(at: arguments[1])
        exit(0)
    } catch {
        FileHandle.standardError.write(Data("flyhigh-prompt-raiser: \(error.localizedDescription)\n".utf8))
        exit(1)
    }
}
guard arguments.count == 1, kinds.contains(where: { $0.name == arguments[0] }) else {
    say(usage)
    exit(arguments.contains("--help") ? 0 : 64)
}
say("asking \(arguments[0])")
guard ask(arguments[0]) else { exit(1) }
let application = NSApplication.shared
application.setActivationPolicy(.accessory)
application.run()
