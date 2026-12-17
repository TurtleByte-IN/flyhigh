import AppKit

extension Ink {
    var color: NSColor {
        switch self {
        case .rgba(let bits):
            func component(_ shift: Int) -> CGFloat { CGFloat((bits >> shift) & 255) / 255 }
            return NSColor(srgbRed: component(24), green: component(16), blue: component(8), alpha: component(0))
        }
    }
}

extension Lettering {
    @MainActor func attributed(_ text: String, answer: Bool) -> NSAttributedString {
        let styles: [Style: NSFont.TextStyle] = [
            .largetitle: .largeTitle, .title1: .title1, .title2: .title2, .title3: .title3,
            .headline: .headline, .callout: .callout, .subheadline: .subheadline,
            .footnote: .footnote, .caption1: .caption1, .caption2: .caption2,
        ]
        let base = style.flatMap { styles[$0] }.map { NSFont.preferredFont(forTextStyle: $0) }
            ?? NSFont.systemFont(ofSize: size ?? (answer ? 14 : 13))
        var face = font.flatMap { NSFont(name: $0, size: base.pointSize) } ?? base
        if emphasized { face = NSFontManager.shared.convert(face, toHaveTrait: .boldFontMask) }
        let foreground = color?.color ?? (answer ? NSColor.labelColor : .white)
        let result = NSMutableAttributedString(string: text, attributes: [.font: face, .foregroundColor: foreground])
        guard !answer else { return result }
        for match in text.matches(of: /\[\[sf:([a-zA-Z0-9.\-]+)\]\]/).reversed() {
            let name = String(match.1)
            guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: name) else { continue }
            let attachment = NSTextAttachment()
            attachment.image = symbol.withSymbolConfiguration(.init(paletteColors: [foreground]))
            attachment.bounds = CGRect(x: 0, y: face.descender, width: face.pointSize, height: face.pointSize)
            result.replaceCharacters(in: NSRange(match.range, in: text), with: NSAttributedString(attachment: attachment))
        }
        return result
    }
}

extension Drawing {
    var anchor: CGPoint? {
        switch self {
        case .line(_, let p, _, _), .circle(_, let p, _, _), .arc(_, let p, _, _, _, _), .label(_, let p, _, _): p
        case .polyline(_, let points, _): points.first
        case .platter(_, let frame, _, _), .box(_, let frame, _): frame.origin
        }
    }
}

/// A mark keeps the coordinate system of its original display. AppKit maps its bounds
/// into the new display frame, including non-uniform resolution changes.
@MainActor
final class Mark: NSView {
    override var isFlipped: Bool { true }
    let id: DrawingID
    private var path: NSBezierPath?
    private var paint = Paint()
    private var pick: CGPath?
    private(set) var area = CGRect.zero
    private(set) var glass = false
    private(set) var spoken: String?
    private var endpoint: CGPoint?
    var dismissCenter: CGPoint { endpoint ?? CGPoint(x: area.maxX, y: area.minY) }
    private var material: (view: NSView, tint: NSColor?, solid: Bool)?

