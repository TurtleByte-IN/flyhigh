import Carbon.HIToolbox

/// Holds one system-wide keyboard shortcut for this process. The app's `ShortcutController` and
/// the helper's `HelperHandoff` each own one; nothing else registers a shortcut.
@MainActor
protocol HotKeyHolding: AnyObject {
    /// The shortcut this process holds now, if any.
    var held: Shortcut? { get }
    /// Lets go of what is held, then takes `shortcut`. False when the system refuses it, which
    /// leaves nothing held.
    func hold(_ shortcut: Shortcut, onPressed: @escaping @MainActor () -> Void) -> Bool
    func release()
    /// Whether `shortcut` could be taken right now. Nothing stays held by asking.
    func canHold(_ shortcut: Shortcut) -> Bool
}

/// A Carbon hot key. Carbon's hot keys need no permission and swallow the keystroke, which an
/// event monitor cannot do.
///
/// The key is registered exclusive (`kEventHotKeyExclusive`), so one press reaches one listener:
/// the system refuses a second exclusive registration of the same keys with
/// `eventHotKeyExistsErr`, whichever process asks. That refusal is how FlyHigh learns another app
/// holds a shortcut, and what keeps the app and its helper from both listening.
@MainActor
final class GlobalHotKey: HotKeyHolding {
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private var action: (@MainActor () -> Void)?
    private(set) var held: Shortcut?

    // 'FLYH': a signature of our own, so the handler sees only our hot key.
    private static let signature: OSType = 0x464C_5948

    init() {}

    isolated deinit {
        release()
    }

    func hold(_ shortcut: Shortcut, onPressed: @escaping @MainActor () -> Void) -> Bool {
        release()
        guard installHandler() else { return false }
        guard let registered = Self.register(shortcut, id: 1) else { return false }
        hotKey = registered
        held = shortcut
        action = onPressed
        return true
    }

    func release() {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        hotKey = nil
        held = nil
        action = nil
    }

    func canHold(_ shortcut: Shortcut) -> Bool {
        if shortcut == held { return true }
        guard let probe = Self.register(shortcut, id: 2) else { return false }
        UnregisterEventHotKey(probe)
        return true
    }

    private static func register(_ shortcut: Shortcut, id: UInt32) -> EventHotKeyRef? {
        var reference: EventHotKeyRef?
        let status = RegisterEventHotKey(
            shortcut.keyCode, shortcut.modifiers, EventHotKeyID(signature: signature, id: id),
            GetEventDispatcherTarget(), OptionBits(kEventHotKeyExclusive), &reference
        )
        return status == noErr ? reference : nil
    }

    /// Installed once and kept for the life of this object.
    private func installHandler() -> Bool {
        if handler != nil { return true }
        var pressed = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let installed = InstallEventHandler(
            GetEventDispatcherTarget(),
            { _, event, context in
                guard let context, let event else { return OSStatus(eventNotHandledErr) }
                var id = EventHotKeyID()
                let read = GetEventParameter(
                    event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                    nil, MemoryLayout<EventHotKeyID>.size, nil, &id
                )
                guard read == noErr, id.signature == GlobalHotKey.signature, id.id == 1 else {
                    return OSStatus(eventNotHandledErr)
                }
                let hotKey = Unmanaged<GlobalHotKey>.fromOpaque(context).takeUnretainedValue()
                // Carbon dispatches hot key events on the main thread.
                MainActor.assumeIsolated { hotKey.action?() }
                return noErr
            },
            1, &pressed, Unmanaged.passUnretained(self).toOpaque(), &handler
        )
        return installed == noErr
    }
}
