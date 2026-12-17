import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import ImageIO
import UniformTypeIdentifiers
import VideoToolbox

/// Turns a frame's picture into a file a model accepts.
///
/// JPEG is made by VideoToolbox's hardware JPEG encoder, straight from the frame's surface.
/// HEIC goes through ImageIO, the only public way to get an HEVC picture inside a HEIF file.
/// Pictures must be `420f`: two planes, full range, colour at half resolution.
final class StillEncoder: @unchecked Sendable {
    // @unchecked: everything that changes is touched under `lock`, one encode at a time.

    static let pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange

    /// Whether this Mac has the hardware JPEG encoder. Every Apple silicon Mac does; a virtual
    /// machine may not.
    static let isAvailable: Bool = (try? makeSession(width: 64, height: 64)) != nil

    private let lock = NSLock()
    private var session: VTCompressionSession?
    private var sessionSize: (width: Int, height: Int) = (0, 0)
    private var sessionQuality = -1.0
    private var frameNumber: CMTimeValue = 0
    /// Where a picture is copied to be masked, so the frame itself is never painted on.
    private var scratch: CVPixelBuffer?

    deinit {
        if let session { VTCompressionSessionInvalidate(session) }
    }

    func encode(_ buffer: CVPixelBuffer, as options: StillOptions, masking masks: [PixelRect]) throws(CaptureError) -> Data {
        guard CVPixelBufferGetPixelFormatType(buffer) == Self.pixelFormat else {
            throw .encodingFailed(status: kCVReturnInvalidPixelFormat)
        }
        lock.lock()
        defer { lock.unlock() }
        let picture = masks.isEmpty ? buffer : try maskedCopy(of: buffer, masks: masks)
        switch options.format {
        case .jpeg: return try jpeg(picture, quality: options.quality)
        case .heic: return try heic(picture, quality: options.quality)
        }
    }

    // MARK: JPEG

    private static func makeSession(width: Int, height: Int) throws(CaptureError) -> VTCompressionSession {
        var session: VTCompressionSession?
        let status = VTCompressionSessionCreate(
            allocator: nil,
            width: Int32(width),
            height: Int32(height),
            codecType: kCMVideoCodecType_JPEG,
            encoderSpecification: [
                kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: kCFBooleanTrue
            ] as CFDictionary,
            imageBufferAttributes: nil,
            compressedDataAllocator: nil,
            outputCallback: nil,
            refcon: nil,
            compressionSessionOut: &session
        )
        guard status == noErr, let session else { throw .encoderUnavailable(status: status) }
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        return session
    }

    private func jpeg(_ buffer: CVPixelBuffer, quality: Double) throws(CaptureError) -> Data {
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        if session == nil || sessionSize != (width, height) {
            if let session { VTCompressionSessionInvalidate(session) }
            session = try Self.makeSession(width: width, height: height)
            sessionSize = (width, height)
            sessionQuality = -1
        }
        guard let session else { throw .encoderUnavailable(status: kVTInvalidSessionErr) }
        if sessionQuality != quality {
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_Quality, value: quality as CFNumber)
            sessionQuality = quality
        }

