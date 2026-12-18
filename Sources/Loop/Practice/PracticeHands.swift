import Clocks
import Commands
import CoreGraphics
import Foundation
import Hands
import Overlay
import Synchronization

/// The practice's hands: they carry out the model's lines on the sample alone.
///
/// No event is posted and no accessibility action is sent: a click on one of the sample's
/// elements is handed to the sample, typed text goes to the sample's element that has the
/// keyboard, and FlyHigh's pointer is moved as Hands moves it, at the user's cursor speed. A
/// line that would reach anything outside the sample (a point outside it, a key, a shortcut,
/// `open`, the wheel) fails with words that say so, and nothing happens. So the practice
/// cannot change anything outside the sample, also when the model answers wrongly.
public final class PracticeHands: HandsPort {
    /// Where FlyHigh's pointer goes and what it does, for the overlay
    /// (`OverlayShowing.follow`).
    public let pointer: AsyncStream<PointerEvent>

    private let pointerEvents: AsyncStream<PointerEvent>.Continuation
    private let surface: any PracticeSurface
    /// The sample as an app, as the live map and Safety are told it.
    public let sample: SeenApp

    private struct State {
        var mapping: FrameMapping?
        var rect: CGRect?
        var at: CGPoint
        var speed: CursorSpeed
        var stops = 0
    }

    private let state: Mutex<State>

    static let elsewhere = "In practice FlyHigh works only in the sample app: it clicks and types there, and does "
        + "nothing else. Nothing was done."

