import Carbon.HIToolbox
import CoreGraphics
import Foundation
import notify

// `make shortcut-check`: tries the built FlyHigh.app and its shortcut helper on this Mac.
//
// Without options it posts no input and opens no window: it switches the helper on, starts,
// quits and kills the app and the helper, and after each step asks the system who holds the
// shortcut. With `--press simulated` or `--press real` it also presses the shortcut and watches
// FlyHigh's command bar. See AGENTS.md, "The shortcut and its helper".

setvbuf(stdout, nil, _IOLBF, 0)

// The same names as App/Sources/Shortcut/Shared. If they drift apart this check fails at its
// first step, which is the test that they agree.
let appBundleID = "in.turtlebyte.flyhigh"
let shortcutKey = "flyhigh.shortcut"
let helperHoldsName = "in.turtlebyte.flyhigh.shortcut.helper-holds"

struct Keys: Equatable {
    var keyCode: UInt32
    var modifiers: UInt32
}

enum Press: String {
    case none, simulated, real
}

var appPath = ".build/xcode/Build/Products/Release/FlyHigh.app"
var press = Press.none
var chosenKeys: Keys?
var handoverRounds = 0

var arguments = CommandLine.arguments.dropFirst()
while let argument = arguments.popFirst() {
    switch argument {
    case "--app":
        appPath = arguments.popFirst() ?? appPath
    case "--press":
        guard let mode = arguments.popFirst().flatMap(Press.init(rawValue:)) else {
            print("--press takes none, simulated or real")
            exit(2)
        }
        press = mode
    case "--shortcut":
        let parts = (arguments.popFirst() ?? "").split(separator: ":").compactMap { UInt32($0) }
        guard parts.count == 2 else {
            print("--shortcut takes <key code>:<Carbon modifier mask>, for example 49:4096 for Control+Space")
            exit(2)
        }
        chosenKeys = Keys(keyCode: parts[0], modifiers: parts[1])
    case "--handover":
        guard let rounds = arguments.popFirst().flatMap({ Int($0) }), rounds > 0 else {
            print("--handover takes a number of rounds")
            exit(2)
        }
        handoverRounds = rounds
    default:
        print(
            """
            usage: flyhigh-shortcut-check [--app <FlyHigh.app>] [--press none|simulated|real] [--shortcut <code>:<mask>]

              --press none       (default) posts no input and opens no window: who holds the shortcut
                                 as the app and the helper start, quit and crash.
              --press simulated  also presses the shortcut through System Events and watches the
                                 command bar. Types real keys: hands off the Mac while it runs.
              --press real       the same, but waits for a person to press the shortcut.
              --shortcut         the shortcut to try. Default: Control+Space when pressing, else a
                                 key no keyboard has (F19 with every modifier), so nothing collides.
              --handover N       instead of the steps: N rounds of five starts of FlyHigh (the
                                 helper holding, FlyHigh quit or crashed and started again at
                                 once, the helper only just started, no helper running), and
                                 after each whether the shortcut ended with FlyHigh.
            """
        )
        exit(argument == "--help" ? 0 : 2)
    }
}

let appURL = URL(fileURLWithPath: appPath).standardizedFileURL
let unpressable = Keys(keyCode: UInt32(kVK_F19), modifiers: UInt32(controlKey | optionKey | cmdKey | shiftKey))
let keys = chosenKeys ?? (press == .none ? unpressable : Keys(keyCode: UInt32(kVK_Space), modifiers: UInt32(controlKey)))

// MARK: - Looking at the system

@discardableResult
func run(_ tool: String, _ arguments: [String]) -> (status: Int32, output: String) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: tool)
    process.arguments = arguments
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe
    do { try process.run() } catch { return (-1, "\(error)") }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return (process.terminationStatus, String(decoding: data, as: UTF8.self))
}

