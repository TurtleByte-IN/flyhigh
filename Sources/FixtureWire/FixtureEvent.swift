import Clocks
import CoreGraphics

/// What the fixture app tells the bench, one JSON object per line on its standard output.
/// Rectangles are in global display coordinates: origin at the top left of the main display.
public enum FixtureEvent: Sendable, Equatable, Codable {
    /// The window is on screen. Sent once.
    case ready(field: CGRect, button: CGRect, label: CGRect)
    /// The fixture's window started taking the keyboard (`true`), or stopped (`false`).
    case active(Bool, at: Instant)
    /// The text field took keyboard focus.
    case focus(at: Instant)
    /// The text field's content changed to `value`.
    case text(value: String, at: Instant)
    /// The button was pressed while the field held `value`.
    case button(value: String, at: Instant)
}
