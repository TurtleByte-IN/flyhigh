import CoreGraphics
import Foundation
import ImageIO
import Testing

@testable import Model

/// What Gemini Live 1 writes for a one-number size (a scroll amount, a circle's radius, a line's
/// width) on its scale of 0 to 1000, on frames of different shapes (FLY-47). Off unless asked
/// for, apart from the live check because it makes 30 requests billed to the Gemini key:
///
///     FLYHIGH_LIVE_SIZES=1 doppler run --project flyhigh --config prd -- swift test --filter GeminiLiveSizes
///
/// Each scene is drawn with a thing of known size in frame pixels and the model is asked for a
/// size equal to it. The number it writes is read three ways (frame pixels, 0 to 1000 across,
/// 0 to 1000 down) and printed, one `SIZES` line a reply. `FLYHIGH_SIZES_RUNS` sets the replies
/// per scene (2). It fails only when a scroll goes the wrong way, which the normalised prompt's
/// scroll line is there to prevent.
@Suite(
    .enabled(if: ProcessInfo.processInfo.environment["FLYHIGH_LIVE_SIZES"] == "1"
        && !(ProcessInfo.processInfo.environment["GEMINI_API_KEY"] ?? "").isEmpty),
    .timeLimit(.minutes(5))
)
struct GeminiLiveSizesLiveTests {
    enum Kind: String, Sendable, CaseIterable {
        case disc, horizontalBar, verticalBar, scrollDown, scrollRight
    }

    struct Scene: Sendable, CustomTestStringConvertible {
        let kind: Kind
        let width: Int
        let height: Int
        var testDescription: String { "\(kind.rawValue) \(width)x\(height)" }

        /// The thing drawn, in frame pixels, origin top left, off centre.
        var shape: CGRect {
            let (w, h) = (CGFloat(width), CGFloat(height))
            switch kind {
            case .disc:
                let r = min(w, h) / 8
                return CGRect(x: w * 0.62 - r, y: h * 0.35 - r, width: 2 * r, height: 2 * r)
            case .horizontalBar: return CGRect(x: w * 0.2, y: h * 0.6, width: w * 0.5, height: 60)
            case .verticalBar: return CGRect(x: w * 0.3, y: h * 0.15, width: 60, height: h * 0.6)
            case .scrollDown: return CGRect(x: w * 0.55, y: h * 0.2, width: 160, height: 180)
            case .scrollRight: return CGRect(x: w * 0.2, y: h * 0.55, width: 200, height: 120)
            }
        }

        /// The size asked for, in frame pixels, and the axis it lies along.
        var expected: (pixels: Double, across: Bool) {
            switch kind {
            case .disc: (shape.width / 2, true)
            case .horizontalBar: (shape.height, false)
            case .verticalBar: (shape.width, true)
            case .scrollDown: (shape.height, false)
            case .scrollRight: (shape.width, true)
            }
        }

        var request: String {
            switch kind {
            case .disc:
                "Draw a red circle exactly on the outline of the blue disc, the same size as the disc. Then write done."
            case .horizontalBar:
                "Draw a red line along the middle of the green bar, from its left end to its right end, "
                    + "exactly as thick as the bar is tall. Then write done."
            case .verticalBar:
                "Draw a red line along the middle of the green bar, from its top end to its bottom end, "
                    + "exactly as thick as the bar is wide. Then write done."
            case .scrollDown:
                "Scroll down by exactly the height of the orange box, so the content moves up by that much. "
                    + "Then write done."
            case .scrollRight:
                "Scroll right by exactly the width of the orange box, so the content moves left by that much. "
                    + "Then write done."
            }
        }

