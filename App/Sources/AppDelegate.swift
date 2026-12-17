import AppKit
import Carbon.HIToolbox

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let commandPanel = CommandPanel()
    private var hotKey: GlobalHotKey?

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem.button?.title = "FlyHigh"
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        // Control+Space by default.
        hotKey = GlobalHotKey(keyCode: kVK_Space, modifiers: controlKey) { [commandPanel] in
            commandPanel.toggle()
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        let toggle = menu.addItem(withTitle: "Command Field", action: #selector(toggleCommandField), keyEquivalent: "")
        toggle.target = self
        if hotKey != nil {
            toggle.keyEquivalent = " "
            toggle.keyEquivalentModifierMask = .control
        } else {
            menu.addItem(withTitle: "Control+Space is taken by another app", action: nil, keyEquivalent: "")
        }

        menu.addItem(.separator())
        for entry in PermissionReport.current.entries {
            let state = entry.granted ? "Granted" : "Not Granted. Open Settings…"
            let item = menu.addItem(
                withTitle: "\(entry.name): \(state)", action: #selector(openSettings(_:)), keyEquivalent: ""
            )
            item.target = self
            item.representedObject = entry.settingsUrl
        }

        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit FlyHigh", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }

    @objc private func toggleCommandField() {
        commandPanel.toggle()
    }

    @objc private func openSettings(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        NSWorkspace.shared.open(url)
    }
}
