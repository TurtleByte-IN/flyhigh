import Foundation

public protocol DrawingFrame: Sendable {
    var pixelWidth: Int { get }
    var pixelHeight: Int { get }
    var pointsPerPixel: CGSize { get }
    func screenPoint(x: Int, y: Int) -> CGPoint
}

public enum Ink: Sendable, Equatable {
    case rgba(UInt32)

    init(_ word: Substring) throws {
        if let value = Self.names[word.lowercased()] { self = .rgba(value); return }
        let hex = word.dropFirst()
        guard word.first == "#", hex.count == 6 || hex.count == 8, hex.allSatisfy(\.isHexDigit),
              let value = UInt32(hex, radix: 16) else { throw DrawingError.color }
        self = .rgba(hex.count == 6 ? value << 8 | 255 : value)
    }

    private static let names: [String: UInt32] = [
        "red": 0xff0000ff, "green": 0x008000ff, "blue": 0x0000ffff, "indigo": 0x4841bbff,
        "yellow": 0xffff00ff, "orange": 0xffa500ff, "pink": 0xffc0cbff, "purple": 0x800080ff,
        "cyan": 0x00ffffff, "magenta": 0xff00ffff, "black": 0x000000ff, "white": 0xffffffff,
        "gray": 0x808080ff, "grey": 0x808080ff, "teal": 0x008080ff, "brown": 0xa52a2aff,
        "transparent": 0, "clear": 0, "lime": 0x00ff00ff, "navy": 0x000080ff,
    ]
}

public struct Paint: Sendable, Equatable {
    public var stroke: Ink?, fill: Ink?
    public var width: CGFloat = 3
    public init() {}
}

public struct Lettering: Sendable, Equatable {
    public enum Style: String, Sendable {
        case largetitle, title1, title2, title3, headline, callout, subheadline, footnote, caption1, caption2
    }
    public var color: Ink?, style: Style?, font: String?, size: CGFloat?
    public var emphasized = false
    public init() {}
}

public enum DrawingError: Error, Equatable {
    case syntax, coordinate, unknownElement, emptyShape, color, option, size, style, missingText
}

public enum DrawingCommand: Sendable, Equatable {
    case draw(Drawing), clear
}

public struct DrawingParser: Sendable {
    private let frame: any DrawingFrame
    private let elements: [String: (Int, Int)]

    /// Use the frame and element centres sent on this turn, never the latest frame.
    public init(frame: any DrawingFrame, elements: [String: (Int, Int)] = [:]) {
        self.frame = frame
        self.elements = elements
    }

    private func point(_ parts: inout ArraySlice<Substring>) throws -> CGPoint {
        guard let first = parts.popFirst() else { throw DrawingError.coordinate }
        let x: Int, y: Int
        if first.hasPrefix("#") {
            guard let pair = elements[String(first.dropFirst())] else { throw DrawingError.unknownElement }
            (x, y) = pair
        } else {
            guard let a = Int(first), let next = parts.popFirst(), let b = Int(next) else { throw DrawingError.coordinate }
            (x, y) = (a, b)
        }
        guard (0..<frame.pixelWidth).contains(x), (0..<frame.pixelHeight).contains(y) else { throw DrawingError.coordinate }
        return frame.screenPoint(x: x, y: y)
    }

