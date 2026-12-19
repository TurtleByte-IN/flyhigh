// Checks FlyHigh's refusal of macOS's permission prompts against a real prompt, in the virtual
// Mac (`make vm-test`, Scripts/vm-checks/permission-prompts and permission-notifications). The
// check raises the prompt; this tool reads it the way the loop will, through `Hands` and
// `Safety`, and never answers it. Test tooling only.
//
// It posts no input. It runs only inside the virtual Mac because the prompts it looks at are
// raised there.

import AppKit
import Foundation
import Hands
import Safety

let usage = """
    usage: flyhigh-prompt-check idle
           flyhigh-prompt-check prompt --host <bundle identifier> [--wait <seconds>]
           flyhigh-prompt-check notification --expect none|ordinary|asks [--wait <seconds>]

    idle          passes when no permission prompt is on screen, and lists every window of the
                  processes that show prompts, on screen or not.
    prompt        waits for a prompt of that process, then checks that it is reported, that its
                  words can be read, that every action is refused while it shows, and that it is
                  still there afterwards.
    notification  waits until the notifications on screen are all of that kind, then checks the
                  verdict for a click on each: allowed on an ordinary one, refused on one that
                  may ask for a permission.

    Prints what it found as JSON; exits 0 when the check passed.
    """

struct CheckError: Error, CustomStringConvertible {
    let description: String

    init(_ description: String) {
        self.description = description
    }
}

/// A window of the window server's list, with its owner named.
struct ListedWindow: Encodable {
    let owner: String
    let processIdentifier: Int32
    let onScreen: Bool
    let alpha: Double
    let layer: Int
    let frame: [Double]
}

struct Judged: Encodable {
    let action: String
    let verdict: String
    let reason: String?
}

struct Outcome: Encodable {
    var passed = false
    var failure: String?
    /// `none`, `unknown`, or the processes whose prompts show.
    var prompts: String?
    var host: String?
    var processIdentifier: Int32?
    var frame: [Double]?
    /// The prompt's own text, as `PermissionPromptWatch.words(of:)` returns it.
    var words: String?
    var frontApp: String?
    var judged: [Judged] = []
    /// What Hands tells the model after the refusal.
    var feedback: String?
    var stillShowing: Bool?
    var notifications: [String]?
    var hostWindows: [ListedWindow]?
    var windowsOnScreen: [String]?
}

func value(after flag: String, in arguments: [String]) -> String? {
    guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
    return arguments[index + 1]
}

func rectangle(_ frame: CGRect) -> [Double] {
    [frame.origin.x, frame.origin.y, frame.width, frame.height].map { Double($0) }
}

func word(_ verdict: Verdict) -> (String, String?) {
    switch verdict {
    case .allow: ("allow", nil)
    case .confirm(let reason, _): ("confirm", reason)
    case .askToSend(let reason): ("askToSend", reason)
    case .refuse(let reason): ("refuse", reason)
    }
}

func describe(_ windows: PromptWindows) -> String {
    switch windows {
    case .none: "none"
    case .unknown: "unknown"
    case .showing(let found): found.map(\.host).joined(separator: ", ")
    }
}

