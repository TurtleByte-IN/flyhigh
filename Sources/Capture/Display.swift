import CoreGraphics

/// A connected display.
public struct Display: Sendable, Equatable {
    /// The display's `CGDirectDisplayID`.
    public let id: UInt32
    /// Where the display is, in screen points: global display coordinates, origin at the top
    /// left of the main display.
    public let frame: CGRect
    /// The display's pixels per point.
    public let scale: Double
    public let isMain: Bool

    /// Every display in use, the main one first.
    public static var all: [Display] {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return [] }
        let main = CGMainDisplayID()
        return ids.prefix(Int(count)).map { id in
            let frame = CGDisplayBounds(id)
            let pixels = CGDisplayCopyDisplayMode(id).map { Double($0.pixelWidth) } ?? Double(frame.width)
            return Display(id: id, frame: frame, scale: pixels / Double(max(frame.width, 1)), isMain: id == main)
        }
        .sorted { $0.isMain && !$1.isMain }
    }

    /// The display that holds a screen point, such as the pointer's position: the display the
    /// user works on.
    public static func containing(_ point: CGPoint) -> Display? {
        all.first { $0.frame.contains(point) }
    }
}
