import AppKit
import Capture
import Clocks
import CoreGraphics
import FixtureWire
import Foundation
import Hands
import ImageIO

/// The capture bench (`--capture`): what seeing the screen costs, without a model or a turn.
///
/// 1. Changing screen: the pointer is moved, the frame that follows is taken and encoded.
/// 2. Frame rate: the pointer is kept moving for a few seconds.
/// 3. Still screen: nothing is touched for a few seconds, and the processor time this process
///    used is read.
/// 4. Checks on real pictures: a masked rectangle is black, this process's own window is left
///    out, and one-app mode shows the fixture app and nothing else.
@MainActor
enum CaptureBench {
    private static let patience = Duration.seconds(5)
    private static let idleSeconds = 5.0
    private static let movingSeconds = 3.0

    static func run(_ options: BenchOptions) async throws {
        guard ScreenRecordingPermission.isGranted else {
            throw BenchError("""
                the app you run this from needs the Screen Recording permission.
                Grant it at \(ScreenRecordingPermission.settingsURL.absoluteString)
                """)
        }
        guard AccessibilityPermission.canPostEvents else {
            throw BenchError("""
                the app you run this from needs the Accessibility permission.
                Grant it at \(AccessibilityPermission.settingsURL.absoluteString)
                """)
        }

        let startedAt = Date()
        let fixtureURL = options.fixture.map { URL(fileURLWithPath: $0) }
            ?? Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("flyhigh-fixture")
        guard let fixtureURL else { throw BenchError("could not work out where the fixture app is; pass --fixture") }
        let fixture = try FixtureProcess(executable: fixtureURL)
        defer { fixture.terminate() }
        var events = fixture.events.makeAsyncIterator()
        let ready = try await fixture.next(from: &events, within: .seconds(10), expecting: "its window") {
            if case .ready = $0 { true } else { false }
        }
        guard case .ready(let field, _, let label) = ready else { fatalError("matched above") }
        let home = CGPoint(x: label.midX, y: label.midY)

        let hands = try InputPoster()
        // The settings a fresh install has, so runs on different Macs measure the same thing.
        let settings = CaptureSettings()
        let whole = ScreenStream.Configuration(settings: settings)
        let stream = try await ScreenStream.start(whole)
        let firstStart = stream.answers
        _ = try await stream.nextFrame(arrivingAfter: Instant(nanoseconds: 0), timeout: patience)

        // 0. Setting a stream up and stopping it: how long ScreenCaptureKit takes to answer
        // each call that `CaptureCall.patience` bounds (FLY-84).
        var starts: [[String: Double]] = []
        for _ in 1...options.runs {
            let started = try await ScreenStream.start(whole)
            let answers = started.answers
            await started.stop()
            starts.append([
                Name.shareableContent: answers.shareableContent,
                Name.startCapture: answers.startCapture,
                Name.stopCapture: started.answers.stopCapture,
            ].compactMapValues { $0 })
        }

        // 1. A changing screen.
        var runs: [[String: Double]] = []
        for number in (1 - options.warmups)...options.runs {
            let moved = try hands.move(to: CGPoint(x: home.x + CGFloat(number % 2) * 6, y: home.y))
            let frame = try await stream.nextFrame(arrivingAfter: moved.first, timeout: patience)
            let jpeg = try frame.encoded(as: StillOptions(format: .jpeg, quality: settings.quality))
            let heic = try frame.encoded(as: StillOptions(format: .heic, quality: settings.quality))
            guard number > 0 else { continue }
            runs.append([
                Span.moveToFrame.rawValue: frame.arrived.milliseconds(since: moved.first),
                Name.changing: jpeg.ready.milliseconds(since: frame.arrived),
                Name.jpegEncode: jpeg.encodeMilliseconds,
                Name.jpegBytes: Double(jpeg.data.count),
                Name.heicEncode: heic.encodeMilliseconds,
                Name.heicBytes: Double(heic.data.count),
            ])
        }

        // The same on a screen that has not changed: the picture made before is handed over.
        guard let resting = stream.latestFrame else { throw BenchError("no frame to rest on") }
        _ = try resting.encoded()
        for index in runs.indices {
            let asked = Instant.now
            let still = try resting.encoded()
            runs[index][Name.still] = max(still.ready, .now).milliseconds(since: asked)
        }

        // 2. Frame rate while the screen keeps changing.
        let framesPerSecond = try await rate(of: stream, for: movingSeconds) {
            let angle = Double($0) / 20
            try hands.move(to: CGPoint(x: home.x + 12 * cos(angle), y: home.y + 12 * sin(angle)))
        }

        // 4a. A masked rectangle is black in the picture, and only there.
        var checks: [(String, Bool)] = []
        let fieldCentre = CGPoint(x: field.midX, y: field.midY)
        let moved = try hands.move(to: home)
        let shown = try await stream.nextFrame(arrivingAfter: moved.first, timeout: patience)
        let plain = try Picture(shown.encoded())
        let masked = try Picture(shown.encoded(masking: [field]))
        checks.append(("a masked rectangle is black in the picture", masked.isBlack(at: fieldCentre) && !plain.isBlack(at: fieldCentre)))

        // 4b. A small picture of a display, as the displays beside the main view get.
        let thumbnailAsked = Instant.now
        let thumbnail = try await stream.thumbnail(of: CGMainDisplayID())
        let thumbnailMs = thumbnail.ready.milliseconds(since: thumbnailAsked)
        checks.append(("a thumbnail shows the display", try !Picture(thumbnail).isBlack(at: fieldCentre)))

        // 3. A still screen, as far as the whole display is still while other apps run.
        let idleWhole = try await idle(stream)

        // 4c. This process's own window is left out. ScreenCaptureKit lists an app a moment
        // after its first window appears, and only a listed app can be left out. In an app the
        // stream notices the window by itself; a command-line tool runs no AppKit event loop
        // to tell it, so the bench sets the stream up again until the window is known.
        let ownRect = CGRect(x: field.minX, y: field.maxY + 140, width: 160, height: 120)
        let ownCentre = CGPoint(x: ownRect.midX, y: ownRect.midY)
        let window = showOwnWindow(at: ownRect)
        var tries = 0
        while !stream.ownWindowsHidden, tries < 20 {
            try await Task.sleep(for: .milliseconds(100))
            try await stream.reconfigure(whole)
            tries += 1
        }
        let hidden = try Picture(try await fresh(stream).encoded())
        checks.append(("FlyHigh's own window is left out of the picture", stream.ownWindowsHidden && !hidden.isMagenta(at: ownCentre)))
        var showing = whole
        showing.hidesOwnWindows = false
        try await stream.reconfigure(showing)
        let visible = try Picture(try await fresh(stream).encoded())
        checks.append(("the same window is in the picture when not left out", visible.isMagenta(at: ownCentre)))
        window.orderOut(nil)

        // 4d and 3. One-app mode: the fixture's window and nothing else. Nothing else can
        // change this picture, so this is the still screen proper.
        try await stream.reconfigure(ScreenStream.Configuration(settings: settings, scope: .process(fixture.processID)))
        let alone = try await fresh(stream)
        let onlyApp = try Picture(alone.encoded())
        let corner = CGPoint(x: alone.geometry.screenRect.minX + 3, y: alone.geometry.screenRect.minY + 3)
        checks.append(("one-app mode shows the app", !onlyApp.isBlack(at: fieldCentre)))
        checks.append(("one-app mode shows nothing else", onlyApp.isBlack(at: corner)))
        let idleOneApp = try await idle(stream)
        await stream.stop()

        let mode = CGDisplayCopyDisplayMode(CGMainDisplayID())
        let report = CaptureBenchReport(
            startedAt: startedAt,
            host: .current(framePixelWidth: shown.pixelWidth, framePixelHeight: shown.pixelHeight),
            options: options,
            settings: settings,
            displayPixelWidth: mode?.pixelWidth ?? 0,
            displayPixelHeight: mode?.pixelHeight ?? 0,
            displayRefreshHz: mode?.refreshRate ?? 0,
            summary: Dictionary(uniqueKeysWithValues: Name.columns.compactMap { name in
                Summary(of: runs.compactMap { $0[name] }).map { (name, $0) }
            }).merging(Dictionary(uniqueKeysWithValues: Name.startColumns.compactMap { name in
                Summary(of: starts.compactMap { $0[name] }).map { (name, $0) }
            })) { first, _ in first },
            runs: runs,
            starts: starts,
            firstStart: [
                Name.shareableContent: firstStart.shareableContent, Name.startCapture: firstStart.startCapture,
            ].compactMapValues { $0 },
            framesPerSecondWhileChanging: framesPerSecond,
            idleWholeDisplay: idleWhole,
            idleOneApp: idleOneApp,
            thumbnailMs: thumbnailMs,
            thumbnailBytes: thumbnail.data.count,
            thumbnailPixelWidth: thumbnail.geometry.pixelWidth,
            thumbnailPixelHeight: thumbnail.geometry.pixelHeight,
            checks: Dictionary(uniqueKeysWithValues: checks)
        )
        report.printTable()
        for (what, passed) in checks {
            print("\(passed ? "ok    " : "FAILED")  \(what)")
        }
        let output = URL(fileURLWithPath: options.output ?? defaultOutput(startedAt))
        try report.write(to: output)
        print("\nRaw runs: \(output.path)")
        if let failed = checks.first(where: { !$0.1 }) {
            throw BenchError("check failed: \(failed.0)")
        }
    }

