import AppKit

@MainActor public protocol SecureRegions: AnyObject {
    /// Current desktop points. nil means not yet known; suppress all overlay content.
    var passwordFields: [CGRect]? { get }
}

private final class PassivePanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(frame: CGRect, interactive: Bool = false) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        ignoresMouseEvents = !interactive
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    }
}

private final class Dismiss: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        let hover = bounds.contains(convert(window?.mouseLocationOutsideOfEventStream ?? .zero, from: nil))
        let disk = NSBezierPath(ovalIn: bounds.insetBy(dx: 4, dy: 4))
        NSGraphicsContext.current?.cgContext.setShadow(offset: CGSize(width: 0, height: -1), blur: 4, color: NSColor.black.withAlphaComponent(0.22).cgColor)
        (hover ? NSColor.current : .windowBackgroundColor).setFill()
        disk.fill()
        NSColor.separatorColor.setStroke(); disk.stroke()
        let x = NSBezierPath()
        x.move(to: CGPoint(x: 9, y: 9)); x.line(to: CGPoint(x: 15, y: 15))
        x.move(to: CGPoint(x: 9, y: 15)); x.line(to: CGPoint(x: 15, y: 9))
        x.lineWidth = 1.6; x.lineCapStyle = .round
        (hover ? NSColor.white : .labelColor).setStroke(); x.stroke()
    }
}

private final class Canvas: NSView {
    override var isFlipped: Bool { true }
    let pointer = Quill(frame: CGRect(x: 0, y: 0, width: 64, height: 64))
    var marks: [Mark] { subviews.compactMap { $0 as? Mark } }
    var desktop = CGRect.zero
    var panel: NSPanel { window! as! NSPanel }
}

/// Retain for a session. Open before starting Capture, which filters this process's windows.
@MainActor public final class DesktopOverlay: NSObject, OverlaySurface, PointerSink {
    public var settings: OverlaySettings
    public var systemCursor = false { didSet { if systemCursor { apply(.hidden) } } }
    private let regions: any SecureRegions
    private var panels: [CGDirectDisplayID: NSPanel] = [:]
    private var canvases: [Canvas] { panels.values.compactMap { $0.contentView as? Canvas } }
    private let closePanel = PassivePanel(frame: CGRect(x: 0, y: 0, width: 24, height: 24), interactive: true)
    private weak var hovered: Mark?
    private var timer: Timer?
    private var motion: Motion?
    private var reduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    private let answerID = DrawingID(rawValue: UUID().uuidString)

