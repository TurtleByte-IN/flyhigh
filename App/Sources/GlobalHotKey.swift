import Carbon.HIToolbox

/// A system-wide keyboard shortcut. Carbon's hot keys need no permission and swallow the
/// keystroke, which an event monitor cannot do.
@MainActor
final class GlobalHotKey {
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let action: @MainActor () -> Void

    /// `nil` when the system refuses the shortcut, for instance because another app holds it.
    init?(keyCode: Int, modifiers: Int, action: @escaping @MainActor () -> Void) {
        self.action = action

        var pressed = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let installed = InstallEventHandler(
            GetEventDispatcherTarget(),
            { _, _, context in
                guard let context else { return OSStatus(eventNotHandledErr) }
                let hotKey = Unmanaged<GlobalHotKey>.fromOpaque(context).takeUnretainedValue()
                // Carbon dispatches hot key events on the main thread.
                MainActor.assumeIsolated { hotKey.action() }
                return noErr
            },
            1, &pressed, Unmanaged.passUnretained(self).toOpaque(), &handler
        )
        guard installed == noErr else { return nil }

        // 'FLYH': a signature of our own, so the handler sees only our hot key.
        let id = EventHotKeyID(signature: 0x464C_5948, id: 1)
        let registered = RegisterEventHotKey(
            UInt32(keyCode), UInt32(modifiers), id, GetEventDispatcherTarget(), 0, &hotKey
        )
        guard registered == noErr else {
            RemoveEventHandler(handler)
            return nil
        }
    }
}
