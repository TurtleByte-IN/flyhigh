import CoreGraphics
import Foundation

/// A rectangle of whole pixels of a frame, origin at the frame's top left.
public struct PixelRect: Sendable, Hashable, Codable {
    public var x: Int
    public var y: Int
    public var width: Int
    public var height: Int

    public init(x: Int, y: Int, width: Int, height: Int) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    /// The smallest whole-pixel rectangle that covers `rect`, cut to a frame of `frameWidth` by
    /// `frameHeight` pixels. `nil` when nothing of `rect` lies inside the frame.
    public init?(covering rect: CGRect, frameWidth: Int, frameHeight: Int) {
        guard !rect.isNull, !rect.isInfinite, rect.width > 0, rect.height > 0 else { return nil }
        let left = max(0, Int(rect.minX.rounded(.down)))
        let top = max(0, Int(rect.minY.rounded(.down)))
        let right = min(frameWidth, Int(rect.maxX.rounded(.up)))
        let bottom = min(frameHeight, Int(rect.maxY.rounded(.up)))
        guard right > left, bottom > top else { return nil }
        self.init(x: left, y: top, width: right - left, height: bottom - top)
    }

    public func union(_ other: PixelRect) -> PixelRect {
        let left = min(x, other.x)
        let top = min(y, other.y)
        return PixelRect(
            x: left,
            y: top,
            width: max(x + width, other.x + other.width) - left,
            height: max(y + height, other.y + other.height) - top
        )
    }
}

/// Where a frame's pixels are on the screen. The one place that turns a picture coordinate into a
/// screen point and back: a model answers in the pixels of the picture it was sent, and input is
/// posted in screen points.
///
/// Screen points are global display coordinates: origin at the top left of the main display.
public struct FrameGeometry: Sendable, Equatable, Codable {
    /// The display the frame shows (a `CGDirectDisplayID`).
    public let displayID: UInt32
    public let pixelWidth: Int
    public let pixelHeight: Int
    /// The part of the screen the frame shows, in screen points.
    public let screenRect: CGRect
    /// The display's own pixels per point: 2 on a Retina display. The frame is usually smaller
    /// than the display, so this is not the frame's pixels per point.
    public let displayScale: Double

    public init(displayID: UInt32, pixelWidth: Int, pixelHeight: Int, screenRect: CGRect, displayScale: Double) {
        self.displayID = displayID
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.screenRect = screenRect
        self.displayScale = displayScale
    }

    /// Screen points covered by one frame pixel, across and down. The two differ by a hair when
    /// the frame's size was rounded to whole pixels.
    public var pointsPerPixel: CGSize {
        CGSize(width: screenRect.width / CGFloat(pixelWidth), height: screenRect.height / CGFloat(pixelHeight))
    }

    /// The screen point at the centre of the whole pixel `x`,`y`: where to click for a model that
    /// answered with that pixel.
    public func screenPoint(x: Int, y: Int) -> CGPoint {
        screenPoint(at: CGPoint(x: CGFloat(x) + 0.5, y: CGFloat(y) + 0.5))
    }

    /// The screen point of a position in the frame measured in pixels from its top left corner,
    /// fractions allowed: 0,0 is the corner itself, not the first pixel's centre.
    public func screenPoint(at position: CGPoint) -> CGPoint {
        let scale = pointsPerPixel
        return CGPoint(x: screenRect.minX + position.x * scale.width, y: screenRect.minY + position.y * scale.height)
    }

    /// The position in the frame, in pixels from its top left corner, of a screen point.
    public func position(ofScreenPoint point: CGPoint) -> CGPoint {
        let scale = pointsPerPixel
        return CGPoint(x: (point.x - screenRect.minX) / scale.width, y: (point.y - screenRect.minY) / scale.height)
    }

    /// The whole pixel that holds a screen point, or `nil` when the point is outside the frame.
    public func pixel(atScreenPoint point: CGPoint) -> (x: Int, y: Int)? {
        let position = position(ofScreenPoint: point)
        let x = Int(position.x.rounded(.down))
        let y = Int(position.y.rounded(.down))
        guard x >= 0, y >= 0, x < pixelWidth, y < pixelHeight else { return nil }
        return (x, y)
    }

    /// Every pixel a rectangle of screen points touches, or `nil` when it lies outside the frame.
    public func pixelRect(coveringScreenRect rect: CGRect) -> PixelRect? {
        let origin = position(ofScreenPoint: rect.origin)
        let scale = pointsPerPixel
        return PixelRect(
            covering: CGRect(x: origin.x, y: origin.y, width: rect.width / scale.width, height: rect.height / scale.height),
            frameWidth: pixelWidth,
            frameHeight: pixelHeight
        )
    }

    /// The screen points a rectangle of pixels covers.
    public func screenRect(of pixels: PixelRect) -> CGRect {
        let scale = pointsPerPixel
        return CGRect(
            x: screenRect.minX + CGFloat(pixels.x) * scale.width,
            y: screenRect.minY + CGFloat(pixels.y) * scale.height,
            width: CGFloat(pixels.width) * scale.width,
            height: CGFloat(pixels.height) * scale.height
        )
    }

    /// The size of the picture of a `nativeWidth` by `nativeHeight` display whose long edge is at
    /// most `longEdge` pixels. Never larger than the display, and even both ways: the picture is
    /// stored with colour at half resolution, which needs whole pairs of pixels.
    public static func fittedSize(nativeWidth: Int, nativeHeight: Int, longEdge: Int) -> (width: Int, height: Int) {
        let scale = min(1, Double(max(longEdge, 2)) / Double(max(nativeWidth, nativeHeight, 1)))
        func fit(_ native: Int) -> Int {
            let scaled = Int((Double(native) * scale).rounded())
            return max(2, scaled - scaled % 2)
        }
        return (fit(nativeWidth), fit(nativeHeight))
    }
}
