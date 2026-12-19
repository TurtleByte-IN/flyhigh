import ApplicationServices
import Carbon.HIToolbox
import Clocks
import Commands
import Synchronization

public enum HandsError: Error, Equatable {
    /// The process lacks the Accessibility permission, so posted events would be dropped.
    case postingNotPermitted
    case eventCreationFailed
    /// The process may not watch input: the Accessibility permission is missing.
    case monitoringNotPermitted
}

/// When an input's events were handed to the system.
public struct PostedInput: Sendable, Equatable {
    /// Just before the first event was posted.
    public let first: Instant
    /// Just after the last event was posted.
    public let last: Instant
}

/// The mark on every event FlyHigh posts, in the event's source user data ("FLYH"). Whoever
/// watches input can tell FlyHigh's events from the user's by it.
public let flyHighEventTag: Int64 = 0x464C_5948

/// Posts pointer and keyboard input as Core Graphics events at the HID level, where apps cannot
/// tell them from the user's own. Points are in global display coordinates: origin at the top
/// left of the main display, in points.
///
/// Core Graphics events and not `IOHIDPostEvent`: Apple deprecated that call in macOS 11, and
/// its header names the replacements, an event tap for posting and `IOHIDUserDevice` for
/// simulating a device (IOKit/hidsystem/IOHIDLib.h, `HIDPostEventDeprecatedMsg`).
public final class InputPoster {
    private let source: CGEventSource?
    private let sink: @Sendable (CGEvent) -> Void
    private let warp: @Sendable (CGPoint) -> Void
    private let locate: @Sendable () -> CGPoint
    private(set) var heldKeys: [Key] = []
    private(set) var heldButtons: [MouseButton] = []
    /// Tells when posted button and wheel events have been routed. `nil` in tests.
    let echo: EventEcho?
    /// How many button and wheel events have been posted.
    private(set) var pointerEventsPosted = 0

    public init() throws(HandsError) {
        guard AccessibilityPermission.canPostEvents else { throw .postingNotPermitted }
        guard let source = CGEventSource(stateID: .hidSystemState) else { throw .eventCreationFailed }
        source.userData = flyHighEventTag
        self.source = source
        sink = { $0.post(tap: .cghidEventTap) }
        warp = { CGWarpMouseCursorPosition($0) }
        locate = { Self.pointerLocation }
        echo = EventEcho()
    }

    /// A poster that hands its events to `sink` instead of the system, for tests. `locate`
    /// answers for the Mac's pointer, and `warp` moves it, so a test never reads or moves the
    /// real one.
    init(
        sendingTo sink: @escaping @Sendable (CGEvent) -> Void, warpingWith warp: @escaping @Sendable (CGPoint) -> Void,
        locatingPointerWith locate: @escaping @Sendable () -> CGPoint
    ) {
        source = nil
        self.sink = sink
        self.warp = warp
        self.locate = locate
        echo = nil
    }

    /// Where the pointer is now.
    public var pointerLocation: CGPoint { locate() }

    /// Where the Mac's pointer is now.
    public static var pointerLocation: CGPoint {
        CGEvent(source: nil)?.location ?? .zero
    }

    /// Puts the pointer back where it was before FlyHigh borrowed it, without an event: no app
    /// sees a move. Lands within a point of `point`.
    public func putPointerBack(to point: CGPoint) {
        warp(point)
    }

    /// Moves the pointer at once. With a mouse button held, the move is a drag.
    @discardableResult
    public func move(to point: CGPoint) throws(HandsError) -> PostedInput {
        post(try InputEvents.move(to: point, dragging: heldButtons.last, flags: heldFlags, source: source))
    }

    @discardableResult
    public func click(
        at point: CGPoint, button: MouseButton = .left, count: Int = 1
    ) throws(HandsError) -> PostedInput {
        post(try InputEvents.click(at: point, button: button, count: count, flags: heldFlags, source: source))
    }

