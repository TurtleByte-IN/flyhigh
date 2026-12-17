import ApplicationServices
import Clocks

/// Walks one app's accessibility tree and lists its actionable elements.
///
/// The walk is bounded three ways, so no app can make it long: it stops at the first call the
/// app does not answer within the messaging timeout, it leaves out what lies outside its
/// window or scroll area, and it has a ceiling on elements visited and on time.
struct AXWalker {
    struct Limits {
        var visited = 4000
        var elements = 800
        var depth = 60
        var milliseconds = 400.0
    }

    struct Result {
        var elements: [ScannedElement<AXElement>] = []
        /// The walk stopped early: the app did not answer, or a limit was reached.
        var isPartial = false
        var unresponsive = false
        var visited = 0
    }

    var limits = Limits()
    /// The identifier of the app's list of pages (`PartLayout.navigatorIdentifier`), for an app
    /// whose parts are told apart. An element in that list opens the part its identifier names.
    var navigatorIdentifier: String?

    private var result = Result()
    private var started = Instant.now
    private var focused: AXElement?
    private var insideNavigator = false

    /// The read made for every element: one message to the app.
    private static let attributes = [
        kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute,
        kAXEnabledAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXPlaceholderValueAttribute,
        kAXIdentifierAttribute,
    ]

    /// `openMenus` are the menus the app reported open, outermost first.
    mutating func walk(application: AXElement, openMenus: [AXElement]) -> Result {
        result = Result()
        started = .now
        insideNavigator = false

        let (values, error) = application.values([
            kAXFocusedUIElementAttribute, kAXFocusedWindowAttribute, kAXWindowsAttribute, kAXMenuBarAttribute,
        ])
        if error.isUnresponsive {
            result.unresponsive = true
            result.isPartial = true
            return result
        }
        focused = AXElement.element(values[0])
        let focusedWindow = AXElement.element(values[1])
        let windows = AXElement.elements(values[2]) ?? []
        let menuBar = AXElement.element(values[3])

        for menu in openMenus {
            visit(menu, layer: .menu, depth: 0, clip: nil, nameSink: nil)
        }
        // The menu bar before the windows: it is small, and a window that hits a limit must
        // not cost the menus.
        for item in menuBar?.elements(kAXChildrenAttribute) ?? [] {
            visit(item, layer: .menuBar, depth: 1, clip: nil, nameSink: nil)
        }
        if let focusedWindow {
            visit(focusedWindow, layer: .focusedWindow, depth: 0, clip: nil, nameSink: nil)
        }
        for window in windows where window != focusedWindow {
            visit(window, layer: .otherWindow, depth: 0, clip: nil, nameSink: nil)
        }
        AppParts.spreadToRows(&result.elements)
        return result
    }

    /// The app did not answer a call within the messaging timeout.
    struct NoAnswer: Error {}

    /// Reads one element again, for an update that needs no walk. `nil` when it is gone or is
    /// not something the map lists. An app that does not answer says nothing about the
    /// element, so that is thrown and not taken for gone.
    static func read(
        _ element: AXElement, layer: MapLayer, focused: AXElement?
    ) throws(NoAnswer) -> ScannedElement<AXElement>? {
        let (values, error) = element.values(attributes)
        if error.isUnresponsive { throw NoAnswer() }
        guard error == .success, let role = values[0] as? String,
              let word = roleWord(role: role, subrole: values[1] as? String),
              let position = AXElement.point(values[5]), let size = AXElement.size(values[6])
        else { return nil }
        var name = (values[2] as? String).nonEmpty ?? (values[3] as? String).nonEmpty
            ?? (values[7] as? String).nonEmpty ?? windowButtonName(values[1] as? String) ?? ""
        if name.isEmpty { name = firstText(in: element, depth: 0) ?? "" }
        return ScannedElement(
            key: element, role: word, name: name, frame: CGRect(origin: position, size: size),
            isSecure: values[1] as? String == kAXSecureTextFieldSubrole,
            isDisabled: values[4] as? Bool == false, isFocused: element == focused, layer: layer
        )
    }

    // MARK: - The walk

    private var stopped: Bool {
        result.unresponsive || result.isPartial
    }

