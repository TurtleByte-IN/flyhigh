import CoreGraphics

/// Coordinates in drawings are global desktop points, top left of the main display.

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
    case line(id: DrawingID, from: CGPoint, to: CGPoint, paint: Paint = .init())
    case circle(id: DrawingID, center: CGPoint, radius: CGFloat, paint: Paint = .init())
    case arc(id: DrawingID, center: CGPoint, radius: CGFloat, startDegrees: CGFloat, endDegrees: CGFloat, paint: Paint = .init())
    case polyline(id: DrawingID, points: [CGPoint], paint: Paint = .init())
    case box(id: DrawingID, frame: CGRect, paint: Paint = .init())
    case label(id: DrawingID, at: CGPoint, text: String, style: Lettering = .init())
    case platter(id: DrawingID, frame: CGRect, tint: Ink? = nil, radius: CGFloat = 12)

    public var id: DrawingID {
        switch self {
        case .line(let id, _, _, _), .circle(let id, _, _, _), .arc(let id, _, _, _, _, _),
             .polyline(let id, _, _), .box(let id, _, _), .label(let id, _, _, _), .platter(let id, _, _, _):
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
