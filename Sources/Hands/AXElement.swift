import ApplicationServices

/// An accessibility element of another app. Two values are equal when they name the same
/// element, whichever call returned them: Apple documents `AXUIElementRef` as comparable with
/// `CFEqual` (AXUIElement.h, "AXUIElementRef").
struct AXElement: Hashable, @unchecked Sendable {
    // @unchecked: an AXUIElementRef is an immutable token for an element in another process;
    // every call on it is a message to that process.
    let raw: AXUIElement

    init(_ raw: AXUIElement) {
        self.raw = raw
    }

    static func application(_ pid: pid_t) -> AXElement {
        AXElement(AXUIElementCreateApplication(pid))
    }

    static let systemWide = AXElement(AXUIElementCreateSystemWide())

    /// How long any accessibility call of this process waits for the other app. Apple: "Pass
    /// the system-wide accessibility object … to set the timeout globally for this process"
    /// (AXUIElement.h, `AXUIElementSetMessagingTimeout`). Left alone, a call to a stopped app
    /// came back after 1.5 seconds (measured on macOS 27.2).
    static func setMessagingTimeout(seconds: Float) {
        AXUIElementSetMessagingTimeout(systemWide.raw, seconds)
    }

    static func == (lhs: AXElement, rhs: AXElement) -> Bool {
        CFEqual(lhs.raw, rhs.raw)
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(CFHash(raw))
    }

    var processIdentifier: pid_t? {
        var pid: pid_t = 0
        return AXUIElementGetPid(raw, &pid) == .success ? pid : nil
    }

    /// One attribute. The error tells a missing attribute from an app that did not answer.
    func value(_ attribute: String) -> (value: CFTypeRef?, error: AXError) {
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(raw, attribute as CFString, &value)
        return (error == .success ? value : nil, error)
    }

    /// Several attributes in one message to the app. A slot is `nil` where the element has no
    /// such attribute.
    func values(_ attributes: [String]) -> (values: [CFTypeRef?], error: AXError) {
        var result: CFArray?
        let error = AXUIElementCopyMultipleAttributeValues(
            raw, attributes as CFArray, AXCopyMultipleAttributeOptions(rawValue: 0), &result
        )
        guard error == .success, let array = result as? [CFTypeRef], array.count == attributes.count else {
            return (Array(repeating: nil, count: attributes.count), error == .success ? .failure : error)
        }
        return (array.map { Self.isError($0) ? nil : $0 }, .success)
    }

    func string(_ attribute: String) -> String? {
        value(attribute).value as? String
    }

    func element(_ attribute: String) -> AXElement? {
        Self.element(value(attribute).value)
    }

    func elements(_ attribute: String) -> [AXElement]? {
        Self.elements(value(attribute).value)
    }

    func set(_ attribute: String, to value: CFTypeRef) -> AXError {
        AXUIElementSetAttributeValue(raw, attribute as CFString, value)
    }

    func isSettable(_ attribute: String) -> Bool {
        var settable: DarwinBoolean = false
        return AXUIElementIsAttributeSettable(raw, attribute as CFString, &settable) == .success && settable.boolValue
    }

    func perform(_ action: String) -> AXError {
        AXUIElementPerformAction(raw, action as CFString)
    }

    func actions() -> [String] {
        var names: CFArray?
        guard AXUIElementCopyActionNames(raw, &names) == .success else { return [] }
        return names as? [String] ?? []
    }

    /// The topmost element at a screen point, in any app.
    static func atScreenPoint(_ point: CGPoint) -> AXElement? {
        var found: AXUIElement?
        guard AXUIElementCopyElementAtPosition(systemWide.raw, Float(point.x), Float(point.y), &found) == .success
        else { return nil }
        return found.map(AXElement.init)
    }

    // MARK: - Decoding

    static func element(_ value: CFTypeRef?) -> AXElement? {
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return AXElement(value as! AXUIElement)
    }

    static func elements(_ value: CFTypeRef?) -> [AXElement]? {
        (value as? [AXUIElement])?.map(AXElement.init)
    }

    static func point(_ value: CFTypeRef?) -> CGPoint? {
        guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        return AXValueGetValue(value as! AXValue, .cgPoint, &point) ? point : nil
    }

    static func size(_ value: CFTypeRef?) -> CGSize? {
        guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var size = CGSize.zero
        return AXValueGetValue(value as! AXValue, .cgSize, &size) ? size : nil
    }

    private static func isError(_ value: CFTypeRef) -> Bool {
        CFGetTypeID(value) == AXValueGetTypeID() && AXValueGetType(value as! AXValue) == .axError
    }
}

extension AXError {
    /// The app did not answer in time, or cannot be reached.
    var isUnresponsive: Bool { self == .cannotComplete }
}
