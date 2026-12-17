import CoreGraphics
import Foundation
import ImageIO
import Testing

@testable import Model

/// One real live session per service. Off unless asked for, because it needs keys, the network
/// and a few cents:
///
///     FLYHIGH_LIVE=1 doppler run --project flyhigh --config dev -- swift test --filter LiveSession
///
/// A service whose key is not in the environment is skipped. No sound is played and the
/// microphone is not used: the spoken request is a recording from the Hearing tests.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["FLYHIGH_LIVE"] == "1"), .timeLimit(.minutes(2)))
struct LiveSessionLiveTests {
    struct Target: Sendable, CustomTestStringConvertible {
        let choice: ModelChoice
        let key: String
        var testDescription: String { "\(choice.provider) \(choice.model)" }
    }

    static let targets: [Target] = [
        (ModelChoice.realtime, "OPENAI_API_KEY"), (.geminiLive, "GEMINI_API_KEY"),
    ].compactMap { choice, name in
        guard let key = ProcessInfo.processInfo.environment[name], !key.isEmpty else { return nil }
        return Target(choice: choice, key: key)
    }

    private static let verbs: Set<Substring> = [
        "move", "click", "hold", "release", "press", "hotkey", "text", "scroll", "sleep", "wait", "confirm",
        "open", "say", "done", "line", "circle", "arc", "polyline", "box", "label", "platter", "clear",
    ]

    /// A window with one blue button in the middle, 800 by 500 pixels, as JPEG: the one format
    /// both services take.
    private static func picture() throws -> EncodedFrame {
        let (width, height) = (800, 500)
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        context.setFillColor(CGColor(red: 0.95, green: 0.95, blue: 0.95, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(red: 0.1, green: 0.4, blue: 0.9, alpha: 1))
        context.fill(CGRect(x: 340, y: 220, width: 120, height: 60))
        let image = try #require(context.makeImage())
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return EncodedFrame(data: data as Data, mediaType: "image/jpeg", pixelWidth: width, pixelHeight: height, capturedAt: 10)
    }

    /// The samples of a 16 kHz mono 16-bit WAV file from the Hearing tests.
    private static func recording(_ name: String) throws -> [Int16] {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "HearingTests/Samples/\(name)")
        let file = try Data(contentsOf: url)
        let marker = try #require(file.range(of: Data("data".utf8)))
        let body = file[(marker.upperBound + 4)...]
        return body.withUnsafeBytes { bytes in
            (0..<bytes.count / 2).map { Int16(littleEndian: bytes.loadUnaligned(fromByteOffset: $0 * 2, as: Int16.self)) }
        }
    }

    private func engine(_ target: Target, _ change: (inout ModelSettings) -> Void = { _ in }) throws -> LiveEngine {
        var settings = ModelSettings()
        settings.choice = target.choice
        change(&settings)
        return try LiveEngine(settings: settings, keys: FixedKey(key: target.key))
    }

    @Test(arguments: targets)
    func aTypedRequestWithAFrameReturnsAClickOnTheButton(target: Target) async throws {
        let engine = try engine(target)
        defer { engine.stop() }
        let turn = TurnInput(
            instruction: "Click the blue rectangle, then write done.",
            frame: try Self.picture(),
            clock: TurnClock(now: Date(), monotonicSeconds: 10.5)
        )
        let reply = try await collect(engine.respond(to: turn))

        #expect(reply.end == .completed)
        // The rectangle spans 340...460 across and 220...280 down, in the middle of 800 by 500.
        let click = try #require(reply.lines.first { $0.hasPrefix("click ") }, "no click in \(reply.lines)")
        let numbers = click.dropFirst(6).prefix { $0 != " " }.split(separator: ",").compactMap { Int($0) }
        try #require(numbers.count == 2, "not a pixel click: \(click)")
        if target.choice.providerID == .google {
            // Gemini Live answers on a scale of 0 to 1000 across and down, not in pixels: the
            // same rectangle is 425...575 by 440...560 there. This only checks that it saw it.
            #expect((425...575).contains(numbers[0]) && (440...560).contains(numbers[1]), "clicked outside: \(click)")
        } else {
            #expect((340...460).contains(numbers[0]) && (220...280).contains(numbers[1]), "clicked outside: \(click)")
        }
        #expect(reply.usage?.firstTokenMilliseconds != nil)
    }

    @Test(arguments: targets, [LiveSettings.SpeechDetection.service, .onDevice])
    func aSpokenRequestReturnsCommandLines(target: Target, detection: LiveSettings.SpeechDetection) async throws {
        let engine = try engine(target) {
            $0.live.speechDetection = detection
            $0.live.streaming = .always
        }
        defer { engine.stop() }
        var reader = LiveReader(engine)
        engine.start()
        #expect(try await reader.next() == .connected)
        engine.send(.frame(try Self.picture()))

        // "Open Safari and search for flights to Tokyo", at the speed it was spoken, then silence.
        let samples = try Self.recording("open-safari.wav") + [Int16](repeating: 0, count: 16_000 * 3)
        if detection == .onDevice { engine.send(.speechStarted) }
        let speech = samples.count - 16_000 * 3
        for start in stride(from: 0, to: samples.count, by: 1600) {
            engine.send(.audio(Array(samples[start..<min(start + 1600, samples.count)])))
            if detection == .onDevice, start < speech, start + 1600 >= speech { engine.send(.speechEnded) }
            try await Task.sleep(for: .milliseconds(100))
        }

        let events = try await reader.throughReply()
        let written = lines(events)
        #expect(!written.isEmpty, "no command line in \(events)")
        #expect(written.allSatisfy { Self.verbs.contains($0.prefix { $0 != " " }) }, "not all commands: \(written)")
        #expect(written.contains { $0.lowercased().contains("safari") }, "Safari is not in \(written)")
    }
}
