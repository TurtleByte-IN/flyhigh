import AppKit
import Clocks
import Commands
import CoreGraphics
import FixtureWire
import Foundation
import Hands
import Synchronization

/// The Hands bench: `flyhigh-bench hands`. It runs every action line of the command grammar
/// against the fixture app through `CommandRunner` and times each kind, checks the named
/// failures, and times the live map on a real app.
///
/// Per command kind it prints the two spans the loop bench prints per turn:
/// `ready_to_start_ms`, from the line being handed to Hands to the first input being posted or
/// the accessibility action being sent, and `execution_ms`, from there to the fixture app
/// reporting the effect (or, for a command with no effect to report, to the command returning).
@MainActor
enum HandsBench {
    nonisolated static let usage = """
        Usage: flyhigh-bench hands [options]

          --runs N          measured runs of the command script (default 20)
          --map-app NAME    a running app whose live map is timed; may be given several times
                            (default Finder)
          --exercise NAME   bring this running app forward, press cmd+N then cmd+W in it, and
                            check that its live map followed both changes (Finder is a safe one)
          --hotkey NAME     also fire this named system shortcut for real, then press Escape
          --output PATH     where to write the results as JSON
                            (default bench-results/flyhigh-hands-<time>.json)
          --fixture PATH    the fixture app's executable (default: beside this one)
          --takeover        let FlyHigh take the Mac's pointer over, as the setting of that name
                            does; by default it leaves the pointer where it is

        The bench moves the pointer, clicks and types. Keep your hands off the keyboard and
        pointer while it runs.
        """

    struct Options {
        var runs = 20
        var mapApps: [String] = []
        var exercise: String?
        var hotkey: String?
        var output: String?
        var fixture: String?
        var takeover = false

        init(_ arguments: [String]) throws {
            var rest = arguments[...]
            while let flag = rest.popFirst() {
                func value() throws -> String {
                    guard let value = rest.popFirst() else { throw BenchError("\(flag) needs a value") }
                    return value
                }
                switch flag {
                case "--runs":
                    guard let count = Int(try value()), count > 0 else { throw BenchError("--runs needs at least 1") }
                    runs = count
                case "--map-app": mapApps.append(try value())
                case "--exercise": exercise = try value()
                case "--hotkey": hotkey = try value()
                case "--output": output = try value()
                case "--fixture": fixture = try value()
                case "--takeover": takeover = true
                default: throw BenchError("unknown option \(flag)\n\n\(usage)")
                }
            }
            if mapApps.isEmpty { mapApps = ["Finder"] }
            if let exercise, !mapApps.contains(exercise) { mapApps.append(exercise) }
        }
    }

    struct Sample {
        var readyToStart: Double
        var execution: Double
        var route: CommandOutcome.Route
        var usedRealPointer: Bool
    }

    struct KindResult: Codable {
        let kind: String
        let line: String
        let routes: [String: Int]
        let readyToStartMs: Summary
        let executionMs: Summary
        /// How many of the runs had to use the Mac's own pointer.
        let usedRealPointer: Int
    }

    struct MapResult: Codable {
        let app: String
        let elements: Int
        let accessibilityElementsRead: Int
        let buildMs: Summary
        let isPartial: Bool
        var followedChanges: [String] = []
    }

    struct Results: Codable {
        let startedAt: Date
        let host: BenchReport.Host
        let runs: Int
        let commands: [KindResult]
        let accessibilityClickShare: Double
        let namedFailures: [String: String]
        let fixtureMapLines: [String]
        /// A focus change in the fixture → the live map showing it, from the notification.
        let mapFocusUpdateMs: Summary?
        /// The time the map's own thread spent on one notification-driven update.
        let mapUpdateHandlingMs: Double
        /// Inputs without FlyHigh's tag that the input monitor saw during the run: zero when
        /// nobody touched the Mac, and then proof that none of FlyHigh's own events got through.
        let untaggedInputsSeen: Int
        /// FlyHigh took the Mac's pointer over for the whole run (`--takeover`).
        let takeover: Bool
        /// Of all measured commands, the share that had to use the Mac's own pointer.
        let realPointerShare: Double
        /// Steps after which the user's pointer was not back where it had been. Zero is right.
        let pointerLeftDisplaced: Int
        /// How long a walk of the fixture took while the fixture was stopped dead: the one
        /// messaging timeout, not a wait for the app.
        let hungAppWalkMs: Double
        let realApps: [MapResult]
    }

