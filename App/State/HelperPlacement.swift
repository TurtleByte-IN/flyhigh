import CoreGraphics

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
