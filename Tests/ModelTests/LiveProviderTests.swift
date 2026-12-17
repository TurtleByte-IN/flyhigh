import CoreGraphics
import Foundation
import ImageIO
import Testing

@testable import Model

/// One real request per provider. Off unless asked for, because it needs keys, the network and
/// a few cents:
///
///     FLYHIGH_LIVE=1 OPENAI_API_KEY=… ANTHROPIC_API_KEY=… GEMINI_API_KEY=… swift test --filter Live
///
/// A provider whose key is not in the environment is skipped. `FLYHIGH_LOCAL_MODEL` (with
/// `FLYHIGH_LOCAL_URL` when the server is not Ollama's default) adds a local server, and
/// `FLYHIGH_LIVE_CLAUDE_CODE=1` adds Claude through the Claude Code that is installed and
/// signed in on this Mac, billed to that sign-in.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["FLYHIGH_LIVE"] == "1"))
struct LiveProviderTests {
    private static let environment = ProcessInfo.processInfo.environment

    struct Target: Sendable, CustomTestStringConvertible {
        let choice: ModelChoice
        let key: String?
        var testDescription: String { "\(choice.provider) \(choice.model)" }
    }

    static let targets: [Target] = {
        var targets: [Target] = []
        for (choice, name) in [
            (ModelChoice.terra, "OPENAI_API_KEY"), (.haiku, "ANTHROPIC_API_KEY"), (.hydrogen, "GEMINI_API_KEY"),
        ] {
            if let key = environment[name], !key.isEmpty { targets.append(Target(choice: choice, key: key)) }
        }
        if let model = environment["FLYHIGH_LOCAL_MODEL"] {
            targets.append(Target(choice: ModelChoice(.local, model: model), key: environment["FLYHIGH_LOCAL_API_KEY"]))
        }
        if environment["FLYHIGH_LIVE_CLAUDE_CODE"] == "1" {
            targets.append(Target(choice: .haikuThroughClaudeCode, key: nil))
        }
        return targets
    }()

    /// A window with one blue button in the middle, 800 by 500 pixels.
    static func picture() throws -> EncodedFrame {
        let (width, height) = (800, 500)
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(red: 0.95, green: 0.95, blue: 0.95, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(red: 0.1, green: 0.4, blue: 0.9, alpha: 1))
        context.fill(CGRect(x: 340, y: 220, width: 120, height: 60))
        let image = try #require(context.makeImage())
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return EncodedFrame(data: data as Data, mediaType: "image/png", pixelWidth: width, pixelHeight: height, capturedAt: 10)
    }

    @Test(arguments: targets)
    func aRealRequestWithAFrameStreamsCommandLines(target: Target) async throws {
        var settings = ModelSettings()
        settings.choice = target.choice
        settings.openAIServiceTier = .fast
        if let url = Self.environment["FLYHIGH_LOCAL_URL"] { settings.localBaseURL = url }
        let engine = try TurnEngine(settings: settings, keys: FixedKey(key: target.key))

        let turn = TurnInput(
            instruction: "Click the blue rectangle, then write done.",
            frame: try Self.picture(),
            clock: TurnClock(now: Date(), monotonicSeconds: 10.5)
        )
        let reply = try await collect(engine.respond(to: turn))

        #expect(reply.end == .completed)
        // The rectangle spans 340...460 across and 220...280 down.
        let click = try #require(reply.lines.first { $0.hasPrefix("click ") }, "no click in \(reply.lines)")
        let numbers = click.dropFirst(6).prefix { $0 != " " }.split(separator: ",").compactMap { Int($0) }
        try #require(numbers.count == 2, "not a pixel click: \(click)")
        #expect((340...460).contains(numbers[0]) && (220...280).contains(numbers[1]), "clicked outside: \(click)")
        #expect(reply.lines.last?.hasPrefix("done") == true)
        let usage = try #require(reply.usage)
        #expect(usage.outputTokens > 0)
        #expect(usage.firstTokenMilliseconds != nil)
    }

    @Test(arguments: targets)
    func theKeyCheckAcceptsTheKeyAndRefusesAWrongOne(target: Target) async throws {
        var settings = ModelSettings()
        if let url = Self.environment["FLYHIGH_LOCAL_URL"] { settings.localBaseURL = url }
        guard target.choice.providerID != .claudeCode else {
            // No key on this route: what can be checked is that Claude Code is ready.
            guard case .ready = await ClaudeCode.status(settings: settings) else {
                Issue.record("Claude Code is not installed and signed in")
                return
            }
            return
        }
        #expect(await KeyCheck.check(target.key, for: target.choice, settings: settings) == .works)
        guard target.choice.providerID != .local else { return }
        guard case .refused = await KeyCheck.check("not-a-key", for: target.choice, settings: settings) else {
            Issue.record("a wrong key was not refused")
            return
        }
    }
}