    static func run(_ arguments: [String]) async throws {
        let options = try Options(arguments)
        guard AccessibilityPermission.isGranted, AccessibilityPermission.canPostEvents else {
            throw BenchError("""
                the app you run this from needs the Accessibility permission.
                Grant it at \(AccessibilityPermission.settingsURL.absoluteString)
                """)
        }
        let startedAt = Date()
        let fixtureURL = options.fixture.map { URL(fileURLWithPath: $0) }
            ?? Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("flyhigh-fixture")
        guard let fixtureURL else { throw BenchError("could not work out where the fixture app is; pass --fixture") }

        // The bench takes the keyboard and the pointer. It starts only once nobody has touched
        // either for a while, so that it never types over someone at work.
        let monitor = InputMonitor()
        try monitor.start()
        let waitingSince = Instant.now
        var idleSince = Instant.now
        print("Waiting for the keyboard and pointer to be still for 3 seconds…")
        while Instant.now.milliseconds(since: idleSince) < 3000 {
            guard Instant.now.milliseconds(since: waitingSince) < 60_000 else {
                throw BenchError("the Mac is in use: the keyboard or pointer was touched all through the last minute")
            }
            try await Task.sleep(for: .milliseconds(200))
            if let last = monitor.activity.lastInput, last > idleSince { idleSince = last }
        }

        let fixture = try FixtureProcess(executable: fixtureURL)
        defer { fixture.terminate() }
        var bench = try await Script(fixture: fixture, monitor: monitor, takeover: options.takeover)
        try await bench.prepare()

        for _ in 0..<2 { try await bench.runOnce(measured: false) }
        for number in 1...options.runs {
            try await bench.runOnce(measured: true)
            print("run \(number) of \(options.runs)")
        }
        try await bench.orderCheck()
        let failures = try await bench.namedFailures()
        if let hotkey = options.hotkey {
            try await bench.fire(hotkey: hotkey)
        }
        let hungWalk = await bench.hungAppWalk()
        let leaked = bench.stopMonitor()
        var realApps: [MapResult] = []
        for name in options.mapApps {
            if let result = try await mapRealApp(named: name, exercise: name == options.exercise, runner: bench.runner) {
                realApps.append(result)
            }
        }

        let commands = bench.order.map { kind -> KindResult in
            let samples = bench.samples[kind] ?? []
            var routes: [String: Int] = [:]
            for sample in samples { routes[sample.route.rawValue, default: 0] += 1 }
            return KindResult(
                kind: kind, line: bench.lines[kind] ?? "", routes: routes,
                readyToStartMs: Summary(of: samples.map(\.readyToStart))!,
                executionMs: Summary(of: samples.map(\.execution))!,
                usedRealPointer: samples.filter(\.usedRealPointer).count
            )
        }
        let all = bench.samples.values.flatMap { $0 }
        let clicks = bench.samples.filter { $0.key.hasPrefix("click") }.flatMap(\.value)
        let share = Double(clicks.filter { $0.route == .accessibility }.count) / Double(max(clicks.count, 1))
        let results = Results(
            startedAt: startedAt, host: .current(framePixelWidth: bench.mapping.pixelWidth, framePixelHeight: bench.mapping.pixelHeight),
            runs: options.runs, commands: commands, accessibilityClickShare: share, namedFailures: failures,
            fixtureMapLines: bench.mapLines, mapFocusUpdateMs: Summary(of: bench.focusUpdates),
            mapUpdateHandlingMs: bench.map.statistics.lastUpdateMilliseconds, untaggedInputsSeen: leaked,
            takeover: options.takeover,
            realPointerShare: Double(all.filter(\.usedRealPointer).count) / Double(max(all.count, 1)),
            pointerLeftDisplaced: bench.pointerLeftDisplaced,
            hungAppWalkMs: hungWalk,
            realApps: realApps
        )
        report(results)

        let stamp = startedAt.formatted(.iso8601.timeSeparator(.omitted).dateSeparator(.omitted))
        let output = URL(fileURLWithPath: options.output ?? "bench-results/flyhigh-hands-\(stamp).json")
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(results).write(to: output)
        print("\nRaw results: \(output.path)")
    }

