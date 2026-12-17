import AppKit
import Clocks
import CoreGraphics
import Foundation
import Testing

@testable import Hands

/// An accessibility tree that is not an app.
private struct Node: PartNode {
    var role: String?
    var identifier: String?
    var children: [Node] = []
    var selected: [Node]?
    var answers = true

    var roleAndIdentifier: (role: String?, identifier: String?)? { answers ? (role, identifier) : nil }
    var selectedRows: [Node]? { selected }

    static func group(_ children: Node...) -> Node { Node(role: "AXGroup", children: children) }

    static func row(_ identifier: String?) -> Node {
        Node(role: "AXRow", children: [Node(role: "AXCell", children: [Node(role: "AXButton", identifier: identifier)])])
    }
}

private let layout = PartLayout.systemSettings

/// System Settings' window as read on macOS 27.2.1: window, group, split group, group, scroll
/// area, outline; the page's content beside it.
private func settingsWindow(
    selected: [String?], navigator: String = "com.apple.settings.sidebar.collectionView", role: String = "AXOutline"
) -> Node {
    let pages = ["com.apple.settings.general", "com.apple.settings.appearance", "com.apple.settings.privacyAndSecurity"]
    let outline = Node(
        role: role, identifier: navigator, children: [Node.group()] + pages.map(Node.row),
        selected: selected.map(Node.row)
    )
    let sidebar = Node.group(Node(role: "AXScrollArea", children: [outline]))
    let content = Node.group(Node(role: "AXScrollArea", children: [Node(role: "AXButton", identifier: "Dark")]))
    return Node(
        role: "AXWindow", identifier: "Main",
        children: [.group(Node(role: "AXSplitGroup", children: [sidebar, Node(role: "AXSplitter"), content]))]
    )
}

/// System Settings' window as read on macOS 26.6.2: the sidebar outline has no identifier and
/// sits in the first group of the split group; each row names its page with a static text in
/// its cell. The page beside it holds a list of its own.
private func settingsWindow26(selected: [String?], holder: String = "main, SidebarNavigationSplitView") -> Node {
    func row(_ identifier: String?) -> Node {
        Node(role: "AXRow", children: [Node(role: "AXCell", children: [Node(role: "AXStaticText", identifier: identifier)])])
    }
    let pages = [
        "com.apple.systempreferences.GeneralSettings", "com.apple.Appearance-Settings.extension",
        "com.apple.settings.PrivacySecurity.extension",
    ]
    let outline = Node(role: "AXOutline", children: pages.map(row), selected: selected.map(row))
    let sidebar = Node.group(Node(role: "AXScrollArea", children: [outline]))
    let search = Node.group(Node(role: "AXTextField"))
    let pageList = Node(role: "AXOutline", children: [row("page.list")], selected: [row("page.list")])
    let content = Node.group(Node.group(Node(role: "AXScrollArea", children: [pageList])))
    let split = Node(role: "AXSplitGroup", identifier: holder, children: [sidebar, search, Node(role: "AXSplitter"), content])
    return Node(role: "AXWindow", identifier: "main", children: [.group(split)])
}

@Suite struct AppPartsTests {
    @Test func thePartShowingIsTheIdentifierInTheSelectedSidebarRow() {
        for page in ["com.apple.settings.appearance", "com.apple.settings.privacyAndSecurity"] {
            #expect(AppParts.showing(inWindow: settingsWindow(selected: [page]), layout: layout) == .known(page))
        }
    }

    @Test func aTableOrAListOfPagesIsReadTheSameWay() {
        for role in ["AXTable", "AXList"] {
            let window = settingsWindow(selected: ["com.apple.settings.general"], role: role)
            #expect(AppParts.showing(inWindow: window, layout: layout) == .known("com.apple.settings.general"))
        }
    }

    @Test func anUnknownLayoutIsNotKnown() {
        // A later macOS that names its sidebar differently, or has none.
        let renamed = settingsWindow(selected: ["com.apple.settings.appearance"], navigator: "sidebar.v2")
        #expect(AppParts.showing(inWindow: renamed, layout: layout) == .unknown)
        #expect(AppParts.showing(inWindow: Node(role: "AXWindow"), layout: layout) == .unknown)
        // An identifier on something that is not a list of pages does not count.
        let group = settingsWindow(selected: ["com.apple.settings.appearance"], role: "AXGroup")
        #expect(AppParts.showing(inWindow: group, layout: layout) == .unknown)
    }

