import AppKit
import Carbon.HIToolbox

/// Another app's global shortcut, for the check of whether keys FlyHigh posts fire one (FLY-4).
/// It holds a chord no keyboard shortcut of the system uses and prints a line when the system
/// delivers it.
@MainActor
enum HotKeyListener {
    /// As the command grammar writes it: what a check posts to fire it.
    static let chord = "ctrl+option+cmd+shift+f12"

    static func run(_ list: [String]) throws {
        let arguments = try Arguments(list, flags: [])
        let seconds = arguments.value("--seconds").flatMap(Double.init) ?? 120

        var pressed = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let installed = InstallEventHandler(
            GetEventDispatcherTarget(),
            { _, _, _ in
                print("fired")
                return noErr
            },
            1, &pressed, nil, nil
        )
        var reference: EventHotKeyRef?
        let registered = RegisterEventHotKey(
            UInt32(kVK_F12), UInt32(controlKey | optionKey | cmdKey | shiftKey),
            EventHotKeyID(signature: 0x464C_5654, id: 1), GetEventDispatcherTarget(), 0, &reference
        )
        guard installed == noErr, registered == noErr else {
            throw DriveError("could not register \(chord) as a global shortcut (status \(registered))")
        }
        print("listening for \(chord)")

        // Carbon delivers hot keys through the application's event loop.
        let application = NSApplication.shared
        application.setActivationPolicy(.prohibited)
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { exit(0) }
        application.run()
    }
}