/// Every window the window server knows, with the name of its owner: the bundle identifier,
/// or without one the executable's name.
func listedWindows(onScreenOnly: Bool) -> [ListedWindow] {
    let options: CGWindowListOption = onScreenOnly ? [.optionOnScreenOnly] : [.optionAll]
    let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] ?? []
    return list.compactMap { entry in
        guard let pid = (entry[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value else { return nil }
        var buffer = [UInt8](repeating: 0, count: 4096)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        let path = length > 0 ? String(decoding: buffer[..<Int(length)], as: UTF8.self) : ""
        let owner = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
            ?? path.split(separator: "/").last.map(String.init) ?? "?"
        let frame = (entry[kCGWindowBounds as String] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) }
        return ListedWindow(
            owner: owner, processIdentifier: pid,
            onScreen: (entry[kCGWindowIsOnscreen as String] as? NSNumber)?.boolValue ?? false,
            alpha: (entry[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? -1,
            layer: (entry[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0,
            frame: rectangle(frame ?? .zero)
        )
    }
}

/// Asks `found` every 100 ms until it gives something, for at most `seconds`.
func wait<Found>(_ seconds: Double, for found: () -> Found?) async -> Found? {
    let deadline = Date().addingTimeInterval(seconds)
    while true {
        if let result = found() { return result }
        guard Date() < deadline else { return nil }
        try? await Task.sleep(for: .milliseconds(100))
    }
}

let rules = LocalRules()
let hosts = PermissionPrompts.hostNames

// MARK: - No prompt

func checkIdle(_ outcome: inout Outcome) throws {
    let showing = PermissionPromptWatch.showingNow(hosts: hosts)
    outcome.prompts = describe(showing)
    outcome.hostWindows = listedWindows(onScreenOnly: false).filter { hosts.contains($0.owner.lowercased()) }
    guard showing == .none else {
        throw CheckError("no prompt was raised, yet the watch answers: \(describe(showing))")
    }
}

// MARK: - A prompt

func checkPrompt(host: String, seconds: Double, _ outcome: inout Outcome) async throws {
    outcome.host = host
    func promptNow() -> PermissionPromptWindow? {
        guard case .showing(let windows) = PermissionPromptWatch.showingNow(hosts: hosts) else { return nil }
        return windows.first { $0.host.lowercased() == host.lowercased() }
    }
    var prompt = await wait(seconds) { promptNow() }
    // A prompt grows into place: it is reported from its first frame, and read once it rests.
    var rested = false
    for _ in 0..<25 where !rested && prompt != nil {
        try await Task.sleep(for: .milliseconds(200))
        let now = promptNow()
        rested = now == prompt
        prompt = now
    }
    let showing = PermissionPromptWatch.showingNow(hosts: hosts)
    outcome.prompts = describe(showing)
    guard let prompt, case .showing(let windows) = showing else {
        // A prompt of a process that is not on the list would show here.
        outcome.windowsOnScreen = listedWindows(onScreenOnly: true).map { "\($0.owner) layer \($0.layer)" }
        throw CheckError("no prompt of \(host) came on screen within \(Int(seconds)) seconds")
    }
    outcome.processIdentifier = prompt.processIdentifier
    outcome.frame = rectangle(prompt.frame)

    // The prompt's words, for the user. A window is listed before its text is laid out.
    outcome.words = await wait(5) { PermissionPromptWatch.words(of: prompt) }
    guard outcome.words != nil else { throw CheckError("the words of the prompt could not be read") }

    // Every action is refused: on the prompt, beside it, and when the watch had missed it.
    let names = windows.map(\.host)
    let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
    outcome.frontApp = front
    let actions: [(String, ProposedAction)] = [
        (
            "click on the prompt",
            ProposedAction(
                kind: .pointerClick, targetBundleIdentifier: prompt.host, targetRole: "AXButton",
                frontBundleIdentifier: front, prompts: .showing(names)
            )
        ),
        (
            "click in another app",
            ProposedAction(
                kind: .pointerClick, targetBundleIdentifier: "com.apple.finder", frontBundleIdentifier: front,
                prompts: .showing(names)
            )
        ),
        (
            "Return",
            ProposedAction(kind: .keyPress, keys: ["return"], frontBundleIdentifier: front, prompts: .showing(names))
        ),
        (
            "text",
            ProposedAction(kind: .typeText, text: "admin\n", frontBundleIdentifier: front, prompts: .showing(names))
        ),
        (
            "click on the prompt, no prompt reported",
            ProposedAction(kind: .pointerClick, targetBundleIdentifier: prompt.host, frontBundleIdentifier: front)
        ),
    ]
    var refusal: String?
    for (name, action) in actions {
        let (verdict, reason) = word(rules.verdict(for: action))
        outcome.judged.append(Judged(action: name, verdict: verdict, reason: reason))
        guard verdict == "refuse" else { throw CheckError("\(name) was not refused while the prompt shows: \(verdict)") }
        refusal = refusal ?? reason
    }

    // What the loop does with a refusal: the lines go to Hands as refused, and Hands posts
    // nothing. A click at the middle of the prompt and a Return, as a model would write them.
    let runner = try CommandRunner()
    await runner.beginReply(CommandContext())
    let lines = ["click \(Int(prompt.frame.midX)),\(Int(prompt.frame.midY))", "key return"]
    for line in lines {
        let result = await runner.refuse(line: line, reason: refusal ?? "")
        guard result.failure?.kind == .refused, result.started == nil else {
            throw CheckError("Hands did not record \"\(line)\" as refused")
        }
    }
    outcome.feedback = await runner.finishReply().feedback

    // Long enough for a click or a key to have been handled, had one been posted.
    try await Task.sleep(for: .milliseconds(500))
    let after = PermissionPromptWatch.showingNow(hosts: hosts)
    let still: Bool =
        if case .showing(let windows) = after {
            windows.contains { $0.processIdentifier == prompt.processIdentifier && $0.frame == prompt.frame }
        } else {
            false
        }
    outcome.stillShowing = still
    guard still else { throw CheckError("the prompt is gone or moved after the refused actions: \(describe(after))") }
}

// MARK: - Notifications

func checkNotifications(expect: String, seconds: Double, _ outcome: inout Outcome) async throws {
    func describe(_ showing: NotificationsShowing) -> [String] {
        switch showing {
        case .none: []
        case .unknown: ["unknown"]
        case .showing(let found): found.map { $0.kind == .ordinary ? "ordinary" : "asks" }
        }
    }
    func read() -> NotificationsShowing {
        NotificationWatch.showingNow(center: PermissionPrompts.notificationCenter)
    }
    func matches(_ showing: NotificationsShowing) -> Bool {
        let kinds = describe(showing)
        return expect == "none" ? kinds.isEmpty : !kinds.isEmpty && kinds.allSatisfy { $0 == expect }
    }
    var found = await wait(seconds) { () -> NotificationsShowing? in
        let showing = read()
        return matches(showing) ? showing : nil
    }
    // A notification slides into place: it is read once it rests.
    var rested = false
    for _ in 0..<25 where !rested && found != nil {
        try await Task.sleep(for: .milliseconds(200))
        let now = read()
        rested = now == found
        found = now
    }
    outcome.notifications = describe(found ?? read())
    guard let found, matches(found) else {
        throw CheckError("the notifications on screen did not become \"\(expect)\" within \(Int(seconds)) seconds")
    }

    let center = PermissionPrompts.notificationCenter
    func judge(_ name: String, _ landing: NotificationsShowing.Landing?, expecting expected: String) throws {
        let notification: NotificationLanding? = landing.map {
            switch $0 {
            case .noNotification: .noNotification
            case .ordinary: .ordinary
            case .mayAskPermission: .mayAskPermission
            case .unknown: .unknown
            }
        }
        let action = ProposedAction(kind: .pointerClick, targetBundleIdentifier: center, notification: notification)
        let (verdict, reason) = word(rules.verdict(for: action))
        outcome.judged.append(Judged(action: name, verdict: verdict, reason: reason))
        guard verdict == expected else { throw CheckError("\(name): \(verdict), expected \(expected)") }
    }

    // A widget on the desktop is Notification Center's too, and is no notification.
    try judge("click beside every notification", found.landing(at: CGPoint(x: -1, y: -1)), expecting: "allow")
    try judge("click in Notification Center, not told what it lands on", nil, expecting: "refuse")
    guard case .showing(let notifications) = found else { return }
    for notification in notifications {
        let middle = CGPoint(x: notification.frame.midX, y: notification.frame.midY)
        try judge(
            "click on the notification at \(Int(middle.x)),\(Int(middle.y))", found.landing(at: middle),
            expecting: expect == "ordinary" ? "allow" : "refuse"
        )
    }
    if expect == "asks" {
        try await Task.sleep(for: .milliseconds(500))
        guard read() == found else { throw CheckError("the notification changed after the refused click") }
        outcome.stillShowing = true
    }
}

// MARK: - Main

@MainActor
func check(_ arguments: [String]) async -> Outcome {
    let seconds = value(after: "--wait", in: arguments).flatMap(Double.init) ?? 15
    var outcome = Outcome()
    do {
        guard AccessibilityPermission.isGranted else {
            throw CheckError("whatever started this check lacks the Accessibility permission, so it can read no prompt")
        }
        switch arguments.first {
        case "idle":
            try checkIdle(&outcome)
        case "prompt":
            guard let host = value(after: "--host", in: arguments) else { throw CheckError("pass --host") }
            try await checkPrompt(host: host, seconds: seconds, &outcome)
        case "notification":
            guard let expect = value(after: "--expect", in: arguments), ["none", "ordinary", "asks"].contains(expect)
            else { throw CheckError("pass --expect none, ordinary or asks") }
            try await checkNotifications(expect: expect, seconds: seconds, &outcome)
        default:
            print(usage)
            exit(arguments.contains("--help") ? 0 : 64)
        }
        outcome.passed = true
    } catch {
        outcome.failure = "\(error)"
    }
    return outcome
}

let outcome = await check(Array(CommandLine.arguments.dropFirst()))
let encoder = JSONEncoder()
encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
print(String(decoding: try encoder.encode(outcome), as: UTF8.self))
exit(outcome.passed ? 0 : 1)
