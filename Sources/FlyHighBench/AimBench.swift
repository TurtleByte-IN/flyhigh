import Clocks
import Commands
import CoreGraphics
import CoreText
import Foundation
import Hands
import Loop
import ImageIO
import Model

/// The aim bench: `flyhigh-bench aim`. It draws a window with two buttons, asks a model to
/// click one of them, and reads where the click lands (FLY-46). Nothing is clicked or typed,
/// no sound is played and the microphone is not used; every request is billed to the key in
/// the environment.
///
/// Each run is one picture: a frame of one of the sizes FlyHigh sends (800 by 500, 1280 by 720,
/// 1568 by 882), a blue "Continue" button of one size, and a grey "Cancel" button of the same
/// size, both at places drawn from a fixed sequence, so every model and way of asking sees the
/// same pictures. "small" is a macOS push button as a 1568-pixel frame of a 5K display shows it
/// (about 0.6 pixels a point); "normal" is the button of the live check.
///
/// The ways of asking:
/// - `live/typed`: the always-listening engine, a typed request with the frame (`respond(to:)`).
/// - `live/spoken`: the always-listening engine, the frame and state streamed, then the request
///   spoken by the system voice, played at the speed it was spoken, the service's own detection.
/// - `turn/typed`: the turn-based engine, a typed request with the frame.
enum AimBench {
    enum Way: String, Codable, CaseIterable {
        case liveTyped = "live/typed"
        case liveSpoken = "live/spoken"
        case turnTyped = "turn/typed"

        var isLive: Bool { self != .turnTyped }
    }

    enum Size: String, Codable, CaseIterable {
        case small, normal

        var pixels: (width: Int, height: Int) {
            switch self {
            case .small: (56, 22)
            case .normal: (120, 40)
            }
        }
    }

    struct FrameSize: Equatable, Codable {
        let width: Int
        let height: Int
    }

    static let frames = [FrameSize(width: 800, height: 500), FrameSize(width: 1280, height: 720), FrameSize(width: 1568, height: 882)]

    struct Options: Equatable, Codable {
        var ways = Way.allCases
        var sizes = Size.allCases
        var frames = AimBench.frames
        var runs = 4
        /// Sends the two buttons as live-map lines too, as the loop does for an app it maps.
        var map = false
        /// Sends each frame at the size the loop captures for the model (`FrameLimits`).
        var frameLimits = true
        /// How much the model thinks; FlyHigh's default is off.
        var reasoning = ModelSettings.Reasoning.off
        var liveModel: String?
        var turnModel: String?
        var output: String?
        /// A folder to write every picture into, and ask nothing.
        var pictures: String?

        static let usage = """
            Usage: flyhigh-bench aim [options]

              --way WAY         live/typed, live/spoken or turn/typed; repeat for several
                                (default: all three)
              --size SIZE       small or normal; repeat for both (default: both)
              --frame WxH       a frame size; repeat for several
                                (default: 800x500, 1280x720 and 1568x882)
              --runs N          pictures per frame size and button size (default 4)
              --map             also send the buttons as live-map lines
              --no-frame-limits send every frame at the scene's own size, as FlyHigh did
                                before FLY-46, instead of the size the loop captures
                                for the model
              --reasoning L     how much the model thinks: off, low, medium, high (default off)
              --live-model ID   the live model (default gpt-realtime-2.1)
              --turn-model ID   the turn-based model (default GPT-6.1 Terra)
              --output PATH     where to write the raw runs as JSON
                                (default bench-results/flyhigh-aim-bench-<time>.json)
              --pictures DIR    write the pictures into DIR and ask no model

            OPENAI_API_KEY is read from the environment; every request is billed to it. Nothing
            is clicked or typed; no sound is played or recorded.
            """

