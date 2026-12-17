import ApplicationServices

/// Which part of an app is showing, for an app whose parts FlyHigh tells apart: in System
/// Settings, the page. Safety judges some parts differently from the rest of their app.
public enum ShowingPart: Sendable, Equatable {
    /// The app is not one whose parts are told apart.
    case wholeApp
    /// The app is one, and the part could not be told: the app did not answer, its layout is
    /// not the known one, or nothing is selected.
    case unknown
    /// The part's identifier, as the app itself names it. Not translated.
    case known(String)

    /// What `Safety.ProposedAction.targetPart` and `frontPart` take: `nil` unless known.
    public var identifier: String? {
        if case .known(let identifier) = self { return identifier }
        return nil
    }
}

/// How one app's parts are told apart: by the selected row of a list of its pages.
///
/// An app whose sensitive part must be told later gets an entry in `all`. One that shows its
/// parts another way (tabs, separate windows) gets another kind of entry and a reader beside
/// `AppParts.showing(in:layout:)`; nothing that reads a `ShowingPart` changes.
struct PartLayout: Sendable, Equatable {
    let bundleIdentifier: String
    /// The accessibility identifier of the outline, table or list of pages. The identifier
    /// found in its selected row names the part showing, and an element in it with an
    /// identifier opens the part of that name.
    let navigatorIdentifier: String

    /// System Settings, read on macOS 27.2.1 on 17 December 2026: the sidebar is an `AXOutline`
    /// with this identifier, five levels below the window, and each row holds a button whose
    /// identifier names its page (`com.apple.settings.appearance`). A sub-page leaves its
    /// page's row selected. Identifiers are the developer's, not translated
    /// (`kAXIdentifierAttribute`, AXAttributeConstants.h;
    /// https://developer.apple.com/documentation/appkit/nsaccessibilityprotocol/accessibilityidentifier()).
    static let systemSettings = PartLayout(
        bundleIdentifier: "com.apple.systempreferences",
        navigatorIdentifier: "com.apple.settings.sidebar.collectionView"
    )

    static let all = [systemSettings]

    static func layout(for bundleIdentifier: String?) -> PartLayout? {
        guard let bundleIdentifier = bundleIdentifier?.lowercased() else { return nil }
        return all.first { $0.bundleIdentifier == bundleIdentifier }
    }
}

/// What the part reader needs of an accessibility element, so the reading can be tested
/// against a tree that is not an app.
protocol PartNode {
    /// `nil` when the app did not answer.
    var roleAndIdentifier: (role: String?, identifier: String?)? { get }
    var children: [Self] { get }
    var selectedRows: [Self]? { get }
}

extension AXElement: PartNode {
    var roleAndIdentifier: (role: String?, identifier: String?)? {
        let (values, error) = values([kAXRoleAttribute, kAXIdentifierAttribute])
        guard error == .success else { return nil }
        return (values[0] as? String, values[1] as? String)
    }

    var children: [AXElement] { elements(kAXChildrenAttribute) ?? [] }
    var selectedRows: [AXElement]? { elements(kAXSelectedRowsAttribute) }
}

/// Tells which part of an app is showing. It reads; it never acts.
public enum AppParts {
    /// The part showing in a running app, read from the app now: about seven messages to it.
    /// For the moment just before an action is judged, when the live map may not have caught
    /// up with what the last action opened.
    public static func showing(processIdentifier: Int32, bundleIdentifier: String?) -> ShowingPart {
        guard let layout = PartLayout.layout(for: bundleIdentifier) else { return .wholeApp }
        return showing(in: AXElement.application(processIdentifier), layout: layout)
    }

    static func showing(in application: AXElement, layout: PartLayout) -> ShowingPart {
        let window = application.element(kAXFocusedWindowAttribute) ?? application.element(kAXMainWindowAttribute)
            ?? application.elements(kAXWindowsAttribute)?.first
        guard let window else { return .unknown }
        return showing(inWindow: window, layout: layout)
    }

    /// How deep below the window the list of pages is looked for, and how many elements are
    /// read on the way. System Settings' sidebar is the sixth element read.
    static let navigatorDepth = 8
    static let navigatorSearchLimit = 40
    /// How deep inside the selected row its identifier is looked for. System Settings: two.
    static let rowDepth = 3

    static func showing<Node: PartNode>(inWindow window: Node, layout: PartLayout) -> ShowingPart {
        var budget = navigatorSearchLimit
        guard let navigator = navigator(in: window, layout: layout, depth: 0, budget: &budget),
              let rows = navigator.selectedRows, rows.count == 1,
              let identifier = identifier(in: rows[0], depth: 0)
        else { return .unknown }
        return .known(identifier)
    }

    private static let listRoles: Set<String> = [kAXOutlineRole, kAXTableRole, kAXListRole]

    private static func navigator<Node: PartNode>(
        in node: Node, layout: PartLayout, depth: Int, budget: inout Int
    ) -> Node? {
        guard budget > 0 else { return nil }
        budget -= 1
        guard let (role, identifier) = node.roleAndIdentifier else {
            // No answer: stop asking.
            budget = 0
            return nil
        }
        if let role, listRoles.contains(role) {
            // Another list's rows are not walked.
            return identifier == layout.navigatorIdentifier ? node : nil
        }
        guard depth < navigatorDepth else { return nil }
        for child in node.children {
            if let found = navigator(in: child, layout: layout, depth: depth + 1, budget: &budget) { return found }
            if budget <= 0 { return nil }
        }
        return nil
    }

    private static func identifier<Node: PartNode>(in node: Node, depth: Int) -> String? {
        guard let (_, identifier) = node.roleAndIdentifier else { return nil }
        if let identifier, !identifier.isEmpty { return identifier }
        guard depth < rowDepth else { return nil }
        for child in node.children {
            if let found = self.identifier(in: child, depth: depth + 1) { return found }
        }
        return nil
    }

    /// Gives a row the part that a control inside it opens: a click on the row is a click on
    /// the control. `elements` are one walk's, in any order.
    static func spreadToRows<Key>(_ elements: inout [ScannedElement<Key>]) {
        let openers = elements.filter { $0.opensPart != nil }
        guard !openers.isEmpty else { return }
        for index in elements.indices where elements[index].role == "row" && elements[index].opensPart == nil {
            let row = elements[index]
            elements[index].opensPart = openers.first {
                $0.layer == row.layer && row.frame.contains($0.frame.center)
            }?.opensPart
        }
    }
}