    /// The first frame of a stream that was just set up anew.
    private static func fresh(_ stream: ScreenStream) async throws -> CapturedFrame {
        try await stream.nextFrame(arrivingAfter: Instant(nanoseconds: 0), timeout: patience)
    }

    /// Frames a second while `change` is called every other millisecond.
    private static func rate(
        of stream: ScreenStream, for seconds: Double, change: (Int) throws -> Void
    ) async throws -> Double {
        guard let first = stream.latestFrame else { return 0 }
        let started = Instant.now
        var step = 0
        while Instant.now.milliseconds(since: started) < seconds * 1000 {
            try change(step)
            step += 1
            try await Task.sleep(for: .milliseconds(2))
        }
        guard let last = stream.latestFrame, last.sequence > first.sequence else { return 0 }
        return Double(last.sequence - first.sequence) / (last.arrived.milliseconds(since: first.arrived) / 1000)
    }

    /// Touches nothing for a while and reads what that cost this process.
    private static func idle(_ stream: ScreenStream) async throws -> CaptureBenchReport.Idle {
        // A new stream sends frames for about two seconds whatever the screen does, and what
        // the bench itself just did (a pointer move) has to settle too.
        try await Task.sleep(for: .seconds(3))
        let framesBefore = stream.latestFrame?.sequence ?? 0
        let cpuBefore = processorSeconds()
        let started = Instant.now
        try await Task.sleep(for: .seconds(idleSeconds))
        let seconds = Instant.now.milliseconds(since: started) / 1000
        return CaptureBenchReport.Idle(
            seconds: seconds,
            frames: Int((stream.latestFrame?.sequence ?? 0) - framesBefore),
            processorPercent: (processorSeconds() - cpuBefore) / seconds * 100
        )
    }