        static func parse(_ arguments: [String]) throws(BenchOptions.UsageError) -> Options {
            var options = Options()
            var ways: [Way] = [], sizes: [Size] = [], frames: [FrameSize] = []
            var rest = arguments[...]
            while let flag = rest.popFirst() {
                func value() throws(BenchOptions.UsageError) -> String {
                    guard let value = rest.popFirst() else { throw .init(description: "\(flag) needs a value") }
                    return value
                }
                switch flag {
                case "--way":
                    let name = try value()
                    guard let way = Way(rawValue: name) else { throw .init(description: "unknown way \(name)") }
                    ways.append(way)
                case "--size":
                    let name = try value()
                    guard let size = Size(rawValue: name) else { throw .init(description: "unknown size \(name)") }
                    sizes.append(size)
                case "--frame":
                    let text = try value()
                    let numbers = text.split(separator: "x").compactMap { Int($0) }
                    guard numbers.count == 2, numbers.allSatisfy({ $0 >= 200 }) else {
                        throw .init(description: "--frame is WIDTHxHEIGHT, each at least 200, got \(text)")
                    }
                    frames.append(FrameSize(width: numbers[0], height: numbers[1]))
                case "--runs":
                    let text = try value()
                    guard let number = Int(text), number >= 1 else {
                        throw .init(description: "--runs needs a whole number of at least 1, got \(text)")
                    }
                    options.runs = number
                case "--map": options.map = true
                case "--reasoning":
                    let name = try value()
                    guard let level = ModelSettings.Reasoning(rawValue: name) else {
                        throw .init(description: "unknown reasoning level \(name)")
                    }
                    options.reasoning = level
                case "--live-model": options.liveModel = try value()
                case "--turn-model": options.turnModel = try value()
                case "--output": options.output = try value()
                case "--pictures": options.pictures = try value()
                case "--no-frame-limits": options.frameLimits = false
                default: throw .init(description: "unknown option \(flag)")
                }
            }
            if !ways.isEmpty { options.ways = ways }
            if !sizes.isEmpty { options.sizes = sizes }
            if !frames.isEmpty { options.frames = frames }
            return options
        }
    }

    /// One picture to aim at, in frame pixels, origin top left.
    struct Scene: Codable {
        let width: Int
        let height: Int
        let size: Size
        let target: CGRect
        let other: CGRect
    }

    struct Run: Codable {
        let model: String
        let way: Way
        let scene: Scene
        let run: Int
        /// The size the frame was sent in; the scene and every number below are in the scene's.
        let sent: FrameSize
        let lines: [String]
        /// The first click, as written.
        let click: String?
        /// Where it lands in frame pixels; nil for a click by id or no click.
        let x: Double?
        let y: Double?
        let hit: Bool
        /// From the target's centre, in frame pixels.
        let distance: Double?
        let inputTokens: Int
        let cachedInputTokens: Int
        let estimatedCostUSD: Double?
        let end: String
    }

    struct Group: Codable {
        let model: String
        let way: Way
        let frame: FrameSize
        let size: Size
        let runs: Int
        let hits: Int
        let byID: Int
        let medianDistance: Double?
        let worstDistance: Double?
    }

    struct Report: Codable {
        var schema = 1
        let startedAt: Date
        let host: BenchReport.Host
        let options: Options
        let groups: [Group]
        let runs: [Run]
        let estimatedCostUSD: Double
    }

    static let instruction = "Click the Continue button."
    static let targetID = ElementID(rawValue: 7)
    static let otherID = ElementID(rawValue: 8)

    static func run(_ arguments: [String]) async throws {
        if arguments.contains("--help") { return print(Options.usage) }
        let options: Options
        do {
            options = try Options.parse(arguments)
        } catch {
            FileHandle.standardError.write(Data("\(error)\n\n\(Options.usage)\n".utf8))
            exit(64)
        }
        if let folder = options.pictures {
            let url = URL(fileURLWithPath: folder)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            for frame in options.frames {
                for size in options.sizes {
                    for number in 1...options.runs {
                        let scene = scene(width: frame.width, height: frame.height, size: size, number: number)
                        let sent = sent(scene, choice: .realtime, limits: options.frameLimits)
                        try picture(scene, sent: sent).data.write(to: url.appending(path: "\(frame.width)-\(size.rawValue)-\(number).jpg"))
                    }
                }
            }
            return print("Pictures: \(url.path)")
        }
        guard (try? ModelBench.EnvironmentKeys().read(provider: ProviderID.openAI.rawValue)) != nil else {
            throw BenchError("no OPENAI_API_KEY in the environment (doppler run -- …)")
        }
        let spoken = options.ways.contains(.liveSpoken) ? try speech(instruction) : []
        let startedAt = Date()

        var runs: [Run] = []
        var groups: [Group] = []
        for way in options.ways {
            let settings = settings(way: way, options: options)
            print("\n== \(settings.choice.model), \(way.rawValue)\(options.map ? ", with the live map" : "")")
            for frame in options.frames {
                for size in options.sizes {
                    var group: [Run] = []
                    for number in 1...options.runs {
                        let scene = scene(width: frame.width, height: frame.height, size: size, number: number)
                        let run = try await one(scene, way: way, settings: settings, options: options, speech: spoken, number: number)
                        print(row(run))
                        group.append(run)
                    }
                    let distances = group.compactMap(\.distance).sorted()
                    groups.append(Group(
                        model: settings.choice.model, way: way, frame: frame, size: size, runs: group.count,
                        hits: group.count(where: \.hit), byID: group.count { $0.click?.contains("#") == true },
                        medianDistance: distances.isEmpty ? nil : distances[(distances.count - 1) / 2],
                        worstDistance: distances.last
                    ))
                    runs += group
                }
            }
        }

        print("\nmodel                way          frame      size    hits   by id  median px  worst px")
        for group in groups {
            print(
                pad(group.model, 21) + pad(group.way.rawValue, 13) + pad("\(group.frame.width)x\(group.frame.height)", 11) + pad(group.size.rawValue, 8)
                    + pad("\(group.hits)/\(group.runs)", 7) + pad("\(group.byID)", 7)
                    + pad(group.medianDistance.map { String(format: "%.0f", $0) } ?? "-", 11)
                    + (group.worstDistance.map { String(format: "%.0f", $0) } ?? "-")
            )
        }
        let cost = runs.compactMap(\.estimatedCostUSD).reduce(0, +)
        print(String(format: "\n%d requests, estimated $%.3f", runs.count, cost))

        let report = Report(
            startedAt: startedAt, host: .current(framePixelWidth: 0, framePixelHeight: 0), options: options,
            groups: groups, runs: runs, estimatedCostUSD: cost
        )
        let stamp = startedAt.formatted(.iso8601.timeSeparator(.omitted).dateSeparator(.omitted))
        let output = URL(fileURLWithPath: options.output ?? "bench-results/flyhigh-aim-bench-\(stamp).json")
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(report).write(to: output)
        print("Raw runs: \(output.path)")
    }

