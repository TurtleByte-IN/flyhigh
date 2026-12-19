import AppKit
import Clocks
import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import ScreenCaptureKit

public enum CaptureError: Error, Equatable {
    case screenRecordingNotGranted
    /// The display is not connected, or ScreenCaptureKit does not list it.
    case displayNotFound(UInt32)
    /// One-app mode was asked for an app that is not running.
    case applicationNotRunning
    /// No new frame arrived in time. The screen did not change, or capture stalled.
    case timedOut
    /// ScreenCaptureKit did not answer a call to set up or stop capture in time
    /// (`CaptureCall.patience`). The call was given up on.
    case notAnswering
    case stopped(reason: String)
    /// The frame carries no picture: it was built by hand, in a test.
    case noPixels
    /// This Mac has no hardware encoder for the format asked for.
    case encoderUnavailable(status: Int32)
    case encodingFailed(status: Int32)
}

/// A running capture of one display through ScreenCaptureKit.
///
/// Frames arrive already scaled to the picture a model is sent, and stay on the graphics chip.
/// ScreenCaptureKit delivers a frame only when the screen changes, so a still screen yields none
/// and costs nothing here.
public final class ScreenStream: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    // @unchecked: `live`, `configuration` and `ownWindowsWatch` are touched under `lock`;
    // `sequence` only on `queue`; the rest is constant or locks by itself.

    /// What is in the picture.
    public enum Scope: Sendable, Equatable {
        /// The whole display: every app, the desktop, the Dock and the menu bar.
        case everything
        /// One-app mode: only this app's windows, at their places on the display. Everything
        /// else, the desktop and the menu bar included, is absent and black.
        case application(bundleIdentifier: String)
        /// One-app mode for a process that has no bundle identifier.
        case process(pid_t)
    }

    public struct Configuration: Sendable, Equatable {
        public var settings: CaptureSettings
        /// The display to capture (a `CGDirectDisplayID`); `nil` is the main display.
        public var displayID: UInt32?
        public var scope: Scope
        /// Leaves this process's own windows out of the picture, so FlyHigh never sees its own
        /// pointer, drawings or command bar.
        public var hidesOwnWindows: Bool

        public init(
            settings: CaptureSettings = CaptureSettings(),
            displayID: UInt32? = nil,
            scope: Scope = .everything,
            hidesOwnWindows: Bool = true
        ) {
            self.settings = settings
            self.displayID = displayID
            self.scope = scope
            self.hidesOwnWindows = hidesOwnWindows
        }
    }

    /// One SCStream and what its frames mean. Replaced whole when the configuration changes.
    private struct Live {
        let stream: SCStream
        let geometry: FrameGeometry
        let options: StillOptions
        let ownWindowsHidden: Bool
    }

    /// How long ScreenCaptureKit took to answer the last setting up and the last stop, in
    /// milliseconds; `nil` for a call not made or not answered. For the capture bench.
    public struct Answers: Sendable, Equatable {
        public var shareableContent: Double?
        public var startCapture: Double?
        public var stopCapture: Double?
    }

    private let mailbox = FrameMailbox()
    private let encoder = StillEncoder()
    private let queue = DispatchQueue(label: "in.turtlebyte.flyhigh.capture", qos: .userInteractive)
    private let lock = NSLock()
    private var live: Live?
    private var current: Configuration
    private var ownWindowsWatch: (any NSObjectProtocol)?
    private var hidingOwnWindows = false
    /// The last setting up or stopping asked for. Each waits for the one before, so two never
    /// run at once and leave a stream nobody holds.
    private var settingUp: Task<Void, any Error>?
    private var sequence: UInt64 = 0
    private var answered = Answers()

    private init(_ configuration: Configuration) {
        current = configuration
    }

    deinit {
        if let ownWindowsWatch { NotificationCenter.default.removeObserver(ownWindowsWatch) }
    }

    /// Starts capturing.
    public static func start(_ configuration: Configuration = Configuration()) async throws -> ScreenStream {
        let screenStream = ScreenStream(configuration)
        try await screenStream.open(configuration)
        return screenStream
    }

    public var configuration: Configuration {
        lock.withLock { current }
    }

    /// Whether this process's windows are being left out. `false` while the process has no
    /// window ScreenCaptureKit knows of: there is nothing to leave out yet, and the stream
    /// starts leaving them out by itself when the first one appears.
    public var ownWindowsHidden: Bool {
        lock.withLock { live?.ownWindowsHidden ?? false }
    }

    public var answers: Answers {
        lock.withLock { answered }
    }

    /// The newest frame captured so far, without waiting. `nil` until the first frame.
    public var latestFrame: CapturedFrame? {
        mailbox.latest
    }

    /// The newest frame that arrived after `instant`, waiting for one if none has yet. Pass the
    /// time an input was posted to see its effect without a fixed sleep.
    public func nextFrame(arrivingAfter instant: Instant, timeout: Duration) async throws -> CapturedFrame {
        try await mailbox.next(arrivingAfter: instant, timeout: timeout)
    }

    /// What changed on screen since `frame` was captured, for a reader that did not see every
    /// frame in between.
    public func change(since frame: CapturedFrame) -> ScreenChange {
        mailbox.change(since: frame)
    }

    /// Changes what is captured: another display, one-app mode, other settings. Capture starts
    /// anew, so the next frame is a whole picture and frames from before are forgotten.
    public func reconfigure(_ configuration: Configuration) async throws {
        try await open(configuration)
    }

    public func stop() async {
        try? await oneAtATime {
            let old = self.lock.withLock { () -> Live? in
                defer { self.live = nil }
                return self.live
            }
            if let old {
                let asked = Instant.now
                let stopped = (try? await Self.stopCapture(old.stream)) != nil
                self.lock.withLock { self.answered.stopCapture = stopped ? Instant.now.milliseconds(since: asked) : nil }
            }
            self.mailbox.fail(.stopped(reason: "stopped by caller"))
        }
    }

    /// Stops a stream, waiting for ScreenCaptureKit no longer than `CaptureCall.patience`.
    private static func stopCapture(_ stream: SCStream) async throws {
        try await CaptureCall.answer { (answer: @escaping @Sendable (Result<Void, any Error>) -> Void) in
            stream.stopCapture { error in answer(error.map { .failure($0) } ?? .success(())) }
        }
    }

    /// What can be shared, waiting for ScreenCaptureKit no longer than `CaptureCall.patience`.
    private static func shareableContent() async throws -> SCShareableContent {
        try await CaptureCall.answer { (answer: @escaping @Sendable (Result<Listed, any Error>) -> Void) in
            SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: false) { content, error in
                if let content { answer(.success(Listed(content: content))) } else { answer(.failure(error ?? CaptureError.notAnswering)) }
            }
        }.content
    }

    /// ScreenCaptureKit's list of what can be shared, which it hands out once and nobody changes
    /// after: its own async version returns it across threads too. It is not marked Sendable.
    private struct Listed: @unchecked Sendable {
        let content: SCShareableContent
    }

    private func oneAtATime(_ work: @escaping @Sendable () async throws -> Void) async throws {
        let task = lock.withLock { () -> Task<Void, any Error> in
            let before = settingUp
            let task = Task {
                _ = await before?.result
                try await work()
            }
            settingUp = task
            return task
        }
        try await task.value
    }

    // MARK: Setting up

    struct Plan {
        let filter: SCContentFilter
        let configuration: SCStreamConfiguration
        let geometry: FrameGeometry
        let ownWindowsHidden: Bool
        /// How long ScreenCaptureKit took to say what can be shared.
        let contentMilliseconds: Double
    }

    /// Works out what to ask ScreenCaptureKit for. `longEdge` overrides the settings' own, for
    /// thumbnails.
    static func plan(_ configuration: Configuration, displayID: UInt32? = nil, longEdge: Int? = nil) async throws -> Plan {
        guard ScreenRecordingPermission.isGranted else {
            throw CaptureError.screenRecordingNotGranted
        }
        let asked = Instant.now
        let content = try await shareableContent()
        let contentMilliseconds = Instant.now.milliseconds(since: asked)
        let displayID = displayID ?? configuration.displayID ?? CGMainDisplayID()
        guard let display = content.displays.first(where: { $0.displayID == displayID }),
              let mode = CGDisplayCopyDisplayMode(displayID)
        else { throw CaptureError.displayNotFound(displayID) }

        let own = content.applications.filter { $0.processID == getpid() }
        let filter: SCContentFilter
        var ownWindowsHidden = false
        switch configuration.scope {
        case .everything:
            ownWindowsHidden = configuration.hidesOwnWindows && !own.isEmpty
            filter = SCContentFilter(
                display: display, excludingApplications: ownWindowsHidden ? own : [], exceptingWindows: []
            )
        case .application(let bundleIdentifier):
            let applications = content.applications.filter {
                $0.bundleIdentifier == bundleIdentifier && $0.processID != getpid()
            }
            guard !applications.isEmpty else { throw CaptureError.applicationNotRunning }
            filter = SCContentFilter(display: display, including: applications, exceptingWindows: [])
            ownWindowsHidden = true
        case .process(let processID):
            let applications = content.applications.filter { $0.processID == processID }
            guard !applications.isEmpty else { throw CaptureError.applicationNotRunning }
            filter = SCContentFilter(display: display, including: applications, exceptingWindows: [])
            ownWindowsHidden = processID != getpid()
        }

        let settings = configuration.settings
        let bounds = CGDisplayBounds(displayID)
        let size = FrameGeometry.fittedSize(
            nativeWidth: mode.pixelWidth, nativeHeight: mode.pixelHeight, longEdge: longEdge ?? settings.longEdge
        )
        let geometry = FrameGeometry(
            displayID: displayID,
            pixelWidth: size.width,
            pixelHeight: size.height,
            screenRect: bounds,
            displayScale: Double(mode.pixelWidth) / Double(bounds.width)
        )

        let stream = SCStreamConfiguration()
        stream.streamName = "FlyHigh"
        stream.width = size.width
        stream.height = size.height
        // The picture's size was rounded to whole pixels, so its shape differs from the
        // display's by a hair. Filling it keeps the mapping in `FrameGeometry` exact.
        stream.preservesAspectRatio = false
        stream.captureResolution = .best
        // Zero is the display's own refresh rate.
        stream.minimumFrameInterval = settings.maximumFramesPerSecond
            .map { CMTime(value: 1, timescale: CMTimeScale($0)) } ?? .zero
        stream.showsCursor = settings.showsPointer
        // What the hardware JPEG encoder takes as it is: no conversion between capture and file.
        // JPEG files hold full-range BT.601 colour, and readers assume sRGB.
        stream.pixelFormat = StillEncoder.pixelFormat
        stream.colorMatrix = CGDisplayStream.yCbCrMatrix_ITU_R_601_4
        stream.colorSpaceName = CGColorSpace.sRGB
        stream.backgroundColor = .black
        // The mailbox holds one buffer and a reader may hold a few more; eight is the most
        // ScreenCaptureKit allows.
        stream.queueDepth = 6
        return Plan(
            filter: filter, configuration: stream, geometry: geometry, ownWindowsHidden: ownWindowsHidden,
            contentMilliseconds: contentMilliseconds
        )
    }

    private func open(_ configuration: Configuration) async throws {
        try await oneAtATime { try await self.openNow(configuration) }
    }

    private func openNow(_ configuration: Configuration) async throws {
        let plan = try await Self.plan(configuration)
        let stream = SCStream(filter: plan.filter, configuration: plan.configuration, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)

        let next = Live(
            stream: stream,
            geometry: plan.geometry,
            options: configuration.settings.stillOptions,
            ownWindowsHidden: plan.ownWindowsHidden
        )
        // Frames of the old stream stop counting from here; its last ones may still be on
        // their way, and `stream(_:didOutputSampleBuffer:of:)` drops them.
        let old = lock.withLock { () -> Live? in
            defer {
                live = next
                current = configuration
            }
            return live
        }
        if old != nil {
            queue.sync { mailbox.reset(after: sequence) }
        }
        if let old { _ = try? await Self.stopCapture(old.stream) }
        let asked = Instant.now
        // SCStream is not marked Sendable; the late answer only stops it, which it allows
        // from any thread.
        nonisolated(unsafe) let unheld = stream
        do {
            try await CaptureCall.answer { (answer: @escaping @Sendable (Result<Void, any Error>) -> Void) in
                stream.startCapture { error in answer(error.map { .failure($0) } ?? .success(())) }
            } late: { _ in
                // Started after it was given up on: nobody holds it.
                unheld.stopCapture { _ in }
            }
            lock.withLock {
                answered = Answers(
                    shareableContent: plan.contentMilliseconds, startCapture: Instant.now.milliseconds(since: asked)
                )
            }
        } catch {
            // A stream that never started captures nothing: leave no stream behind that seems
            // to, so the next setting up starts afresh.
            lock.withLock {
                if live?.stream === stream { live = nil }
                answered = Answers(shareableContent: plan.contentMilliseconds)
            }
            mailbox.fail(.stopped(reason: error.localizedDescription))
            throw error
        }
        watchForOwnWindows(wanted: configuration.scope == .everything && configuration.hidesOwnWindows && !plan.ownWindowsHidden)
    }

    /// ScreenCaptureKit lists an app only once it has a window, and can leave out only apps it
    /// lists. So a stream started before this process's first window watches for one, and sets
    /// itself up again when it appears. AppKit tells of the window from its event loop, so this
    /// works in an app and not in a command-line tool. Until the stream is set up again, about
    /// half a second on macOS 27.2, the window is in the picture: open FlyHigh's windows before
    /// starting capture where that matters.
    private func watchForOwnWindows(wanted: Bool) {
        let stale = lock.withLock { () -> (any NSObjectProtocol)? in
            defer { ownWindowsWatch = nil }
            return ownWindowsWatch
        }
        if let stale { NotificationCenter.default.removeObserver(stale) }
        guard wanted else { return }

        let watch = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: nil, queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            Task { await self.hideOwnWindowsNow() }
        }
        lock.withLock { ownWindowsWatch = watch }
    }

    private func hideOwnWindowsNow() async {
        let wanted = lock.withLock { () -> Configuration? in
            guard !hidingOwnWindows, let live, !live.ownWindowsHidden else { return nil }
            hidingOwnWindows = true
            return current
        }
        guard let wanted else { return }
        defer { lock.withLock { hidingOwnWindows = false } }
        // The app is listed a moment after its window appears; ask a few times.
        for _ in 0..<20 {
            guard lock.withLock({ live?.ownWindowsHidden == false && current == wanted }) else { return }
            if let content = try? await Self.shareableContent(),
               content.applications.contains(where: { $0.processID == getpid() }) {
                try? await open(wanted)
                return
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    // MARK: Frames

    public func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        let arrived = Instant.now
        // An idle frame says the screen did not change and carries no picture: nothing to do.
        guard type == .screen, sampleBuffer.isValid,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              let info = attachments.first,
              let rawStatus = info[.status] as? Int,
              let status = SCFrameStatus(rawValue: rawStatus),
              status == .complete || status == .started,
              let displayTime = info[.displayTime] as? UInt64,
              let buffer = sampleBuffer.imageBuffer,
              let live = lock.withLock({ self.live }),
              live.stream === stream,
              CVPixelBufferGetWidth(buffer) == live.geometry.pixelWidth,
              CVPixelBufferGetHeight(buffer) == live.geometry.pixelHeight
        else { return }

        let geometry = live.geometry
        let dirty = Self.dirtyRects(info[.dirtyRects], in: geometry)
        // A new stream's first frames are not the screen yet. Seen on macOS 27.2: one frame that
        // says nothing changed and is blank, then sometimes one whose surface was not drawn on.
        let first = mailbox.latest == nil
        if first, status != .started, dirty.isEmpty || !StillEncoder.isPainted(buffer) { return }

        sequence += 1
        let whole = PixelRect(x: 0, y: 0, width: geometry.pixelWidth, height: geometry.pixelHeight)
        mailbox.deliver(CapturedFrame(
            sequence: sequence,
            arrived: arrived,
            displayTime: Instant(machAbsoluteTime: displayTime),
            geometry: geometry,
            // The first frame of a stream is a whole picture, whatever it says changed.
            changed: first ? [whole] : dirty,
            pixels: FramePixels(buffer: buffer, encoder: encoder, options: live.options)
        ))
    }

    /// The header says the rectangles come as `NSValue`; macOS 27.2 sends dictionaries. Both are
    /// read. They are in pixels of the frame, with fractions when the frame is scaled.
    static func dirtyRects(_ value: Any?, in geometry: FrameGeometry) -> [PixelRect] {
        guard let list = value as? [Any] else { return [] }
        return list.compactMap { item -> PixelRect? in
            let rect: CGRect? = if let value = item as? NSValue, String(cString: value.objCType).contains("CGRect") {
                value.rectValue
            } else if let dictionary = item as? NSDictionary {
                CGRect(dictionaryRepresentation: dictionary)
            } else {
                nil
            }
            return rect.flatMap {
                PixelRect(covering: $0, frameWidth: geometry.pixelWidth, frameHeight: geometry.pixelHeight)
            }
        }
    }

    public func stream(_ stream: SCStream, didStopWithError error: any Error) {
        guard lock.withLock({ live?.stream === stream }) else { return }
        mailbox.fail(.stopped(reason: error.localizedDescription))
    }

    // MARK: Other displays

    /// A small picture of one display, taken now. For the displays that are not the main view.
    public func thumbnail(of displayID: UInt32, masking screenRects: [CGRect] = []) async throws -> EncodedStill {
        let configuration = configuration
        let plan = try await Self.plan(
            configuration, displayID: displayID, longEdge: configuration.settings.thumbnailLongEdge
        )
        let sample = try await SCScreenshotManager.captureSampleBuffer(
            contentFilter: plan.filter, configuration: plan.configuration
        )
        let captured = Instant.now
        guard let buffer = sample.imageBuffer else { throw CaptureError.noPixels }
        let frame = CapturedFrame(
            sequence: 0,
            arrived: captured,
            displayTime: captured,
            geometry: plan.geometry,
            changed: [],
            pixels: FramePixels(buffer: buffer, encoder: encoder, options: configuration.settings.stillOptions)
        )
        return try frame.encoded(masking: screenRects)
    }

    /// Small pictures of every display but the one being captured, taken now.
    public func thumbnailsOfOtherDisplays() async throws -> [EncodedStill] {
        let main = configuration.displayID ?? CGMainDisplayID()
        var thumbnails: [EncodedStill] = []
        for display in Display.all where display.id != main {
            thumbnails.append(try await thumbnail(of: display.id))
        }
        return thumbnails
    }
}