    /// Types `text` as the characters themselves, whatever the keyboard layout.
    @discardableResult
    public func type(_ text: String) throws(HandsError) -> PostedInput {
        post(try InputEvents.typing(text, layout: nil, source: source))
    }

    /// Types `text` with the keys of `layout`; a character the layout lacks goes as itself.
    @discardableResult
    func type(_ text: String, layout: KeyboardLayout) throws(HandsError) -> PostedInput {
        post(try InputEvents.typing(text, layout: layout, source: source))
    }

    /// Presses and lets go of a chord: its modifiers go down in order, the key is tapped, and
    /// the modifiers come up in reverse.
    @discardableResult
    func press(_ strokes: [KeyStroke], key: KeyStroke?, modifiers: [Key]) throws(HandsError) -> PostedInput {
        post(try InputEvents.chord(modifierStrokes: strokes, modifiers: modifiers, key: key, held: heldFlags, source: source))
    }

    @discardableResult
    func hold(_ key: Key, stroke: KeyStroke) throws(HandsError) -> PostedInput {
        var flags = heldFlags
        if let flag = InputEvents.flag(for: key) { flags.insert(flag) }
        let posted = post([try InputEvents.key(stroke.keyCode, down: true, flags: flags, source: source)])
        heldKeys.append(key)
        heldStrokes[key] = stroke
        return posted
    }

    @discardableResult
    func hold(_ button: MouseButton, at point: CGPoint? = nil) throws(HandsError) -> PostedInput {
        let posted = post([
            try InputEvents.mouse(
                InputEvents.types(for: button).down, at: point ?? pointerLocation, button: button, clickState: 1,
                flags: heldFlags, source: source
            ),
        ])
        heldButtons.append(button)
        return posted
    }

    /// Lets go of everything held, newest first: buttons at `point`, or where the pointer is.
    /// Returns what was held, by the grammar's names.
    @discardableResult
    func releaseAll(at point: CGPoint? = nil) -> (released: [String], posted: PostedInput?) {
        var events: [CGEvent] = []
        var names: [String] = []
        let location = point ?? pointerLocation
        for button in heldButtons.reversed() {
            if let event = try? InputEvents.mouse(
                InputEvents.types(for: button).up, at: location, button: button, clickState: 1,
                flags: heldFlags, source: source
            ) {
                events.append(event)
            }
            names.append("mouse \(button.rawValue)")
        }
        heldButtons = []
        while let key = heldKeys.popLast() {
            if let stroke = heldStrokes.removeValue(forKey: key),
               let event = try? InputEvents.key(stroke.keyCode, down: false, flags: heldFlags, source: source) {
                events.append(event)
            }
            names.append(key.name)
        }
        return (names, events.isEmpty ? nil : post(events))
    }

    /// Scrolls at `point`, in points; `nil` is where the pointer is. Positive `down` shows what
    /// is further down.
    @discardableResult
    func scroll(down: Int, right: Int, at point: CGPoint? = nil) throws(HandsError) -> PostedInput {
        let event = try InputEvents.scroll(down: down, right: right, flags: heldFlags, source: source)
        if let point { event.location = point }
        return post([event])
    }

    var isHoldingAnything: Bool { !heldKeys.isEmpty || !heldButtons.isEmpty }

    private var heldStrokes: [Key: KeyStroke] = [:]

    private var heldFlags: CGEventFlags {
        heldKeys.reduce(into: CGEventFlags()) { flags, key in
            if let flag = InputEvents.flag(for: key) { flags.insert(flag) }
        }
    }

    private func post(_ events: [CGEvent]) -> PostedInput {
        let first = Instant.now
        events.forEach(sink)
        pointerEventsPosted += events.count(where: { EventEcho.counts($0.type) })
        return PostedInput(first: first, last: .now)
    }
}