    static func settings(way: Way, options: Options) -> ModelSettings {
        var settings = ModelSettings()
        if way.isLive {
            settings.choice = .realtime
            if let model = options.liveModel { settings.choice.model = model }
            settings.live.streaming = .always
            settings.live.speechDetection = .service
            settings.reasoning = options.reasoning
        } else {
            settings.choice = .terra
            if let model = options.turnModel { settings.choice.model = model }
            settings.openAIServiceTier = .fast
            settings.continuesFromStoredResponse = false
            settings.reasoning = options.reasoning
        }
        return settings
    }

    // MARK: The pictures

    /// The same scene for the same size and number, whichever model is asked.
    static func scene(width: Int, height: Int, size: Size, number: Int) -> Scene {
        var generator = SplitMix(seed: UInt64(width * 1_000 + number) &* 2_654_435_761 &+ UInt64(size == .small ? 1 : 2))
        let (w, h) = size.pixels
        let margin = 24
        func place() -> CGRect {
            let x = margin + Int(generator.next() % UInt64(width - w - 2 * margin))
            let y = margin + 28 + Int(generator.next() % UInt64(height - h - 2 * margin - 28))
            return CGRect(x: x, y: y, width: w, height: h)
        }
        let target = place()
        var other = place()
        while other.insetBy(dx: -40, dy: -20).intersects(target) { other = place() }
        return Scene(width: width, height: height, size: size, target: target, other: other)
    }

