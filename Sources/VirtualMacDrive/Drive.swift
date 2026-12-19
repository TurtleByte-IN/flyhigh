import AppKit
import Clocks
import Commands
import CoreGraphics
import Foundation
import Hands
import Safety

/// One reply's worth of command lines against an app: mapped, judged and carried out the way
/// the loop will do it once it is built (AGENTS.md, "Hands": "The loop piece still has to").
@MainActor
enum Drive {
    struct AppReport: Encodable {
        let name: String?
        let bundleIdentifier: String?
        let processIdentifier: Int32
    }

    struct LineReport: Encodable {
        /// The line as it was given, and as it was run once its placeholders were filled in.
        let line: String
        var sent: String
        /// `allow`, `confirm` or `refuse`; `none` for a line Safety is not asked about.
        var verdict = "none"
        var reason: String?
        /// The part of the target app that was showing when the line was judged.
        var partWhenJudged: String?
        var ran = false
        var route: String?
        var usedRealPointer = false
        /// The app did not confirm the accessibility action within the messaging timeout.
        var unconfirmed = false
        /// From the first input or action to the end of the line. Measured in the guest: not a
        /// speed number.
        var milliseconds: Double?
        var failureKind: String?
        var failure: String?
    }

    struct ReplyOutput: Encodable {
        /// Who macOS answers for when this tool asks for permissions.
        let bundleIdentifier: String?
        let accessibilityGranted: Bool
        let canPostEvents: Bool
        let app: AppReport?
        let partBefore: String
        var lines: [LineReport] = []
        var feedback = ""
        var failed = false
        var partAfter = ""
        var frontAfter: String?
        var frontPartAfter: String?
        let pointerBefore: [Double]
        var pointerAfter: [Double] = []
        /// The Mac's pointer is not where it was before the reply.
        var pointerDisplaced = false
    }

    struct ElementReport: Encodable {
        let id: String
        let role: String
        let name: String
        let frame: [Double]
        let secure: Bool
        let disabled: Bool
        let focused: Bool
        let opensPart: String?
        let layer: Int
    }

    struct MapOutput: Encodable {
        let app: AppReport?
        let part: String
        let isPartial: Bool
        let walkMilliseconds: Double
        let elements: [ElementReport]
        /// The map as the model is given it.
        let lines: [String]
    }

    // MARK: - Finding things

    static func application(_ wanted: String?) throws -> NSRunningApplication {
        guard let wanted, wanted != "front" else {
            guard let front = NSWorkspace.shared.frontmostApplication else { throw DriveError("no app is in front") }
            return front
        }
        let lowered = wanted.lowercased()
        guard let app = NSWorkspace.shared.runningApplications.first(where: {
            $0.bundleIdentifier?.lowercased() == lowered || $0.localizedName?.lowercased() == lowered
        }) else { throw DriveError("\(wanted) is not running") }
        return app
    }

    static func describe(_ app: NSRunningApplication) -> AppReport {
        AppReport(name: app.localizedName, bundleIdentifier: app.bundleIdentifier, processIdentifier: app.processIdentifier)
    }

    static func word(_ part: ShowingPart) -> String {
        switch part {
        case .wholeApp: "whole_app"
        case .unknown: "unknown"
        case .known(let identifier): identifier
        }
    }

    static func showing(_ app: NSRunningApplication) -> ShowingPart {
        AppParts.showing(processIdentifier: app.processIdentifier, bundleIdentifier: app.bundleIdentifier)
    }

    /// The whole main display as the picture a model is sent, as the Hands bench builds it.
    static func mapping() -> FrameMapping {
        let display = CGMainDisplayID()
        let bounds = CGDisplayBounds(display)
        let mode = CGDisplayCopyDisplayMode(display)
        return FrameMapping(
            pixelWidth: mode?.pixelWidth ?? Int(bounds.width), pixelHeight: mode?.pixelHeight ?? Int(bounds.height),
            displayFrame: bounds, capturedAt: .now
        )
    }

    static func pixel(of point: CGPoint, in mapping: FrameMapping) -> String {
        let scale = mapping.pointsPerPixel
        let x = Int((point.x - mapping.displayFrame.minX) / scale.width)
        let y = Int((point.y - mapping.displayFrame.minY) / scale.height)
        return "\(x),\(y)"
    }

