import CoreGraphics
import Testing

@testable import Capture

/// Window lists as the window server gave them in the virtual Mac (macOS 26.6.2), with the
/// Screen Recording permission and after it was removed.
private func window(_ owner: String, pid: pid_t, name: String?) -> [String: Any] {
    var window: [String: Any] = [kCGWindowOwnerName as String: owner, kCGWindowOwnerPID as String: pid]
    if let name { window[kCGWindowName as String] = name }
    return window
}

private let own: pid_t = 500

@Test func otherAppsWindowNamesMeanTheScreenCanBeRead() {
    let granted = [
        window("Dock", pid: 10, name: "Dock"), window("Window Server", pid: 11, name: "Menubar"),
        window("Finder", pid: 12, name: ""), window("TextEdit", pid: 13, name: "Untitled"),
    ]
    #expect(ScreenRecordingPermission.namesVisible(in: granted, ownProcess: own) == true)
}

@Test func onlyTheDocksAndTheWindowServersNamesMeanItWasTakenAway() {
    let removed = [
        window("Dock", pid: 10, name: "Dock"), window("Window Server", pid: 11, name: "Menubar"),
        window("Finder", pid: 12, name: nil), window("TextEdit", pid: 13, name: nil),
        window("FlyHigh", pid: own, name: "FlyHigh Setup"),
    ]
    #expect(ScreenRecordingPermission.namesVisible(in: removed, ownProcess: own) == false)
}

@Test func aListWithNoOtherAppCannotTell() {
    let alone = [window("Dock", pid: 10, name: "Dock"), window("FlyHigh", pid: own, name: "FlyHigh Setup")]
    #expect(ScreenRecordingPermission.namesVisible(in: alone, ownProcess: own) == nil)
}
