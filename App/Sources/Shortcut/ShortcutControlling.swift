/// Why a shortcut cannot be used as it is.
enum ShortcutConflict: Equatable, Sendable {
    /// The user's Spotlight shortcut uses the same keys.
    case spotlight
    /// The user's shortcut for switching the input source uses the same keys.
    case inputSourceSwitch
    /// The system refused the keys: another app holds them.
    case heldByAnotherApp
}

/// The helper that keeps the shortcut alive after FlyHigh is quit, as the system sees it.
enum HelperState: Equatable, Sendable {
    /// Off: never switched on, or switched off.
    case notRegistered
    /// On, and allowed to run.
    case enabled
    /// Switched on, but the user turned FlyHigh off under Login Items & Extensions in System
    /// Settings. It runs again once they allow it there.
    case requiresApproval
    /// The system finds no helper in this copy of FlyHigh.
    case notFound
}

/// Everything the app's screens need of the shortcut. `ShortcutController` is the one
/// implementation; nothing else in the app registers a shortcut.
@MainActor
protocol ShortcutControlling: AnyObject {
    var shortcut: Shortcut { get }
    /// What stands in the way of `candidate`. Asking changes no setting.
    func conflicts(for candidate: Shortcut) -> [ShortcutConflict]
    /// Empty means registered and saved. Otherwise the old shortcut stays.
    func setShortcut(_ new: Shortcut) -> [ShortcutConflict]
    /// Called on each press. Also called once, when it is first set, if the helper opened
    /// FlyHigh because the shortcut was pressed.
    var onPressed: (() -> Void)? { get set }
    var helperState: HelperState { get }
    func setHelperEnabled(_ on: Bool) throws
    var startsAtLogin: Bool { get }
    func setStartsAtLogin(_ on: Bool) throws
}
