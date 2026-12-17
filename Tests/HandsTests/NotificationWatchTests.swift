import CoreGraphics
import Testing

@testable import Hands

private typealias Watch = NotificationWatch

/// An accessibility tree that is not an app.
private struct Node: NotificationNode {
    var subrole: String?
    var frame: CGRect?
    var children: [Node] = []
    var answers = true

    var notificationFacts: (subrole: String?, frame: CGRect?, children: [Node])? {
        answers ? (subrole, frame, children) : nil
    }

    init(_ subrole: String? = nil, _ frame: CGRect? = CGRect(x: 0, y: 0, width: 10, height: 10), _ children: [Node] = [], answers: Bool = true) {
        self.subrole = subrole
        self.frame = frame
        self.children = children
        self.answers = answers
    }
}

// Notification Center's windows as the virtual Mac showed them through accessibility, macOS
// 26.6.2, 18 December 2026: subroles and frames as read, texts left out (they are not used).

/// The three widgets of a new desktop, each a window of its own: window, hosting view, the
/// widget (identifier `widget-local:…`, no subrole), its content.
private let widgets: [Node] = [
    CGRect(x: 8, y: 218, width: 360, height: 180), CGRect(x: 188, y: 38, width: 180, height: 180),
    CGRect(x: 8, y: 38, width: 180, height: 180),
].map { frame in
    Node("AXUnknown", frame, [Node("AXHostingView", frame, [Node(nil, frame.insetBy(dx: 8, dy: 8), [Node(nil), Node(nil)])])])
}

private let screen = CGRect(x: 0, y: 0, width: 1024, height: 768)
private let column = CGRect(x: 272, y: 0, width: 752, height: 688)

/// The window titled "Notification Center", which appears while a notification shows: window,
/// hosting view, group, scroll area, then the notifications, each holding a title and a body.
private func center(_ notifications: [Node]) -> Node {
    Node(
        "AXSystemDialog", screen,
        [
            Node(
                "AXHostingView", screen,
                [
                    Node(nil, column, [Node(nil, column, notifications)]),
                    // `widgets-overlay-view`, empty.
                    Node(nil, CGRect(x: 512, y: 384, width: 0, height: 0)),
                ]
            )
        ]
    )
}

private func notification(_ subrole: String, height: CGFloat, y: CGFloat = 46) -> Node {
    Node(subrole, CGRect(x: 664, y: y, width: 344, height: height), [Node(nil), Node(nil)])
}

/// "“Raiser” Notifications. Notifications may include alerts, sounds, and icon badges.", with
/// the actions Allow and Don't Allow.
private let asksToNotify = notification("AXNotificationCenterAlert", height: 73)
/// "App Background Activity. “true” can run in the background. You can manage background
/// activity in Login Items & Extensions."
private let backgroundItem = notification("AXNotificationCenterAlert", height: 89)
/// "Ordinary title. An ordinary body", posted with AppleScript's `display notification`.
private let posted = notification("AXNotificationCenterBanner", height: 57)

@Suite struct NotificationWatchTests {
    @Test func aDesktopOfWidgetsShowsNoNotification() {
        #expect(Watch.notifications(in: widgets) == .none)
        #expect(Watch.notifications(in: [Node]()) == .none)
        #expect(Watch.notifications(in: [center([])] + widgets) == .none)
    }

    @Test func theQuestionWhetherAnAppMayNotifyMayAskForAPermission() {
        let found = Watch.notifications(in: [center([asksToNotify])] + widgets)
        #expect(found == .showing([ShownNotification(kind: .mayAskPermission, frame: CGRect(x: 664, y: 46, width: 344, height: 73))]))
    }

    @Test func theNoticeOfABackgroundItemMayAskForAPermission() {
        let found = Watch.notifications(in: [center([backgroundItem])] + widgets)
        #expect(found == .showing([ShownNotification(kind: .mayAskPermission, frame: CGRect(x: 664, y: 46, width: 344, height: 89))]))
    }