    /// Fills in `{role:name}`, `{@role:name}`, `{opens:part}`, `{@opens:part}` and `{@pt:X,Y}`.
    static func resolve(_ line: String, in snapshot: MapSnapshot, mapping: FrameMapping) throws -> String {
        var result = ""
        var rest = line[...]
        while let open = rest.firstIndex(of: "{") {
            guard let close = rest[open...].firstIndex(of: "}") else { break }
            result += rest[..<open]
            var inside = rest[rest.index(after: open)..<close]
            rest = rest[rest.index(after: close)...]
            let asPixel = inside.first == "@"
            if asPixel { inside = inside.dropFirst() }
            guard let colon = inside.firstIndex(of: ":") else { throw DriveError("{\(inside)} is not {role:name}") }
            let kind = String(inside[..<colon])
            let name = String(inside[inside.index(after: colon)...])
            if kind == "pt" {
                let numbers = name.split(separator: ",").compactMap { Double($0) }
                guard numbers.count == 2 else { throw DriveError("{@pt:\(name)} needs X,Y") }
                result += pixel(of: CGPoint(x: numbers[0], y: numbers[1]), in: mapping)
                continue
            }
            let candidates: [MapElement]
            if kind == "opens" {
                candidates = snapshot.elements.filter { $0.opensPart?.lowercased() == name.lowercased() }
            } else {
                let ofRole = snapshot.elements.filter { kind == "*" || $0.role == kind }
                let exact = ofRole.filter { $0.name.lowercased() == name.lowercased() }
                candidates = exact.isEmpty ? ofRole.filter { $0.name.lowercased().contains(name.lowercased()) } : exact
            }
            // A row and the control inside it both open a part: the control is the one to name.
            guard let element = candidates.first(where: { $0.role != "row" }) ?? candidates.first else {
                throw DriveError("the live map holds no \(kind) \"\(name)\"")
            }
            result += asPixel ? pixel(of: CGPoint(x: element.frame.midX, y: element.frame.midY), in: mapping) : element.id.description
        }
        return result + rest
    }

    // MARK: - What Safety is asked

    /// The action a command is, described for the rules: the three part fields are read from
    /// the apps just before the action is judged, not taken from the map the model was sent.
    static func proposed(
        _ command: Command, target app: NSRunningApplication, snapshot: MapSnapshot, mapping: FrameMapping,
        focused: inout MapElement?
    ) -> ProposedAction? {
        let front = NSWorkspace.shared.frontmostApplication
        func element(_ target: Target) -> MapElement? {
            switch target {
            case .element(let id): snapshot.element(id)
            case .pixel(let pixel): snapshot.element(at: mapping.point(forPixel: (pixel.x, pixel.y)))
            }
        }
        var action: ProposedAction
        var landsOn: MapElement?
        var keysOnly = false
        switch command {
        case .move(let target, _):
            action = ProposedAction(kind: .pointerMove)
            landsOn = element(target)
        case .click(let target, _, _):
            action = ProposedAction(kind: .pointerClick)
            landsOn = element(target)
        case .holdMouse:
            action = ProposedAction(kind: .pointerHold)
        case .scroll:
            action = ProposedAction(kind: .scroll)
        case .holdKey(let key):
            action = ProposedAction(kind: .keyPress, keys: [key.name])
            keysOnly = true
        case .press(let chord):
            action = ProposedAction(kind: .keyPress, keys: chord.description.split(separator: "+").map(String.init))
            keysOnly = true
        case .hotkey(let name):
            action = ProposedAction(kind: .hotkey, keys: [name])
            keysOnly = true
        case .text(let text):
            action = ProposedAction(kind: .typeText, text: text)
            keysOnly = true
        case .open(let name):
            // The app the line opens, or for a link or a file the app macOS opens it with: a
            // file that a terminal opens is judged as the terminal (FLY-39).
            var action = ProposedAction(kind: .openApp, targetAppName: name)
            action.targetBundleIdentifier = AppOpener.application(opening: name)?.bundleIdentifier
            action.frontBundleIdentifier = front?.bundleIdentifier
            action.frontPart = front.map { showing($0).identifier } ?? nil
            return action
        case .release, .sleep, .wait, .confirm, .confirmCancel, .say, .done:
            return nil
        }
        // Keys go to the app that has the keyboard, whatever was mapped.
        let aimedAt = keysOnly ? (front ?? app) : app
        if case .click = command, let landsOn { focused = landsOn }
        // What the keys will reach, as far as FlyHigh knows: what it clicked last, else what had
        // the focus in the mapped app.
        if keysOnly { landsOn = focused }
        action.targetBundleIdentifier = aimedAt.bundleIdentifier
        action.targetAppName = aimedAt.localizedName
        action.targetRole = landsOn?.role
        action.targetName = landsOn?.name
        action.targetIsSecureField = landsOn?.isSecure
        action.opensPart = landsOn?.opensPart
        action.targetPart = showing(aimedAt).identifier
        action.frontBundleIdentifier = front?.bundleIdentifier
        action.frontPart = front.map { showing($0).identifier } ?? nil
        return action
    }

    // MARK: - The commands