        frameNumber += 1
        let output = Output()
        let status = VTCompressionSessionEncodeFrame(
            session,
            imageBuffer: buffer,
            presentationTimeStamp: CMTime(value: frameNumber, timescale: 600),
            duration: .invalid,
            frameProperties: nil,
            infoFlagsOut: nil
        ) { status, _, sample in
            output.status = status
            output.data = sample?.dataBuffer.flatMap(Self.data(of:))
        }
        guard status == noErr else { throw .encodingFailed(status: status) }
        // Waits for the handler above, so `output` is complete after this line.
        VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
        guard output.status == noErr, let data = output.data else { throw .encodingFailed(status: output.status) }
        return data
    }

    private final class Output: @unchecked Sendable {
        // @unchecked: written by the encoder's handler, read after the encoder has finished.
        var status: OSStatus = kVTInvalidSessionErr
        var data: Data?
    }

    private final class Retained: @unchecked Sendable {
        // @unchecked: only kept alive, never used.
        let block: CMBlockBuffer
        init(_ block: CMBlockBuffer) { self.block = block }
    }

    /// The encoder's bytes as `Data`, without copying them when they are in one piece.
    private static func data(of block: CMBlockBuffer) -> Data? {
        var pieceLength = 0
        var totalLength = 0
        var pointer: UnsafeMutablePointer<CChar>?
        let status = CMBlockBufferGetDataPointer(
            block, atOffset: 0, lengthAtOffsetOut: &pieceLength, totalLengthOut: &totalLength, dataPointerOut: &pointer
        )
        guard status == kCMBlockBufferNoErr, let pointer, totalLength > 0 else { return nil }
        if pieceLength == totalLength {
            let retained = Retained(block)
            return Data(bytesNoCopy: pointer, count: totalLength, deallocator: .custom { _, _ in _ = retained })
        }
        var data = Data(count: totalLength)
        let copied = data.withUnsafeMutableBytes {
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: totalLength, destination: $0.baseAddress!)
        }
        return copied == kCMBlockBufferNoErr ? data : nil
    }

    // MARK: HEIC

    private func heic(_ buffer: CVPixelBuffer, quality: Double) throws(CaptureError) -> Data {
        var image: CGImage?
        let status = VTCreateCGImageFromCVPixelBuffer(buffer, options: nil, imageOut: &image)
        guard status == noErr, let image else { throw .encodingFailed(status: status) }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.heic.identifier as CFString, 1, nil) else {
            throw .encoderUnavailable(status: kVTCouldNotFindVideoEncoderErr)
        }
        CGImageDestinationAddImage(
            destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
        )
        guard CGImageDestinationFinalize(destination) else { throw .encodingFailed(status: kVTVideoEncoderMalfunctionErr) }
        return data as Data
    }

    // MARK: Masking

    private func maskedCopy(of source: CVPixelBuffer, masks: [PixelRect]) throws(CaptureError) -> CVPixelBuffer {
        let width = CVPixelBufferGetWidth(source)
        let height = CVPixelBufferGetHeight(source)
        if scratch.map({ CVPixelBufferGetWidth($0) != width || CVPixelBufferGetHeight($0) != height }) ?? true {
            scratch = try Self.makeBuffer(width: width, height: height)
        }
        guard let scratch else { throw .encodingFailed(status: kCVReturnAllocationFailed) }
        try Self.copy(source, to: scratch)
        try Self.paint(masks, on: scratch)
        return scratch
    }

    /// A picture buffer of the format the encoder takes, on a surface the graphics chip can read.
    static func makeBuffer(width: Int, height: Int) throws(CaptureError) -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            nil, width, height, pixelFormat,
            [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary,
            &buffer
        )
        guard status == kCVReturnSuccess, let buffer else { throw .encodingFailed(status: status) }
        return buffer
    }

    private static func copy(_ source: CVPixelBuffer, to destination: CVPixelBuffer) throws(CaptureError) {
        guard CVPixelBufferLockBaseAddress(source, .readOnly) == kCVReturnSuccess else {
            throw .encodingFailed(status: kCVReturnError)
        }
        defer { CVPixelBufferUnlockBaseAddress(source, .readOnly) }
        guard CVPixelBufferLockBaseAddress(destination, []) == kCVReturnSuccess else {
            throw .encodingFailed(status: kCVReturnError)
        }
        defer { CVPixelBufferUnlockBaseAddress(destination, []) }
        for plane in 0..<2 {
            guard let from = CVPixelBufferGetBaseAddressOfPlane(source, plane),
                  let to = CVPixelBufferGetBaseAddressOfPlane(destination, plane)
            else { throw .encodingFailed(status: kCVReturnError) }
            let fromStride = CVPixelBufferGetBytesPerRowOfPlane(source, plane)
            let toStride = CVPixelBufferGetBytesPerRowOfPlane(destination, plane)
            let rows = CVPixelBufferGetHeightOfPlane(source, plane)
            if fromStride == toStride {
                memcpy(to, from, fromStride * rows)
            } else {
                let bytes = min(fromStride, toStride)
                for row in 0..<rows {
                    memcpy(to + row * toStride, from + row * fromStride, bytes)
                }
            }
        }
        CVBufferPropagateAttachments(source, destination)
    }

    /// Whether every part of a picture was drawn. A surface nothing was drawn on holds zeroes,
    /// and brightness, blue difference and red difference all zero is a colour no screen can
    /// show, so it is found without guessing. Looks at a grid of 64 pixels.
    static func isPainted(_ buffer: CVPixelBuffer) -> Bool {
        guard CVPixelBufferGetPixelFormatType(buffer) == pixelFormat,
              CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess
        else { return false }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let luma = CVPixelBufferGetBaseAddressOfPlane(buffer, 0),
              let chroma = CVPixelBufferGetBaseAddressOfPlane(buffer, 1)
        else { return false }
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        let lumaStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        let chromaStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
        for row in 0..<8 {
            for column in 0..<8 {
                let x = ((2 * column + 1) * width / 16) & ~1
                let y = ((2 * row + 1) * height / 16) & ~1
                let colour = chroma + (y / 2) * chromaStride + x
                if luma.load(fromByteOffset: y * lumaStride + x, as: UInt8.self) == 0,
                   colour.load(as: UInt16.self) == 0 {
                    return false
                }
            }
        }
        return true
    }

    /// Paints `masks` black. Colour is stored for squares of two by two pixels, so a mask's
    /// edges move outwards to even pixels: a little more is hidden, never less.
    static func paint(_ masks: [PixelRect], on buffer: CVPixelBuffer) throws(CaptureError) {
        guard CVPixelBufferGetPixelFormatType(buffer) == pixelFormat,
              CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess
        else { throw .encodingFailed(status: kCVReturnInvalidPixelFormat) }
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let luma = CVPixelBufferGetBaseAddressOfPlane(buffer, 0),
              let chroma = CVPixelBufferGetBaseAddressOfPlane(buffer, 1)
        else { throw .encodingFailed(status: kCVReturnError) }
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        let lumaStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        let chromaStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)

        for mask in masks {
            let left = max(0, mask.x) & ~1
            let top = max(0, mask.y) & ~1
            let right = min(width, (mask.x + mask.width + 1) & ~1)
            let bottom = min(height, (mask.y + mask.height + 1) & ~1)
            guard right > left, bottom > top else { continue }
            for row in top..<bottom {
                memset(luma + row * lumaStride + left, 0, right - left)
            }
            // One row of colour per two rows of picture; two bytes (blue and red difference) per
            // two pixels. 128 is no colour.
            for row in (top / 2)..<((bottom + 1) / 2) {
                memset(chroma + row * chromaStride + left, 128, ((right + 1) & ~1) - left)
            }
        }
    }
}
