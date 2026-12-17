import ApplicationServices
import Clocks

public enum HandsError: Error, Equatable {
    /// The process lacks the Accessibility permission, so posted events would be dropped.
    case postingNotPermitted
    case eventCreationFailed
}

public enum PointerButton: Sendable {
    case left
    case right
}

/// When an input's events were handed to the system.
public struct PostedInput: Sendable, Equatable {
    /// Just before the first event was posted.
    public let first: Instant
    /// Just after the last event was posted.
    public let last: Instant
}

/// Posts pointer and keyboard input as Core Graphics events at the HID level, where they are
/// indistinguishable to apps from the user's own. Points are in global display coordinates:
/// origin at the top left of the main display, in points.
public final class InputPoster {
    private let source: CGEventSource

    public init() throws(HandsError) {
        guard AccessibilityPermission.canPostEvents else { throw .postingNotPermitted }
        guard let source = CGEventSource(stateID: .hidSystemState) else { throw .eventCreationFailed }
        self.source = source
    }

    @discardableResult
    public func move(to point: CGPoint) throws(HandsError) -> PostedInput {
        post(try InputEvents.move(to: point, source: source))
    }

    @discardableResult
    public func click(at point: CGPoint, button: PointerButton = .left) throws(HandsError) -> PostedInput {
        post(try InputEvents.click(at: point, button: button, source: source))
    }

    /// Types `text` as the characters themselves, whatever the keyboard layout.
    @discardableResult
    public func type(_ text: String) throws(HandsError) -> PostedInput {
        post(try InputEvents.typing(text, source: source))
    }

    private func post(_ events: [CGEvent]) -> PostedInput {
        let first = Instant.now
        for event in events {
            event.post(tap: .cghidEventTap)
        }
        return PostedInput(first: first, last: .now)
    }
}

enum InputEvents {
    static func move(to point: CGPoint, source: CGEventSource?) throws(HandsError) -> [CGEvent] {
        [try mouse(.mouseMoved, at: point, button: .left, source: source)]
    }

    static func click(at point: CGPoint, button: PointerButton, source: CGEventSource?) throws(HandsError) -> [CGEvent] {
        let (down, up, cgButton): (CGEventType, CGEventType, CGMouseButton) = switch button {
        case .left: (.leftMouseDown, .leftMouseUp, .left)
        case .right: (.rightMouseDown, .rightMouseUp, .right)
        }
        let events = [
            try mouse(down, at: point, button: cgButton, source: source),
            try mouse(up, at: point, button: cgButton, source: source),
        ]
        for event in events {
            event.setIntegerValueField(.mouseEventClickState, value: 1)
        }
        return events
    }

    /// A key-down and key-up per character, each carrying the character itself.
    static func typing(_ text: String, source: CGEventSource?) throws(HandsError) -> [CGEvent] {
        var events: [CGEvent] = []
        events.reserveCapacity(text.count * 2)
        for character in text {
            let units = Array(character.utf16)
            for keyDown in [true, false] {
                guard let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: keyDown) else {
                    throw .eventCreationFailed
                }
                event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                events.append(event)
            }
        }
        return events
    }

    private static func mouse(
        _ type: CGEventType, at point: CGPoint, button: CGMouseButton, source: CGEventSource?
    ) throws(HandsError) -> CGEvent {
        guard let event = CGEvent(
            mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: button
        ) else { throw .eventCreationFailed }
        return event
    }
}
