// A real-input check: opens the fixture app, clicks its text field, types a sentence, clicks
// Submit, and reads back what the fixture's window then shows. The clicks and keys are posted
// through `Hands`, as FlyHigh posts them. Test tooling only.
//
// It takes the pointer and the keyboard of the Mac it runs on, so it runs only inside the virtual
// Mac (`make vm-test`, AGENTS.md, "Checks that really click and type").

import CoreGraphics
import FixtureWire
import Foundation
import Hands

struct CheckError: Error, CustomStringConvertible {
    let description: String

    init(_ description: String) {
        self.description = description
    }
}

/// What the check found, printed as one JSON object.
struct Outcome: Encodable {
    var passed = false
    let typed: String
    /// The text the fixture says its field held when Submit was pressed.
    var submitted: String?
    /// Every text the fixture's window showed afterwards, read through the accessibility interface.
    var shown: [String] = []
    var failure: String?
}

let usage = """
    usage: flyhigh-fixture-check [--text <sentence>] [--fixture <path>] [--screenshot <path>]

    Types <sentence> into the fixture app with real input and checks that the fixture shows it as
    submitted. Prints the outcome as JSON; exits 0 when it passed. --screenshot saves a picture of
    the screen while the fixture still shows the result. --fixture defaults to flyhigh-fixture
    beside this tool.
    """

func value(after flag: String, in arguments: [String]) -> String? {
    guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
    return arguments[index + 1]
}

/// Runs a system tool and returns what it printed.
func run(_ tool: String, _ arguments: [String]) throws -> String {
    let process = Process()
    let output = Pipe()
    let errors = Pipe()
    process.executableURL = URL(fileURLWithPath: tool)
    process.arguments = arguments
    process.standardOutput = output
    process.standardError = errors
    try process.run()
    let printed = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    let complaint = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
        throw CheckError("\(tool) failed: \(complaint.trimmingCharacters(in: .whitespacesAndNewlines))")
    }
    return printed
}

/// Whether the system shows a normal window of the process `pid`.
func windowIsOnScreen(of pid: Int32) -> Bool {
    let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
    return (windows as? [[CFString: Any]] ?? []).contains {
        $0[kCGWindowOwnerPID] as? Int32 == pid
    }
}

@MainActor
func perform(text: String, fixtureURL: URL, screenshot: String?, outcome: inout Outcome) async throws {
    guard AccessibilityPermission.canPostEvents else {
        throw CheckError("whatever started this check lacks the Accessibility permission, so its input would be dropped")
    }

    let fixture = Process()
    let events = Pipe()
    fixture.executableURL = fixtureURL
    fixture.standardOutput = events
    do {
        try fixture.run()
    } catch {
        throw CheckError("could not start the fixture app at \(fixtureURL.path): \(error.localizedDescription)")
    }
    defer { fixture.terminate() }

    let decoder = JSONDecoder()
    var lines = events.fileHandleForReading.bytes.lines.makeAsyncIterator()
    var hasKeyboard = false

    /// The first event `pick` accepts. The fixture is killed when it takes too long, which ends
    /// its output and so this wait.
    @discardableResult
    func next<Found: Sendable>(_ what: String, _ pick: (FixtureEvent) -> Found?) async throws -> Found {
        let watchdog = Task { [fixture] in
            try await Task.sleep(for: .seconds(10))
            fixture.terminate()
        }
        defer { watchdog.cancel() }
        while let line = try await lines.next() {
            let event = try decoder.decode(FixtureEvent.self, from: Data(line.utf8))
            if case .active(let active, _) = event { hasKeyboard = active }
            if let found = pick(event) { return found }
        }
        throw CheckError("the fixture app did not report \(what) within 10 seconds")
    }

    let (field, button) = try await next("its window") {
        if case .ready(let field, let button, _) = $0 { (field, button) } else { nil }
    }
    // The fixture says "ready" before the system has put its window on screen, and a click posted
    // in that gap goes to whatever is underneath. Wait until the system lists the window.
    var patience = 100
    while !windowIsOnScreen(of: fixture.processIdentifier) {
        patience -= 1
        guard patience > 0 else { throw CheckError("the fixture's window did not come on screen within 5 seconds") }
        try await Task.sleep(for: .milliseconds(50))
    }
    let hands = try InputPoster()

    // The pointer goes to a place before it clicks there, as it does when FlyHigh works an app.
    let fieldCentre = CGPoint(x: field.midX, y: field.midY)
    try hands.move(to: fieldCentre)
    try hands.click(at: fieldCentre)
    try await next("focus in its text field") { if case .focus = $0 { true } else { nil } }
    // Keys go to whichever app has the keyboard when they are dispatched: wait for the fixture.
    if !hasKeyboard {
        try await next("that it has the keyboard") { if case .active(true, _) = $0 { true } else { nil } }
    }

    try hands.type(text)
    try await next("the text \"\(text)\"") { if case .text(text, _) = $0 { true } else { nil } }

    let buttonCentre = CGPoint(x: button.midX, y: button.midY)
    try hands.move(to: buttonCentre)
    try hands.click(at: buttonCentre)
    outcome.submitted = try await next("a press of Submit") { if case .button(let value, _) = $0 { value } else { nil } }

    // Read the window as another app would, not as the fixture reports itself.
    let script = """
        tell application "System Events" to get value of every static text of \
        (first window of (first application process whose unix id is \(fixture.processIdentifier)))
        """
    outcome.shown = try run("/usr/bin/osascript", ["-s", "s", "-e", script])
        .trimmingCharacters(in: CharacterSet(charactersIn: "{}\n"))
        .components(separatedBy: ", ")
        .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\"")) }
    if let screenshot {
        _ = try run("/usr/sbin/screencapture", ["-x", screenshot])
    }

    guard outcome.submitted == text else {
        throw CheckError("Submit was pressed while the field held \"\(outcome.submitted ?? "")\", not \"\(text)\"")
    }
    guard outcome.shown.contains("Submitted: \(text)") else {
        throw CheckError("the fixture's window does not show \"Submitted: \(text)\"")
    }
}

@MainActor
func check(text: String, fixtureURL: URL, screenshot: String?) async -> Outcome {
    var outcome = Outcome(typed: text)
    do {
        try await perform(text: text, fixtureURL: fixtureURL, screenshot: screenshot, outcome: &outcome)
        outcome.passed = true
    } catch {
        outcome.failure = "\(error)"
    }
    return outcome
}

let arguments = Array(CommandLine.arguments.dropFirst())
if arguments.contains("--help") {
    print(usage)
    exit(0)
}
let text = value(after: "--text", in: arguments) ?? "FlyHigh types this sentence."
let fixtureURL = value(after: "--fixture", in: arguments).map { URL(fileURLWithPath: $0) }
    ?? Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("flyhigh-fixture")
guard let fixtureURL else {
    FileHandle.standardError.write(Data("flyhigh-fixture-check: pass --fixture\n".utf8))
    exit(64)
}

let outcome = await check(
    text: text, fixtureURL: fixtureURL, screenshot: value(after: "--screenshot", in: arguments)
)
let encoder = JSONEncoder()
encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
print(String(decoding: try encoder.encode(outcome), as: UTF8.self))
exit(outcome.passed ? 0 : 1)
