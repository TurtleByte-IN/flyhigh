import Clocks
import CoreGraphics
import CoreMedia
import Foundation
import ScreenCaptureKit

/// One frame of the screen, as timing and size. Pixel access comes with the capture pipeline.
public struct CapturedFrame: Sendable, Equatable {
    /// When ScreenCaptureKit handed the frame to this process.
    public let arrived: Instant
    /// When the frame was unpacked and ready to be sent on. Nothing is encoded yet, so this is
    /// moments after `arrived`.
    public let ready: Instant
    /// When the display shows the frame, by ScreenCaptureKit's display time. Measured on this
    /// Mac, this is about one refresh later than `arrived`: frames reach us before the screen.
    public let displayTime: Instant
    public let pixelWidth: Int
    public let pixelHeight: Int

    public init(arrived: Instant, ready: Instant, displayTime: Instant, pixelWidth: Int, pixelHeight: Int) {
        self.arrived = arrived
        self.ready = ready
        self.displayTime = displayTime
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
    }
}

public enum CaptureError: Error, Equatable {
    case screenRecordingNotGranted
    case mainDisplayNotFound
    /// No new frame arrived in time. The screen did not change, or capture stalled.
    case timedOut
    case stopped(reason: String)
}

/// A running capture of the main display through ScreenCaptureKit.
///
/// ScreenCaptureKit delivers a frame only when the screen changes, so a still screen yields none.
public final class ScreenStream: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    // @unchecked: `stream` is written once, in `start`, before the object is shared; everything
    // that changes afterwards lives in `mailbox`, which locks.

    public struct Configuration: Sendable {
        public var framesPerSecond: Int
        public var showsCursor: Bool

        public init(framesPerSecond: Int = 60, showsCursor: Bool = true) {
            self.framesPerSecond = framesPerSecond
            self.showsCursor = showsCursor
        }
    }

    private let mailbox = FrameMailbox()
    private let queue = DispatchQueue(label: "in.turtlebyte.flyhigh.capture", qos: .userInteractive)
    private var stream: SCStream?

    /// Starts capturing the main display at its native pixel size.
    public static func start(_ configuration: Configuration = Configuration()) async throws -> ScreenStream {
        guard ScreenRecordingPermission.isGranted else {
            throw CaptureError.screenRecordingNotGranted
        }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let mainDisplayID = CGMainDisplayID()
        guard let display = content.displays.first(where: { $0.displayID == mainDisplayID }) else {
            throw CaptureError.mainDisplayNotFound
        }

        let filter = SCContentFilter(display: display, excludingWindows: [])
        let scale = CGFloat(filter.pointPixelScale)
        let streamConfiguration = SCStreamConfiguration()
        streamConfiguration.width = Int(filter.contentRect.width * scale)
        streamConfiguration.height = Int(filter.contentRect.height * scale)
        streamConfiguration.minimumFrameInterval = CMTime(
            value: 1, timescale: CMTimeScale(configuration.framesPerSecond)
        )
        streamConfiguration.showsCursor = configuration.showsCursor
        streamConfiguration.pixelFormat = kCVPixelFormatType_32BGRA

        let screenStream = ScreenStream()
        let stream = SCStream(filter: filter, configuration: streamConfiguration, delegate: screenStream)
        try stream.addStreamOutput(screenStream, type: .screen, sampleHandlerQueue: screenStream.queue)
        screenStream.stream = stream
        try await stream.startCapture()
        return screenStream
    }

    /// The newest frame captured so far.
    public var latestFrame: CapturedFrame? {
        mailbox.latest
    }

    /// The newest frame that arrived after `instant`, waiting for one if none has yet.
    public func nextFrame(arrivingAfter instant: Instant, timeout: Duration) async throws -> CapturedFrame {
        try await mailbox.next(arrivingAfter: instant, timeout: timeout)
    }

    public func stop() async {
        try? await stream?.stopCapture()
        mailbox.fail(.stopped(reason: "stopped by caller"))
    }

    public func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        let arrived = Instant.now
        guard type == .screen, sampleBuffer.isValid,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              let info = attachments.first,
              let rawStatus = info[.status] as? Int,
              let status = SCFrameStatus(rawValue: rawStatus),
              status == .complete || status == .started,
              let displayTime = info[.displayTime] as? UInt64,
              let pixelBuffer = sampleBuffer.imageBuffer
        else { return }

        let pixelWidth = CVPixelBufferGetWidth(pixelBuffer)
        let pixelHeight = CVPixelBufferGetHeight(pixelBuffer)
        mailbox.deliver(CapturedFrame(
            arrived: arrived,
            ready: .now,
            displayTime: Instant(machAbsoluteTime: displayTime),
            pixelWidth: pixelWidth,
            pixelHeight: pixelHeight
        ))
    }

    public func stream(_ stream: SCStream, didStopWithError error: any Error) {
        mailbox.fail(.stopped(reason: error.localizedDescription))
    }
}
