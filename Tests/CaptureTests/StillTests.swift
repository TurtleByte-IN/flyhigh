import Clocks
import CoreGraphics
import CoreVideo
import Foundation
import ImageIO
import Testing

@testable import Capture

/// A picture of the encoder's format, grey all over.
private func greyBuffer(width: Int, height: Int) throws -> CVPixelBuffer {
    let buffer = try StillEncoder.makeBuffer(width: width, height: height)
    CVPixelBufferLockBaseAddress(buffer, [])
    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
    for plane in 0..<2 {
        memset(
            CVPixelBufferGetBaseAddressOfPlane(buffer, plane), plane == 0 ? 200 : 90,
            CVPixelBufferGetBytesPerRowOfPlane(buffer, plane) * CVPixelBufferGetHeightOfPlane(buffer, plane)
        )
    }
    return buffer
}

private func byte(_ buffer: CVPixelBuffer, plane: Int, x: Int, y: Int) -> UInt8 {
    CVPixelBufferLockBaseAddress(buffer, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
    return CVPixelBufferGetBaseAddressOfPlane(buffer, plane)!
        .load(fromByteOffset: y * CVPixelBufferGetBytesPerRowOfPlane(buffer, plane) + x, as: UInt8.self)
}

/// The red, green and blue of one pixel of an encoded picture, and the picture's size.
private func decoded(_ data: Data, x: Int, y: Int) throws -> (size: (Int, Int), rgb: [UInt8]) {
    let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
    let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    var pixel = [UInt8](repeating: 0, count: 4)
    let context = try #require(CGContext(
        data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
    ))
    // Core Graphics counts rows from the bottom.
    context.draw(image, in: CGRect(x: -x, y: -(image.height - 1 - y), width: image.width, height: image.height))
    return ((image.width, image.height), Array(pixel.prefix(3)))
}

@Suite struct MaskPaintingTests {
    @Test func paintsTheMaskBlackAndLeavesTheRestAlone() throws {
        let buffer = try greyBuffer(width: 64, height: 32)
        try StillEncoder.paint([PixelRect(x: 10, y: 8, width: 12, height: 6)], on: buffer)
        #expect(byte(buffer, plane: 0, x: 10, y: 8) == 0)
        #expect(byte(buffer, plane: 0, x: 21, y: 13) == 0)
        #expect(byte(buffer, plane: 1, x: 10, y: 4) == 128)
        #expect(byte(buffer, plane: 1, x: 21, y: 6) == 128)
        #expect(byte(buffer, plane: 0, x: 9, y: 8) == 200)
        #expect(byte(buffer, plane: 0, x: 22, y: 8) == 200)
        #expect(byte(buffer, plane: 0, x: 10, y: 7) == 200)
        #expect(byte(buffer, plane: 0, x: 10, y: 14) == 200)
        #expect(byte(buffer, plane: 1, x: 9, y: 4) == 90)
        #expect(byte(buffer, plane: 1, x: 22, y: 4) == 90)
        #expect(byte(buffer, plane: 1, x: 10, y: 3) == 90)
        #expect(byte(buffer, plane: 1, x: 10, y: 7) == 90)
    }

    @Test func anOddMaskGrowsToEvenPixelsSoNoColourShowsAtItsEdge() throws {
        let buffer = try greyBuffer(width: 64, height: 32)
        try StillEncoder.paint([PixelRect(x: 11, y: 9, width: 2, height: 2)], on: buffer)
        for (x, y) in [(10, 8), (13, 11)] {
            #expect(byte(buffer, plane: 0, x: x, y: y) == 0)
        }
        #expect(byte(buffer, plane: 0, x: 14, y: 8) == 200)
        #expect(byte(buffer, plane: 1, x: 10, y: 4) == 128)
        #expect(byte(buffer, plane: 1, x: 13, y: 5) == 128)
        #expect(byte(buffer, plane: 1, x: 14, y: 4) == 90)
    }

    @Test func aMaskOutsideThePictureIsCutToIt() throws {
        let buffer = try greyBuffer(width: 64, height: 32)
        try StillEncoder.paint([PixelRect(x: 60, y: 30, width: 100, height: 100), PixelRect(x: -5, y: -5, width: 2, height: 2)], on: buffer)
        #expect(byte(buffer, plane: 0, x: 63, y: 31) == 0)
        #expect(byte(buffer, plane: 1, x: 63, y: 15) == 128)
        #expect(byte(buffer, plane: 0, x: 0, y: 0) == 200)
    }
}

@Suite struct UnpaintedSurfaceTests {
    private func fill(_ buffer: CVPixelBuffer, luma: Int32, colour: Int32) {
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        for plane in 0..<2 {
            memset(
                CVPixelBufferGetBaseAddressOfPlane(buffer, plane), plane == 0 ? luma : colour,
                CVPixelBufferGetBytesPerRowOfPlane(buffer, plane) * CVPixelBufferGetHeightOfPlane(buffer, plane)
            )
        }
    }

    @Test func aSurfaceOfZeroesWasNeverDrawnOn() throws {
        let buffer = try StillEncoder.makeBuffer(width: 64, height: 32)
        fill(buffer, luma: 0, colour: 0)
        #expect(!StillEncoder.isPainted(buffer))
    }

    @Test func aBlackScreenIsAPicture() throws {
        let buffer = try StillEncoder.makeBuffer(width: 64, height: 32)
        fill(buffer, luma: 0, colour: 128)
        #expect(StillEncoder.isPainted(buffer))
    }

