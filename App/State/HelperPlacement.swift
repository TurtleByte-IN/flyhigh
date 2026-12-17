import CoreGraphics

/// System Settings may still be launching when the first sample arrives.
struct SettingsVisit {
    private var appeared = false

    enum GrantAction { case wait, returnToSetup, closeAndReturn }

    func onGrant(requested: Bool, granted: Bool, launchedHere: Bool, windows: Int) -> GrantAction {
        guard requested && granted else { return .wait }
        return launchedHere && windows == 1 ? .closeAndReturn : .returnToSetup
    }

    mutating func finished(windowVisible: Bool, elapsed: Double) -> Bool {
        if windowVisible { appeared = true }
        return !windowVisible && (appeared || elapsed >= 5)
    }
}

enum HelperPlacement {
    static func frame(beside window: CGRect, in desktop: CGRect) -> CGRect {
        let width = min(300, desktop.width)
        let height = min(300, desktop.height)
        let right = window.maxX + 16
        let left = window.minX - width - 16
        let x = right + width <= desktop.maxX ? right : left
        return CGRect(x: max(desktop.minX, min(x, desktop.maxX - width)),
                      y: max(desktop.minY, min(window.maxY, desktop.maxY) - height),
                      width: width, height: height)
    }
}