/// Counts FlyHigh's own button and wheel events as the window server passes them on to apps.
///
/// A click is routed by where the pointer is when the window server gets to it, a few
/// milliseconds after it was posted: put the pointer back at once and the click is lost
/// (measured on macOS 27.2: back within 3 ms lost every click, after 8 ms none). Seeing the
/// event here is the sign that it has been routed.
final class EventEcho: @unchecked Sendable {
    // @unchecked: `tap` is written in `init` and read in the callback and `deinit` only.
    private let seen = Mutex(0)
    private let thread = RunLoopThread(name: "in.turtlebyte.flyhigh.hands.echo")
    private var tap: CFMachPort?

    static func counts(_ type: CGEventType) -> Bool {
        switch type {
        case .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp,
             .scrollWheel: true
        default: false
        }
    }

    /// `nil` when the process may not watch events.
    init?() {
        let types: [CGEventType] = [
            .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp, .scrollWheel,
        ]
        let mask = types.reduce(CGEventMask(0)) { $0 | (1 << CGEventMask($1.rawValue)) }
        let callback: CGEventTapCallBack = { _, type, event, context in
            if let context {
                Unmanaged<EventEcho>.fromOpaque(context).takeUnretainedValue().received(type, event)
            }
            return Unmanaged.passUnretained(event)
        }
        guard let tap = CGEvent.tapCreate(
            tap: .cgAnnotatedSessionEventTap, place: .tailAppendEventTap, options: .listenOnly,
            eventsOfInterest: mask, callback: callback, userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            thread.stop()
            return nil
        }
        self.tap = tap
        thread.add(CFMachPortCreateRunLoopSource(nil, tap, 0))
    }

    deinit {
        if let tap {
            nonisolated(unsafe) let port = tap
            thread.sync {
                CGEvent.tapEnable(tap: port, enable: false)
                CFMachPortInvalidate(port)
            }
        }
        thread.stop()
    }

    /// How many of FlyHigh's button and wheel events have been passed on so far.
    var count: Int { seen.withLock { $0 } }

    private func received(_ type: CGEventType, _ event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
        } else if event.getIntegerValueField(.eventSourceUserData) == flyHighEventTag {
            seen.withLock { $0 += 1 }
        }
    }
}

enum InputEvents {
    static func move(
        to point: CGPoint, dragging: MouseButton? = nil, flags: CGEventFlags = [], source: CGEventSource?
    ) throws(HandsError) -> [CGEvent] {
        let type: CGEventType = switch dragging {
        case nil: .mouseMoved
        case .left: .leftMouseDragged
        case .right: .rightMouseDragged
        case .middle: .otherMouseDragged
        }
        return [try mouse(type, at: point, button: dragging ?? .left, clickState: 0, flags: flags, source: source)]
    }

    /// A down and an up per click; the click state counts up, as it does for a real double click.
    static func click(
        at point: CGPoint, button: MouseButton, count: Int = 1, flags: CGEventFlags = [], source: CGEventSource?
    ) throws(HandsError) -> [CGEvent] {
        let (down, up) = types(for: button)
        var events: [CGEvent] = []
        for state in 1...max(count, 1) {
            events.append(try mouse(down, at: point, button: button, clickState: state, flags: flags, source: source))
            events.append(try mouse(up, at: point, button: button, clickState: state, flags: flags, source: source))
        }
        return events
    }

    /// A key-down and key-up per character. With a layout, each is the key the user would
    /// press; without one, or for a character the layout lacks, the event carries the character
    /// itself.
    static func typing(_ text: String, layout: KeyboardLayout?, source: CGEventSource?) throws(HandsError) -> [CGEvent] {
        var events: [CGEvent] = []
        events.reserveCapacity(text.count * 2)
        for character in text {
            let character: Character = character == "\r\n" ? "\n" : character
            if let stroke = layout?.stroke(for: character) {
                var flags = CGEventFlags()
                if stroke.shift { flags.insert(.maskShift) }
                if stroke.option { flags.insert(.maskAlternate) }
                events.append(try key(stroke.keyCode, down: true, flags: flags, source: source))
                events.append(try key(stroke.keyCode, down: false, flags: flags, source: source))
            } else {
                let units = Array(character.utf16)
                for keyDown in [true, false] {
                    let event = try key(0, down: keyDown, flags: [], source: source)
                    event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                    events.append(event)
                }
            }
        }
        return events
    }

