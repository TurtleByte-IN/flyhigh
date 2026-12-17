import CoreGraphics
import Testing

@testable import Hands

// The permission prompts as the virtual Mac showed them, macOS 26.6.2, 18 December 2026: each
// prompt's entry in the window server's list and its accessibility tree, written down from
// what `make vm-test` raised (Scripts/vm-checks/permission-prompts). They keep the cases
// covered where no virtual Mac runs. "Raiser" is the app that asked.

private typealias Watch = PermissionPromptWatch
private typealias Window = PermissionPromptWatch.ScreenWindow

/// What Safety hands in (`PermissionPrompts.hostNames`): every process by bundle identifier and
/// by executable, lowercased. Written out because Hands does not know Safety.
private let hosts: Set<String> = [
    "com.apple.usernotificationcenter", "usernotificationcenter",
    "com.apple.tcc.authorizationpromptservice", "authorizationpromptservice",
    "com.apple.accessibility.universalaccessauthwarn", "universalaccessauthwarn",
    "com.apple.corelocationagent", "corelocationagent",
    "com.apple.securityagent", "securityagent",
    "com.apple.localauthentication.uiagent", "coreautha",
    "com.apple.coreservices.uiagent", "coreservicesuiagent",
]

/// The processes with a window on screen, by the process identifiers they had.
private let owners: [Int32: Watch.Owner] = [
    390: Watch.Owner(bundleIdentifier: "com.apple.controlcenter", executableName: "ControlCenter"),
    201: Watch.Owner(bundleIdentifier: nil, executableName: "WindowServer"),
    388: Watch.Owner(bundleIdentifier: "com.apple.dock", executableName: "Dock"),
    453: Watch.Owner(bundleIdentifier: "com.apple.notificationcenterui", executableName: "NotificationCenter"),
    393: Watch.Owner(bundleIdentifier: "com.apple.finder", executableName: "Finder"),
    768: Watch.Owner(bundleIdentifier: "com.apple.UserNotificationCenter", executableName: "UserNotificationCenter"),
    965: Watch.Owner(
        bundleIdentifier: "com.apple.accessibility.universalAccessAuthWarn", executableName: "universalAccessAuthWarn"
    ),
    402: Watch.Owner(bundleIdentifier: "com.apple.CoreLocationAgent", executableName: "CoreLocationAgent"),
    2455: Watch.Owner(bundleIdentifier: "com.apple.SecurityAgent", executableName: "SecurityAgent"),
    2393: Watch.Owner(bundleIdentifier: "com.apple.LocalAuthentication.UIAgent", executableName: "coreautha"),
    371: Watch.Owner(bundleIdentifier: "com.apple.coreservices.uiagent", executableName: "CoreServicesUIAgent"),
]

private func window(_ pid: Int32, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, alpha: Double = 1) -> Window {
    Window(processIdentifier: pid, frame: CGRect(x: x, y: y, width: width, height: height), alpha: alpha)
}

/// A new desktop with nothing asked: the menu bar's items, the Dock, the three widgets, the
/// Finder's desktop and the wallpaper.
private let desktop: [Window] = [
    window(390, 796, 0, 32, 30), window(390, 828, 0, 42, 30), window(390, 870, 0, 154, 30),
    window(201, 0, 0, 1024, 30), window(388, 0, 0, 1024, 768),
    window(453, 8, 218, 360, 180), window(453, 188, 38, 180, 180), window(453, 8, 38, 180, 180),
    window(201, 0, 0, 1024, 65), window(393, 0, 0, 1024, 768), window(388, 0, 0, 1024, 768),
    window(201, 0, 0, 1024, 768),
]

/// An accessibility tree that is not an app.
private struct Node: PromptNode {
    var role: String?
    var text: String?
    var children: [Node] = []

    var roleAndText: (role: String?, text: String?)? { (role, text) }
    var promptChildren: [Node] { children }

    static func text(_ text: String) -> Node { Node(role: "AXStaticText", text: text) }
    static let image = Node(role: "AXImage")
    static let button = Node(role: "AXButton")
    static func field(_ value: String) -> Node { Node(role: "AXTextField", text: value) }
    static func window(_ children: [Node]) -> Node { Node(role: "AXWindow", children: children) }
}

@Suite struct CapturedPromptTests {
    @Test func aDesktopWithNothingAskedShowsNoPrompt() {
        #expect(Watch.prompts(in: desktop, hosts: hosts) { owners[$0] } == .none)
    }