    /// - Parameters:
    ///   - sample: the sample as an app, as the live map and Safety are told it.
    ///   - speed: the user's cursor speed (`HandsSettings.cursorSpeed`).
    ///   - pointer: where FlyHigh's pointer starts: where the Mac's pointer is, as for Hands.
    public init(surface: any PracticeSurface, sample: SeenApp, speed: CursorSpeed, pointer start: CGPoint) {
        self.surface = surface
        self.sample = sample
        state = Mutex(State(at: start, speed: speed))
        (pointer, pointerEvents) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(256))
    }

    /// The user's cursor speed, read when a practice task starts.
    public func use(_ speed: CursorSpeed) {
        state.withLock { $0.speed = speed }
    }

    /// The sample's area as the last `map()` read it.
    public var sampleRect: CGRect? { state.withLock { $0.rect } }

    public func map() async -> SeenMap {
        let surface = surface
        let (elements, version, rect) = await MainActor.run { (surface.elements, surface.version, surface.screenRect) }
        state.withLock { $0.rect = rect }
        return SeenMap(version: version, app: sample, elements: rect == nil ? [] : elements.map(\.seen))
    }

    public func lines(of map: SeenMap, in mapping: FrameMapping) async -> [String] {
        map.elements.compactMap { element in
            mapping.pixelRect(for: element.frame).map {
                MapSnapshot.line(
                    id: element.id, role: element.role, name: element.name, pixels: $0, isSecure: element.isSecure,
                    isFocused: element.isFocused
                )
            }
        }
    }

    public func beginReply(mapping: FrameMapping, shown: SeenMap) async {
        state.withLock { $0.mapping = mapping }
    }

    public func run(line: String, command: Command?) async -> ActionResult {
        guard let command else {
            let message = if case .rejected(let rejection) = CommandParser.parse(line) {
                rejection.message
            } else {
                "This line is not a command."
            }
            return ActionResult(failure: CommandFailure(.rejected, message))
        }
        do {
            let started = try await perform(command)
            return ActionResult(started: started, finished: .now)
        } catch {
            return ActionResult(failure: error, finished: .now)
        }
    }

    public func refuse(line: String, reason: String) async {}

    /// Nothing is ever held: the practice takes no `hold`.
    public func finishReply() async -> [String] { [] }

    public func stop() async {
        state.withLock { $0.stops += 1 }
    }

    // MARK: - Carrying out a line

    /// Returns when the first input went to the sample, or `nil` when the line touches nothing.
    private func perform(_ command: Command) async throws(CommandFailure) -> Instant? {
        let stops = state.withLock { $0.stops }
        switch command {
        case .say, .done, .release, .confirm, .confirmCancel:
            return nil
        case .sleep(let milliseconds):
            try await pause(milliseconds ?? CommandRunner.defaultSleepMilliseconds, unless: stops)
            return nil
        case .wait(let until):
            let left = until - Double(Instant.now.nanoseconds) / 1e9
            guard left <= CommandRunner.longestWaitSeconds else {
                throw CommandFailure(.waitTooLong, "A wait may point at most \(Int(CommandRunner.longestWaitSeconds)) seconds ahead.")
            }
            try await pause(left * 1000, unless: stops)
            return nil
        case .move(let target, let speed):
            let place = try await place(of: target)
            let started = Instant.now
            try await glide(to: place.point, speed: speed, unless: stops)
            return started
        case .click(let target, let button, _):
            guard button == .left else {
                throw CommandFailure(.refused, "The sample takes only left clicks. Nothing was done.")
            }
            let place = try await place(of: target)
            let started = Instant.now
            // As Hands does: the pointer is put where the click lands, and pressed there.
            state.withLock { $0.at = place.point }
            pointerEvents.yield(.sampledMove(place.point))
            pointerEvents.yield(.pressed(place.point))
            pointerEvents.yield(.released(place.point))
            if let id = place.element {
                let surface = surface
                await MainActor.run { surface.click(id) }
            }
            return started
        case .text(let text):
            let surface = surface
            let started = Instant.now
            guard await MainActor.run(body: { surface.type(text) }) else {
                throw CommandFailure(
                    .keyboardElsewhere, "Nothing in the sample has the keyboard. Click where the text goes first. Nothing was typed."
                )
            }
            return started
        case .press, .hotkey, .holdKey, .holdMouse, .scroll, .open:
            throw CommandFailure(.refused, Self.elsewhere)
        }
    }

    /// Where a target lands in the sample, and the element there. Fails for anything outside it.
    private func place(of target: Target) async throws(CommandFailure) -> (point: CGPoint, element: UInt32?) {
        let surface = surface
        let (elements, rect) = await MainActor.run { (surface.elements, surface.screenRect) }
        guard let rect else { throw CommandFailure(.noLiveMap, "The practice sample is not on screen. Nothing was done.") }
        switch target {
        case .element(let id):
            guard let element = elements.first(where: { $0.id == id.rawValue }), rect.intersects(element.frame) else {
                throw CommandFailure(.elementGone, "\(id) is no longer on screen. Use the new picture and map.")
            }
            return (CGPoint(x: element.frame.midX, y: element.frame.midY), element.id)
        case .pixel(let pixel):
            guard let mapping = state.withLock({ $0.mapping }), mapping.contains(pixel: (pixel.x, pixel.y)) else {
                throw CommandFailure(.outsidePicture, "\(pixel.x),\(pixel.y) is outside the picture. " + Self.elsewhere)
            }
            let point = mapping.point(forPixel: (pixel.x, pixel.y))
            guard rect.contains(point) else { throw CommandFailure(.outsidePicture, Self.elsewhere) }
            let hit = elements.filter { $0.frame.contains(point) }.min {
                $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height
            }
            return (point, hit?.id)
        }
    }

    /// Moves FlyHigh's pointer as Hands does: at the user's cursor speed, 120 steps a second.
    private func glide(to point: CGPoint, speed: Double?, unless stops: Int) async throws(CommandFailure) {
        let (from, preset) = state.withLock { ($0.at, $0.speed) }
        let seconds = preset.seconds(toMove: hypot(point.x - from.x, point.y - from.y), speed: speed)
        let stepSeconds = 1.0 / 120
        let steps = Int(min(seconds, 5) / stepSeconds)
        if steps > 1 {
            for step in 1..<steps {
                let fraction = Double(step) / Double(steps)
                let between = CGPoint(x: from.x + (point.x - from.x) * fraction, y: from.y + (point.y - from.y) * fraction)
                state.withLock { $0.at = between }
                pointerEvents.yield(.sampledMove(between))
                try await pause(stepSeconds * 1000, unless: stops)
            }
        }
        state.withLock { $0.at = point }
        pointerEvents.yield(.sampledMove(point))
    }

    /// Waits, and fails as soon as the hands are stopped.
    private func pause(_ milliseconds: Double, unless stops: Int) async throws(CommandFailure) {
        let until = Instant.now.nanoseconds + UInt64(max(milliseconds, 0) * 1_000_000)
        while true {
            guard state.withLock({ $0.stops }) == stops, !Task.isCancelled else {
                throw CommandFailure(.interrupted, "Stopped.")
            }
            let now = Instant.now.nanoseconds
            guard now < until else { return }
            try? await Task.sleep(nanoseconds: min(until - now, 20_000_000))
        }
    }
}
