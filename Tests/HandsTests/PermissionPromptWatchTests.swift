import CoreGraphics
import Testing

@testable import Hands

private typealias Watch = PermissionPromptWatch
private typealias Window = PermissionPromptWatch.ScreenWindow

/// The names Safety hands in, lowercased: here two of them.
private let hosts: Set<String> = ["com.apple.usernotificationcenter", "usernotificationcenter", "coreautha"]

private let frame = CGRect(x: 800, y: 300, width: 260, height: 300)

/// Who owns which window in these tests.
private func owner(_ pid: Int32) -> Watch.Owner? {
    switch pid {
    case 1: Watch.Owner(bundleIdentifier: "com.apple.Safari", executableName: "Safari")
    case 2: Watch.Owner(bundleIdentifier: "com.apple.UserNotificationCenter", executableName: "UserNotificationCenter")
    case 3: Watch.Owner(bundleIdentifier: nil, executableName: "coreautha")
    case 4: Watch.Owner(bundleIdentifier: nil, executableName: "WindowServer")
    case 5: Watch.Owner(bundleIdentifier: nil, executableName: nil)
    default: nil
    }
}

private func window(_ pid: Int32?, frame: CGRect? = frame, alpha: Double? = 1) -> Window {
    Window(processIdentifier: pid, frame: frame, alpha: alpha)
}

/// An accessibility tree that is not an app.
private struct Node: PromptNode {
    var role: String?
    var text: String?
    var children: [Node] = []
    var answers = true

    var roleAndText: (role: String?, text: String?)? { answers ? (role, text) : nil }
    var promptChildren: [Node] { children }

    static func text(_ text: String?) -> Node { Node(role: "AXStaticText", text: text) }
    static func button(_ title: String) -> Node { Node(role: "AXButton", text: title) }
}

@Suite struct PermissionPromptWatchTests {
    @Test func noWindowOfAHostMeansNoPrompt() {
        #expect(Watch.prompts(in: [], hosts: hosts, owner: owner) == .none)
        #expect(Watch.prompts(in: [window(1), window(4), window(1)], hosts: hosts, owner: owner) == .none)
    }

    @Test func aWindowOfAHostIsAPromptNamedByItsIdentifier() {
        let found = Watch.prompts(in: [window(1), window(2)], hosts: hosts, owner: owner)
        #expect(found == .showing([PermissionPromptWindow(host: "com.apple.UserNotificationCenter", processIdentifier: 2, frame: frame)]))
    }

    @Test func aHostWithoutAnIdentifierIsKnownByItsExecutable() {
        let found = Watch.prompts(in: [window(3)], hosts: hosts, owner: owner)
        #expect(found == .showing([PermissionPromptWindow(host: "coreautha", processIdentifier: 3, frame: frame)]))
    }

    @Test func everyPromptOnScreenIsReported() {
        let other = CGRect(x: 0, y: 0, width: 400, height: 200)
        let found = Watch.prompts(in: [window(2), window(1), window(3, frame: other)], hosts: hosts, owner: owner)
        guard case .showing(let windows) = found else {
            Issue.record("\(found)")
            return
        }
        #expect(windows.map(\.host) == ["com.apple.UserNotificationCenter", "coreautha"])
        #expect(windows.map(\.frame) == [frame, other])
    }

    @Test func aWindowThatCannotBeSeenIsNobodysPrompt() {
        let unseen = [
            window(2, alpha: 0), window(2, frame: .zero), window(2, frame: CGRect(x: 0, y: 0, width: 300, height: 0)),
        ]
        #expect(Watch.prompts(in: unseen, hosts: hosts, owner: owner) == .none)
    }

    // MARK: When it cannot be told

    @Test func aListThatCouldNotBeReadIsUnknown() {
        #expect(Watch.prompts(in: nil, hosts: hosts, owner: owner) == .unknown)
    }

    @Test func aWindowWhoseOwnerCannotBeToldIsUnknown() {
        // The process is gone or names nothing, or the entry lacks what is read of it.
        for untold in [window(9), window(5), window(nil), window(1, frame: nil), window(1, alpha: nil)] {
            #expect(Watch.prompts(in: [window(1), untold], hosts: hosts, owner: owner) == .unknown)
        }
    }

    @Test func aPromptFoundIsReportedEvenBesideAWindowThatCannotBeTold() {
        let found = Watch.prompts(in: [window(9), window(2)], hosts: hosts, owner: owner)
        #expect(found == .showing([PermissionPromptWindow(host: "com.apple.UserNotificationCenter", processIdentifier: 2, frame: frame)]))
    }

    @Test func eachProcessIsAskedForOnce() {
        var asked: [Int32] = []
        _ = Watch.prompts(in: [window(1), window(1), window(9), window(9), window(2)], hosts: hosts) { pid in
            asked.append(pid)
            return owner(pid)
        }
        #expect(asked == [1, 9, 2])
    }

    @Test func aWindowListEntryIsReadAsTheWindowServerWritesIt() {
        let entry: [String: Any] = [
            kCGWindowOwnerPID as String: 77, kCGWindowAlpha as String: 1.0,
            kCGWindowBounds as String: ["X": 800, "Y": 300, "Width": 260, "Height": 300],
        ]
        #expect(Window(entry) == window(77))
        #expect(Window([:]) == window(nil, frame: nil, alpha: nil))
    }

    @Test func thisProcessIsNamedByItsExecutable() {
        // Reads this test process only: no window, no input.
        let own = Watch.owner(of: getpid())
        #expect(own?.executableName?.isEmpty == false)
        #expect(Watch.owner(of: getpid()) == own)
    }

    // MARK: A prompt's words

    @Test func thePromptsFirstTextsAreItsWords() {
        // An alert as CFUserNotification describes one: a header, a message, buttons.
        let alert = Node(
            role: "AXWindow",
            children: [
                Node(role: "AXImage"),
                Node(role: "AXGroup", children: [.text("“Notes” would like to access the camera."), .text("  Needed to scan. \n")]),
                .button("Don’t Allow"), .button("Allow"),
            ]
        )
        #expect(Watch.words(in: alert) == "“Notes” would like to access the camera.\nNeeded to scan.")
    }

    @Test func aPromptWithoutTextOrAnAnswerHasNoWords() {
        #expect(Watch.words(in: Node(role: "AXWindow", children: [.button("OK"), .text("  "), .text(nil)])) == nil)
        let silent = Node(role: "AXWindow", children: [Node(role: "AXGroup", answers: false), .text("Too late")])
        #expect(Watch.words(in: silent) == nil)
    }

    @Test func aPromptsWordsAreKeptShort() {
        let many = Node(role: "AXWindow", children: (1...9).map { .text("Line \($0)") })
        #expect(Watch.words(in: many) == "Line 1\nLine 2\nLine 3")
        let long = Node(role: "AXWindow", children: [.text(String(repeating: "a", count: 2000))])
        #expect(Watch.words(in: long)?.count == Watch.longestWords)
        var deep = Node.text("Deep")
        for _ in 0...Watch.wordsDepth { deep = Node(role: "AXGroup", children: [deep]) }
        #expect(Watch.words(in: Node(role: "AXWindow", children: [deep])) == nil)
    }
}