        func picture() throws -> EncodedFrame {
            let context = try #require(CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            ))
            context.setFillColor(CGColor(red: 0.95, green: 0.95, blue: 0.95, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            // CoreGraphics counts from the bottom left.
            let flipped = CGRect(x: shape.minX, y: CGFloat(height) - shape.maxY, width: shape.width, height: shape.height)
            switch kind {
            case .disc:
                context.setFillColor(CGColor(red: 0.1, green: 0.4, blue: 0.9, alpha: 1))
                context.fillEllipse(in: flipped)
            case .horizontalBar, .verticalBar:
                context.setFillColor(CGColor(red: 0.1, green: 0.7, blue: 0.3, alpha: 1))
                context.fill(flipped)
            case .scrollDown, .scrollRight:
                // Text-like rows so the picture reads as scrollable content.
                context.setFillColor(CGColor(red: 0.75, green: 0.75, blue: 0.75, alpha: 1))
                for y in stride(from: 20, to: height - 20, by: 36) {
                    context.fill(CGRect(x: 30, y: y, width: width - 60, height: 12))
                }
                context.setFillColor(CGColor(red: 1, green: 0.55, blue: 0.1, alpha: 1))
                context.fill(flipped)
            }
            let image = try #require(context.makeImage())
            let data = NSMutableData()
            let destination = try #require(CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil))
            CGImageDestinationAddImage(destination, image, nil)
            #expect(CGImageDestinationFinalize(destination))
            return EncodedFrame(data: data as Data, mediaType: "image/jpeg", pixelWidth: width, pixelHeight: height, capturedAt: 10)
        }

        /// The one size a reply wrote for this scene, as the model wrote it.
        func written(in lines: [String]) -> Double? {
            for line in lines {
                let words = line.split(separator: " ")
                guard let verb = words.first else { continue }
                switch kind {
                case .disc where verb == "circle" && words.count > 1:
                    let parts = words[1].split(separator: ",")
                    if parts.count == 3 { return Double(parts[2]) }
                case .horizontalBar, .verticalBar:
                    guard verb == "line", let at = words.firstIndex(of: "width"), at + 1 < words.count else { continue }
                    return Double(words[at + 1])
                case .scrollDown where verb == "scroll" && words.count > 1:
                    return Double(words[1].split(separator: ",")[0])
                case .scrollRight where verb == "scroll" && words.count > 1:
                    let parts = words[1].split(separator: ",")
                    if parts.count == 2 { return Double(parts[1]) }
                default: continue
                }
            }
            return nil
        }
    }

    static let shapes = [(1280, 720), (800, 800), (600, 900)]
    static let scenes = Kind.allCases.flatMap { kind in shapes.map { Scene(kind: kind, width: $0.0, height: $0.1) } }

    @Test(arguments: scenes)
    func whatItWritesForASize(scene: Scene) async throws {
        let key = try #require(ProcessInfo.processInfo.environment["GEMINI_API_KEY"])
        let runs = Int(ProcessInfo.processInfo.environment["FLYHIGH_SIZES_RUNS"] ?? "") ?? 2
        for run in 1...runs {
            var settings = ModelSettings()
            settings.choice = .geminiLive
            let engine = try LiveEngine(settings: settings, keys: FixedKey(key: key))
            defer { engine.stop() }
            let reply = try await collect(engine.respond(to: TurnInput(
                instruction: scene.request, frame: try scene.picture(),
                clock: TurnClock(now: Date(), monotonicSeconds: 10.5)
            )))
            let value = scene.written(in: reply.lines)
            let (w, h) = (Double(scene.width), Double(scene.height))
            let expected = scene.expected
            let row: [String: Any] = [
                "scene": scene.kind.rawValue, "frame": "\(scene.width)x\(scene.height)", "run": run,
                "expected_pixels": expected.pixels,
                "expected_across": (expected.pixels / w * 1000).rounded(),
                "expected_down": (expected.pixels / h * 1000).rounded(),
                "written": value as Any? ?? NSNull(),
                "lines": reply.lines,
            ]
            let json = try JSONSerialization.data(withJSONObject: row, options: [.sortedKeys, .withoutEscapingSlashes])
            print("SIZES " + String(decoding: json, as: UTF8.self))
            if scene.kind == .scrollDown || scene.kind == .scrollRight {
                #expect((value ?? 0) > 0, "\(scene.kind) went the wrong way or not at all: \(reply.lines)")
            }
        }
    }
}