    /// Processor time this process has used, user and system, on all its threads.
    private static func processorSeconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        func seconds(_ time: timeval) -> Double { Double(time.tv_sec) + Double(time.tv_usec) / 1_000_000 }
        return seconds(usage.ru_utime) + seconds(usage.ru_stime)
    }

    /// A magenta window of this process, at `rect` in global display coordinates.
    private static func showOwnWindow(at rect: CGRect) -> NSWindow {
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        // AppKit measures from the bottom left of the primary screen.
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let window = NSWindow(
            contentRect: NSRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.backgroundColor = NSColor(srgbRed: 1, green: 0, blue: 1, alpha: 1)
        window.level = .floating
        window.ignoresMouseEvents = true
        window.orderFrontRegardless()
        return window
    }

    private static func defaultOutput(_ date: Date) -> String {
        let stamp = date.formatted(.iso8601.timeSeparator(.omitted).dateSeparator(.omitted))
        return "bench-results/flyhigh-capture-\(stamp).json"
    }

    enum Name {
        /// Changing screen: the frame arrived → its JPEG still is ready.
        static let changing = "capture_to_ready_ms"
        /// Still screen: a still was asked for → it is ready. The picture made before is handed out
        /// again, so this is near zero.
        static let still = "capture_to_ready_still_ms"
        /// Encoding one frame, each format, and the size of that still.
        static let jpegEncode = "jpeg_encode_ms"
        static let heicEncode = "heic_encode_ms"
        static let jpegBytes = "jpeg_bytes"
        static let heicBytes = "heic_bytes"
        static let columns = [Span.moveToFrame.rawValue, changing, still, jpegEncode, heicEncode, jpegBytes, heicBytes]
        /// How long ScreenCaptureKit took to answer each call of setting up a stream and stopping it.
        static let shareableContent = "shareable_content_ms"
        static let startCapture = "start_capture_ms"
        static let stopCapture = "stop_capture_ms"
        static let startColumns = [shareableContent, startCapture, stopCapture]
    }
}