    @Test func noSelectedRowSeveralOrOneWithoutAnIdentifierIsNotKnown() {
        #expect(AppParts.showing(inWindow: settingsWindow(selected: []), layout: layout) == .unknown)
        let two = settingsWindow(selected: ["com.apple.settings.general", "com.apple.settings.appearance"])
        #expect(AppParts.showing(inWindow: two, layout: layout) == .unknown)
        #expect(AppParts.showing(inWindow: settingsWindow(selected: [nil]), layout: layout) == .unknown)
        #expect(AppParts.showing(inWindow: settingsWindow(selected: [""]), layout: layout) == .unknown)
        var unsupported = settingsWindow(selected: [])
        unsupported.children[0].children[0].children[0].children[0].children[0].selected = nil
        #expect(AppParts.showing(inWindow: unsupported, layout: layout) == .unknown)
    }

    @Test func anAppThatDoesNotAnswerIsNotKnown() {
        var window = settingsWindow(selected: ["com.apple.settings.appearance"])
        window.children[0].answers = false
        #expect(AppParts.showing(inWindow: window, layout: layout) == .unknown)
    }

    @Test func theSearchForTheListOfPagesIsBounded() {
        // Buried deeper than any window is looked into.
        var deep = settingsWindow(selected: ["com.apple.settings.appearance"])
        for _ in 0..<AppParts.navigatorDepth { deep = Node(role: "AXGroup", children: [deep]) }
        #expect(AppParts.showing(inWindow: deep, layout: layout) == .unknown)
        // Behind more elements than are read.
        let crowd = (0..<AppParts.navigatorSearchLimit).map { _ in Node(role: "AXButton") }
        let late = Node(role: "AXWindow", children: crowd + [settingsWindow(selected: ["com.apple.settings.appearance"])])
        #expect(AppParts.showing(inWindow: late, layout: layout) == .unknown)
    }

    @Test func anAppWhosePartsAreNotToldApartIsAWholeApp() {
        #expect(AppParts.showing(processIdentifier: 1, bundleIdentifier: "com.apple.Safari") == .wholeApp)
        #expect(AppParts.showing(processIdentifier: 1, bundleIdentifier: nil) == .wholeApp)
        #expect(PartLayout.layout(for: "COM.APPLE.SYSTEMPREFERENCES") == .systemSettings)
    }

    @Test func onlyAKnownPartHasAnIdentifierForSafety() {
        #expect(ShowingPart.known("com.apple.settings.appearance").identifier == "com.apple.settings.appearance")
        #expect(ShowingPart.unknown.identifier == nil)
        #expect(ShowingPart.wholeApp.identifier == nil)
    }

    @Test func aRowOpensWhatTheControlInsideItOpens() {
        let rowFrame = CGRect(x: 0, y: 100, width: 200, height: 30)
        var elements = [
            ScannedElement(key: "row", role: "row", name: "Privacy & Security", frame: rowFrame),
            ScannedElement(
                key: "button", role: "button", name: "Privacy & Security",
                frame: rowFrame.insetBy(dx: 8, dy: 2), opensPart: "com.apple.settings.privacyAndSecurity"
            ),
            ScannedElement(key: "other row", role: "row", name: "General", frame: rowFrame.offsetBy(dx: 0, dy: 30)),
            ScannedElement(key: "content", role: "button", name: "Dark", frame: CGRect(x: 300, y: 100, width: 60, height: 30)),
        ]
        AppParts.spreadToRows(&elements)
        #expect(elements.map(\.opensPart) == [
            "com.apple.settings.privacyAndSecurity", "com.apple.settings.privacyAndSecurity", nil, nil,
        ])
    }

    @Test func onMacOS26ThePageIsTheIdentifierInTheSelectedRowOfTheFirstListInTheSplitView() {
        for page in ["com.apple.Appearance-Settings.extension", "com.apple.settings.PrivacySecurity.extension"] {
            #expect(AppParts.showing(inWindow: settingsWindow26(selected: [page]), layout: layout) == .known(page))
        }
        // Search results listed: no row selected, or one without an identifier.
        #expect(AppParts.showing(inWindow: settingsWindow26(selected: []), layout: layout) == .unknown)
        #expect(AppParts.showing(inWindow: settingsWindow26(selected: [nil]), layout: layout) == .unknown)
        // Without the split view's identifier, no list counts: not the page's own list either.
        let renamed = settingsWindow26(selected: ["com.apple.Appearance-Settings.extension"], holder: "other")
        #expect(AppParts.showing(inWindow: renamed, layout: layout) == .unknown)
    }
}

