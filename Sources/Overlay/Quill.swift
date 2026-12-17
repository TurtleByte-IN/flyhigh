import AppKit

public struct OverlaySettings: Codable, Equatable, Sendable {
    public enum Speed: String, Codable, Sendable { case deliberate, balanced, fast }
    public var speed: Speed = .balanced
    public init() {}

    private static let key = "flyhigh.overlay.settings"
    public static func load(from defaults: UserDefaults = .standard) -> Self {
        guard let data = defaults.data(forKey: key), let value = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return value
    }
    public func save(to defaults: UserDefaults = .standard) throws {
        defaults.set(try JSONEncoder().encode(self), forKey: Self.key)
    }
}

public enum PointerEvent: Sendable {
    case moved(CGPoint), pressed(CGPoint), released(CGPoint), dragging(CGPoint)
    /// Already interpolated by Hands at the user's chosen speed.
    case sampledMove(CGPoint)
    case waiting, paused, hidden
}

/// A producer posts input first. No UI work or animation completion on the producer's executor.
public protocol PointerSink: Sendable {
    func posted(_ event: PointerEvent)
}

struct Motion {
    enum State { case rest, moving, clicking, waiting, paused }
    var state = State.rest
    var origin: CGPoint
    var target: CGPoint
    var began: TimeInterval
    var duration: TimeInterval = 0

    func position(at now: TimeInterval) -> CGPoint {
        guard state == .moving, duration > 0 else { return target }
        let t = min(1, max(0, (now - began) / duration))
        let fraction = Self.ease(t)
        return CGPoint(x: origin.x + (target.x - origin.x) * fraction, y: origin.y + (target.y - origin.y) * fraction)
    }

    func lean(at now: TimeInterval, reduced: Bool) -> CGFloat {
        guard !reduced, duration > 0, now > began, now < began + duration else { return 0 }
        let degrees: CGFloat = state == .clicking ? 5 : 4
        return degrees * .pi / 180 * sin(.pi * (now - began) / duration)
    }

    // Invert the x component of the prototype's cubic Bezier, then sample y.
    static func ease(_ x: Double, first: Double = 0.42) -> Double {
        if x <= 0 || x >= 1 { return x }
        var lo = 0.0, hi = 1.0
        for _ in 0..<16 {
            let u = (lo + hi) / 2
            let value = 3*u*(1-u)*((1-u)*first + u*0.58) + u*u*u
            if value < x { lo = u } else { hi = u }
        }
        let u = (lo + hi) / 2
        return u*u*(3 - 2*u)
    }

    mutating func update(_ event: PointerEvent, at now: TimeInterval, speed: OverlaySettings.Speed, reduced: Bool) {
        origin = position(at: now)
        began = now
        duration = 0
        switch event {
        case .moved(let point):
            target = point
            state = .rest
            if !reduced && origin != target {
                state = .moving
                duration = speed == .deliberate ? 1.8 : (speed == .balanced ? 1.2 : 0.6)
            }
        case .pressed(let point), .released(let point):
            target = point
            state = .clicking
            duration = 1.1
        case .sampledMove(let point), .dragging(let point): target = point; state = .rest
        case .waiting: state = .waiting
        case .paused: target = origin; state = .paused
        case .hidden: state = .rest
        }
    }
}

extension NSColor {
    static let current = NSColor(srgbRed: 72/255, green: 65/255, blue: 187/255, alpha: 1)
    static let lavender = NSColor(srgbRed: 171/255, green: 170/255, blue: 1, alpha: 1)
}

@MainActor
final class Quill: NSView {
    override var isFlipped: Bool { true }
    var state = Motion.State.rest
    var elapsed = 0.0
    var lean: CGFloat = 0
    private static let feather: NSBezierPath = {
        // The shaft end (4,52) is the action point. The plume rises to its right.
        let angle = -22 * CGFloat.pi / 180
        let c = cos(angle) / 3, s = sin(angle) / 3
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: (x-4)*c - (y-52)*s, y: (x-4)*s + (y-52)*c)
        }
        let path = CGMutablePath()
        path.move(to: p(4,52))
        path.addQuadCurve(to: p(59,6), control: p(5,14))
        path.addLine(to: p(53,24)); path.addLine(to: p(34,30)); path.addLine(to: p(49,30))
        path.addQuadCurve(to: p(36,43), control: p(45,39))
        path.addLine(to: p(21,45)); path.addLine(to: p(31,49))
        path.addQuadCurve(to: p(10,54), control: p(21,55))
        path.addLine(to: p(39,24)); path.closeSubpath()
        let result = NSBezierPath(cgPath: path)
        result.lineJoinStyle = .round
        result.windingRule = .evenOdd
        return result
    }()

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        context.translateBy(x: bounds.midX, y: bounds.midY)
        if lean != 0 { context.rotate(by: lean) }
        if state == .paused && !contrast { context.setAlpha(0.58) }
        let path = Self.feather
        context.setShadow(offset: CGSize(width: 0, height: -1), blur: 1, color: NSColor.black.withAlphaComponent(0.34).cgColor)
        NSColor.white.setStroke()
        path.lineWidth = contrast ? 4 : 8/3
        path.stroke()
        NSColor.current.setFill()
        path.fill()
        switch state {
        case .clicking:
            context.setShadow(offset: .zero, blur: 0, color: nil)
            let progress = Motion.ease(min(1, elapsed / 1.1), first: 0)
            NSColor(srgbRed: 37/255, green: 28/255, blue: 135/255, alpha: 1 - progress).setFill()
            path.fill()
        case .waiting:
            context.setShadow(offset: .zero, blur: 0, color: nil)
            path.addClip()
            NSColor.lavender.setStroke()
            context.setLineDash(phase: -elapsed * 13 * .pi, lengths: [4, 4])
            context.setLineWidth(8/3)
            context.addPath(path.cgPath)
            context.strokePath()
        case .paused:
            let badge = NSBezierPath(ovalIn: CGRect(x: 8, y: -25, width: 12, height: 12))
            badge.fill(); badge.stroke()
            NSColor.white.setFill()
            for x in [11, 15] { NSRect(x: x, y: -22, width: 2, height: 6).fill() }
        case .rest, .moving:
            break
        }
    }
}
