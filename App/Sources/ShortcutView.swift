import Carbon.HIToolbox
import ServiceManagement
import SwiftUI

extension Shortcut {
    private static let codes = [0,11,8,2,14,3,5,4,34,38,40,37,46,45,31,35,12,15,1,17,32,9,13,7,16,6,29,18,19,20,21,23,22,26,28,25,49]
    private static let labels = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789").map(String.init) + [String(localized: "Space")]
    private static let masks: [(NSEvent.ModifierFlags, Int, String)] = [
        (.control, controlKey, "⌃"), (.option, optionKey, "⌥"), (.shift, shiftKey, "⇧"), (.command, cmdKey, "⌘")
    ]
    var display: String {
        let prefix = Self.masks.filter { modifiers & UInt32($0.1) != 0 }.map(\.2).joined()
        return prefix + (Self.codes.firstIndex(of: Int(keyCode)).map { Self.labels[$0] } ?? String(keyCode))
    }

    @MainActor static func recorded(_ event: NSEvent) -> Self? {
        let flags = event.modifierFlags
        guard !flags.intersection([.control, .command, .option]).isEmpty, codes.contains(Int(event.keyCode)) else { return nil }
        let mask = masks.filter { flags.contains($0.0) }.reduce(0) { $0 | $1.1 }
        return Self(keyCode: UInt32(event.keyCode), modifiers: UInt32(mask))
    }
}

@MainActor @Observable final class ShortcutEditor {
    let controller: (any ShortcutControlling)?
    var label = ""
    var conflicts: [ShortcutConflict] = []
    var failure: String?
    var helper: HelperState = .notFound
    var login = false
    private var monitor: Any?
    var recording: Bool { monitor != nil }

    init(_ controller: (any ShortcutControlling)?) {
        self.controller = controller
        refresh()
    }

    func refresh() {
        guard let controller else { return }
        helper = controller.helperState
        login = controller.startsAtLogin
        label = controller.shortcut.display
        conflicts = controller.conflicts(for: controller.shortcut)
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    func record() {
        guard let controller else { return }
        failure = nil
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            if event.keyCode == kVK_Escape { stop(); refresh(); return nil }
            guard let candidate = Shortcut.recorded(event) else {
                failure = String(localized: "Use Control, Option or Command with a letter, number or Space.")
                return nil
            }
            stop()
            failure = nil
            conflicts = controller.conflicts(for: candidate)
            if conflicts.isEmpty { conflicts = controller.setShortcut(candidate) }
            label = controller.shortcut.display
            return nil
        }
    }

    func change(_ action: (any ShortcutControlling) throws -> Void) {
        guard let controller else { return }
        do { try action(controller); failure = nil } catch { failure = error.localizedDescription }
        refresh()
    }
}

struct ShortcutView: View {
    let editor: ShortcutEditor
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Show or hide the command bar from any app.")
            HStack {
                Text(editor.label).font(.title3.monospaced()).accessibilityLabel("Shortcut: \(editor.label)")
                Spacer()
                if editor.recording {
                    Button("Cancel recording") { editor.stop(); editor.refresh() }
                } else {
                    Button("Record shortcut") { editor.record() }.disabled(editor.controller == nil)
                }
            }
            if editor.controller == nil { Text("Shortcut control isn’t connected yet.") }
            if editor.recording { Text("Press a shortcut. Escape cancels.") }
            if editor.conflicts.contains(.spotlight) { Text("This shortcut opens Spotlight. Choose another.") }
            if editor.conflicts.contains(.inputSourceSwitch) { Text("This shortcut switches input sources. Choose another.") }
            if editor.conflicts.contains(.heldByAnotherApp) { Text("Another app uses this shortcut. Choose another.") }
            Divider()
            Toggle("Keep the shortcut after quitting FlyHigh", isOn: Binding(
                get: { editor.helper == .enabled }, set: { on in editor.change { try $0.setHelperEnabled(on) } }
            )).disabled(editor.helper == .notFound)
            Toggle("Start FlyHigh at login", isOn: Binding(
                get: { editor.login }, set: { on in editor.change { try $0.setStartsAtLogin(on) } }
            )).disabled(editor.controller == nil)
            if editor.helper == .requiresApproval {
                Button("Allow FlyHigh in Login Items & Extensions…") { SMAppService.openSystemSettingsLoginItems() }
            }
            if let failure = editor.failure { Text(failure).foregroundStyle(.red) }
        }
        .onAppear { editor.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in editor.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in editor.stop() }
        .onDisappear { editor.stop() }
    }
}
