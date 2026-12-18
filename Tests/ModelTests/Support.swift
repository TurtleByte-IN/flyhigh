import CoreGraphics
import Foundation
import ImageIO
import Synchronization
import Testing

@testable import Model

/// A transport that replays scripted answers, one per request, and keeps the requests it saw.
final class ScriptedTransport: ModelTransport, Sendable {
    enum Step: Sendable {
        /// Answers with a status and a body, line by line, then closes.
        case answer(status: Int = 200, body: String)
        /// Sends the body, then drops the connection.
        case dropped(after: String)
        /// Sends the body, then stays open until the request is cancelled.
        case open(after: String)
        /// Fails before any answer, as a request to a server that cannot be reached does.
        case unreachable(URLError.Code)
    }

    private let state: Mutex<(steps: [Step], requests: [URLRequest])>

    init(_ steps: Step...) {
        state = Mutex((steps, []))
    }

    var requests: [URLRequest] { state.withLock { $0.requests } }

    /// Replaces the next answer, for one that can only be written once the request is known.
    func replaceFirst(with step: Step) {
        state.withLock { $0.steps[0] = step }
    }

    /// The JSON body of a request this transport saw.
    func body(_ index: Int) throws -> [String: Any] {
        let data = try #require(requests[index].httpBody)
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func send(_ request: URLRequest, onLine: (Int, String) throws -> Void) async throws -> Int {
        let step = try state.withLock { state in
            state.requests.append(request)
            guard !state.steps.isEmpty else { throw URLError(.badServerResponse) }
            return state.steps.removeFirst()
        }
        // `URLSession`'s line sequence hands out no empty lines; neither does this.
        func play(_ status: Int, _ body: String) throws {
            for line in body.split(separator: "\n") { try onLine(status, String(line)) }
        }
        switch step {
        case .answer(let status, let body):
            try play(status, body)
            return status
        case .dropped(let body):
            try play(200, body)
            throw URLError(.networkConnectionLost)
        case .open(let body):
            try play(200, body)
            try await Task.sleep(for: .seconds(60))
            return 200
        case .unreachable(let code):
            throw URLError(code)
        }
    }
}

/// A key store that holds one key for every provider, or none.
struct FixedKey: ModelKeyStore {
    var key: String? = "test-key-0123456789"
    func read(provider: String) throws -> String? { key }
    func save(_ key: String, provider: String) throws {}
    func delete(provider: String) throws {}
}

/// A stream written from the vendor's documented event shapes. See `Streams/README.md`.
func stream(_ name: String, type: String = "sse") throws -> String {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: type, subdirectory: "Streams"))
    return try String(contentsOf: url, encoding: .utf8)
}

func settings(_ choice: ModelChoice, _ change: (inout ModelSettings) -> Void = { _ in }) -> ModelSettings {
    var settings = ModelSettings()
    settings.choice = choice
    change(&settings)
    return settings
}

func engine(
    _ choice: ModelChoice, _ transport: ScriptedTransport, keys: FixedKey = FixedKey(),
    _ change: (inout ModelSettings) -> Void = { _ in }
) throws -> TurnEngine {
    try TurnEngine(settings: settings(choice, change), keys: keys, transport: transport)
}

struct Reply: Equatable {
    var lines: [String] = []
    var usage: Usage?
    var end: ReplyEnd?
}

func collect(_ events: AsyncThrowingStream<ModelEvent, any Error>) async throws -> Reply {
    var reply = Reply()
    for try await event in events {
        switch event {
        case .commandLine(let line): reply.lines.append(line)
        case .usage(let usage): reply.usage = usage
        case .replyEnded(let end): reply.end = end
        }
    }
    return reply
}

func frame(_ bytes: [UInt8] = [0xFF, 0xD8, 0xFF, 0xD9], at seconds: Double = 100) -> EncodedFrame {
    EncodedFrame(data: Data(bytes), mediaType: "image/jpeg", pixelWidth: 1280, pixelHeight: 800, capturedAt: seconds)
}

/// What the live checks show a model: a window with one blue button, 800 by 500 pixels. The
/// button is off centre, so a click on a scale of 0 to 1000 cannot be taken for one in pixels.
enum DrawnButton {
    static let (width, height) = (800, 500)
    /// In frame pixels, origin top left.
    static let rect = CGRect(x: 100, y: 380, width: 120, height: 60)

    static func picture(png: Bool) throws -> EncodedFrame {
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        context.setFillColor(CGColor(red: 0.95, green: 0.95, blue: 0.95, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(red: 0.1, green: 0.4, blue: 0.9, alpha: 1))
        // CoreGraphics counts from the bottom left.
        context.fill(CGRect(x: rect.minX, y: CGFloat(height) - rect.maxY, width: rect.width, height: rect.height))
        let image = try #require(context.makeImage())
        let data = NSMutableData()
        let type = (png ? "public.png" : "public.jpeg") as CFString
        let destination = try #require(CGImageDestinationCreateWithData(data, type, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return EncodedFrame(
            data: data as Data, mediaType: png ? "image/png" : "image/jpeg",
            pixelWidth: width, pixelHeight: height, capturedAt: 10
        )
    }

    /// Whether the first click among a reply's lines lands on the button, once its numbers
    /// are read in the scale the model states, as the loop will read them.
    static func expectClick(in lines: [String], from choice: ModelChoice) throws {
        let click = try #require(lines.first { $0.hasPrefix("click ") }, "no click in \(lines)")
        let numbers = click.dropFirst(6).prefix { $0 != " " }.split(separator: ",").compactMap { Double($0) }
        try #require(numbers.count == 2, "not a click at a point: \(click)")
        let space = choice.coordinateScale.space(pixelWidth: width, pixelHeight: height)
        let point = CGPoint(
            x: numbers[0] * Double(width) / Double(space.width), y: numbers[1] * Double(height) / Double(space.height)
        )
        #expect(rect.contains(point), "\(click) is \(point) in frame pixels, outside \(rect)")
    }
}