    private static func report(_ results: Results) {
        func cell(_ text: String, _ width: Int) -> String {
            text.padding(toLength: max(width, text.count), withPad: " ", startingAt: 0)
        }
        func ms(_ value: Double) -> String { String(format: "%8.3f", value) }
        print("\nThe fixture app's live map, as the model is given it:")
        results.fixtureMapLines.forEach { print("  " + $0) }
        print("\n\(results.runs) runs per command kind. Milliseconds.")
        print(
            cell("command", 24) + cell("route", 15)
                + "ready_to_start_ms p50      p95   execution_ms p50      p95   Mac's pointer"
        )
        for command in results.commands {
            let route = command.routes.sorted { $0.value > $1.value }.map(\.key).joined(separator: "/")
            print(
                cell(command.kind, 24) + cell(route, 15) + "             " + ms(command.readyToStartMs.p50) + " "
                    + ms(command.readyToStartMs.p95) + "       " + ms(command.executionMs.p50) + " " + ms(command.executionMs.p95)
                    + "   " + (command.usedRealPointer == 0 ? "no" : "borrowed")
            )
        }
        print(String(format: "\nClicks done by accessibility action: %.0f %%", results.accessibilityClickShare * 100))
        if results.takeover {
            print("FlyHigh had taken the Mac's pointer over for this run (--takeover).")
        } else {
            print(String(
                format: "Commands that had to borrow the Mac's own pointer: %.0f %% of all; "
                    + "steps after which it was not back where the user had it: %d",
                results.realPointerShare * 100, results.pointerLeftDisplaced
            ))
        }
        if let update = results.mapFocusUpdateMs {
            print(String(
                format: "Live map, a focus change to the map showing it: p50 %.3f ms, p95 %.3f ms (%d samples); "
                    + "the map's own work for one such update: %.3f ms",
                update.p50, update.p95, update.count, results.mapUpdateHandlingMs
            ))
        }
        print(
            "Inputs without FlyHigh's tag seen by the input monitor during the run: \(results.untaggedInputsSeen)"
                + (results.untaggedInputsSeen == 0
                    ? " (every event FlyHigh posted was recognised as its own)"
                    : " (someone touched the Mac, or events of FlyHigh's got through: the numbers are disturbed)")
        )
        print(String(
            format: "A walk of the fixture while it was stopped dead gave up after %.0f ms (messaging timeout %.0f ms)",
            results.hungAppWalkMs, Double(LiveMap.messagingTimeoutSeconds) * 1000
        ))
        print("\nNamed failures:")
        for (line, failure) in results.namedFailures.sorted(by: { $0.key < $1.key }) {
            print("  " + cell(line, 28) + failure)
        }
        for app in results.realApps {
            print(String(
                format: "\nLive map of %@: %d elements from %d accessibility elements read; a full walk takes "
                    + "p50 %.2f ms, p95 %.2f ms, max %.2f ms (%d walks)%@",
                app.app, app.elements, app.accessibilityElementsRead, app.buildMs.p50, app.buildMs.p95, app.buildMs.max,
                app.buildMs.count, app.isPartial ? "; the walk hit a limit" : ""
            ))
            app.followedChanges.forEach { print("  " + $0) }
        }
    }