    @Test func aSurfaceDrawnOnOnlyInPartIsNotYetAPicture() throws {
        let buffer = try greyBuffer(width: 64, height: 32)
        #expect(StillEncoder.isPainted(buffer))
        CVPixelBufferLockBaseAddress(buffer, [])
        for plane in 0..<2 {
            // The lower half of both planes back to zeroes.
            let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, plane)
            let rows = CVPixelBufferGetHeightOfPlane(buffer, plane)
            memset(CVPixelBufferGetBaseAddressOfPlane(buffer, plane)! + stride * (rows / 2), 0, stride * (rows / 2))
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        #expect(!StillEncoder.isPainted(buffer))
    }
}

/// These need the hardware JPEG encoder. Every Apple silicon Mac has it; CI's virtual machine
/// may not.
@Suite(.enabled(if: StillEncoder.isAvailable)) struct StillEncodingTests {
    private let geometry = FrameGeometry(
        displayID: 1, pixelWidth: 320, pixelHeight: 200,
        screenRect: CGRect(x: 0, y: 0, width: 640, height: 400), displayScale: 2
    )

    private func frame() throws -> CapturedFrame {
        CapturedFrame(
            sequence: 1,
            arrived: .now,
            displayTime: .now,
            geometry: geometry,
            changed: [],
            pixels: FramePixels(
                buffer: try greyBuffer(width: 320, height: 200), encoder: StillEncoder(), options: StillOptions()
            )
        )
    }

    @Test(arguments: StillFormat.allCases) func aStillIsAFileOfItsFormatAtTheFramesSize(format: StillFormat) throws {
        let frame = try frame()
        let still = try frame.encoded(as: StillOptions(format: format, quality: 0.7))
        let picture = try decoded(still.data, x: 5, y: 5)
        #expect(picture.size == (320, 200))
        #expect(still.format == format)
        #expect(still.geometry == geometry)
        #expect(still.captured == frame.arrived)
        #expect(still.ready >= frame.arrived)
        // Luma 200 with a blue-green cast: bright, far from black.
        #expect(picture.rgb.allSatisfy { $0 > 100 })
        let source = try #require(CGImageSourceCreateWithData(still.data as CFData, nil))
        let type = try #require(CGImageSourceGetType(source)) as String
        #expect(type == (format == .jpeg ? "public.jpeg" : "public.heic"))
    }

    @Test(arguments: StillFormat.allCases) func whatIsUnderAMaskNeverReachesTheFile(format: StillFormat) throws {
        // Screen points: twice the pixels here. Pixels 100...139 across, 50...69 down.
        let still = try frame().encoded(
            masking: [CGRect(x: 200, y: 100, width: 80, height: 40)], as: StillOptions(format: format, quality: 0.7)
        )
        #expect(try decoded(still.data, x: 120, y: 60).rgb.allSatisfy { $0 < 12 })
        #expect(try decoded(still.data, x: 104, y: 54).rgb.allSatisfy { $0 < 12 })
        #expect(try decoded(still.data, x: 60, y: 60).rgb.allSatisfy { $0 > 100 })
        #expect(try decoded(still.data, x: 120, y: 120).rgb.allSatisfy { $0 > 100 })
    }

    @Test func maskingDoesNotPaintOnTheFrameItself() throws {
        let frame = try frame()
        _ = try frame.encoded(masking: [CGRect(x: 200, y: 100, width: 80, height: 40)])
        let plain = try frame.encoded()
        #expect(try decoded(plain.data, x: 120, y: 60).rgb.allSatisfy { $0 > 100 })
    }

    @Test func theSamePictureIsEncodedOnce() throws {
        let frame = try frame()
        let first = try frame.encoded()
        let again = try frame.encoded()
        #expect(first == again)
        let masked = try frame.encoded(masking: [CGRect(x: 0, y: 0, width: 20, height: 20)])
        #expect(masked.data != first.data)
    }

    @Test func aFrameWithoutAPictureCannotBeEncoded() {
        #expect(throws: CaptureError.noPixels) { try testFrame(arrivingAt: 1).encoded() }
    }
}

@Suite struct CaptureSettingsTests {
    private func emptyDefaults() throws -> UserDefaults {
        let name = "flyhigh.capture.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test func nothingStoredGivesTheDefaults() throws {
        #expect(CaptureSettings(defaults: try emptyDefaults()) == CaptureSettings())
        #expect(CaptureSettings().format == .jpeg)
        #expect(CaptureSettings().longEdge == 1568)
    }

    @Test func whatIsSavedIsReadBackUnderTheModulesKeys() throws {
        let defaults = try emptyDefaults()
        var settings = CaptureSettings()
        settings.longEdge = 2576
        settings.format = .heic
        settings.quality = 0.5
        settings.maximumFramesPerSecond = 30
        settings.showsPointer = false
        settings.thumbnailLongEdge = 200
        settings.save(to: defaults)
        #expect(CaptureSettings(defaults: defaults) == settings)
        #expect(defaults.integer(forKey: "flyhigh.capture.longEdge") == 2576)
        #expect(defaults.string(forKey: "flyhigh.capture.format") == "heic")

        settings.maximumFramesPerSecond = nil
        settings.save(to: defaults)
        #expect(CaptureSettings(defaults: defaults).maximumFramesPerSecond == nil)
    }

    @Test func aStoredValueOutOfRangeKeepsTheDefault() throws {
        let defaults = try emptyDefaults()
        defaults.set(0, forKey: "flyhigh.capture.longEdge")
        defaults.set("bmp", forKey: "flyhigh.capture.format")
        defaults.set(7.0, forKey: "flyhigh.capture.quality")
        defaults.set(-3, forKey: "flyhigh.capture.maximumFramesPerSecond")
        let settings = CaptureSettings(defaults: defaults)
        #expect(settings.longEdge == 1568)
        #expect(settings.format == .jpeg)
        #expect(settings.quality == 1)
        #expect(settings.maximumFramesPerSecond == nil)
    }
}
