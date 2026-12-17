struct Shortcut: Codable, Equatable, Sendable { var keyCode: UInt32; var modifiers: UInt32 }
enum ShortcutConflict: Equatable, Sendable { case spotlight, inputSourceSwitch, heldByAnotherApp }
enum HelperState: Equatable, Sendable { case notRegistered, enabled, requiresApproval, notFound }
@MainActor protocol ShortcutControlling: AnyObject {
    var shortcut: Shortcut { get }
    func conflicts(for candidate: Shortcut) -> [ShortcutConflict]
    func setShortcut(_ new: Shortcut) -> [ShortcutConflict]
    var onPressed: (() -> Void)? { get set }
    var helperState: HelperState { get }
    func setHelperEnabled(_ on: Bool) throws
    var startsAtLogin: Bool { get }
    func setStartsAtLogin(_ on: Bool) throws
}

@MainActor func makeShortcutController() -> (any ShortcutControlling)? { nil }
