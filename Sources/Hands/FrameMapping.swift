import Clocks
import CoreGraphics

/// How the pixels of one frame sent to the model lie on the screen. Capture publishes what this
/// holds; the loop hands it to Hands with each reply.
public struct FrameMapping: Sendable, Equatable {
    public var pixelWidth: Int
    public var pixelHeight: Int
    /// The part of the screen the frame shows, in global display coordinates (points, origin at
    /// the top left of the main display).
    public var displayFrame: CGRect
    /// When the frame was captured. A command that points at something which changed after
    /// this moment is stale.
    public var capturedAt: Instant

    public init(pixelWidth: Int, pixelHeight: Int, displayFrame: CGRect, capturedAt: Instant) {
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.displayFrame = displayFrame
        self.capturedAt = capturedAt
    }

    /// Screen points per frame pixel.
    public var pointsPerPixel: CGSize {
        CGSize(
            width: displayFrame.width / CGFloat(max(pixelWidth, 1)),
            height: displayFrame.height / CGFloat(max(pixelHeight, 1))
        )
    }

    public func contains(pixel: (x: Int, y: Int)) -> Bool {
        (0..<pixelWidth).contains(pixel.x) && (0..<pixelHeight).contains(pixel.y)
    }

    /// The screen point at the middle of a frame pixel.
    public func point(forPixel pixel: (x: Int, y: Int)) -> CGPoint {
        let scale = pointsPerPixel
        return CGPoint(
            x: displayFrame.minX + (CGFloat(pixel.x) + 0.5) * scale.width,
            y: displayFrame.minY + (CGFloat(pixel.y) + 0.5) * scale.height
        )
    }

    /// A screen rectangle in whole frame pixels, cut to the frame. `nil` when none of it shows.
    public func pixelRect(for rect: CGRect) -> (x: Int, y: Int, width: Int, height: Int)? {
        let visible = rect.intersection(displayFrame)
        guard !visible.isNull, visible.width > 0, visible.height > 0 else { return nil }
        let scale = pointsPerPixel
        let minX = Int(((visible.minX - displayFrame.minX) / scale.width).rounded())
        let minY = Int(((visible.minY - displayFrame.minY) / scale.height).rounded())
        let maxX = Int(((visible.maxX - displayFrame.minX) / scale.width).rounded())
        let maxY = Int(((visible.maxY - displayFrame.minY) / scale.height).rounded())
        guard maxX > minX, maxY > minY else { return nil }
        return (minX, minY, maxX - minX, maxY - minY)
    }
}
