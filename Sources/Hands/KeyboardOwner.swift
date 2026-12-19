import AppKit
import ApplicationServices

/// Which app has the keyboard, read from the system, and how an app is brought forward.
///
/// Posted keys go to whichever app has the keyboard when the window server gets to them. So
/// before FlyHigh posts a key it asks, through this, whether that app is the one the keys are
/// for. The calls are closures so that a test can answer for the system.
struct KeyboardOwner: Sendable {
    enum Answer: Sendable, Equatable {
        /// The app is in front, and the element asked about, if any, has the keyboard in it.
        case has
        /// The app is in front, but another element of it has the keyboard.
        case focusElsewhere
        case notInFront
        /// The app did not answer within the messaging timeout: it is busy, or only just
        /// started. Whether it is in front is not known.
        case noAnswer
    }

    /// Whether the app has the keyboard now, read from the app itself in one message. With an
    /// element, also whether that element has the keyboard inside the app.
    var holds: @Sendable (_ app: pid_t, _ element: AXElement?) -> Answer
    /// Asks an app to come forward. It is in front only once `holds` says so.
    var bringForward: @Sendable (pid_t) -> Void
    /// The ordinary app whose window is on top at a screen point: the app a click there brings
    /// forward. `nil` where that is not known.
    var appWithWindow: @Sendable (_ at: CGPoint) -> pid_t?

    static let system = KeyboardOwner(
        holds: { pid, element in
            let app = AXElement.application(pid)
            var attributes = [kAXFrontmostAttribute]
            if element != nil { attributes.append(kAXFocusedUIElementAttribute) }
            let (values, error) = app.values(attributes)
            let inFront: Bool
            if error == .success, let answered = values[0] as? Bool {
                inFront = answered
            } else if error.isUnresponsive {
                return .noAnswer
            } else {
                // An app that cannot say: the workspace's word, which lags where no run loop runs.
                inFront = NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
            }
            guard inFront else { return .notInFront }
            guard let element else { return .has }
            return AXElement.element(values[1]) == element ? .has : .focusElsewhere
        },
        bringForward: { pid in
            // "AXFrontmost" set to true brings an app forward without a click (AGENTS.md,
            // "What we learnt").
            _ = AXElement.application(pid).set(kAXFrontmostAttribute, to: kCFBooleanTrue)
        },
        appWithWindow: { point in
            // The window server's list, front to back; it needs no permission for the owner
            // and the frame, and one read took a third of a millisecond (AGENTS.md, "Hands").
            let own = ProcessInfo.processInfo.processIdentifier
            let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
            guard let windows = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
                return nil
            }
            for window in windows {
                // FlyHigh's own windows over the screen take no clicks; a window nobody can
                // see takes none either.
                guard let pid = window[kCGWindowOwnerPID as String] as? pid_t, pid != own,
                      (window[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                      let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                      let frame = CGRect(dictionaryRepresentation: bounds), frame.contains(point)
                else { continue }
                // The Dock, the menu bar's extras and the like: a click there can hand the
                // keyboard to anyone.
                return NSRunningApplication(processIdentifier: pid)?.activationPolicy == .regular ? pid : nil
            }
            return nil
        }
    )

    /// Knows no app and brings none forward: every key goes out as it is posted.
    static let none = KeyboardOwner(holds: { _, _ in .has }, bringForward: { _ in }, appWithWindow: { _ in nil })
}
