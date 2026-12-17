import CoreGraphics

struct ShellResize {
    static let welcome = CGSize(width: 640, height: 470)
    static let steps = CGSize(width: 600, height: 704)
    static let settings = CGSize(width: 792, height: 592)
    let from: CGRect
    let to: CGSize
    let duration: Double

    init(from: CGRect, to: CGSize, reduced: Bool) {
        self.from = from
        self.to = to
        let distance = hypot(to.width - from.width, to.height - from.height)
        let full = hypot(Self.steps.width - Self.welcome.width, Self.steps.height - Self.welcome.height)
        duration = reduced || distance == 0 ? 0 : 0.72 * min(1, max(0.25, distance / full))
    }

    func frame(at elapsed: Double) -> CGRect {
        if elapsed >= duration { return centered(to) }
        if elapsed <= 0 { return from }
        // Invert the time axis of the approved cubic Bézier (.45, 0, .55, 1).
        let time = elapsed / duration
        var low = 0.0, high = 1.0
        for _ in 0..<18 {
            let t = (low + high) / 2
            let x = t * (1.35 + t * (-1.05 + 0.7 * t))
            if x == time { low = t; high = t; break }
            if x < time { low = t } else { high = t }
        }
        let t = (low + high) / 2
        let progress = t * t * (3 - 2 * t)
        return centered(CGSize(width: from.width + progress * (to.width - from.width),
                               height: from.height + progress * (to.height - from.height)))
    }

    private func centered(_ size: CGSize) -> CGRect {
        CGRect(x: from.midX - size.width / 2, y: from.midY - size.height / 2,
               width: size.width, height: size.height)
    }
}
