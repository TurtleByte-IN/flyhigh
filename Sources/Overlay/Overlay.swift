import CoreGraphics

/// FlyHigh's own pointer and the drawings it puts over the screen.
///
/// Interface only: nothing is drawn yet. Points are in global display coordinates: origin at the
/// top left of the main display, in points.

/// The name a model gives a drawing, so it can replace or remove it later.
public struct DrawingID: Sendable, Hashable, Codable, RawRepresentable, ExpressibleByStringLiteral {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public init(stringLiteral value: String) {
        self.init(rawValue: value)
    }
}

public enum Drawing: Sendable, Equatable {
    case line(id: DrawingID, from: CGPoint, to: CGPoint)
    case circle(id: DrawingID, center: CGPoint, radius: CGFloat)
    case arc(id: DrawingID, center: CGPoint, radius: CGFloat, startDegrees: CGFloat, endDegrees: CGFloat)
    case polyline(id: DrawingID, points: [CGPoint])
    case label(id: DrawingID, at: CGPoint, text: String)
    /// A glass panel behind other drawings.
    case platter(id: DrawingID, frame: CGRect)

    public var id: DrawingID {
        switch self {
        case .line(let id, _, _), .circle(let id, _, _), .arc(let id, _, _, _, _),
             .polyline(let id, _), .label(let id, _, _), .platter(let id, _):
            id
        }
    }
}

/// The surface above every app where the pointer and drawings appear.
@MainActor
public protocol OverlaySurface {
    /// Shows a drawing, replacing any drawing with the same id.
    func show(_ drawing: Drawing)
    func remove(_ id: DrawingID)
    func removeAll()
    func movePointer(to point: CGPoint)
}