@Suite struct MapPartTests {
    private func at(_ milliseconds: UInt64) -> Instant { Instant(nanoseconds: milliseconds * 1_000_000) }
    private let frame = CGRect(x: 10, y: 10, width: 80, height: 20)

    @Test func thePartIsNotKnownUntilAWalkTellsAndAChangeOfPartIsAChangeOfTheMap() {
        var store = MapStore<String>()
        #expect(store.snapshot().part == .unknown)
        #expect(MapSnapshot.empty.part == .unknown)
        let before = store.version
        store.setPart(.known("com.apple.settings.appearance"))
        #expect(store.snapshot().part == .known("com.apple.settings.appearance"))
        #expect(store.version == before + 1)
        store.setPart(.known("com.apple.settings.appearance"))
        #expect(store.version == before + 1)
        store.setPart(.known("com.apple.settings.privacyAndSecurity"))
        #expect(store.snapshot().version == before + 2)
    }

    @Test func whatAnElementOpensComesFromTheWalkAndOutlivesARereadOfTheElement() {
        var store = MapStore<String>()
        let opener = ScannedElement(key: "a", role: "button", name: "Privacy & Security", frame: frame, opensPart: "privacy")
        store.replaceAll([opener], at: at(1))
        #expect(store.snapshot().elements[0].opensPart == "privacy")

        // One element read again carries no part of its own.
        store.update(ScannedElement(key: "a", role: "button", name: "Privacy & Security", frame: frame), at: at(2))
        #expect(store.snapshot().elements[0].opensPart == "privacy")

        // The next walk finds it outside the list of pages.
        store.replaceAll([ScannedElement(key: "a", role: "button", name: "Privacy & Security", frame: frame)], at: at(3))
        #expect(store.snapshot().elements[0].opensPart == nil)
    }
}

/// Reads the real System Settings, which must be running. It reads only: nothing is clicked,
/// typed or brought forward. Opt-in, because it needs the Accessibility grant of whoever runs
/// it: `FLYHIGH_SETTINGS_CHECK=1 swift test --filter SystemSettingsPart`.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["FLYHIGH_SETTINGS_CHECK"] == "1"))
struct SystemSettingsPartCheck {
    @Test func thePartShowingAndTheRowThatOpensPrivacyAndSecurityAreFound() async throws {
        let app = try #require(
            NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.systempreferences").first,
            "open System Settings first"
        )
        let fresh = AppParts.showing(processIdentifier: app.processIdentifier, bundleIdentifier: app.bundleIdentifier)
        let identifier = try #require(fresh.identifier, "the page showing could not be told")
        #expect(identifier.hasPrefix("com.apple."))
        print("System Settings shows \(identifier)")
        var reads: [Double] = []
        for _ in 0..<20 {
            let began = Instant.now
            _ = AppParts.showing(processIdentifier: app.processIdentifier, bundleIdentifier: app.bundleIdentifier)
            reads.append(Instant.now.milliseconds(since: began))
        }
        reads.sort()
        print(String(format: "reading the part: p50 %.1f ms, max %.1f ms over 20 reads", reads[9], reads[19]))

        let map = LiveMap()
        map.follow(processIdentifier: app.processIdentifier)
        let snapshot = await map.refreshed()
        map.stop()
        #expect(snapshot.part == fresh)
        #expect(map.showingPartNow() == fresh)
        let openers = snapshot.elements.filter { $0.opensPart == "com.apple.settings.privacyAndSecurity" }
        #expect(openers.contains { $0.role == "button" })
        #expect(openers.contains { $0.role == "row" })
        if let expected = ProcessInfo.processInfo.environment["FLYHIGH_SETTINGS_EXPECT"] {
            #expect(identifier == expected)
        }
    }
}