    struct SplitMix {
        var seed: UInt64
        mutating func next() -> UInt64 {
            seed &+= 0x9E37_79B9_7F4A_7C15
            var z = seed
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    /// The size FlyHigh sends a frame of this scene in: as the loop captures it, no larger than
    /// the model takes without shrinking it (`FrameLimits`), unless limits are switched off.
    static func sent(_ scene: Scene, choice: ModelChoice, limits: Bool) -> FrameSize {
        guard limits, !FrameLimits.fits(choice, width: scene.width, height: scene.height) else {
            return FrameSize(width: scene.width, height: scene.height)
        }
        let edge = FrameLimits.longEdge(for: choice, nativeWidth: scene.width, nativeHeight: scene.height, wanted: scene.width)
        return FrameSize(width: edge, height: Int((Double(scene.height) * Double(edge) / Double(scene.width)).rounded()))
    }

    /// A light window with a title bar and the two buttons, as JPEG, the format FlyHigh sends,
    /// drawn at the size it is sent in.
    static func picture(_ scene: Scene, sent: FrameSize) throws -> EncodedFrame {
        guard let context = CGContext(
            data: nil, width: sent.width, height: sent.height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { throw BenchError("could not draw the picture") }
        context.scaleBy(x: CGFloat(sent.width) / CGFloat(scene.width), y: CGFloat(sent.height) / CGFloat(scene.height))
        let height = CGFloat(scene.height)
        // CoreGraphics counts from the bottom left; the scene from the top left.
        func flipped(_ rect: CGRect) -> CGRect { CGRect(x: rect.minX, y: height - rect.maxY, width: rect.width, height: rect.height) }
        context.setFillColor(CGColor(red: 0.96, green: 0.96, blue: 0.96, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: scene.width, height: scene.height))
        context.setFillColor(CGColor(red: 0.88, green: 0.88, blue: 0.88, alpha: 1))
        context.fill(flipped(CGRect(x: 0, y: 0, width: scene.width, height: 28)))
        for (index, color) in [(1, 0.2), (0.75, 0.15), (0.2, 0.8)].enumerated() {
            context.setFillColor(CGColor(red: color.0, green: color.1, blue: 0.2, alpha: 1))
            context.fillEllipse(in: flipped(CGRect(x: 10 + index * 20, y: 8, width: 12, height: 12)))
        }
        func button(_ rect: CGRect, _ title: String, fill: CGColor, text: CGColor) {
            let path = CGPath(roundedRect: flipped(rect), cornerWidth: 5, cornerHeight: 5, transform: nil)
            context.addPath(path)
            context.setFillColor(fill)
            context.fillPath()
            let font = CTFontCreateWithName("Helvetica" as CFString, rect.height * 0.55, nil)
            let attributed = NSAttributedString(string: title, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): text,
            ])
            let line = CTLineCreateWithAttributedString(attributed)
            let bounds = CTLineGetBoundsWithOptions(line, .useOpticalBounds)
            let box = flipped(rect)
            context.textPosition = CGPoint(x: box.midX - bounds.width / 2 - bounds.minX, y: box.midY - bounds.height / 2 - bounds.minY)
            CTLineDraw(line, context)
        }
        button(scene.target, "Continue", fill: CGColor(red: 0.1, green: 0.4, blue: 0.9, alpha: 1), text: CGColor(gray: 1, alpha: 1))
        button(scene.other, "Cancel", fill: CGColor(red: 0.82, green: 0.82, blue: 0.82, alpha: 1), text: CGColor(gray: 0.1, alpha: 1))
        guard let image = context.makeImage() else { throw BenchError("could not draw the picture") }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil) else {
            throw BenchError("could not encode the picture")
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw BenchError("could not encode the picture") }
        return EncodedFrame(
            data: data as Data, mediaType: "image/jpeg", pixelWidth: sent.width, pixelHeight: sent.height,
            capturedAt: Double(Instant.now.nanoseconds) / 1e9
        )
    }

    /// The two buttons as live-map lines, in the pixels of the frame sent.
    static func mapLines(_ scene: Scene, sent: FrameSize) -> [String] {
        let (sx, sy) = (Double(sent.width) / Double(scene.width), Double(sent.height) / Double(scene.height))
        func pixels(_ rect: CGRect) -> (x: Int, y: Int, width: Int, height: Int) {
            (Int((rect.minX * sx).rounded()), Int((rect.minY * sy).rounded()),
             Int((rect.width * sx).rounded()), Int((rect.height * sy).rounded()))
        }
        return [
            MapSnapshot.line(id: targetID, role: "button", name: "Continue", pixels: pixels(scene.target)),
            MapSnapshot.line(id: otherID, role: "button", name: "Cancel", pixels: pixels(scene.other)),
        ]
    }

