/// The moments FlyHigh notes while its command bar opens, when asked to (`flyhigh.app.barTimingLog`).
/// Each is an instant on the uptime clock; the bar bench subtracts the shortcut press from it.
public enum BarMark: String, Sendable, CaseIterable, Codable {
    /// The app's shortcut handler was called.
    case hotKey
    /// The bar's window is key and in front, still transparent and before its view is built.
    case windowKey
    /// The bar's view is built and laid out.
    case viewBuilt
    /// `show` returned: the window is key and in front, its view built, the motion started.
    case shown
    /// The field has the keyboard and the main thread is free to hand it keys.
    case takesKeys
    /// The first frame of the opening motion is on the display.
    case firstFrame
    /// The last frame of the opening motion is on the display: the bar is fully drawn.
    case drawn
}

/// The stretches of one opening of the command bar, as the bar bench prints them
/// (`flyhigh-bench bar`). Each starts when the bench posted the shortcut's first key.
public enum BarSpan: String, Sendable, CaseIterable, Codable {
    /// → FlyHigh's shortcut handler ran: the window server and Carbon delivering the press.
    case hotKey = "press_to_hot_key_ms"
    /// → the bar's window was key and in front, still transparent.
    case windowKey = "press_to_window_key_ms"
    /// → the bar's view was built and laid out.
    case viewBuilt = "press_to_view_built_ms"
    /// → `show` returned (`BarMark.shown`).
    case shown = "press_to_shown_ms"
    /// → the field had the keyboard, and keys typed went straight into it.
    case takesKeys = "press_to_takes_keys_ms"
    /// → the first frame of the opening motion was on the display.
    case firstFrame = "press_to_first_frame_ms"
    /// → the last frame of the opening motion was on the display: the bar fully drawn.
    case drawn = "press_to_drawn_ms"
    /// → the window server listed the bar, read from outside FlyHigh.
    case listed = "press_to_listed_ms"
    /// → the window server held the bar fully opaque, read from outside FlyHigh. With `listed`
    /// it times any build, also one that notes nothing, such as one from before the bench.
    case opaque = "press_to_opaque_ms"

    /// What FlyHigh notes for this stretch; `nil` for what the bench reads from outside.
    public var mark: BarMark? {
        switch self {
        case .hotKey: .hotKey
        case .windowKey: .windowKey
        case .viewBuilt: .viewBuilt
        case .shown: .shown
        case .takesKeys: .takesKeys
        case .firstFrame: .firstFrame
        case .drawn: .drawn
        case .listed, .opaque: nil
        }
    }
}
