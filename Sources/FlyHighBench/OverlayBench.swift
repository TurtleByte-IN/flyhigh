import AppKit
import Capture
import Clocks
import FixtureWire
import Hands
import Overlay

extension FrameGeometry: DrawingFrame {}

@MainActor
enum OverlayBench {
    static func runEventLoop() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.run()
    }

    private final class Regions: SecureRegions {
        var passwordFields: [CGRect]? = []
    }

    static func run(options: BenchOptions) async throws {
        // Input is posted to a real field; the preview below never posts anything.
        guard ScreenRecordingPermission.isGranted, AccessibilityPermission.canPostEvents else {
            throw BenchError("Screen Recording and Accessibility are required for the overlay bench")
        }
        _ = NSApplication.shared
        let url = options.fixture.map { URL(fileURLWithPath: $0) }
            ?? Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("flyhigh-fixture")
        guard let url else { throw BenchError("pass --fixture") }
        let fixture = try FixtureProcess(executable: url, focusField: true)
        defer { fixture.terminate() }
        var events = fixture.events.makeAsyncIterator()
        let ready = try await fixture.next(from: &events, within: .seconds(5), expecting: "the field") {
            if case .ready = $0 { true } else { false }
        }
        guard case .ready(let field, let button, _) = ready else { throw BenchError("fixture not ready") }
        if !fixture.isActive {
            guard let target = NSRunningApplication(processIdentifier: fixture.processID) else {
                throw BenchError("fixture exited before activation")
            }
            NSApp.yieldActivation(to: target)
            target.activate(options: [.activateAllWindows])
            _ = try await fixture.next(from: &events, within: .seconds(5), expecting: "keyboard focus") {
                if case .active(true, _) = $0 { true } else { false }
            }
        }
        let before = NSEvent.mouseLocation
        let hands = try InputPoster()
        let regions = Regions()
        let overlay = DesktopOverlay(regions: regions)
        defer { overlay.close() }
        let stream = try await ScreenStream.start(.init(hidesOwnWindows: false))
        let first = try await stream.nextFrame(arrivingAfter: .init(nanoseconds: 0), timeout: .seconds(3))
        let geometry = first.geometry
        let parser = DrawingParser(frame: geometry)
        let spot = CGPoint(x: field.midX, y: field.midY)
        guard let pixel = geometry.pixel(atScreenPoint: spot) else { throw BenchError("fixture must be on main display") }
        var samples: [[String: Double]] = []
        var expected = ""
        // Change the same pixels every run. A dirty rectangle alone isn't proof of presentation.
        for run in (1-options.warmups)...options.runs {
            var row: [String: Double] = [:]
            overlay.systemCursor = true
            let magenta = run.isMultiple(of: 2)
            let color = magenta ? "magenta" : "black"
            let command = "circle \(pixel.x),\(pixel.y),12 \(color) fill \(color) id probe"
            let start = Instant.now
            guard case .draw(let drawing) = try parser.parse(command) else { throw BenchError("expected a drawing") }
            overlay.show(drawing)
            let visible = try await observed(stream, after: start) { picture in
                magenta ? picture.isMagenta(at: spot) : picture.isBlack(at: spot)
            }
            row["line_to_display_ms"] = visible.displayTime.milliseconds(since: start)
            // Alternate order to avoid charging one variant for warming up the fixture.
            for enabled in [magenta, !magenta] {
                overlay.systemCursor = !enabled
                if enabled { overlay.movePointer(to: spot) }
                guard NSWorkspace.shared.frontmostApplication?.processIdentifier == fixture.processID else {
                    throw BenchError("fixture lost focus")
                }
                expected += "a"
                let posted = try hands.type("a")
                if enabled { overlay.posted(.moved(CGPoint(x: button.midX, y: button.midY))) }
                let value = expected
                let event = try await fixture.next(from: &events, within: .seconds(3), expecting: "typed character") {
                    if case .text(let actual, _) = $0 { actual == value } else { false }
                }
                guard case .text(_, let at) = event else { throw BenchError("missing text acknowledgement") }
                row[enabled ? "quill_execution_ms" : "baseline_execution_ms"] = at.milliseconds(since: posted.first)
            }
            if run > 0 { samples.append(row) }
        }
        overlay.systemCursor = true
        let probeStart = Instant.now
        overlay.show(.circle(id: "probe", center: spot, radius: 24, paint: magentaPaint))
        let shown = try await observed(stream, after: probeStart) { $0.isMagenta(at: spot) }
        regions.passwordFields = [field]
        overlay.refresh()
        _ = try await observed(stream, after: shown.arrived) { !$0.isMagenta(at: spot) }
        regions.passwordFields = []
        overlay.refresh()
        _ = try await observed(stream, after: shown.arrived) { $0.isMagenta(at: spot) }
        await stream.stop()
        let filtered = try await ScreenStream.start()
        let clean = try await filtered.nextFrame(arrivingAfter: .init(nanoseconds: 0), timeout: .seconds(3))
        let hidden = filtered.ownWindowsHidden
        await filtered.stop()
        guard hidden, try !Picture(clean.encoded()).isMagenta(at: spot), NSEvent.mouseLocation == before else {
            throw BenchError("capture exclusion or parked pointer check failed")
        }
        try checkDismissal(overlay)
        if let output = options.output { try JSONEncoder().encode(samples).write(to: URL(fileURLWithPath: output)) }
        for name in ["line_to_display_ms", "baseline_execution_ms", "quill_execution_ms"] {
            guard let stats = Summary(of: samples.compactMap { $0[name] }) else { throw BenchError("missing samples") }
            print("\(name) n=\(stats.count) p50=\(stats.p50) p95=\(stats.p95)")
        }
        print("secure field hidden, capture excluded, mouse parked")
    }

    /// Place ink under the guest's stationary pointer, not the pointer over the ink.
    private static func checkDismissal(_ overlay: DesktopOverlay) throws {
        overlay.removeAll()
        let mouse = InputPoster.pointerLocation
        let panel = NSApp.windows.first { $0.isVisible && $0 is NSPanel && $0.ignoresMouseEvents }
        guard let panel, !panel.canBecomeKey, !panel.canBecomeMain, let canvas = panel.contentView else {
            throw BenchError("expected a passive, non-key overlay panel")
        }
        let count = canvas.subviews.count
        let dx: CGFloat = mouse.x > 40 ? -30 : 30
        overlay.show(.line(id: "hover", from: mouse, to: CGPoint(x: mouse.x + dx, y: mouse.y)))
        guard let button = NSApp.windows.first(where: { $0.isVisible && !$0.ignoresMouseEvents && $0 is NSPanel })?.contentView as? NSButton else {
            throw BenchError("hover did not reveal a dismiss button")
        }
        button.performClick(nil)
        guard canvas.subviews.count == count, button.window?.ignoresMouseEvents == true else {
            throw BenchError("dismiss left the mark or its hit target behind")
        }
        overlay.say("Clear me")
        overlay.show(.circle(id: "second", center: mouse, radius: 10))
        guard let menu = button.menu, canvas.subviews.count == count + 2 else { throw BenchError("missing mark or answer") }
        menu.performActionForItem(at: 0)
        guard canvas.subviews.count == count else { throw BenchError("clear all left a mark behind") }
        print("passive panel, hover, dismissal and clear all passed")
    }

    static func preview(_ option: String?) async throws {
        let dark = option == "--dark" || option == "--background"
        let app = NSApplication.shared
        app.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        guard let screen = NSScreen.screens.first else { throw BenchError("no display") }
        let backdrop = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        backdrop.backgroundColor = dark ? .darkGray : .white
        backdrop.ignoresMouseEvents = true
        backdrop.orderFrontRegardless()
        guard let url = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("flyhigh-fixture")
        else { throw BenchError("no fixture") }
        let fixture = try FixtureProcess(executable: url)
        defer { fixture.terminate(); backdrop.orderOut(nil) }
        var events = fixture.events.makeAsyncIterator()
        let ready = try await fixture.next(from: &events, within: .seconds(5), expecting: "fixture") {
            if case .ready = $0 { true } else { false }
        }
        guard case .ready(let field, let button, _) = ready else { throw BenchError("no controls") }
        let overlay = DesktopOverlay(regions: Regions())
        defer { overlay.close() }
        let bounds = CGDisplayBounds(CGMainDisplayID())
        let parser = DrawingParser(frame: FrameGeometry(displayID: CGMainDisplayID(), pixelWidth: Int(bounds.width),
            pixelHeight: Int(bounds.height), screenRect: bounds, displayScale: screen.backingScaleFactor))
        let x = Int(field.minX), y = Int(field.minY), bx = Int(button.midX), by = Int(button.midY)
        let commands = [
            "box \(x-6),\(y-6),\(x+266),\(y+30)",
            "circle \(bx),\(by),59",
            "line \(x),\(y+94),\(x+170),\(y+94)",
            "arc \(bx),\(by),77,15,155",
            "polyline \(x-52),\(y-90) \(x-52),\(y+10) \(x-14),\(y+10)",
            "label \(x-90),\(y-115) emphasized : [[sf:pencil]] Type here",
            "platter \(x+80),\(y+133),\(x+380),\(y+213) tint #ABAaff99 radius 12",
            "label \(x+110),\(y+158) style headline : Press Submit when ready"
        ]
        for line in commands {
            if case .draw(let mark) = try parser.parse(line) { overlay.show(mark) }
        }
        overlay.say("The field is ready for your answer.")
        let target: CGPoint
        switch option {
        case "--small":
            backdrop.backgroundColor = .gray
            let check = NSButton(checkboxWithTitle: "", target: nil, action: nil)
            check.frame = CGRect(x: 72, y: 72, width: 16, height: 16)
            backdrop.contentView?.addSubview(check)
            target = CGPoint(x: check.frame.midX, y: bounds.height - check.frame.midY)
        case "--text":
            target = CGPoint(x: x + 160, y: y + 170)
        case "--indigo":
            let control = NSButton(title: "", target: nil, action: nil)
            control.frame = CGRect(x: 40, y: 180, width: 100, height: 60)
            control.isBordered = false
            control.wantsLayer = true
            control.layer?.backgroundColor = NSColor(srgbRed: 72/255, green: 65/255, blue: 187/255, alpha: 1).cgColor
            backdrop.contentView?.addSubview(control)
            target = CGPoint(x: control.frame.midX, y: bounds.height - control.frame.midY)
        case "--background":
            target = CGPoint(x: 80, y: 80)
        case nil, "--dark":
            target = CGPoint(x: button.midX, y: button.midY)
        default:
            throw BenchError("unknown overlay preview")
        }
        overlay.movePointer(to: target)
        for window in app.windows where window.isVisible { window.displayIfNeeded() }
        FileHandle.standardOutput.write(Data("Overlay preview ready. Press Return in the terminal to close.\n".utf8))
        while let request = await Task.detached(operation: { readLine() }).value, request == "demo" {
            // Stage the preview on the guest screen, never on the action producer.
            overlay.movePointer(to: CGPoint(x: field.midX, y: field.midY))
            try await Task.sleep(for: .milliseconds(1500))
            overlay.movePointer(to: target)
            try await Task.sleep(for: .milliseconds(1250))
            overlay.posted(.pressed(target))
        }
    }

    private static var magentaPaint: Paint {
        var paint = Paint()
        paint.fill = .rgba(0xff00ffff)
        return paint
    }

    private static func observed(_ stream: ScreenStream, after start: Instant, matches: (Picture) -> Bool) async throws -> CapturedFrame {
        var last = start
        while Instant.now.milliseconds(since: start) < 2000 {
            let frame = try await stream.nextFrame(arrivingAfter: last, timeout: .seconds(2))
            if try matches(Picture(frame.encoded())) { return frame }
            last = frame.arrived
        }
        throw BenchError("expected pixels did not reach the display")
    }
}
