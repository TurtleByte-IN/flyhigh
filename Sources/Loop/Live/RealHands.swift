import AppKit
import Clocks
import Commands
import CoreGraphics
import Hands
import Safety
import Synchronization

/// The real hands: Hands's live map of the front app and its command runner, behind the loop's
/// `HandsPort`, and the user's own input as the loop takes it.
public final class RealHands: HandsPort {
    public let liveMap: LiveMap
    public let runner: CommandRunner
    private let monitor: InputMonitor
    /// The snapshot last handed to the loop, so its lines and the reply are tied to the very
    /// map the loop saw.
    private let shown = Mutex(MapSnapshot.empty)

    /// - Parameters:
    ///   - settings: the user's pointer and quiet-period settings.
    ///   - processIdentifier: the one app to map, in front or not; `nil` maps whichever app is
    ///     in front and follows the user from app to app, as the app does.
    public init(
        settings: HandsSettings = HandsSettings(defaults: .standard), following processIdentifier: pid_t? = nil
    ) throws(HandsError) {
        liveMap = LiveMap()
        monitor = InputMonitor()
        runner = try CommandRunner(map: liveMap, activity: monitor.activity, settings: settings)
        if let processIdentifier {
            liveMap.follow(processIdentifier: processIdentifier)
        } else {
            liveMap.followFrontApp()
        }
    }

    public func use(_ settings: HandsSettings) async {
        await runner.use(settings)
    }

    /// The user's own input, from now on. Clicks in FlyHigh's own windows are left out: they
    /// are the user working FlyHigh, not taking the Mac back.
    public func userEvents() throws(HandsError) -> AsyncStream<UserEvent> {
        try monitor.start()
        let inputs = monitor.inputs
        return AsyncStream { continuation in
            let task = Task {
                var last: CGPoint?
                for await input in inputs {
                    defer { last = input.location }
                    let kind: UserEvent.Kind
                    switch input.kind {
                    case .pointerMoved:
                        kind = .pointerMoved(
                            dx: Double(input.location.x - (last ?? input.location).x),
                            dy: Double(input.location.y - (last ?? input.location).y)
                        )
                    case .click, .scroll:
                        if WindowServer.owner(at: input.location, own: .overlayLeftOut) == getpid() { continue }
                        kind = input.kind == .click ? .click : .scroll
                    case .key: kind = .key
                    case .escape: kind = .escape
                    }
                    continuation.yield(UserEvent(kind, at: input.at))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    public func map() async -> SeenMap {
        // Of the app the map follows now, not the one it followed a moment ago (FLY-69).
        let snapshot = await liveMap.snapshotOfFollowedApp()
        shown.withLock { $0 = snapshot }
        return SeenMap(snapshot)
    }

    private func snapshot(for map: SeenMap) -> MapSnapshot {
        let kept = shown.withLock { $0 }
        return kept.version == map.version ? kept : liveMap.snapshot
    }

    public func lines(of map: SeenMap, in mapping: FrameMapping) async -> [String] {
        snapshot(for: map).lines(in: mapping)
    }

    public func beginReply(mapping: FrameMapping, shown map: SeenMap) async {
        await runner.beginReply(CommandContext(mapping: mapping, shownMap: snapshot(for: map)))
    }

    public func run(line: String, command: Command?) async -> ActionResult {
        let outcome = if let command { await runner.run(command, line: line) } else { await runner.run(line: line) }
        return ActionResult(
            failure: outcome.failure, isUnconfirmed: outcome.isUnconfirmed, started: outcome.started,
            finished: outcome.finished
        )
    }

    public func refuse(line: String, reason: String) async {
        await runner.refuse(line: line, reason: reason)
    }

    public func finishReply() async -> [String] {
        await runner.finishReply().released
    }

    public func stop() async {
        await runner.stop()
    }
}

extension SeenMap {
    init(_ snapshot: MapSnapshot) {
        self.init(
            version: snapshot.version,
            app: snapshot.app.map {
                SeenApp(processIdentifier: $0.processIdentifier, bundleIdentifier: $0.bundleIdentifier, name: $0.name)
            },
            elements: snapshot.elements.map {
                SeenElement(
                    id: $0.id, role: $0.role, name: $0.name, frame: $0.frame, isSecure: $0.isSecure,
                    isFocused: $0.isFocused, layer: $0.layer.rawValue, opensPart: $0.opensPart
                )
            }
        )
    }
}

/// What the window server says is where. It needs no permission for a window's owner and frame.
enum WindowServer {
    /// How this process's own windows count when asking what is at a point.
    enum Own {
        /// None of them counts: what is asked for is the app FlyHigh would act on.
        case leftOut
        /// The overlay, which covers every display and lets clicks through, does not count;
        /// the command bar and FlyHigh's windows do.
        case overlayLeftOut
    }

    /// The process whose window is topmost at a screen point, leaving out windows that cannot
    /// be seen.
    static func owner(at point: CGPoint, own: Own) -> pid_t? {
        let me = getpid()
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]
        else { return nil }
        for window in windows {
            guard let bounds = window[kCGWindowBounds as String] as? [String: CGFloat],
                  let pid = window[kCGWindowOwnerPID as String] as? pid_t,
                  (window[kCGWindowAlpha as String] as? Double ?? 1) > 0
            else { continue }
            let frame = CGRect(
                x: bounds["X"] ?? 0, y: bounds["Y"] ?? 0, width: bounds["Width"] ?? 0, height: bounds["Height"] ?? 0
            )
            guard frame.contains(point) else { continue }
            if pid == me {
                // The overlay's panels sit at the screen-saver level (1000) and span a display.
                let layer = window[kCGWindowLayer as String] as? Int ?? 0
                if own == .leftOut || (layer >= 1000 && frame.width > 100) { continue }
            }
            return pid
        }
        return nil
    }
}