    public init(regions: any SecureRegions, settings: OverlaySettings = .load()) {
        self.regions = regions
        self.settings = settings
        super.init()
        let button = Dismiss(frame: CGRect(origin: .zero, size: closePanel.frame.size))
        button.target = self
        button.action = #selector(dismiss)
        button.setAccessibilityLabel("Dismiss mark")
        let menu = NSMenu()
        menu.addItem(withTitle: "Clear all", action: #selector(clear), keyEquivalent: "").target = self
        button.menu = menu
        closePanel.contentView = button
        NotificationCenter.default.addObserver(self, selector: #selector(arrange), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(refresh), name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        arrange()
    }

    public func close() {
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        timer?.invalidate(); timer = nil
        closePanel.orderOut(nil)
        for panel in panels.values { panel.orderOut(nil) }
        panels.removeAll()
    }

    @objc private func arrange() {
        let old = panels
        let previousBounds = old.mapValues { ($0.contentView as? Canvas)?.desktop }
        panels = [:]
        for screen in NSScreen.screens {
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32 else { continue }
            let panel = old[id] ?? PassivePanel(frame: screen.frame)
            let canvas = panel.contentView as? Canvas ?? Canvas(frame: CGRect(origin: .zero, size: screen.frame.size))
            if canvas.window == nil {
                panel.contentView = canvas
                canvas.pointer.isHidden = true
                canvas.addSubview(canvas.pointer)
            }
            panel.setFrame(screen.frame, display: false)
            canvas.desktop = CGDisplayBounds(id)
            for mark in canvas.marks {
                let original = mark.bounds
                mark.frame = canvas.bounds
                mark.bounds = original
            }
            panels[id] = panel
            panel.orderFrontRegardless()
        }
        for (id, panel) in old where panels[id] == nil { panel.orderOut(nil) }
        if previousBounds != panels.mapValues({ ($0.contentView as? Canvas)?.desktop }) {
            apply(.hidden)
        }
        refresh()
    }

    public func show(_ drawing: Drawing) { insert(drawing, answer: false) }

    public func say(_ text: String, on display: CGDirectDisplayID = CGMainDisplayID()) {
        guard let canvas = panels[display]?.contentView as? Canvas else { return }
        insert(.label(id: answerID, at: canvas.desktop.origin, text: text), answer: true)
    }

    private func insert(_ drawing: Drawing, answer: Bool) {
        remove(drawing.id)
        guard let anchor = drawing.anchor, let canvas = canvases.first(where: { $0.desktop.contains(anchor) }) else { return }
        let mark = Mark(drawing, display: canvas.desktop, answer: answer)
        mark.isHidden = true
        canvas.addSubview(mark, positioned: .below, relativeTo: mark.glass ? canvas.subviews.first : canvas.pointer)
        refresh()
        if !mark.isHidden, let spoken = mark.spoken {
            NSAccessibility.post(element: canvas.panel, notification: .announcementRequested,
                                 userInfo: [.announcement: spoken, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        }
    }

    public func remove(_ id: DrawingID) {
        if hovered?.id == id { hideControl() }
        for canvas in canvases { canvas.marks.first { $0.id == id }?.removeFromSuperview() }
    }

    public func removeAll() {
        hideControl()
        for canvas in canvases { for mark in canvas.marks { mark.removeFromSuperview() } }
        schedule()
    }

    @objc private func clear() { removeAll() }
    @objc private func dismiss() { if let hovered { remove(hovered.id) } }

    public nonisolated func posted(_ event: PointerEvent) {
        DispatchQueue.main.async { [weak self] in self?.apply(event) }
    }

    public func movePointer(to point: CGPoint) { apply(.moved(point)) }

    private func apply(_ event: PointerEvent) {
        let time = now
        switch event {
        case .hidden: motion = nil
        case .moved(let p), .sampledMove(let p), .pressed(let p), .released(let p), .dragging(let p):
            if motion == nil { motion = Motion(origin: p, target: p, began: time) }
        default: break
        }
        if systemCursor { motion = nil }
        motion?.update(event, at: time, speed: settings.speed, reduced: reduced)
        drawPointer(time, fields: regions.passwordFields)
        schedule()
    }

    private func drawPointer(_ time: TimeInterval, fields: [CGRect]?) {
        if let m = motion, m.duration > 0 && (time - m.began >= m.duration || (reduced && m.state == .moving)) {
            motion?.state = .rest
            motion?.duration = 0
        }
        for canvas in canvases {
            let view = canvas.pointer
            guard let motion, let fields else { view.isHidden = true; continue }
            let point = motion.position(at: time)
            let rect = CGRect(x: point.x - 32, y: point.y - 32, width: 64, height: 64)
            view.isHidden = !canvas.desktop.intersects(rect) || fields.contains(where: { $0.intersects(rect) })
            if !view.isHidden {
                view.setFrameOrigin(CGPoint(x: rect.minX - canvas.desktop.minX, y: rect.minY - canvas.desktop.minY))
                view.state = motion.state
                view.elapsed = reduced ? 0 : time - motion.began
                view.lean = motion.lean(at: time, reduced: reduced)
                view.needsDisplay = true
            }
        }
    }

    /// Call synchronously whenever Hands publishes new secure rectangles, before displaying marks.
    @objc public func refresh() {
        hovered = nil
        closePanel.orderOut(nil)
        let fields = regions.passwordFields
        for canvas in canvases {
            for mark in canvas.marks {
                mark.updateVisibility(fields: fields, desktop: canvas.desktop)
                mark.updateMaterial()
                mark.needsDisplay = true
            }
        }
        drawPointer(now, fields: fields)
        trackHover(fields)
        schedule()
    }

    private func schedule() {
        let animating = motion.map { $0.duration > 0 || ($0.state == .waiting && !reduced) } ?? false
        let rate: Double = animating ? 60 : (canvases.contains { $0.subviews.count > 1 } ? 30 : 0)
        if rate > 0, timer?.timeInterval == 1/rate { return }
        timer?.invalidate(); timer = nil
        guard rate > 0 else { return }
        let tick = Timer(timeInterval: 1/rate, repeats: true) { [weak self] timer in
            let active = MainActor.assumeIsolated {
                guard let self else { return false }
                let fields = self.regions.passwordFields
                if animating { self.drawPointer(self.now, fields: fields) }
                self.trackHover(fields)
                self.schedule()
                return true
            }
            if !active { timer.invalidate() }
        }
        timer = tick
        RunLoop.main.add(tick, forMode: .common)
    }

    private func hideControl() {
        hovered = nil
        closePanel.ignoresMouseEvents = true
        guard closePanel.isVisible else { return }
        if reduced {
            closePanel.orderOut(nil)
        } else {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.1
                closePanel.animator().alphaValue = 0
            } completionHandler: { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.hovered == nil else { return }
                    self.closePanel.orderOut(nil)
                }
            }
        }
    }

    private func trackHover(_ fields: [CGRect]?) {
        guard let fields else { hideControl(); return }
        let mouse = NSEvent.mouseLocation
        if let hovered, !hovered.isHidden, closePanel.frame.contains(mouse), closePanel.isVisible {
            closePanel.contentView?.needsDisplay = true
            return
        }
        for canvas in canvases where canvas.panel.frame.contains(mouse) {
            let p = canvas.convert(canvas.panel.convertPoint(fromScreen: mouse), from: nil)
            let hit = canvas.marks.reversed().first { !$0.isHidden && $0.containsMark(p) }
            if hit == nil, let hovered, hovered.superview === canvas, !hovered.isHidden,
               canvas.convert(hovered.area, from: hovered).insetBy(dx: -8, dy: -8).contains(p) { return }
            guard let hit else { break }
            let center = canvas.convert(hit.dismissCenter, from: hit)
            let rect = CGRect(x: min(max(0, center.x-12), canvas.bounds.width-24),
                              y: min(max(0, center.y-12), canvas.bounds.height-24), width: 24, height: 24)
            let global = rect.offsetBy(dx: canvas.desktop.minX, dy: canvas.desktop.minY)
            guard !fields.contains(where: { $0.intersects(global) }) else { break }
            closePanel.setFrame(canvas.panel.convertToScreen(canvas.convert(rect, to: nil)), display: true)
            if hovered !== hit {
                hovered = hit
                closePanel.ignoresMouseEvents = false
                closePanel.alphaValue = reduced ? 1 : 0
                closePanel.orderFrontRegardless()
                if !reduced {
                    NSAnimationContext.runAnimationGroup { context in
                        context.duration = 0.16
                        closePanel.animator().alphaValue = 1
                    }
                }
            }
            return
        }
        if hovered != nil { hideControl() }
    }
}