/// A decoded still, to look single pixels up in by screen point.
struct Picture {
    let image: CGImage
    let geometry: FrameGeometry

    init(_ still: EncodedStill) throws {
        guard let source = CGImageSourceCreateWithData(still.data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { throw BenchError("a still could not be decoded") }
        self.image = image
        geometry = still.geometry
    }

    func colour(at screenPoint: CGPoint) -> [UInt8] {
        guard let pixel = geometry.pixel(atScreenPoint: screenPoint) else { return [] }
        var bytes = [UInt8](repeating: 0, count: 4)
        guard let context = CGContext(
            data: &bytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return [] }
        // Core Graphics counts rows from the bottom.
        context.draw(image, in: CGRect(
            x: -pixel.x, y: -(image.height - 1 - pixel.y), width: image.width, height: image.height
        ))
        return Array(bytes.prefix(3))
    }

    func isBlack(at screenPoint: CGPoint) -> Bool {
        let colour = colour(at: screenPoint)
        return colour.count == 3 && colour.allSatisfy { $0 < 16 }
    }

    func isMagenta(at screenPoint: CGPoint) -> Bool {
        let colour = colour(at: screenPoint)
        return colour.count == 3 && colour[0] > 200 && colour[1] < 80 && colour[2] > 200
    }
}

struct CaptureBenchReport: Codable {
    struct Idle: Codable {
        let seconds: Double
        /// Frames that arrived. More than a handful means the screen was not still.
        let frames: Int
        /// Of one processor core, for the whole bench process.
        let processorPercent: Double
    }

    var schema = 1
    let startedAt: Date
    let host: BenchReport.Host
    let options: BenchOptions
    let settings: CaptureSettings
    let displayPixelWidth: Int
    let displayPixelHeight: Int
    let displayRefreshHz: Double
    let summary: [String: Summary]
    let runs: [[String: Double]]
    /// Streams set up and stopped, one per run.
    let starts: [[String: Double]]
    /// The first stream this process set up.
    let firstStart: [String: Double]
    let framesPerSecondWhileChanging: Double
    let idleWholeDisplay: Idle
    let idleOneApp: Idle
    let thumbnailMs: Double
    let thumbnailBytes: Int
    let thumbnailPixelWidth: Int
    let thumbnailPixelHeight: Int
    let checks: [String: Bool]

    func write(to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(self).write(to: url)
    }

    func printTable() {
        print("""
            \(host.machine), \(host.system)
            display \(displayPixelWidth)x\(displayPixelHeight) at \(Self.number(displayRefreshHz)) Hz, \
            picture \(host.framePixelWidth)x\(host.framePixelHeight), \(settings.format.rawValue) quality \(settings.quality), \
            \(runs.count) runs

            """)
        let width = (CaptureBench.Name.columns.map(\.count).max() ?? 0) + 2
        func cell(_ text: String) -> String { String(repeating: " ", count: max(12 - text.count, 0)) + text }
        print("".padding(toLength: width, withPad: " ", startingAt: 0) + ["p50", "p95", "min", "max"].map(cell).joined())
        for name in CaptureBench.Name.columns + CaptureBench.Name.startColumns {
            guard let row = summary[name] else { continue }
            print(name.padding(toLength: width, withPad: " ", startingAt: 0)
                + [row.p50, row.p95, row.min, row.max].map { cell(Self.number($0)) }.joined())
        }
        print("""

            frames a second while the screen changes: \(Self.number(framesPerSecondWhileChanging))
            still, whole display: \(idleWholeDisplay.frames) frames in \(Self.number(idleWholeDisplay.seconds)) s, \
            \(Self.number(idleWholeDisplay.processorPercent)) % of one core
            still, one app only:  \(idleOneApp.frames) frames in \(Self.number(idleOneApp.seconds)) s, \
            \(Self.number(idleOneApp.processorPercent)) % of one core
            thumbnail \(thumbnailPixelWidth)x\(thumbnailPixelHeight): \(Self.number(thumbnailMs)) ms, \(thumbnailBytes) bytes
            first start of this process: \(CaptureBench.Name.startColumns.compactMap { name in
                firstStart[name].map { "\(name) \(Self.number($0))" }
            }.joined(separator: ", "))

            """)
    }

    private static func number(_ value: Double) -> String {
        value >= 1000 ? String(format: "%.0f", value) : String(format: "%.3f", value)
    }
}