    /// Each prompt's window, and the process the list expects to own it.
    @Test(arguments: [
        // Camera, microphone, automation, contacts, reminders, Bluetooth, the local network.
        (768, 382, 118, 260, 218, "com.apple.UserNotificationCenter"),
        // Calendars and photos: one button more.
        (768, 382, 118, 260, 252, "com.apple.UserNotificationCenter"),
        // Screen recording, input monitoring, accessibility, posting events.
        (965, 281, 155, 461, 181, "com.apple.accessibility.universalAccessAuthWarn"),
        (402, 382, 145, 260, 218, "com.apple.CoreLocationAgent"),
        // An administrator's password.
        (2455, 382, 122, 260, 312, "com.apple.SecurityAgent"),
        // The password, where the Mac has no Touch ID.
        (2393, 382, 126, 260, 296, "com.apple.LocalAuthentication.UIAgent"),
        // An app from the internet, opened the first time.
        (371, 382, 142, 260, 232, "com.apple.coreservices.uiagent"),
    ])
    func eachPromptIsReportedWithItsProcess(_ seen: (pid: Int, x: Int, y: Int, width: Int, height: Int, host: String)) {
        let prompt = window(Int32(seen.pid), CGFloat(seen.x), CGFloat(seen.y), CGFloat(seen.width), CGFloat(seen.height))
        let found = Watch.prompts(in: [prompt] + desktop, hosts: hosts) { owners[$0] }
        #expect(found == .showing([
            PermissionPromptWindow(host: seen.host, processIdentifier: Int32(seen.pid), frame: prompt.frame!)
        ]))
    }

    @Test func aPromptIsReportedWhileItStillGrowsIntoPlace() {
        // The microphone's alert a moment after it was raised: small and a third opaque.
        let growing = window(768, 470, 192, 84, 70, alpha: 0.3331538438796997)
        guard case .showing(let windows) = Watch.prompts(in: [growing] + desktop, hosts: hosts, owner: { owners[$0] })
        else {
            Issue.record("a growing prompt was not reported")
            return
        }
        #expect(windows.map(\.host) == ["com.apple.UserNotificationCenter"])
    }

    @Test func twoPromptsAtOnceAreBothReported() {
        // Location and the first opening of an app were on screen together.
        let both = [window(402, 382, 145, 260, 218), window(371, 382, 142, 260, 232)] + desktop
        guard case .showing(let windows) = Watch.prompts(in: both, hosts: hosts, owner: { owners[$0] }) else {
            Issue.record("two prompts were not reported")
            return
        }
        #expect(windows.map(\.host) == ["com.apple.CoreLocationAgent", "com.apple.coreservices.uiagent"])
    }

    // MARK: Their words

    @Test func aSystemAlertsWordsAreItsQuestionAndTheAppsReason() {
        // The camera's alert: an image, two texts, Help, Don't Allow, Allow.
        let alert = Node.window([
            .image, .text("“Raiser” would like to access the Camera."), .text("check"), .button, .button, .button,
        ])
        #expect(Watch.words(in: alert) == "“Raiser” would like to access the Camera.\ncheck")
    }

    @Test func theWarningWindowsWordsAreItsQuestionAndWhereToGrantIt() {
        // Screen recording, asked by universalAccessAuthWarn: its title comes last, as a text.
        let warning = Node.window([
            .image, .image,
            .text("“Raiser” would like to record this computer’s screen and audio."),
            .text("Grant access to this application in Privacy & Security settings, located in System Settings."),
            .button, .button, .button, .text("Screen Recording"),
        ])
        #expect(
            Watch.words(in: warning)
                == "“Raiser” would like to record this computer’s screen and audio.\n"
                + "Grant access to this application in Privacy & Security settings, located in System Settings.\n"
                + "Screen Recording"
        )
    }

    @Test func aPasswordWindowsWordsLeaveItsFieldsOut() {
        // SecurityAgent: who asks, what for, what to do, then the name and the password.
        let password = Node.window([
            .image, .text("osascript"), .text("osascript wants to make changes."),
            .text("Enter your password to allow this."), .field("Managed via Tart"), .field(""), .button, .button,
        ])
        #expect(
            Watch.words(in: password)
                == "osascript\nosascript wants to make changes.\nEnter your password to allow this."
        )
    }

    @Test func theFirstOpeningsWordsAreItsQuestion() {
        let firstOpen = Node.window([
            .image, .text("“Q” is an app created by the app Safari. Are you sure you want to open it?"),
            .text("Safari created this file today at 6:48 PM."), .button, .button, .button,
        ])
        #expect(
            Watch.words(in: firstOpen)
                == "“Q” is an app created by the app Safari. Are you sure you want to open it?\n"
                + "Safari created this file today at 6:48 PM."
        )
    }
}
