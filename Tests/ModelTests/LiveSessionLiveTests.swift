import CoreGraphics
import Foundation
import ImageIO
import Testing

@testable import Model

/// One real live session per service. Off unless asked for, because it needs keys, the network
/// and a few cents:
///
///     FLYHIGH_LIVE=1 doppler run --project flyhigh --config prd -- swift test --filter LiveSession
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
            frame: try DrawnButton.picture(png: false),
            clock: TurnClock(now: Date(), monotonicSeconds: 10.5)
        )
        let reply = try await collect(engine.respond(to: turn))

        #expect(reply.end == .completed)
        // Gemini Live answers on a scale of 0 to 1000, the others in frame pixels: the click is
        // read in the scale the model states.
        try DrawnButton.expectClick(in: reply.lines, from: target.choice)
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
        engine.send(.frame(try DrawnButton.picture(png: false)))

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
