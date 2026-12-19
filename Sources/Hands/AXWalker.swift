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
        /// Menus found open that the app had not reported (`findOpenMenus`), outermost first.
        var menusFoundOpen: [AXElement] = []
    }

    var limits = Limits()
    /// How the app's list of pages is found, for an app whose parts are told apart. An element
    /// in that list opens the part its identifier names; a row there opens the part named by the
    /// first identifier inside it, as the part reader reads a selected row.
    var partLayout: PartLayout?

    private var result = Result()
    private var started = Instant.now
    private var focused: AXElement?
    private var insideNavigator = false
    /// Inside what holds the list of pages, and whether its first list was met already.
    private var insideHolder = false
    private var holderListMet = false
    /// The row of the list of pages being walked, and its depth.
    private var navigatorRow: (index: Int, depth: Int)?

    /// The read made for every element: one message to the app.
    fileprivate static let attributes = [
        kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute,
        kAXEnabledAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXPlaceholderValueAttribute,
        kAXIdentifierAttribute,
    ]

    /// `openMenus` are the menus the app reported open, outermost first. `findOpenMenus` also
    /// looks for menus that opened before anyone listened for the app's word (FLY-36): the
    /// menu of the menu bar's selected item, and a menu shown for the focused element or for
    /// the app itself, as a context menu is. A few messages more; for the first walk of an app.
    mutating func walk(application: AXElement, openMenus: [AXElement], findOpenMenus: Bool = false) -> Result {
        result = Result()
        started = .now
        insideNavigator = false
        insideHolder = false
        holderListMet = false
        navigatorRow = nil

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

        var menus = openMenus
        if findOpenMenus {
            result.menusFoundOpen = Self.menusOpen(application: application, menuBar: menuBar, focused: focused)
                .filter { !openMenus.contains($0) }
            menus += result.menusFoundOpen
        }
        for menu in menus {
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
        // A menu bar holds the Apple menu at least, so an app with one that gave nothing at all
        // is still starting: it answered the first message and not the next, or listed items it
        // could not yet describe (Notes in the virtual Mac, FLY-78). Taken for an answer, the
        // empty map stood until the app happened to post a notification, after the task gave up.
        if menuBar != nil, result.elements.isEmpty, !stopped {
            result.unresponsive = true
            result.isPartial = true
        }
        AppParts.spreadToRows(&result.elements)
        return result
    }

    /// The app did not answer a call within the messaging timeout.
    struct NoAnswer: Error {}

    /// Menus open now, found without the app's word. A menu bar item's menu is its child
    /// whether open or not; the item is selected while it is open. A context menu is a child
    /// of what it was shown for: in TextEdit (macOS 26.6.2) of the text area, which had the
    /// keyboard. Not found: a context menu of an element without the keyboard, and the open
    /// submenu of an open menu; the app's word of them is still heard once the map listens.
    private static func menusOpen(application: AXElement, menuBar: AXElement?, focused: AXElement?) -> [AXElement] {
        var menus: [AXElement] = []
        for item in menuBar?.elements(kAXSelectedChildrenAttribute) ?? [] {
            menus += (item.elements(kAXChildrenAttribute) ?? []).filter { $0.string(kAXRoleAttribute) == kAXMenuRole }
        }
        // An element with many children is a list or a canvas, not what a menu was shown for;
        // asking each child its role would cost a message apiece.
        for holder in [focused, application].compactMap(\.self) {
            guard let children = holder.elements(kAXChildrenAttribute), children.count <= 8 else { continue }
            for child in children where child.string(kAXRoleAttribute) == kAXMenuRole && !menus.contains(child) {
                menus.append(child)
            }
        }
        return menus
    }

    /// Reads one element again, for an update that needs no walk. `nil` when it is gone or is
    /// not something the map lists. An app that does not answer says nothing about the
    /// element, so that is thrown and not taken for gone.
    ///
    /// The name is the one a walk would give: an element with no name of its own is named
    /// from inside by the walk's own rule (`nameInside`), and one the walk never looks into,
    /// a text area for one, stays nameless. `knownName` is the name the last walk gave, kept
    /// where the inside could not be read to its end.
    static func read(
        _ element: AXElement, layer: MapLayer, focused: AXElement?, knownName: String
    ) throws(NoAnswer) -> ScannedElement<AXElement>? {
        let (values, error) = element.values(attributes)
        if error.isUnresponsive { throw NoAnswer() }
        guard error == .success, let role = values[0] as? String,
              let word = roleWord(role: role, subrole: values[1] as? String),
              let position = AXElement.point(values[5]), let size = AXElement.size(values[6])
        else { return nil }
        var name = (values[2] as? String).nonEmpty ?? (values[3] as? String).nonEmpty
            ?? (values[7] as? String).nonEmpty ?? windowButtonName(values[1] as? String) ?? ""
        if name.isEmpty {
            switch nameInside(of: element, role: role) {
            case .found(let inside): name = inside
            case .nothing: break
            case .unsure: name = knownName
            }
        }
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
        if let row = navigatorRow, let identifier, depth - row.depth <= AppParts.rowDepth,
           result.elements[row.index].opensPart == nil {
            result.elements[row.index].opensPart = identifier
        }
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

        var isNavigator = false
        if let partLayout, AppParts.listRoles.contains(role) {
            isNavigator = !insideNavigator
                && partLayout.isNavigator(identifier: identifier, firstListInsideHolder: insideHolder && !holderListMet)
            if insideHolder { holderListMet = true }
        }
        let isHolder = partLayout?.isHolder(identifier) == true && !insideHolder
        if isNavigator { insideNavigator = true }
        if isHolder { insideHolder = true }
        let outerRow = navigatorRow
        if insideNavigator, included, role == kAXRowRole { navigatorRow = (result.elements.count - 1, depth) }
        defer {
            if isNavigator { insideNavigator = false }
            if isHolder { insideHolder = false }
            navigatorRow = outerRow
        }
        let children = element.walkedChildren(role: role)
        guard !children.isEmpty else { return }

        // Sheets and dialogs first: they are what the user must deal with.
        let sheets = role == kAXWindowRole ? children.filter { $0.string(kAXRoleAttribute) == kAXSheetRole } : []
        for sheet in sheets {
            visit(sheet, layer: .dialog, depth: depth + 1, clip: childClip, nameSink: nil)
        }
        for child in children where !sheets.contains(child) {
            visit(child, layer: layer, depth: depth + 1, clip: childClip, nameSink: sink)
        }
    }

    // MARK: - A name from inside

    enum InsideName: Equatable {
        case found(String)
        /// Nothing inside names the element.
        case nothing
        /// The inside could not be read to its end: the app did not answer, or a limit was hit.
        case unsure
    }

    /// How many elements one search for a name inside reads at most.
    static let insideNameLimit = 40

    /// The name the walk gives an element that has none of its own, read from the element
    /// alone. It follows `visit` step for step, because the two must agree: where they differed,
    /// a click by id failed as "changed" every time (FLY-35: a text area, which the walk never
    /// looks into, was named after the link inside it by the single read). The first text or
    /// name inside wins, in reading order; an element with a line of its own in the map names
    /// itself and not what holds it; nothing is looked for inside a menu item or a leaf role.
    /// What `visit` leaves out for lying outside its scroll area is not left out here.
    static func nameInside<Node: NameNode>(of node: Node, role: String, limit: Int = insideNameLimit) -> InsideName {
        guard descendsFrom(role) else { return .nothing }
        var budget = limit
        return nameInside(node.walkedChildren(role: role), depth: 1, budget: &budget)
    }

    private static func nameInside<Node: NameNode>(_ children: [Node], depth: Int, budget: inout Int) -> InsideName {
        for child in children {
            guard budget > 0, depth <= Limits().depth else { return .unsure }
            budget -= 1
            guard let facts = child.namingFacts else { return .unsure }
            guard let role = facts.role, !skippedRoles.contains(role), !facts.isListed else { continue }
            if let name = facts.ownName.nonEmpty { return .found(name) }
            if role == kAXStaticTextRole, let text = child.staticText.nonEmpty {
                return .found(String(text.prefix(MapSnapshot.longestName + 1)))
            }
            guard descendsFrom(role) else { continue }
            let deeper = nameInside(child.walkedChildren(role: role), depth: depth + 1, budget: &budget)
            if deeper != .nothing { return deeper }
        }
        return .nothing
    }

    /// Whether the walk looks inside an element of this role.
    private static func descendsFrom(_ role: String) -> Bool {
        role != kAXMenuItemRole && role != kAXMenuBarItemRole && !leafRoles.contains(role)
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

/// What an element says of itself for the naming of the element that holds it.
struct NamingFacts {
    /// `nil` for an element that is gone.
    var role: String?
    /// Its title, or else its description.
    var ownName: String?
    /// It has a line of its own in the map.
    var isListed = false
}

/// What naming an element from inside needs of an accessibility element, so the rule can be
/// tested against a tree that is not an app.
protocol NameNode {
    /// `nil` when the app did not answer.
    var namingFacts: NamingFacts? { get }
    /// The text of a static text element.
    var staticText: String? { get }
    /// The children a walk goes on to: of a table, an outline or a list, the visible ones.
    func walkedChildren(role: String) -> [Self]
}

extension AXElement: NameNode {
    var namingFacts: NamingFacts? {
        let (values, error) = values(AXWalker.attributes)
        if error.isUnresponsive { return nil }
        guard error == .success, let role = values[0] as? String else { return NamingFacts() }
        var isListed = false
        if AXWalker.roleWord(role: role, subrole: values[1] as? String) != nil, AXElement.point(values[5]) != nil,
           let size = AXElement.size(values[6]) {
            isListed = size.width >= 1 && size.height >= 1
        }
        return NamingFacts(
            role: role, ownName: (values[2] as? String).nonEmpty ?? (values[3] as? String).nonEmpty, isListed: isListed
        )
    }

    var staticText: String? { string(kAXValueAttribute) }

    func walkedChildren(role: String) -> [AXElement] {
        switch role {
        case kAXTableRole, kAXOutlineRole:
            elements(kAXVisibleRowsAttribute) ?? elements(kAXChildrenAttribute) ?? []
        case kAXListRole:
            elements(kAXVisibleChildrenAttribute) ?? elements(kAXChildrenAttribute) ?? []
        default:
            elements(kAXChildrenAttribute) ?? []
        }
    }
}

extension Optional where Wrapped == String {
    /// `nil` for an empty string too.
    var nonEmpty: String? {
        guard let self, !self.isEmpty else { return nil }
        return self
    }
}