    // MARK: - The live map of a real app

    private static func mapRealApp(named name: String, exercise: Bool, runner: CommandRunner) async throws -> MapResult? {
        guard let app = NSWorkspace.shared.runningApplications.first(where: {
            $0.localizedName?.lowercased() == name.lowercased() || $0.bundleIdentifier == name
        }) else {
            print("\n\(name) is not running; its live map was not timed.")
            return nil
        }
        let map = LiveMap()
        map.follow(processIdentifier: app.processIdentifier)
        var builds: [Double] = []
        var snapshot = MapSnapshot.empty
        for _ in 0..<20 {
            snapshot = await map.refreshed()
            builds.append(map.statistics.lastBuildMilliseconds)
        }
        var result = MapResult(
            app: app.localizedName ?? name, elements: snapshot.elements.count,
            accessibilityElementsRead: map.statistics.lastBuildVisited, buildMs: Summary(of: builds)!,
            isPartial: snapshot.isPartial
        )
        guard exercise else { return result }

        // Change the app for real and see whether the map followed from notifications alone:
        // the map as it stands is compared with a fresh walk.
        let following = LiveMap()
        following.followFrontApp()
        await runner.beginReply(CommandContext())
        guard await runner.run(line: "open \(app.bundleURL?.path ?? name)").succeeded else {
            result.followedChanges.append("could not bring \(name) forward")
            return result
        }
        try await Task.sleep(for: .milliseconds(600))
        let frontApp = following.snapshot.app?.processIdentifier
        let watcher = MapWatcher()
        let updates = map.updates
        let watching = Task.detached { for await snapshot in updates { watcher.note(snapshot) } }
        defer { watching.cancel() }
        for (line, what) in [("press cmd+n", "a new window"), ("press cmd+w", "closing it")] {
            let before = map.snapshot
            let walksBefore = map.statistics.builds
            let outcome = await runner.run(line: line)
            guard outcome.succeeded, let started = outcome.started else { continue }
            try await Task.sleep(for: .milliseconds(900))
            let followed = map.snapshot
            let walks = map.statistics.builds - walksBefore
            let latency = watcher.firstCount(otherThan: before.elements.count, since: started)
                .map { String(format: "%.0f ms after the keys", $0.milliseconds(since: started)) } ?? "never"
            let fresh = await map.refreshed()
            let missed = fresh.version != followed.version
            result.followedChanges.append(
                "\(what): \(before.elements.count) → \(followed.elements.count) elements, first shown \(latency), "
                    + "after \(walks) walk(s) set off by notifications; a fresh walk then "
                    + (missed ? "found differences (\(fresh.elements.count) elements)" : "found nothing to correct")
            )
        }
        result.followedChanges.append(
            "a map following the front app: " + (frontApp == app.processIdentifier
                ? "moved to \(name) when it came forward"
                : "did not move to \(name) (it showed process \(frontApp.map(String.init) ?? "none"))")
        )
        _ = await runner.finishReply()
        return result
    }

    // MARK: - The script against the fixture

    /// Collects what the live map published, with when.
    private final class MapWatcher: Sendable {
        private let seen = Mutex<[(at: Instant, focused: ElementID?, count: Int)]>([])

        func note(_ snapshot: MapSnapshot) {
            let focused = snapshot.elements.first(where: \.isFocused)?.id
            seen.withLock { $0.append((.now, focused, snapshot.elements.count)) }
        }

        /// When the map first showed `id` focused, at or after `instant`.
        func firstFocus(of id: ElementID, since instant: Instant) -> Instant? {
            seen.withLock { $0.first { $0.at >= instant && $0.focused == id }?.at }
        }

