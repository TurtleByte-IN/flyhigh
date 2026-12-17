import Clocks
import CoreGraphics

/// What the fixture app tells the bench, one JSON object per line on its standard output.
/// Rectangles are in global display coordinates: origin at the top left of the main display.
public enum FixtureEvent: Sendable, Equatable, Codable {
    /// The window server has put the window on screen: a click posted now reaches it. Sent once.
    case ready(field: CGRect, button: CGRect, label: CGRect)
    /// The fixture's window started taking the keyboard (`true`), or stopped (`false`).
    case active(Bool, at: Instant)
    /// The text field took keyboard focus.
    case focus(at: Instant)
    /// The text field's content changed to `value`.
    case text(value: String, at: Instant)
    /// The button was pressed while the field held `value`.
    case button(value: String, at: Instant)
    /// A raw input event reached the fixture's window. `kind` is `keyDown`, `flagsChanged`,
    /// `leftMouseDown`, `leftMouseUp`, `leftMouseDragged`, `rightMouseDown`, `otherMouseDown`
    /// or `scrollWheel`. `detail` is the chord for a key (`cmd+a`, `shift+left`), the held
    /// modifiers for `flagsChanged`, the click count for a button, and `dy,dx` for the wheel.
    case input(kind: String, detail: String, at: Instant)
}
