import CoreGraphics
import Foundation
import Testing

@testable import Hands

/// Which app the live map starts on, and that a turn reads the map of the app it follows
/// (FLY-69: a task begun while FlyHigh's own window was in front was sent an empty map).
struct LiveMapFollowTests {
    private static func window(_ pid: pid_t, layer: Int = 0, alpha: Double = 1, width: CGFloat = 400) -> [String: Any] {
        [
            kCGWindowOwnerPID as String: pid, kCGWindowLayer as String: layer, kCGWindowAlpha as String: alpha,
            kCGWindowBounds as String: ["X": CGFloat(10), "Y": CGFloat(10), "Width": width, "Height": CGFloat(300)],
        ]
    }

    /// The window server's list as the virtual Mac gave it with FlyHigh's setup in front,
    /// where the fixture's window floats (layer 3) above setup's.
    @Test func theAppSeenFirstIsTheTopmostAppWindowThatIsNotFlyHighs() {
        let own: pid_t = 100, notAnApp: pid_t = 200, fixture: pid_t = 300, finder: pid_t = 400
        let windows = [
            Self.window(own, layer: 25),  // the command bar
            Self.window(500, layer: 25),  // Control Center's menu bar items
            Self.window(500, layer: 24),  // the menu bar
            Self.window(383, layer: 20),  // the Dock
            Self.window(600, alpha: 0),  // cannot be seen
            Self.window(700, width: 0),
            Self.window(notAnApp, layer: 3),
            Self.window(fixture, layer: 3),
            Self.window(own),  // setup, in front
            Self.window(finder),
            Self.window(442, layer: -2_147_483_601),  // a desktop widget
        ]
        let seen = LiveMap.appSeenFirst(in: windows, own: own, isApp: { $0 != notAnApp })
        #expect(seen == fixture)
    }

    @Test func noAppIsSeenWhenOnlyFlyHighShowsAWindow() {
        let own: pid_t = 100
        let windows = [Self.window(own), Self.window(500, layer: 24), Self.window(383, layer: 20), Self.window(442, layer: -20)]
        #expect(LiveMap.appSeenFirst(in: windows, own: own, isApp: { _ in true }) == nil)
    }

    @Test func aTurnReadsTheMapOfTheAppJustFollowed() async {
        let map = LiveMap()
        defer { map.stop() }
        map.follow(processIdentifier: getpid())
        #expect(await map.snapshotOfFollowedApp().app?.processIdentifier == getpid())
        // An app that is not running is still the one followed: its map is empty, not the
        // last app's.
        map.follow(processIdentifier: 99_999)
        #expect(await map.snapshotOfFollowedApp().app?.processIdentifier == 99_999)
    }
}