        /// When the map first held another number of elements than `count`, at or after `instant`.
        func firstCount(otherThan count: Int, since instant: Instant) -> Instant? {
            seen.withLock { $0.first { $0.at >= instant && $0.count != count }?.at }
        }
    }

    private final class LeakCounter: Sendable {
        private let count = Mutex(0)
        var value: Int { count.withLock { $0 } }
        func add() { count.withLock { $0 += 1 } }
    }

    @MainActor
    struct Script {
        let fixture: FixtureProcess
        let map = LiveMap()
        let takeover: Bool
        /// Steps after which the user's pointer was not where it had been.
        var pointerLeftDisplaced = 0
        private var pointerBefore = CGPoint.zero
        private var dragging = false
        let monitor: InputMonitor
        let runner: CommandRunner
        var events: FixtureProcess.Events.Iterator
        var mapping: FrameMapping
        var samples: [String: [Sample]] = [:]
        var order: [String] = []
        var lines: [String: String] = [:]
        var focusUpdates: [Double] = []
        var mapLines: [String] = []

        private let watcher = MapWatcher()
        private let leaks = LeakCounter()
        private var watching: [Task<Void, Never>] = []
        private var fieldRect = CGRect.zero
        private var buttonRect = CGRect.zero
        private var labelRect = CGRect.zero
        private var fieldID = ElementID(rawValue: 0)
        private var buttonID = ElementID(rawValue: 0)
        private var lockedID = ElementID(rawValue: 0)
        private var run = 0

        private static let patience = Duration.seconds(5)

        init(fixture: FixtureProcess, monitor: InputMonitor, takeover: Bool) async throws {
            self.fixture = fixture
            self.monitor = monitor
            self.takeover = takeover
            events = fixture.events.makeAsyncIterator()
            var settings = HandsSettings()
            settings.takesOverPointer = takeover
            runner = try CommandRunner(map: map, settings: settings)
            let display = CGMainDisplayID()
            let mode = CGDisplayCopyDisplayMode(display)
            mapping = FrameMapping(
                pixelWidth: mode?.pixelWidth ?? Int(CGDisplayBounds(display).width),
                pixelHeight: mode?.pixelHeight ?? Int(CGDisplayBounds(display).height),
                displayFrame: CGDisplayBounds(display), capturedAt: .now
            )
        }

        /// The fixture's next event that `matches` accepts.
        private mutating func next(
            within timeout: Duration, expecting what: String, where matches: (FixtureEvent) -> Bool
        ) async throws -> FixtureEvent {
            // A stored property cannot be lent across an await; the iterator is a handle on the
            // one stream, so a copy reads on from the same place.
            var iterator = events
            defer { events = iterator }
            return try await fixture.next(from: &iterator, within: timeout, expecting: what, where: matches)
        }

        mutating func prepare() async throws {
            let ready = try await next(within: .seconds(10), expecting: "its window") {
                if case .ready = $0 { true } else { false }
            }
            guard case .ready(let field, let button, let label) = ready else { fatalError("matched above") }
            (fieldRect, buttonRect, labelRect) = (field, button, label)

            let inputs = monitor.inputs
            let leaks = leaks
            let began = Instant.now
            watching.append(Task.detached { for await input in inputs where input.at > began { leaks.add() } })
            let updates = map.updates
            let watcher = watcher
            watching.append(Task.detached { for await snapshot in updates { watcher.note(snapshot) } })

            map.follow(processIdentifier: fixture.processIdentifier)
            _ = await map.refreshed()
            if !fixture.isActive {
                // Launched from a terminal, the fixture may open behind it; a click brings it forward.
                await fresh()
                let outcome = await runner.run(line: "click \(pixel(labelRect))")
                if let failure = outcome.failure { throw BenchError("could not click the fixture: \(failure.message)") }
                _ = try await next(within: .seconds(5), expecting: "that it has the keyboard") {
                    if case .active(true, _) = $0 { true } else { false }
                }
            }
            let snapshot = await map.refreshed()
            mapLines = snapshot.lines(in: mapping)
            guard let field = snapshot.elements.first(where: { $0.role == "field" && !$0.isSecure }),
                  let button = snapshot.elements.first(where: { $0.role == "button" && $0.name == "Submit" }),
                  let locked = snapshot.elements.first(where: { $0.role == "button" && $0.isDisabled }),
                  snapshot.secureFrames.count == 1 else {
                throw BenchError("the live map of the fixture is missing its controls:\n" + mapLines.joined(separator: "\n"))
            }
            (fieldID, buttonID, lockedID) = (field.id, button.id, locked.id)
        }