    private mutating func visit(_ element: AXElement, layer: MapLayer, depth: Int, clip: CGRect?, nameSink: Int?) {
        guard !stopped else { return }
        guard result.visited < limits.visited, result.elements.count < limits.elements, depth <= limits.depth,
              Instant.now.milliseconds(since: started) < limits.milliseconds else {
            result.isPartial = true
            return
        }
        result.visited += 1

        let (values, error) = element.values(Self.attributes)
        if error.isUnresponsive {
            result.unresponsive = true
            result.isPartial = true
            return
        }
        guard error == .success, let role = values[0] as? String else { return }
        let subrole = values[1] as? String
        if Self.skippedRoles.contains(role) { return }

        var frame: CGRect?
        if let position = AXElement.point(values[5]), let size = AXElement.size(values[6]) {
            frame = CGRect(origin: position, size: size)
        }
        // Outside the window or the scroll area it sits in: not on screen, and neither is
        // anything inside it.
        if let frame, let clip, frame.width > 0, frame.height > 0, !frame.intersects(clip) { return }

        var layer = layer
        if role == kAXSheetRole || subrole == kAXDialogSubrole || subrole == kAXSystemDialogSubrole,
           layer == .focusedWindow {
            layer = .dialog
        }

        let ownName = (values[2] as? String).nonEmpty ?? (values[3] as? String).nonEmpty
        let identifier = (values[8] as? String).nonEmpty
        var sink = nameSink
        var included = false
        if let word = Self.roleWord(role: role, subrole: subrole), let frame, frame.width >= 1, frame.height >= 1 {
            let visible = clip.map { frame.intersection($0) } ?? frame
            let name = ownName ?? (values[7] as? String).nonEmpty ?? Self.windowButtonName(subrole) ?? ""
            result.elements.append(ScannedElement(
                key: element, role: word, name: name, frame: visible,
                isSecure: subrole == kAXSecureTextFieldSubrole, isDisabled: values[4] as? Bool == false,
                isFocused: element == focused, layer: layer, opensPart: insideNavigator ? identifier : nil
            ))
            included = true
            sink = name.isEmpty ? result.elements.count - 1 : nil
        } else if let sink, result.elements[sink].name.isEmpty {
            // A nameless button, row or link takes the first text or picture name found inside it.
            if let ownName {
                result.elements[sink].name = ownName
            } else if role == kAXStaticTextRole, let text = element.string(kAXValueAttribute).nonEmpty {
                result.elements[sink].name = String(text.prefix(MapSnapshot.longestName + 1))
            }
        }

        // A named control needs nothing from inside it. A menu's items are listed when the menu
        // is open, and it is then a root of its own.
        if role == kAXMenuItemRole || role == kAXMenuBarItemRole || Self.leafRoles.contains(role) { return }
        if included, role != kAXRowRole, sink == nil { return }

        var childClip = clip
        if let frame, frame.width > 0, frame.height > 0, Self.clippingRoles.contains(role) {
            childClip = clip.map { $0.intersection(frame) } ?? frame
        }
        let children: [AXElement]?
        switch role {
        case kAXTableRole, kAXOutlineRole:
            children = element.elements(kAXVisibleRowsAttribute) ?? element.elements(kAXChildrenAttribute)
        case kAXListRole:
            children = element.elements(kAXVisibleChildrenAttribute) ?? element.elements(kAXChildrenAttribute)
        default:
            children = element.elements(kAXChildrenAttribute)
        }
        guard let children else { return }

        let isNavigator = navigatorIdentifier != nil && identifier == navigatorIdentifier
        if isNavigator { insideNavigator = true }
        // Sheets and dialogs first: they are what the user must deal with.
        let sheets = role == kAXWindowRole ? children.filter { $0.string(kAXRoleAttribute) == kAXSheetRole } : []
        for sheet in sheets {
            visit(sheet, layer: .dialog, depth: depth + 1, clip: childClip, nameSink: nil)
        }
        for child in children where !sheets.contains(child) {
            visit(child, layer: layer, depth: depth + 1, clip: childClip, nameSink: sink)
        }
        if isNavigator { insideNavigator = false }
    }

    private static func firstText(in element: AXElement, depth: Int) -> String? {
        guard depth < 3 else { return nil }
        for child in (element.elements(kAXChildrenAttribute) ?? []).prefix(6) {
            if let text = child.string(kAXValueAttribute).nonEmpty ?? child.string(kAXTitleAttribute).nonEmpty
                ?? child.string(kAXDescriptionAttribute).nonEmpty {
                return String(text.prefix(MapSnapshot.longestName + 1))
            }
            if let deeper = firstText(in: child, depth: depth + 1) { return deeper }
        }
        return nil
    }

    // MARK: - Roles

    /// The word the map gives a role, or `nil` for a role the map does not list.
    static func roleWord(role: String, subrole: String?) -> String? {
        switch role {
        case kAXButtonRole: "button"
        case kAXTextFieldRole: "field"
        case kAXTextAreaRole: "textarea"
        case kAXCheckBoxRole: subrole == kAXSwitchSubrole ? "switch" : "checkbox"
        case kAXRadioButtonRole: subrole == "AXTabButton" ? "tab" : "radio"
        case kAXPopUpButtonRole: "popup"
        case kAXMenuButtonRole: "menubutton"
        case kAXMenuItemRole: "menuitem"
        case kAXMenuBarItemRole: "menu"
        case "AXLink": "link"
        case kAXSliderRole: "slider"
        case kAXComboBoxRole: "combobox"
        case kAXDisclosureTriangleRole: "disclosure"
        case kAXIncrementorRole: "stepper"
        case kAXColorWellRole: "colorwell"
        case kAXRowRole: "row"
        default: nil
        }
    }

    private static func windowButtonName(_ subrole: String?) -> String? {
        switch subrole {
        case kAXCloseButtonSubrole: "close window"
        case kAXMinimizeButtonSubrole: "minimize window"
        case kAXZoomButtonSubrole, kAXFullScreenButtonSubrole: "zoom window"
        default: nil
        }
    }

    /// Roles with nothing actionable inside.
    private static let leafRoles: Set<String> = [
        kAXTextFieldRole, kAXTextAreaRole, kAXStaticTextRole, kAXImageRole, kAXPopUpButtonRole,
        kAXMenuButtonRole, kAXSliderRole, kAXIncrementorRole, kAXColorWellRole, kAXComboBoxRole,
        kAXValueIndicatorRole, kAXProgressIndicatorRole, kAXBusyIndicatorRole, kAXRulerRole,
    ]

    private static let skippedRoles: Set<String> = [kAXScrollBarRole, kAXGrowAreaRole, kAXSplitterRole, kAXMenuBarRole]

    /// Roles whose frame hides what lies outside it.
    private static let clippingRoles: Set<String> = [
        kAXWindowRole, kAXSheetRole, kAXScrollAreaRole, kAXTableRole, kAXOutlineRole, kAXListRole, kAXMenuRole,
    ]
}

extension Optional where Wrapped == String {
    /// `nil` for an empty string too.
    var nonEmpty: String? {
        guard let self, !self.isEmpty else { return nil }
        return self
    }
}