/// Process ids of running programs whose path ends with `suffix`.
func processes(endingWith suffix: String) -> [pid_t] {
    run("/bin/ps", ["-axo", "pid=,comm="]).output.split(separator: "\n").compactMap { line in
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasSuffix(suffix), let pid = trimmed.split(separator: " ").first else { return nil }
        return pid_t(pid)
    }
}

var appProcesses: [pid_t] { processes(endingWith: "/FlyHigh.app/Contents/MacOS/FlyHigh") }
var helperProcesses: [pid_t] { processes(endingWith: "/FlyHighHelper.app/Contents/MacOS/FlyHighHelper") }

/// What the helper says: whether it holds the shortcut. It says so with its process id, and
/// is believed only while that process exists: a killed helper's number stays behind.
var helperSaysItHolds: Bool {
    var token: Int32 = 0
    guard notify_register_check(helperHoldsName, &token) == NOTIFY_STATUS_OK else { return false }
    defer { notify_cancel(token) }
    var state: UInt64 = 0
    notify_get_state(token, &state)
    let pid = pid_t(truncatingIfNeeded: state)
    return pid > 0 && kill(pid, 0) == 0
}

/// What the system says: whether some process holds the shortcut. Asked the way FlyHigh asks,
/// by trying to register it exclusive and letting go at once.
var somebodyHoldsTheShortcut: Bool {
    var reference: EventHotKeyRef?
    let status = RegisterEventHotKey(
        keys.keyCode, keys.modifiers, EventHotKeyID(signature: 0x464C_4843, id: 1),
        GetEventDispatcherTarget(), OptionBits(kEventHotKeyExclusive), &reference
    )
    if let reference { UnregisterEventHotKey(reference) }
    return status != noErr
}

/// FlyHigh's windows that are not the command bar: its first-run setup and its settings, which
/// open without any press of the shortcut.
let otherWindowNames: Set<String> = ["FlyHigh Setup", "FlyHigh Settings"]
/// The command bar's own window name. The bar floats above ordinary windows, at a level where
/// the menu-bar item also is, so only its name tells it.
let commandBarName = "FlyHigh command bar"

