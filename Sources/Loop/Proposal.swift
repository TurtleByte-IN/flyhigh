import Commands
import CoreGraphics
import Hands
import Safety

/// The one place that turns a parsed command into an action for Safety to judge.
///
/// Every field is read at the moment of judging: the live map as it is now, the app that has
/// the keyboard now, the part of each app that shows now, the prompts on screen now. Nothing
/// is taken from the picture the model was sent, because the last action may have changed
/// what is where.
struct Proposal {
    /// What FlyHigh would use to act, which decides what of the user's own input holds it back.
    enum Need: Equatable {
        /// Judged and held back like any action.
        case acts(InputUse)
        /// Touches nothing on the Mac: `say`, `sleep`, `wait`, `confirm`, `release`, `done`.
        case nothing
    }

    var action: ProposedAction
    /// The screen point the action lands on, when it has one.
    var point: CGPoint?

    /// What a command needs. Clicks go to the app as accessibility actions where the app takes
    /// them, so only a drag, the wheel and a taken-over pointer count as using the pointer.
    static func need(of command: Command, takesOverPointer: Bool) -> Need {
        switch command {
        case .say, .sleep, .wait, .confirm, .confirmCancel, .release, .done: .nothing
        case .press, .text, .hotkey, .holdKey: .acts(.keyboard)
        case .holdMouse, .scroll: .acts(.pointer)
        case .move, .click: .acts(takesOverPointer ? .pointer : .background)
        case .open: .acts(.background)
        }
    }

    /// - Parameters:
    ///   - mapping: the frame the model was sent, for a target written as a pixel.
    ///   - map: the live map now.
    ///   - held: keys and buttons held now, by the grammar's names.
    ///   - opens: for `open`, the app the name, link or file leads to (`Surroundings.appOpening`).
    init?(
        _ command: Command, mapping: FrameMapping?, map: SeenMap, held: [String], pointer: CGPoint?,
        opens: SeenApp? = nil, surroundings: any Surroundings
    ) {
        let kind: ProposedAction.Kind
        var target: Target?
        var keys: [String]?
        var text: String?
        var typed = false
        var appName: String?
        switch command {
        case .move(let to, _): (kind, target) = (.pointerMove, to)
        case .click(let at, _, _): (kind, target) = (.pointerClick, at)
        case .holdMouse: kind = .pointerHold
        case .scroll: kind = .scroll
        case .holdKey(let key): (kind, keys, typed) = (.keyPress, held + [key.name], true)
        case .press(let chord):
            (kind, typed) = (.keyPress, true)
            keys = held + chord.modifiers.map(\.name) + (chord.key.map { [$0.name] } ?? [])
        case .hotkey(let name): (kind, keys, typed) = (.hotkey, surroundings.hotkeyChord(named: name), true)
        case .text(let literal): (kind, text, typed) = (.typeText, literal, true)
        case .open(let name): (kind, appName) = (.openApp, name)
        case .say, .sleep, .wait, .confirm, .confirmCancel, .release, .done: return nil
        }

        let front = surroundings.frontApp()
        var action = ProposedAction(kind: kind, text: text, keys: keys?.filter { !$0.hasPrefix("mouse") })
        action.frontBundleIdentifier = front?.bundleIdentifier
        action.frontPart = front.flatMap(surroundings.part(of:))
        // `open` is judged by the app it leads to, beside the words the model wrote: a file
        // that Terminal opens is judged as Terminal.
        action.targetAppName = appName
        if kind == .openApp { action.targetBundleIdentifier = opens?.bundleIdentifier }

        // Where the action lands, and on what.
        var element: SeenElement?
        var app: SeenApp?
        switch target {
        case .element(let id):
            element = map.element(id)
            app = map.app
            point = element.map { CGPoint(x: $0.frame.midX, y: $0.frame.midY) }
        case .pixel(let pixel):
            if let mapping, mapping.contains(pixel: (pixel.x, pixel.y)) {
                point = mapping.point(forPixel: (pixel.x, pixel.y))
            }
        case nil:
            // A hold or a scroll acts where FlyHigh's pointer is.
            if !typed, kind != .openApp { point = pointer }
        }
        if element == nil, let point {
            app = surroundings.app(at: point)
            if let app, app.processIdentifier == map.app?.processIdentifier { element = map.element(at: point) }
        }
        if typed {
            // Keys land on whatever has the keyboard.
            app = front
            if let front, front.processIdentifier == map.app?.processIdentifier { element = map.focused }
        }
        if let app {
            action.targetBundleIdentifier = app.bundleIdentifier
            action.targetAppName = app.name
            action.targetPart = app.processIdentifier == front?.processIdentifier
                ? action.frontPart : surroundings.part(of: app)
        }
        if let element {
            action.targetRole = element.role
            action.targetName = element.name
            action.targetIsSecureField = element.isSecure
            action.opensPart = element.opensPart
        }

        action.prompts = surroundings.prompts()
        let center = PermissionPrompts.notificationCenter
        if action.targetBundleIdentifier == center || action.frontBundleIdentifier == center {
            action.notification = surroundings.notification(at: typed ? nil : point)
        }
        self.action = action
    }
}
