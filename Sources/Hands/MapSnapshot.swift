import Clocks
import Commands
import CoreGraphics

/// One actionable element of the front app.
public struct MapElement: Sendable, Equatable {
    /// Stable while the element lives, and never given to another element.
    public let id: ElementID
    /// A short word: `button`, `field`, `menuitem`, …
    public var role: String
    public var name: String
    /// In global display coordinates: points, origin at the top left of the main display.
    public var frame: CGRect
    public var isSecure: Bool
    public var isDisabled: Bool
    public var isFocused: Bool
    /// When the element appeared or last changed in role, name, frame, secure or disabled.
    /// Focus moving does not count: FlyHigh's own click moves it.
    public var changedAt: Instant
    /// Where the element sits: open menus first, then sheets and dialogs, the focused window,
    /// the menu bar, other windows.
    public var layer: MapLayer
    /// The part of the app this element opens, by the app's own identifier for it: a row of
    /// System Settings' sidebar opens its page. `nil` for an element not known to open one.
    /// What `Safety.ProposedAction.opensPart` takes.
    public var opensPart: String?

    /// Whether the model would be shown the same element: everything but focus and time.
    public func looksLike(_ other: MapElement) -> Bool {
        role == other.role && name == other.name && isSecure == other.isSecure
            && isDisabled == other.isDisabled && frame.isClose(to: other.frame)
    }
}

public enum MapLayer: Int, Sendable, Comparable, CaseIterable {
    case menu, dialog, focusedWindow, menuBar, otherWindow

    public static func < (lhs: MapLayer, rhs: MapLayer) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// The app a map describes.
public struct MappedApp: Sendable, Equatable {
    public let processIdentifier: Int32
    public let bundleIdentifier: String?
    public let name: String?
}

/// The live map at one moment.
public struct MapSnapshot: Sendable, Equatable {
    public let app: MappedApp?
    /// Most useful first: by layer, then top to bottom, left to right.
    public let elements: [MapElement]
    /// Goes up with every change.
    public let version: UInt64
    /// `true` when the app stopped answering or the walk hit a limit; some elements are missing.
    public let isPartial: Bool
    /// Which part of the app was showing at the last walk. `LiveMap.showingPartNow()` reads it
    /// from the app again.
    public let part: ShowingPart
    /// Where elements disappeared lately, so a command pointing there can be told it is stale.
    let removals: [Removal]
    /// When the app began to be mapped: the front app changed then, and so did every point.
    let since: Instant

    struct Removal: Sendable, Equatable {
        let frame: CGRect
        let at: Instant
    }

    public static let empty = MapSnapshot(
        app: nil, elements: [], version: 0, isPartial: false, part: .unknown, removals: [],
        since: Instant(nanoseconds: 0)
    )

    public func element(_ id: ElementID) -> MapElement? {
        elements.first { $0.id == id }
    }

    /// The element a click at `point` would land on: the smallest one there, in the topmost layer.
    public func element(at point: CGPoint) -> MapElement? {
        var best: MapElement?
        for element in elements where element.frame.contains(point) {
            guard let current = best else {
                best = element
                continue
            }
            if element.layer < current.layer
                || (element.layer == current.layer && element.frame.area < current.frame.area) {
                best = element
            }
        }
        return best
    }

    /// When what is at `point` last changed: an element there appeared, changed or went away.
    public func lastChange(at point: CGPoint) -> Instant? {
        var latest: Instant? = since.nanoseconds == 0 ? nil : since
        func note(_ instant: Instant) {
            if latest.map({ instant > $0 }) ?? true { latest = instant }
        }
        for element in elements where element.frame.contains(point) { note(element.changedAt) }
        for removal in removals where removal.frame.contains(point) { note(removal.at) }
        return latest
    }

    /// The rectangles of password fields, for Capture to mask.
    public var secureFrames: [CGRect] {
        elements.filter(\.isSecure).map(\.frame)
    }

    /// The map as the model is given it, one element per line:
    /// `#ID role "name" X,Y,W,H [secure] [disabled] [focused]`, in pixels of the frame.
    /// Elements outside the frame are left out, and at most `limit` lines are written.
    public func lines(in mapping: FrameMapping, limit: Int = 150) -> [String] {
        var lines: [String] = []
        for element in elements {
            guard lines.count < limit else { break }
            guard let rect = mapping.pixelRect(for: element.frame) else { continue }
            lines.append(Self.line(
                id: element.id, role: element.role, name: element.name, pixels: rect, isSecure: element.isSecure,
                isDisabled: element.isDisabled, isFocused: element.isFocused
            ))
        }
        return lines
    }

    /// One line of the map as the model is given it. Anything that shows the model a map of
    /// its own (the practice sample in setup) writes its lines with this, so the two agree.
    public static func line(
        id: ElementID, role: String, name: String, pixels rect: (x: Int, y: Int, width: Int, height: Int),
        isSecure: Bool = false, isDisabled: Bool = false, isFocused: Bool = false
    ) -> String {
        var line = "\(id) \(role) \"\(quoted(name))\" \(rect.x),\(rect.y),\(rect.width),\(rect.height)"
        if isSecure { line += " secure" }
        if isDisabled { line += " disabled" }
        if isFocused { line += " focused" }
        return line
    }

    static let longestName = 60

    /// A name on one line, inside double quotes: line breaks become spaces, double quotes
    /// single ones, and a long name is cut.
    static func quoted(_ name: String) -> String {
        var result = ""
        var count = 0
        for character in name {
            guard count < longestName else {
                result.append("…")
                break
            }
            if character.isNewline || character == "\t" {
                result.append(" ")
            } else if character == "\"" {
                result.append("'")
            } else {
                result.append(character)
            }
            count += 1
        }
        return result
    }
}

extension CGRect {
    var area: CGFloat { width * height }

    /// Within a point on every side: accessibility frames come back with rounding noise.
    func isClose(to other: CGRect) -> Bool {
        abs(minX - other.minX) <= 1 && abs(minY - other.minY) <= 1
            && abs(width - other.width) <= 1 && abs(height - other.height) <= 1
    }

    var center: CGPoint { CGPoint(x: midX, y: midY) }
}