    static func reply(_ list: [String]) async throws {
        let arguments = try Arguments(list, flags: ["--as-person", "--takeover"])
        guard !arguments.rest.isEmpty else { throw DriveError("reply needs at least one line") }
        let app = try application(arguments.value("--app"))
        let asPerson = arguments.flags.contains("--as-person")

        var safety = SafetySettings()
        for part in arguments.values["--allow-part"] ?? [] { safety.allow(part: part) }
        let rules = LocalRules(settings: safety)

        let map = LiveMap()
        map.follow(processIdentifier: app.processIdentifier)
        var snapshot = await map.refreshed()
        var settings = HandsSettings()
        settings.takesOverPointer = arguments.flags.contains("--takeover")
        let runner = try CommandRunner(map: map, settings: settings)
        let mapping = mapping()

        let pointerBefore = InputPoster.pointerLocation
        var output = ReplyOutput(
            bundleIdentifier: Bundle.main.bundleIdentifier,
            accessibilityGranted: AccessibilityPermission.isGranted, canPostEvents: AccessibilityPermission.canPostEvents,
            app: describe(app), partBefore: word(showing(app)), pointerBefore: [pointerBefore.x, pointerBefore.y]
        )
        await runner.beginReply(CommandContext(mapping: mapping, shownMap: snapshot))
        var focused: MapElement?
        for (index, line) in arguments.rest.enumerated() {
            if line == "then" {
                // The next turn: the model is sent the map as it stands now, which this same
                // live map has kept up to date from the app's notifications.
                let finished = await runner.finishReply()
                output.feedback += finished.feedback
                output.failed = output.failed || finished.failed
                // A model takes a second or more to answer. For up to three, wait until the map
                // holds what the turn's first line names: the app says when a menu has opened,
                // and that can come later than the click returns.
                let next = arguments.rest.dropFirst(index + 1).first
                let began = Instant.now
                repeat {
                    try await Task.sleep(for: .milliseconds(400))
                    snapshot = map.snapshot
                } while next.map({ (try? resolve($0, in: snapshot, mapping: mapping)) == nil }) == true
                    && Instant.now.milliseconds(since: began) < 3000
                focused = nil
                await runner.beginReply(CommandContext(mapping: Drive.mapping(), shownMap: snapshot))
                continue
            }
            var report = LineReport(line: line, sent: line)
            do {
                report.sent = try resolve(line, in: snapshot, mapping: mapping)
            } catch {
                report.failureKind = "unresolved"
                report.failure = "\(error)"
                output.lines.append(report)
                await runner.refuse(line: line, reason: "\(error)")
                continue
            }
            if focused == nil { focused = snapshot.elements.first(where: \.isFocused) }
            var refused: String?
            if case .command(let command) = CommandParser.parse(report.sent),
               let action = proposed(command, target: app, snapshot: snapshot, mapping: mapping, focused: &focused) {
                report.partWhenJudged = action.targetPart
                switch rules.verdict(for: action) {
                case .allow:
                    report.verdict = "allow"
                case .confirm(let reason, _):
                    report.verdict = "confirm"
                    report.reason = reason
                case .askToSend(let reason):
                    report.verdict = "askToSend"
                    report.reason = reason
                case .refuse(let reason):
                    report.verdict = "refuse"
                    report.reason = reason
                    refused = reason
                }
            }
            let outcome: CommandOutcome
            if let refused, !asPerson {
                outcome = await runner.refuse(line: report.sent, reason: refused)
            } else {
                outcome = await runner.run(line: report.sent)
                report.ran = outcome.succeeded
            }
            report.route = outcome.route.rawValue
            report.usedRealPointer = outcome.usedRealPointer
            report.unconfirmed = outcome.isUnconfirmed
            report.milliseconds = outcome.started.map { outcome.finished.milliseconds(since: $0) }
            report.failureKind = outcome.failure?.kind.rawValue
            report.failure = outcome.failure?.message
            output.lines.append(report)
        }
        let finished = await runner.finishReply()
        output.feedback += finished.feedback
        output.failed = output.failed || finished.failed

        // What the reply opened takes a moment to show.
        let settle = arguments.value("--settle").flatMap(Double.init) ?? 500
        try await Task.sleep(for: .milliseconds(settle))
        let pointerAfter = InputPoster.pointerLocation
        output.pointerAfter = [pointerAfter.x, pointerAfter.y]
        output.pointerDisplaced = abs(pointerAfter.x - pointerBefore.x) > 1.5 || abs(pointerAfter.y - pointerBefore.y) > 1.5
        output.partAfter = app.isTerminated ? "gone" : word(showing(app))
        if let front = NSWorkspace.shared.frontmostApplication {
            output.frontAfter = front.bundleIdentifier
            output.frontPartAfter = word(showing(front))
        }
        try printJSON(output)
    }

    /// Where the Mac's pointer is, as `X Y` in screen points.
    static func pointer() {
        let location = InputPoster.pointerLocation
        print("\(Int(location.x.rounded())) \(Int(location.y.rounded()))")
    }

    static func map(_ list: [String]) async throws {
        let arguments = try Arguments(list, flags: [])
        let app = try application(arguments.value("--app"))
        let map = LiveMap()
        map.follow(processIdentifier: app.processIdentifier)
        let snapshot = await map.refreshed()
        let mapping = mapping()
        try printJSON(MapOutput(
            app: describe(app), part: word(showing(app)), isPartial: snapshot.isPartial,
            walkMilliseconds: map.statistics.lastBuildMilliseconds,
            elements: snapshot.elements.map {
                ElementReport(
                    id: $0.id.description, role: $0.role, name: $0.name,
                    frame: [$0.frame.minX, $0.frame.minY, $0.frame.width, $0.frame.height],
                    secure: $0.isSecure, disabled: $0.isDisabled, focused: $0.isFocused, opensPart: $0.opensPart,
                    layer: $0.layer.rawValue
                )
            },
            lines: snapshot.lines(in: mapping)
        ))
    }
}