        /// The frame pixel at the middle of a screen rectangle, as `X,Y`.
        private func pixel(_ rect: CGRect, dx: CGFloat = 0) -> String {
            let scale = mapping.pointsPerPixel
            let x = Int((rect.midX + dx - mapping.displayFrame.minX) / scale.width)
            let y = Int((rect.midY - mapping.displayFrame.minY) / scale.height)
            return "\(x),\(y)"
        }

        private mutating func fresh() async {
            mapping.capturedAt = .now
            await runner.beginReply(CommandContext(mapping: mapping, shownMap: map.snapshot))
        }

        /// Runs one line, waits for the fixture to report its effect when there is one to
        /// report, and records the two spans under `kind`.
        @discardableResult
        private mutating func step(
            _ kind: String, _ line: String, measured: Bool, ack: ((FixtureEvent) -> Instant?)? = nil
        ) async throws -> CommandOutcome {
            if !dragging { pointerBefore = InputPoster.pointerLocation }
            let outcome = await runner.run(line: line)
            if let failure = outcome.failure {
                throw BenchError("\(line): \(failure.kind.rawValue): \(failure.message)")
            }
            let started = outcome.started ?? outcome.received
            var end = outcome.finished
            if let ack {
                let event: FixtureEvent
                do {
                    event = try await next(within: Self.patience, expecting: "the effect of \(line)") {
                        return ack($0) != nil
                    }
                } catch {
                    throw BenchError("after \"\(line)\": \(error)")
                }
                end = ack(event) ?? end
            }
            // The user's pointer must be where it was, unless a drag is holding it just now.
            if case .holdMouse = outcome.command { dragging = true }
            if case .release = outcome.command { dragging = false }
            if !dragging, !takeover {
                try await Task.sleep(for: .milliseconds(2))
                let pointerNow = InputPoster.pointerLocation
                if abs(pointerNow.x - pointerBefore.x) > 1.5 || abs(pointerNow.y - pointerBefore.y) > 1.5 {
                    pointerLeftDisplaced += 1
                }
            }
            if measured {
                if samples[kind] == nil {
                    order.append(kind)
                    lines[kind] = line
                }
                samples[kind, default: []].append(Sample(
                    readyToStart: started.milliseconds(since: outcome.received),
                    execution: max(0, end.milliseconds(since: started)), route: outcome.route,
                    usedRealPointer: outcome.usedRealPointer
                ))
            }
            return outcome
        }