    static func chord(
        modifierStrokes: [KeyStroke], modifiers: [Key], key main: KeyStroke?, held: CGEventFlags = [],
        source: CGEventSource?
    ) throws(HandsError) -> [CGEvent] {
        var events: [CGEvent] = []
        var flags = held
        for (modifier, stroke) in zip(modifiers, modifierStrokes) {
            if let flag = flag(for: modifier) { flags.insert(flag) }
            events.append(try key(stroke.keyCode, down: true, flags: flags, source: source))
        }
        if let main {
            var keyFlags = flags
            if main.shift { keyFlags.insert(.maskShift) }
            if main.option { keyFlags.insert(.maskAlternate) }
            events.append(try key(main.keyCode, down: true, flags: keyFlags, source: source))
            events.append(try key(main.keyCode, down: false, flags: keyFlags, source: source))
        }
        for (modifier, stroke) in zip(modifiers, modifierStrokes).reversed() {
            if let flag = flag(for: modifier), !held.contains(flag) { flags.remove(flag) }
            events.append(try key(stroke.keyCode, down: false, flags: flags, source: source))
        }
        return events
    }

    static func key(_ code: UInt16, down: Bool, flags: CGEventFlags, source: CGEventSource?) throws(HandsError) -> CGEvent {
        guard let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else {
            throw .eventCreationFailed
        }
        var flags = flags
        // A real keyboard marks these keys so; some apps tell an arrow from a letter by it.
        if functionKeyCodes.contains(Int(code)) { flags.insert(.maskSecondaryFn) }
        if arrowKeyCodes.contains(Int(code)) { flags.insert(.maskNumericPad) }
        event.flags = flags
        event.setIntegerValueField(.eventSourceUserData, value: flyHighEventTag)
        return event
    }

    /// In points. Core Graphics counts a wheel up as positive; the grammar counts down.
    static func scroll(down: Int, right: Int, flags: CGEventFlags = [], source: CGEventSource?) throws(HandsError) -> CGEvent {
        guard let event = CGEvent(
            scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2,
            wheel1: Int32(clamping: -down), wheel2: Int32(clamping: -right), wheel3: 0
        ) else { throw .eventCreationFailed }
        event.flags = flags
        event.setIntegerValueField(.eventSourceUserData, value: flyHighEventTag)
        return event
    }

    static func mouse(
        _ type: CGEventType, at point: CGPoint, button: MouseButton, clickState: Int, flags: CGEventFlags,
        source: CGEventSource?
    ) throws(HandsError) -> CGEvent {
        let cgButton: CGMouseButton = switch button {
        case .left: .left
        case .right: .right
        case .middle: .center
        }
        guard let event = CGEvent(
            mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: cgButton
        ) else { throw .eventCreationFailed }
        if clickState > 0 { event.setIntegerValueField(.mouseEventClickState, value: Int64(clickState)) }
        event.flags = flags
        event.setIntegerValueField(.eventSourceUserData, value: flyHighEventTag)
        return event
    }

    static func types(for button: MouseButton) -> (down: CGEventType, up: CGEventType) {
        switch button {
        case .left: (.leftMouseDown, .leftMouseUp)
        case .right: (.rightMouseDown, .rightMouseUp)
        case .middle: (.otherMouseDown, .otherMouseUp)
        }
    }

    static func flag(for key: Key) -> CGEventFlags? {
        switch key {
        case .command, .rightCommand: .maskCommand
        case .shift, .rightShift: .maskShift
        case .option, .rightOption: .maskAlternate
        case .control, .rightControl: .maskControl
        default: nil
        }
    }

    private static let arrowKeyCodes: Set<Int> = [kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow]
    private static let functionKeyCodes: Set<Int> = arrowKeyCodes.union([
        kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12,
        kVK_Home, kVK_End, kVK_PageUp, kVK_PageDown, kVK_ForwardDelete,
    ])
}