    public func parse(_ line: String) throws -> DrawingCommand {
        guard !line.contains(where: \.isNewline) else { throw DrawingError.syntax }
        var rest = line[...]
        func token() throws -> Substring {
            rest = rest.drop(while: \.isWhitespace)
            let word = rest.prefix { !$0.isWhitespace }
            guard !word.isEmpty else { throw DrawingError.syntax }
            rest = rest[word.endIndex...].drop(while: \.isWhitespace)
            return word
        }
        let verb = try token()
        if verb == "clear" && rest.isEmpty { return .clear }
        guard ["line", "box", "circle", "arc", "polyline", "label", "platter"].contains(verb) else { throw DrawingError.syntax }
        // A one-number size (a radius, a width, a font size) is read on the scale across the
        // frame. Frame pixels are square, so it is the same either way; Gemini Live 1, which
        // writes on 0 to 1000 across and down, wrote its sizes on the scale across (FLY-47).
        let scale = frame.pointsPerPixel.width
        func number(_ word: Substring?) throws -> CGFloat {
            guard let word, let n = Double(word), n.isFinite else { throw DrawingError.size }
            return CGFloat(n)
        }
        func size(_ word: Substring?, zero: Bool = false) throws -> CGFloat {
            let n = try number(word) * scale
            guard n.isFinite, n <= CGFloat(Int32.max), n > 0 || (zero && n == 0) else { throw DrawingError.size }
            return n
        }
        var parts = try token().split(separator: ",", omittingEmptySubsequences: false)[...]
        let a = try point(&parts)
        var b = a, radius: CGFloat = 12, start: CGFloat = 0, end: CGFloat = 0
        var points: [CGPoint] = []
        switch verb {
        case "line", "box", "platter":
            b = try point(&parts)
            guard verb == "line" ? a != b : (b.x > a.x && b.y > a.y) else { throw DrawingError.emptyShape }
        case "circle", "arc":
            radius = try size(parts.popFirst())
            if verb == "arc" {
                start = try number(parts.popFirst())
                end = try number(parts.popFirst())
                guard start != end else { throw DrawingError.emptyShape }
            }
        case "polyline":
            points.append(a)
            while !rest.isEmpty {
                let word = rest.prefix { !$0.isWhitespace }
                guard word.contains(",") || (word.first == "#" && elements[String(word.dropFirst())] != nil) else { break }
                var pair = try token().split(separator: ",", omittingEmptySubsequences: false)[...]
                points.append(try point(&pair))
                guard pair.isEmpty else { throw DrawingError.coordinate }
            }
            guard points.contains(where: { $0 != a }) else { throw DrawingError.emptyShape }
        default: break
        }
        guard parts.isEmpty else { throw DrawingError.coordinate }

        var paint = Paint(), lettering = Lettering(), tint: Ink?, name: DrawingID?
        var seen = Set<Substring>()
        let shape = verb != "label" && verb != "platter"
        while !rest.isEmpty && rest.first != ":" {
            let key = try token()
            guard seen.insert(key).inserted else { throw DrawingError.option }
            switch key {
            case "id": name = DrawingID(rawValue: String(try token()))
            case "stroke" where shape: paint.stroke = try Ink(token())
            case "fill" where verb == "box" || verb == "circle": paint.fill = try Ink(token())
            case "width" where shape: paint.width = try size(token())
            case "tint" where verb == "platter": tint = try Ink(token())
            case "radius" where verb == "platter": radius = try size(token(), zero: true)
            case "style" where verb == "label" && lettering.size == nil:
                guard let style = Lettering.Style(rawValue: String(try token())) else { throw DrawingError.style }
                lettering.style = style
            case "size" where verb == "label" && lettering.style == nil: lettering.size = try size(token())
            case "emphasized" where verb == "label": lettering.emphasized = true
            case "font" where verb == "label":
                guard rest.first == "\"", let quote = rest.dropFirst().firstIndex(of: "\"") else { throw DrawingError.style }
                let font = rest.dropFirst()[..<quote]
                rest = rest[quote...].dropFirst()
                guard !font.isEmpty, rest.first?.isWhitespace != false else { throw DrawingError.style }
                lettering.font = String(font)
                rest = rest.drop(while: \.isWhitespace)
            default:
                guard seen.count == 1, verb != "platter" else { throw DrawingError.option }
                if shape { paint.stroke = try Ink(key) } else { lettering.color = try Ink(key) }
            }
        }
        guard verb == "label" || rest.isEmpty else { throw DrawingError.syntax }
        let id = name ?? DrawingID(rawValue: UUID().uuidString)
        let rect = CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y)
        switch verb {
        case "line": return .draw(.line(id: id, from: a, to: b, paint: paint))
        case "circle": return .draw(.circle(id: id, center: a, radius: radius, paint: paint))
        case "arc": return .draw(.arc(id: id, center: a, radius: radius, startDegrees: start, endDegrees: end, paint: paint))
        case "polyline": return .draw(.polyline(id: id, points: points, paint: paint))
        case "box": return .draw(.box(id: id, frame: rect, paint: paint))
        case "platter": return .draw(.platter(id: id, frame: rect, tint: tint, radius: radius))
        default:
            let text = rest.dropFirst().drop(while: \.isWhitespace)
            guard !text.isEmpty else { throw DrawingError.missingText }
            return .draw(.label(id: id, at: a, text: String(text), style: lettering))
        }
    }
}