    init(_ drawing: Drawing, display: CGRect, answer: Bool = false) {
        id = drawing.id
        super.init(frame: CGRect(origin: .zero, size: display.size))
        bounds = display
        switch drawing {
        case .label(_, let point, let text, let style):
            let content = style.attributed(text, answer: answer)
            let inset: CGFloat = answer ? 12 : 4
            let maxWidth = display.width * 0.6 - 24
            let field = NSTextField(wrappingLabelWithString: text)
            field.attributedStringValue = content
            field.preferredMaxLayoutWidth = maxWidth
            let size = field.fittingSize
            area = CGRect(origin: point, size: CGSize(width: ceil(size.width) + 24, height: ceil(size.height) + 2 * inset))
            if answer {
                area.origin = CGPoint(x: display.maxX - display.width * 0.06 - area.width, y: display.minY + display.height * 0.16)
            }
            area.origin.x = max(display.minX, min(area.minX, display.maxX - area.width))
            area.origin.y = max(display.minY, min(area.minY, display.maxY - area.height))
            let background = panel(radius: answer ? 12 : 10, tint: answer ? nil : .current, solid: !answer)
            field.frame = background.bounds.insetBy(dx: 12, dy: inset)
            field.setAccessibilityLabel(text)
            background.addSubview(field)
            spoken = text
        case .platter(_, let rect, let tint, let radius):
            area = rect
            glass = true
            _ = panel(radius: radius, tint: tint?.color, solid: false)
        case .line(_, let a, let b, let style):
            let line = NSBezierPath()
            line.move(to: a); line.line(to: b)
            stroke(line, style)
            endpoint = b
        case .polyline(_, let points, let style):
            let line = NSBezierPath()
            if let first = points.first { line.move(to: first) }
            for point in points.dropFirst() { line.line(to: point) }
            stroke(line, style)
            endpoint = points.last
        case .box(_, let rect, let style):
            stroke(NSBezierPath(roundedRect: rect, xRadius: 8, yRadius: 8), style)
        case .circle(_, let center, let radius, let style):
            stroke(NSBezierPath(ovalIn: CGRect(x: center.x-radius, y: center.y-radius, width: 2*radius, height: 2*radius)), style)
            endpoint = CGPoint(x: center.x + radius / sqrt(2), y: center.y - radius / sqrt(2))
        case .arc(_, let center, let radius, let start, let end, let style):
            let arc = NSBezierPath()
            arc.appendArc(withCenter: center, radius: radius, startAngle: start.truncatingRemainder(dividingBy: 360),
                          endAngle: start.truncatingRemainder(dividingBy: 360) + min(360, max(-360, end-start)), clockwise: end < start)
            stroke(arc, style)
            endpoint = arc.currentPoint
        }
    }

    required init?(coder: NSCoder) { nil }

    private func panel(radius: CGFloat, tint: NSColor?, solid: Bool) -> NSView {
        if !solid {
            let blur = NSVisualEffectView(frame: area)
            blur.blendingMode = .behindWindow
            blur.material = .popover
            blur.state = .active
            blur.wantsLayer = true
            blur.layer?.cornerRadius = radius
            blur.layer?.masksToBounds = true
            addSubview(blur)
        }
        // AppKit owns the effect layer. Put the ink and text on a separate surface.
        let view = NSView(frame: area)
        view.wantsLayer = true
        view.layer?.cornerRadius = radius
        view.layer?.masksToBounds = true
        material = (view, tint, solid)
        addSubview(view)
        updateMaterial()
        return view
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateMaterial()
    }

    func updateMaterial() {
        guard let (view, tint, solid) = material else { return }
        let opaque = solid || NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let color = tint ?? (dark ? NSColor(srgbRed: 36/255, green: 38/255, blue: 43/255, alpha: 1) : .white)
        view.layer?.backgroundColor = color.withAlphaComponent(opaque ? 1 : (glass ? color.alphaComponent * 0.8 : 0.94)).cgColor
        view.layer?.borderWidth = solid ? 0 : (NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? 2 : 1)
        view.layer?.borderColor = NSColor.separatorColor.cgColor
    }

    func updateVisibility(fields: [CGRect]?, desktop: CGRect) {
        guard let parent = superview else { isHidden = true; return }
        let rect = parent.convert(area.insetBy(dx: -5, dy: -5), from: self)
            .offsetBy(dx: desktop.minX, dy: desktop.minY)
        isHidden = fields?.contains { $0.intersects(rect) } ?? true
    }

    private func stroke(_ shape: NSBezierPath, _ style: Paint) {
        paint = style
        shape.lineWidth = style.width
        shape.lineJoinStyle = .round
        shape.lineCapStyle = .round
        path = shape
        pick = shape.cgPath.copy(strokingWithWidth: style.width + 16, lineCap: .round, lineJoin: .round, miterLimit: 1)
        area = shape.bounds.insetBy(dx: -style.width/2, dy: -style.width/2)
    }

    func containsMark(_ local: CGPoint) -> Bool {
        let point = convert(local, from: superview)
        if let pick { return pick.contains(point) || (paint.fill != nil && path?.contains(point) == true) }
        return area.contains(point)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let path else { return }
        if let fill = paint.fill { fill.color.setFill(); path.fill() }
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let stroke = paint.stroke?.color ?? (dark ? .lavender : .current)
        NSGraphicsContext.current?.cgContext.setShadow(offset: CGSize(width: 0, height: -1), blur: 1, color: NSColor.white.cgColor)
        if contrast {
            (dark ? NSColor.black : .white).setStroke()
            path.lineWidth = paint.width + 4
            path.stroke()
        }
        stroke.setStroke()
        path.lineWidth = paint.width
        path.stroke()
    }
}