        mutating func runOnce(measured: Bool) async throws {
            run += 1
            let first = "fly\(run)"
            let second = "Fly \(run)!"
            func input(_ kind: String, _ detail: String? = nil) -> (FixtureEvent) -> Instant? {
                { event in
                    if case .input(kind, let found, let at) = event, detail == nil || detail == found { at } else { nil }
                }
            }
            func focusAck(_ event: FixtureEvent) -> Instant? {
                if case .focus(let at) = event { at } else { nil }
            }
            func textAck(_ value: String) -> (FixtureEvent) -> Instant? {
                { if case .text(value, let at) = $0 { at } else { nil } }
            }
            func buttonAck(_ value: String) -> (FixtureEvent) -> Instant? {
                { if case .button(value, let at) = $0 { at } else { nil } }
            }

            // Reply one: elements named by id. Everything can go as an accessibility action,
            // and the pointer stays where it is.
            await fresh()
            try await step("sleep MS", "sleep 120", measured: false)
            try await step("move X,Y", "move \(pixel(labelRect))", measured: measured)
            let focus = try await step("click #ID (field)", "click \(fieldID)", measured: measured, ack: focusAck)
            try await step("text (first in a reply)", "text \(first)", measured: measured, ack: textAck(first))
            try await step("press enter", "press enter", measured: measured)
            try await step("confirm MS #ID", "confirm 20 \(buttonID)", measured: measured)
            try await step("click #ID (after confirm)", "click \(buttonID)", measured: measured, ack: buttonAck(first))
            guard !(await runner.finishReply()).failed else { throw BenchError("the reply failed") }

            // Reply two: picture coordinates and the keyboard. Once a key has been posted, the
            // rest of a reply goes as events, so that nothing overtakes anything.
            await fresh()
            try await step("click X,Y (field)", "click \(pixel(fieldRect))", measured: measured, ack: focusAck)
            try await step("text (after events)", "text again", measured: measured, ack: textAck("again"))
            try await step("press KEY+KEY", "press cmd+a", measured: measured, ack: input("keyDown", "cmd+a"))
            try await step("text (after events)", "text \(second)", measured: measured, ack: textAck(second))
            try await step("hold KEY", "hold shift", measured: measured, ack: input("flagsChanged", "shift"))
            try await step("press KEY (shift held)", "press left", measured: measured, ack: input("keyDown", "shift+left"))
            try await step("release (key)", "release", measured: measured, ack: input("flagsChanged", ""))
            try await step("scroll DY", "scroll 40", measured: measured, ack: input("scrollWheel"))
            try await step("click X,Y right", "click \(pixel(labelRect)) right", measured: measured, ack: input("rightMouseDown"))
            try await step("click X,Y 2", "click \(pixel(labelRect)) 2", measured: measured, ack: input("leftMouseDown", "2"))
            try await step("hold mouse", "hold mouse", measured: measured, ack: input("leftMouseDown", "1"))
            try await step("move X,Y (drag)", "move \(pixel(labelRect, dx: 30))", measured: measured, ack: input("leftMouseDragged"))
            try await step("release (mouse)", "release", measured: measured, ack: input("leftMouseUp"))
            try await step("sleep MS", "sleep 5", measured: measured)
            let soon = Double(Instant.now.nanoseconds) / 1e9 + 0.005
            try await step("wait TIMESTAMP", "wait \(soon)", measured: measured)
            try await step("confirm cancel", "confirm 5000 \(pixel(buttonRect))", measured: false)
            try await step("confirm cancel", "confirm cancel", measured: measured)
            try await step("click X,Y (after events)", "click \(pixel(buttonRect))", measured: measured, ack: buttonAck(second))
            guard !(await runner.finishReply()).failed else { throw BenchError("the reply failed") }

            // Reply three, once the events above have been handled: a click by picture
            // coordinates that lands on a button goes as an action too.
            await fresh()
            try await step("sleep MS", "sleep 120", measured: false)
            try await step("click X,Y (button)", "click \(pixel(buttonRect))", measured: measured, ack: buttonAck(""))
            try await step("press escape", "press escape", measured: measured)
            try await step("open NAME", "open flyhigh-fixture", measured: measured)
            try await step("say TEXT", "say Submitted \(run)", measured: measured)
            try await step("done", "done Submitted \(run)", measured: measured)
            guard !(await runner.finishReply()).failed else { throw BenchError("the reply failed") }

            // How long the live map took to show the field focused, from the notification.
            if measured, let started = focus.started {
                try await Task.sleep(for: .milliseconds(40))
                if let shown = watcher.firstFocus(of: fieldID, since: started) {
                    focusUpdates.append(shown.milliseconds(since: started))
                }
            }
        }

