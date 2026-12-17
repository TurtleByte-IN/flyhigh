import Clocks
import CoreGraphics
import CoreVideo
import Foundation

/// One frame of the screen. Its picture stays on the graphics chip until a still is asked for.
///
/// Do not keep frames: each holds one of the few picture buffers ScreenCaptureKit owns, and
/// capture stalls when all are held. Keep the `EncodedStill` or the `FrameGeometry` instead.
public struct CapturedFrame: Sendable, Equatable {
    /// Counts up by one per frame of a stream, from 1.
    public let sequence: UInt64
    /// The capture time: when ScreenCaptureKit handed the frame to this process.
    public let arrived: Instant
    /// When the display shows the frame, by ScreenCaptureKit's display time. About one refresh
    /// later than `arrived`: frames reach us before the screen.
    public let displayTime: Instant
    /// The frame's size and where its pixels are on the screen.
    public let geometry: FrameGeometry
    /// What changed since the frame before, as ScreenCaptureKit reports it. The first frame of a
    /// stream is changed everywhere. Empty when nothing visible changed.
    public let changed: [PixelRect]

    let pixels: FramePixels?

    init(
        sequence: UInt64,
        arrived: Instant,
        displayTime: Instant,
        geometry: FrameGeometry,
        changed: [PixelRect],
        pixels: FramePixels? = nil
    ) {
        self.sequence = sequence
        self.arrived = arrived
        self.displayTime = displayTime
        self.geometry = geometry
        self.changed = changed
        self.pixels = pixels
    }

    public var pixelWidth: Int { geometry.pixelWidth }
    public var pixelHeight: Int { geometry.pixelHeight }

    /// The smallest rectangle holding everything in `changed`.
    public var changedBounds: PixelRect? {
        changed.dropFirst().reduce(changed.first) { $0?.union($1) }
    }

    /// The still picture of this frame, ready to send to a model.
    ///
    /// - Parameters:
    ///   - screenRects: Rectangles in screen points to paint black before encoding, such as
    ///     password fields. What is under them never leaves the frame.
    ///   - options: The format and quality; `nil` uses the stream's settings.
    ///
    /// Asking again for the same picture returns the first one without encoding again.
    public func encoded(masking screenRects: [CGRect] = [], as options: StillOptions? = nil) throws(CaptureError) -> EncodedStill {
        guard let pixels else { throw .noPixels }
        let masks = screenRects.compactMap { geometry.pixelRect(coveringScreenRect: $0) }
        return try pixels.still(of: self, masks: masks, options: options)
    }
}

/// A frame as a file a model accepts.
public struct EncodedStill: Sendable, Equatable {
    public let data: Data
    public let format: StillFormat
    /// The picture's size and where its pixels are on the screen.
    public let geometry: FrameGeometry
    /// The capture time of the frame this is a picture of.
    public let captured: Instant
    /// When the display shows the frame this is a picture of.
    public let displayTime: Instant
    /// When the picture was ready to send.
    public let ready: Instant
    /// What masking and encoding took.
    public let encodeMilliseconds: Double

    public var mimeType: String { format.mimeType }
}

/// A frame's picture and what was already made of it.
final class FramePixels: @unchecked Sendable, Equatable {
    // @unchecked: `buffer` is only ever read, and `stills` is touched under `lock`.

    private struct Key: Hashable {
        let options: StillOptions
        let masks: [PixelRect]
    }

    private let buffer: CVPixelBuffer
    private let encoder: StillEncoder
    private let options: StillOptions
    private let lock = NSLock()
    private var stills: [Key: EncodedStill] = [:]

    init(buffer: CVPixelBuffer, encoder: StillEncoder, options: StillOptions) {
        self.buffer = buffer
        self.encoder = encoder
        self.options = options
    }

    static func == (lhs: FramePixels, rhs: FramePixels) -> Bool {
        lhs === rhs
    }

    func still(of frame: CapturedFrame, masks: [PixelRect], options: StillOptions?) throws(CaptureError) -> EncodedStill {
        let key = Key(options: options ?? self.options, masks: masks)
        if let made = lock.withLock({ stills[key] }) {
            return made
        }
        let started = Instant.now
        let data = try encoder.encode(buffer, as: key.options, masking: masks)
        let ready = Instant.now
        let still = EncodedStill(
            data: data,
            format: key.options.format,
            geometry: frame.geometry,
            captured: frame.arrived,
            displayTime: frame.displayTime,
            ready: ready,
            encodeMilliseconds: ready.milliseconds(since: started)
        )
        lock.withLock { stills[key] = still }
        return still
    }
}