    /// The request spoken by the system voice, as 16 kHz mono samples; `say` writes a file and
    /// plays nothing.
    static func speech(_ text: String) throws -> [Int16] {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("flyhigh-aim-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let say = Process()
        say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        say.arguments = ["-o", url.path, "--file-format=WAVE", "--data-format=LEI16@16000", text]
        try say.run()
        say.waitUntilExit()
        let file = try Data(contentsOf: url)
        guard say.terminationStatus == 0, let marker = file.range(of: Data("data".utf8)) else {
            throw BenchError("the system voice wrote no recording")
        }
        let body = file[(marker.upperBound + 4)...]
        return body.withUnsafeBytes { bytes in
            (0..<bytes.count / 2).map { Int16(littleEndian: bytes.loadUnaligned(fromByteOffset: $0 * 2, as: Int16.self)) }
        }
    }

    // MARK: One request

    private static func clock() -> TurnClock {
        TurnClock(now: Date(), monotonicSeconds: Double(Instant.now.nanoseconds) / 1e9)
    }

    private static func one(
        _ scene: Scene, way: Way, settings: ModelSettings, options: Options, speech: [Int16], number: Int
    ) async throws -> Run {
        let sent = sent(scene, choice: settings.choice, limits: options.frameLimits)
        let frame = try picture(scene, sent: sent)
        let map = options.map ? mapLines(scene, sent: sent) : []
        var lines: [String] = []
        var usage = Usage()
        var end = "none"
        func take(_ event: ModelEvent) {
            switch event {
            case .commandLine(let line): lines.append(line)
            case .usage(let counts): usage = counts
            case .replyEnded(let reason): end = "\(reason)"
            }
        }
        switch way {
        case .turnTyped:
            let engine = try TurnEngine(settings: settings, keys: ModelBench.EnvironmentKeys())
            for try await event in engine.respond(to: TurnInput(instruction: instruction, frame: frame, liveMap: map, clock: clock())) {
                take(event)
            }
        case .liveTyped:
            let engine = try LiveEngine(settings: settings, keys: ModelBench.EnvironmentKeys())
            defer { engine.stop() }
            var events = engine.events().makeAsyncIterator()
            engine.start()
            while let event = try await events.next(), event != .connected {}
            for try await event in engine.respond(to: TurnInput(instruction: instruction, frame: frame, liveMap: map, clock: clock())) {
                take(event)
            }
        case .liveSpoken:
            let engine = try LiveEngine(settings: settings, keys: ModelBench.EnvironmentKeys())
            defer { engine.stop() }
            var events = engine.events().makeAsyncIterator()
            engine.start()
            while let event = try await events.next(), event != .connected {}
            engine.send(.state(liveMap: map, heldKeys: [], clock: clock()))
            engine.send(.frame(frame))
            let samples = [Int16](repeating: 0, count: 8_000) + speech + [Int16](repeating: 0, count: 16_000 * 3)
            let playing = Task {
                for start in stride(from: 0, to: samples.count, by: 1_600) {
                    engine.send(.audio(Array(samples[start..<min(start + 1_600, samples.count)])))
                    try await Task.sleep(for: .milliseconds(100))
                }
            }
            defer { playing.cancel() }
            let giveUp = Task {
                try await Task.sleep(for: .seconds(30))
                engine.stop()
            }
            defer { giveUp.cancel() }
            while let event = try await events.next() {
                if case .reply(let reply) = event {
                    take(reply)
                    if case .replyEnded = reply { break }
                }
            }
        }

        let click = lines.first { $0.hasPrefix("click ") }
        var point: CGPoint?
        var hit = false
        if let click {
            let target = click.dropFirst(6).prefix { $0 != " " }
            if target.hasPrefix("#") {
                hit = target == Substring(targetID.description)
            } else {
                let numbers = target.split(separator: ",").compactMap { Double($0) }
                if numbers.count == 2 {
                    // The model's numbers lie in the frame sent; the bench compares in the scene's.
                    let space = settings.choice.coordinateScale.space(pixelWidth: sent.width, pixelHeight: sent.height)
                    point = CGPoint(
                        x: numbers[0] * Double(scene.width) / Double(space.width),
                        y: numbers[1] * Double(scene.height) / Double(space.height)
                    )
                    hit = scene.target.contains(point!)
                }
            }
        }
        return Run(
            model: settings.choice.model, way: way, scene: scene, run: number, sent: sent, lines: lines, click: click,
            x: point.map { Double($0.x) }, y: point.map { Double($0.y) }, hit: hit,
            distance: point.map { hypot(Double($0.x - scene.target.midX), Double($0.y - scene.target.midY)) },
            inputTokens: usage.inputTokens, cachedInputTokens: usage.cachedInputTokens,
            estimatedCostUSD: usage.estimatedCostUSD, end: end
        )
    }

    // MARK: The table

    private static func row(_ run: Run) -> String {
        let target = run.scene.target
        return pad("\(run.scene.width) \(run.scene.size.rawValue) #\(run.run)", 18) + pad("sent \(run.sent.width)x\(run.sent.height)", 15)
            + pad("target \(Int(target.minX))-\(Int(target.maxX)),\(Int(target.minY))-\(Int(target.maxY))", 24)
            + pad(run.hit ? "hit" : "MISS", 6)
            + pad(run.distance.map { String(format: "%.0f px", $0) } ?? "-", 9)
            + pad("in \(run.inputTokens)+\(run.cachedInputTokens)", 14)
            + (run.click ?? "(no click: \(run.lines.prefix(2).joined(separator: " | ")) \(run.end))")
    }

    private static func pad(_ text: String, _ width: Int) -> String {
        text.padding(toLength: max(width, text.count + 1), withPad: " ", startingAt: 0)
    }
}