        /// Types a long text and presses the button by its id in the same reply, with no
        /// waiting in between. The button must see the whole text: an accessibility action
        /// sent straight after the keys would overtake them.
        mutating func orderCheck() async throws {
            for round in 1...5 {
                let text = "abcdefghijklmnopqrstuvwxyz\(round)"
                await fresh()
                await runner.run(line: "click \(pixel(fieldRect))")
                await runner.run(line: "text \(text)")
                await runner.run(line: "click \(buttonID)")
                let report = await runner.finishReply()
                guard !report.failed else { throw BenchError("the order check's reply failed.\n\(report.feedback)") }
                let event = try await next(within: Self.patience, expecting: "the button press") {
                    if case .button = $0 { true } else { false }
                }
                guard case .button(text, _) = event else {
                    throw BenchError("order check: the button was pressed before the typed text arrived: \(event)")
                }
            }
        }

        /// Runs lines that must fail, each as a reply of its own, and returns the name each
        /// failure was given.
        mutating func namedFailures() async throws -> [String: String] {
            var found: [String: String] = [:]
            func expect(_ line: String, _ kind: CommandFailure.Kind, _ outcome: CommandOutcome) throws {
                guard outcome.failure?.kind == kind else {
                    throw BenchError("\(line) should fail as \(kind.rawValue), got \(outcome.failure?.kind.rawValue ?? "success")")
                }
                found[line] = "\(kind.rawValue): \(outcome.failure?.message ?? "")"
            }
            let cases: [(String, CommandFailure.Kind)] = [
                ("click #999999", .elementGone),
                ("click 999999,5", .outsidePicture),
                ("click \(lockedID)", .elementDisabled),
                ("hotkey warp_drive", .unknownHotkey),
                ("open No Such App 4711", .appNotFound),
                ("clack 1,2", .rejected),
            ]
            for (line, kind) in cases {
                await fresh()
                try expect(line, kind, await runner.run(line: line))
            }

            await fresh()
            await runner.run(line: "hold shift")
            try expect("text x (shift held)", .keysHeld, await runner.run(line: "text x"))
            guard await runner.finishReply().released == ["shift"] else {
                throw BenchError("the held key was not released when the line failed")
            }

            // A picture taken before the app was even mapped: whatever it shows is stale.
            var old = mapping
            old.capturedAt = Instant(nanoseconds: 1)
            await runner.beginReply(CommandContext(mapping: old, shownMap: map.snapshot))
            try expect("click X,Y (old picture)", .stale, await runner.run(line: "click \(pixel(buttonRect))"))
            // The fixture saw a shift go down and up above; let those reports pass.
            try await Task.sleep(for: .milliseconds(100))
            return found
        }

        mutating func fire(hotkey: String) async throws {
            await fresh()
            let outcome = await runner.run(line: "hotkey \(hotkey)")
            print("hotkey \(hotkey): " + (outcome.failure.map { "\($0.kind.rawValue): \($0.message)" } ?? "posted"))
            try await Task.sleep(for: .milliseconds(700))
            await runner.run(line: "press escape")
            try await Task.sleep(for: .milliseconds(400))
        }

        /// Stops the fixture dead, as a hung app is, walks it, and lets it go on. Returns how
        /// long the walk took.
        func hungAppWalk() async -> Double {
            kill(fixture.processIdentifier, SIGSTOP)
            let began = Instant.now
            let snapshot = await map.refreshed()
            let took = Instant.now.milliseconds(since: began)
            kill(fixture.processIdentifier, SIGCONT)
            if !snapshot.isPartial { print("the walk of a stopped app did not come back as partial") }
            return took
        }

        /// Stops watching and returns how many of FlyHigh's own events the monitor let through.
        mutating func stopMonitor() -> Int {
            monitor.stop()
            watching.forEach { $0.cancel() }
            return leaks.value
        }
    }
}