    @Test func aNotificationAnAppPostedIsOrdinary() {
        let found = Watch.notifications(in: [center([posted])] + widgets)
        #expect(found == .showing([ShownNotification(kind: .ordinary, frame: CGRect(x: 664, y: 46, width: 344, height: 57))]))
    }

    @Test func aKindOfNotificationNotSeenBeforeMayAsk() {
        // Not captured: any other subrole of Notification Center's counts as doubtful.
        let found = Watch.notifications(in: [center([notification("AXNotificationCenterAlertStack", height: 80)])])
        guard case .showing(let notifications) = found else {
            Issue.record("\(found)")
            return
        }
        #expect(notifications.map(\.kind) == [.mayAskPermission])
    }

    @Test func everyNotificationOnScreenIsReportedAndItsInsideIsNotRead() {
        let inner = Node("AXNotificationCenterBanner", nil, [Node(nil, nil, answers: false)])
        var outer = notification("AXNotificationCenterAlert", height: 73, y: 111)
        outer.children = [inner]
        let found = Watch.notifications(in: [center([posted, outer])])
        guard case .showing(let notifications) = found else {
            Issue.record("\(found)")
            return
        }
        #expect(notifications.map(\.kind) == [.ordinary, .mayAskPermission])
    }

    // MARK: When it cannot be told

    @Test func aTreeThatDoesNotAnswerIsUnknown() {
        #expect(Watch.notifications(in: [Node(nil, screen, answers: false)]) == .unknown)
        let silentColumn = center([posted, Node(nil, nil, answers: false)])
        #expect(Watch.notifications(in: widgets + [silentColumn]) == .unknown)
    }

    @Test func aNotificationWithoutAPlaceIsUnknown() {
        #expect(Watch.notifications(in: [center([Node("AXNotificationCenterAlert", nil)])]) == .unknown)
    }

    @Test func aTreeWithoutEndIsUnknown() {
        let many = Node(nil, screen, (0...Watch.mostElements).map { _ in Node(nil) })
        #expect(Watch.notifications(in: [many, center([asksToNotify])]) == .unknown)
        // Deeper than notifications sit is not read, and is no reason to give up.
        var deep = asksToNotify
        for _ in 0...Watch.deepest { deep = Node(nil, screen, [deep]) }
        #expect(Watch.notifications(in: [deep]) == .none)
    }

    // MARK: What a point lands on

    @Test func aPointLandsOnTheNotificationUnderIt() {
        let both = Watch.notifications(in: [center([posted, notification("AXNotificationCenterAlert", height: 73, y: 111)])])
        #expect(both.landing(at: CGPoint(x: 836, y: 74)) == .ordinary)
        #expect(both.landing(at: CGPoint(x: 836, y: 147)) == .mayAskPermission)
        // A widget, and the empty desktop.
        #expect(both.landing(at: CGPoint(x: 98, y: 128)) == .noNotification)
        #expect(both.landing(at: CGPoint(x: 500, y: 600)) == .noNotification)
        #expect(both.mostDoubtful == .mayAskPermission)
    }

    @Test func whereTwoOverlapTheDoubtfulOneCounts() {
        let overlapping = NotificationsShowing.showing([
            ShownNotification(kind: .ordinary, frame: CGRect(x: 0, y: 0, width: 100, height: 100)),
            ShownNotification(kind: .mayAskPermission, frame: CGRect(x: 50, y: 50, width: 100, height: 100)),
        ])
        #expect(overlapping.landing(at: CGPoint(x: 75, y: 75)) == .mayAskPermission)
        #expect(overlapping.landing(at: CGPoint(x: 25, y: 25)) == .ordinary)
    }

    @Test func withoutAReadingEveryPointIsUnknown() {
        #expect(NotificationsShowing.unknown.landing(at: .zero) == .unknown)
        #expect(NotificationsShowing.unknown.mostDoubtful == .unknown)
        #expect(NotificationsShowing.none.landing(at: .zero) == .noNotification)
        #expect(NotificationsShowing.none.mostDoubtful == .noNotification)
        let ordinary = NotificationsShowing.showing([ShownNotification(kind: .ordinary, frame: screen)])
        #expect(ordinary.mostDoubtful == .ordinary)
    }
}