/// FlyHigh's command bars on screen, leaving out its menu-bar item, its setup and its settings.
/// The system gives a window's name only to a caller that may record the screen. Without the
/// name, every ordinary window of FlyHigh counts as a command bar.
func windowsOnScreen(of pid: pid_t) -> Int {
    let all = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    return all.count { window in
        guard (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid,
            let layer = (window[kCGWindowLayer as String] as? NSNumber)?.intValue,
            let bounds = window[kCGWindowBounds as String] as? [String: Any],
            let height = (bounds["Height"] as? NSNumber)?.doubleValue
        else { return false }
        let name = window[kCGWindowName as String] as? String
        if name == commandBarName { return true }
        if let name, otherWindowNames.contains(name) { return false }
        return layer < 20 && height >= 30
    }
}

@MainActor func wait(upTo seconds: Double, for condition: @MainActor () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end {
        if condition() { return true }
        usleep(20_000)
    }
    return condition()
}

// MARK: - Acting

/// Runs the app with one of its command-line options and returns what it printed.
@MainActor func app(_ options: String...) -> String {
    app(at: appURL, options)
}

@MainActor func app(at url: URL, _ options: [String]) -> String {
    let out = FileManager.default.temporaryDirectory.appending(path: "flyhigh-shortcut-check-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: out) }
    run("/usr/bin/open", ["-n", "-g", "--stdout", out.path, url.path, "--args"] + options)
    var text = ""
    _ = wait(upTo: 10) {
        text = (try? String(contentsOf: out, encoding: .utf8)) ?? ""
        return text.contains("}")
    }
    return text
}

func field(_ name: String, in json: String) -> String? {
    guard let data = json.data(using: .utf8),
        let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let value = object[name]
    else { return nil }
    return "\(value)"
}

/// Opens FlyHigh behind everything else, as a login item would: no window, no focus taken.
@MainActor func startApp(besides running: [pid_t] = []) -> pid_t? {
    run("/usr/bin/open", ["-n", "-g", appURL.path])
    var pid: pid_t?
    _ = wait(upTo: 10) {
        pid = appProcesses.first { !running.contains($0) }
        return pid != nil
    }
    return pid
}

// MARK: - Many starts (`--handover`)

var starts = 0
var failedStarts = 0
var handoverTimes: [Double] = []

/// One start of FlyHigh, and whether the shortcut ended with it: the helper says it holds
/// nothing, somebody holds the shortcut, and no other FlyHigh is left. `others` are FlyHighs
/// already running or just ended. Answers with the new FlyHigh.
@MainActor func handover(
    _ what: String, others: [pid_t] = [], helperRuns: Bool = true, thenQuit: pid_t? = nil
) -> pid_t? {
    starts += 1
    let helpers = helperRuns ? helperProcesses : []
    var began = Date()
    guard let pid = startApp(besides: others) else {
        failedStarts += 1
        print("  FAIL start \(starts), \(what): FlyHigh did not start")
        return nil
    }
    if let thenQuit {
        // Long enough for the new FlyHigh to have asked for the shortcut and been refused.
        usleep(500_000)
        began = Date()
        kill(thenQuit, SIGTERM)
    }
    let handedOver = { @MainActor in !helperSaysItHolds && somebodyHoldsTheShortcut && appProcesses == [pid] }
    let done = wait(upTo: 3, for: handedOver)
    let milliseconds = Date().timeIntervalSince(began) * 1000
    // It has to stay so. A helper that asks again takes up to a second (five tries, 0.2 s
    // apart), and a FlyHigh that gave up leaves the shortcut to nobody once the old one is gone.
    usleep(1_300_000)
    let stays = handedOver()
    // A helper that did not let go is ended by FlyHigh after a second. That is the way out of
    // a stuck helper, not a handover.
    let helperEnded = !helpers.isEmpty && !helpers.allSatisfy { kill($0, 0) == 0 }
    var faults: [String] = []
    if !done { faults.append("not handed over within 3 s") }
    if !stays {
        faults.append(
            "1.3 s later: helper says it holds \(helperSaysItHolds), somebody holds \(somebodyHoldsTheShortcut), FlyHigh \(appProcesses)")
    }
    if helperEnded { faults.append("the helper was ended instead of letting go") }
    if faults.isEmpty {
        if thenQuit == nil { handoverTimes.append(milliseconds) }
        print("  ok   start \(starts), \(what): \(Int(milliseconds)) ms")
    } else {
        failedStarts += 1
        print("  FAIL start \(starts), \(what): \(faults.joined(separator: "; "))")
    }
    return pid
}

/// FlyHigh is quit: the helper has to hold the shortcut again.
@MainActor func quitAndGiveBack(_ pid: pid_t?) {
    guard let pid else { return }
    kill(pid, SIGTERM)
    if !wait(upTo: 3, for: { appProcesses.isEmpty && helperSaysItHolds && somebodyHoldsTheShortcut }) {
        failures += 1
        print("  FAIL after start \(starts): FlyHigh quit and the helper does not hold the shortcut within 3 s")
    }
}

/// Six starts a round, each a way FlyHigh meets its helper.
@MainActor func runHandoverRounds(_ rounds: Int) {
    for round in 1...rounds {
        print("Round \(round) of \(rounds)")
        let first = handover("the helper holds the shortcut")
        // FlyHigh restarts itself by opening a second FlyHigh and then quitting: the second
        // starts while the first still holds the shortcut.
        let restarted = handover(
            "a second FlyHigh started and the first then quit", others: first.map { [$0] } ?? [], thenQuit: first)
        // Quit and opened again at once: the old FlyHigh may still be there, and the helper
        // may be taking the shortcut back, as the new one starts.
        restarted.map { _ = kill($0, SIGTERM) }
        let second = handover("FlyHigh quit and started again at once", others: [first, restarted].compactMap { $0 })
        second.map { _ = kill($0, SIGKILL) }
        let third = handover(
            "FlyHigh crashed and started again at once", others: [first, restarted, second].compactMap { $0 })
        quitAndGiveBack(third)

        // The helper is only just starting: launchd starts it again after a crash.
        let crashed = killHelper()
        _ = wait(upTo: 20) { newHelper(after: crashed) }
        usleep(useconds_t(round % 4) * 60_000)
        quitAndGiveBack(handover("the helper was just started again"))

        // No helper at all when FlyHigh starts; it comes while FlyHigh runs.
        let crashedAgain = killHelper()
        let fifth = handover("the helper was not running", helperRuns: false)
        let helperBack = wait(upTo: 20) { newHelper(after: crashedAgain) }
        usleep(1_300_000)
        if !helperBack || helperSaysItHolds || !somebodyHoldsTheShortcut {
            failures += 1
            print("  FAIL after start \(starts): the helper that came while FlyHigh ran: back \(helperBack), says it holds \(helperSaysItHolds), somebody holds \(somebodyHoldsTheShortcut)")
        }
        quitAndGiveBack(fifth)
    }
    let sorted = handoverTimes.sorted()
    if let slowest = sorted.last {
        // Nearest rank, as the benches count. From `open` being run to the shortcut being FlyHigh's.
        let p50 = sorted[max(0, Int((Double(sorted.count) * 0.5).rounded(.up)) - 1)]
        print("Handed over in p50 \(Int(p50)) ms, at most \(Int(slowest)) ms, from running open.")
    }
    print("Starts: \(starts). Failed: \(failedStarts).")
    failures += failedStarts
}

func savedShortcut() -> [String: Any]? {
    CFPreferencesAppSynchronize(appBundleID as CFString)
    return CFPreferencesCopyAppValue(shortcutKey as CFString, appBundleID as CFString) as? [String: Any]
}

func save(shortcut value: [String: Any]?) {
    CFPreferencesSetAppValue(shortcutKey as CFString, value as CFDictionary?, appBundleID as CFString)
    CFPreferencesAppSynchronize(appBundleID as CFString)
}

@MainActor func pressShortcut() {
    switch press {
    case .none:
        break
    case .simulated:
        var held: [String] = []
        if keys.modifiers & UInt32(controlKey) != 0 { held.append("control down") }
        if keys.modifiers & UInt32(optionKey) != 0 { held.append("option down") }
        if keys.modifiers & UInt32(cmdKey) != 0 { held.append("command down") }
        if keys.modifiers & UInt32(shiftKey) != 0 { held.append("shift down") }
        let script = "tell application \"System Events\" to key code \(keys.keyCode) using {\(held.joined(separator: ", "))}"
        let result = run("/usr/bin/osascript", ["-e", script])
        if result.status != 0 { print("      osascript: \(result.output.trimmingCharacters(in: .whitespacesAndNewlines))") }
    case .real:
        print("  >>> Press FlyHigh's shortcut once, now. Waiting up to 60 seconds.")
    }
}

var pressWait: Double { press == .real ? 60 : 5 }

// MARK: - The check

var failures = 0
var step = 0

@MainActor func expect(_ holds: Bool, _ what: String) {
    step += 1
    print("\(holds ? "  ok  " : "  FAIL") \(step). \(what)")
    if !holds { failures += 1 }
}

let shortcutBefore = savedShortcut()
var helperWasOn = false
var loginWasOn = false

@MainActor func finish() -> Never {
    appProcesses.forEach { kill($0, SIGTERM) }
    _ = app("--shortcut-helper", helperWasOn ? "on" : "off")
    _ = app("--start-at-login", loginWasOn ? "on" : "off")
    save(shortcut: shortcutBefore)
    print(failures == 0 ? "Shortcut check passed: \(step) steps." : "Shortcut check FAILED: \(failures) of \(step) steps.")
    exit(failures == 0 ? 0 : 1)
}

/// Ends the helper as a crash would. Returns the process ids that were killed.
@MainActor func killHelper() -> [pid_t] {
    let old = helperProcesses
    old.forEach { kill($0, SIGKILL) }
    return old
}

/// Whether exactly one helper runs and it is not one of `old`.
@MainActor func newHelper(after old: [pid_t]) -> Bool {
    let now = helperProcesses
    return now.count == 1 && !old.contains(now[0])
}

@MainActor func require(_ holds: Bool, _ what: String) {
    expect(holds, what)
    if !holds { finish() }
}

print("Shortcut check on \(appURL.path), shortcut \(keys.keyCode):\(keys.modifiers), pressing: \(press.rawValue)")

guard FileManager.default.fileExists(atPath: appURL.path) else {
    print("No app at \(appURL.path). Build it first: make app")
    exit(2)
}
guard appProcesses.isEmpty else {
    print("FlyHigh is running (process \(appProcesses)). Quit it first: this check starts and kills FlyHigh.")
    exit(2)
}

let before = app("--shortcut-status")
helperWasOn = field("helper", in: before) == "enabled"
loginWasOn = field("starts_at_login", in: before) == "1"
if helperWasOn {
    // Start from off, so that switching on is what is tested.
    _ = app("--shortcut-helper", "off")
    _ = wait(upTo: 5) { helperProcesses.isEmpty }
}
require(!somebodyHoldsTheShortcut, "nobody holds the shortcut before the helper is on")

save(shortcut: ["keyCode": Int(keys.keyCode), "modifiers": Int(keys.modifiers)])

// The helper, with FlyHigh not running.
let switchedOn = app("--shortcut-helper", "on")
let helperState = field("helper", in: switchedOn) ?? switchedOn
if helperState == "requiresApproval" {
    print("      FlyHigh is switched off under System Settings > General > Login Items & Extensions. Allow it there.")
}
require(helperState == "enabled", "switching the helper on leaves it enabled (it is: \(helperState))")
require(wait(upTo: 5) { helperProcesses.count == 1 }, "the system started the helper")
require(wait(upTo: 3) { helperSaysItHolds && somebodyHoldsTheShortcut }, "FlyHigh not running: the helper holds the shortcut")

if handoverRounds > 0 {
    runHandoverRounds(handoverRounds)
    finish()
}

// FlyHigh starts: it takes the shortcut from the helper.
guard let firstApp = startApp() else {
    expect(false, "FlyHigh starts")
    finish()
}
let handedOver = wait(upTo: 3) { !helperSaysItHolds }
expect(handedOver && somebodyHoldsTheShortcut, "FlyHigh started: the helper let go and FlyHigh holds the shortcut")
expect(windowsOnScreen(of: firstApp) == 0, "started without a press, FlyHigh shows no command bar")

// The helper crashes while FlyHigh runs.
let firstHelper = killHelper()
expect(somebodyHoldsTheShortcut && appProcesses == [firstApp], "helper killed while FlyHigh runs: FlyHigh still holds the shortcut")
expect(wait(upTo: 20) { newHelper(after: firstHelper) }, "the system started the helper again")
usleep(500_000)
expect(!helperSaysItHolds && somebodyHoldsTheShortcut, "the new helper holds nothing while FlyHigh runs")

// FlyHigh crashes.
kill(firstApp, SIGKILL)
expect(wait(upTo: 3) { helperSaysItHolds && somebodyHoldsTheShortcut }, "FlyHigh killed: the helper holds the shortcut again")

// The helper crashes while FlyHigh is not running.
let secondHelper = killHelper()
expect(
    wait(upTo: 20) { newHelper(after: secondHelper) && helperSaysItHolds && somebodyHoldsTheShortcut },
    "helper killed while FlyHigh is not running: the system started it again and it holds the shortcut"
)

// FlyHigh is quit the ordinary way.
if let secondApp = startApp() {
    expect(wait(upTo: 3) { !helperSaysItHolds } && somebodyHoldsTheShortcut, "FlyHigh started again: it holds the shortcut")
    kill(secondApp, SIGTERM)
    expect(
        wait(upTo: 3) { appProcesses.isEmpty && helperSaysItHolds && somebodyHoldsTheShortcut },
        "FlyHigh quit: the helper holds the shortcut again"
    )
} else {
    expect(false, "FlyHigh starts again")
}

if press != .none {
    // Pressed with FlyHigh not running: the helper opens it with the command bar.
    pressShortcut()
    var opened: pid_t?
    let appeared = wait(upTo: pressWait + 5) {
        opened = appProcesses.first
        return opened.map { windowsOnScreen(of: $0) == 1 } ?? false
    }
    expect(appeared, "pressed with FlyHigh quit: FlyHigh opened with its command bar showing")
    expect(appProcesses.count == 1, "one press opened one FlyHigh")
    expect(wait(upTo: 3) { !helperSaysItHolds } && somebodyHoldsTheShortcut, "the helper let go and FlyHigh holds the shortcut")

    if let opened {
        // Pressed with FlyHigh running: one press is one toggle. Two listeners would toggle twice
        // and leave the bar as it was.
        pressShortcut()
        expect(wait(upTo: pressWait) { windowsOnScreen(of: opened) == 0 }, "pressed with FlyHigh running: the command bar hid")
        usleep(700_000)
        expect(windowsOnScreen(of: opened) == 0 && appProcesses == [opened], "and stayed hidden: one press, one toggle")
        pressShortcut()
        expect(wait(upTo: pressWait) { windowsOnScreen(of: opened) == 1 }, "pressed again: the command bar showed")
        usleep(700_000)
        expect(windowsOnScreen(of: opened) == 1 && appProcesses == [opened], "and stayed showing: one press, one toggle")
        kill(opened, SIGTERM)
        _ = wait(upTo: 3) { appProcesses.isEmpty }
    }
}

// Opening FlyHigh at login.
expect(field("starts_at_login", in: app("--start-at-login", "on")) == "1", "FlyHigh can be set to open at login")
expect(field("starts_at_login", in: app("--start-at-login", "off")) == "0", "and set not to")

// Switching the helper off removes it.
let switchedOff = app("--shortcut-helper", "off")
expect(field("helper", in: switchedOff) == "notRegistered", "switching the helper off unregisters it")
expect(wait(upTo: 5) { helperProcesses.isEmpty }, "and the helper is gone")
expect(wait(upTo: 3) { !somebodyHoldsTheShortcut && !helperSaysItHolds }, "and nobody holds the shortcut")

// Deleting FlyHigh leaves nothing running. Tried on a copy, moved into a folder named .Trash.
let scratch = FileManager.default.temporaryDirectory.appending(path: "flyhigh-shortcut-check-\(UUID().uuidString)")
let copy = scratch.appending(path: "FlyHigh.app")
let trashed = scratch.appending(path: ".Trash/FlyHigh.app")
try? FileManager.default.createDirectory(at: trashed.deletingLastPathComponent(), withIntermediateDirectories: true)
run("/usr/bin/ditto", [appURL.path, copy.path])
if field("helper", in: app(at: copy, ["--shortcut-helper", "on"])) == "enabled", wait(upTo: 5, for: { helperProcesses.count == 1 }) {
    try? FileManager.default.moveItem(at: copy, to: trashed)
    expect(wait(upTo: 3) { helperProcesses.isEmpty }, "FlyHigh moved to the Trash: its helper left")
    usleep(1_500_000)
    expect(helperProcesses.isEmpty && !somebodyHoldsTheShortcut, "and the system did not start it again")
    try? FileManager.default.moveItem(at: trashed, to: copy)
} else {
    expect(false, "a copy of FlyHigh can switch its helper on")
}
_ = app(at: copy, ["--shortcut-helper", "off"])
try? FileManager.default.removeItem(at: scratch)

finish()
