import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let commandPanel = CommandPanel()
    private let shell = Shell(shortcut: ShortcutController())
    private var window: ShellWindow?
    private lazy var tasks = TaskController(panel: commandPanel)

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let image = NSImage(named: "MenuBarQuill") {
            statusItem.button?.image = image
        } else {
            statusItem.button?.title = "FlyHigh"
        }
        statusItem.button?.setAccessibilityLabel(String(localized: "FlyHigh menu"))
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        ShellWindow.taskWorksElsewhere = { [weak self] in self?.tasks.worksElsewhere ?? false }
        installEditingMenu()
        commandPanel.models = shell.models
        commandPanel.driver = tasks
        shell.voice = tasks
        shell.practiceDriver = tasks
        commandPanel.openModels = { [weak self] in
            self?.commandPanel.show(.hidden)
            self?.settings()
        }
        shell.closeSetup = { [weak self] in
            UserDefaults.standard.set(true, forKey: "flyhigh.app.setupComplete")
            self?.window?.close()
        }
        shell.shortcut.controller.onPressed = { [weak self] in
            guard let self else { return }
            if commandPanel.state == .hidden { BarTiming.pressed() }
            commandPanel.toggle()
        }
        if CommandLine.arguments.contains("--resume-permissions") {
            present(setup: true, step: 1)
        } else if !UserDefaults.standard.bool(forKey: "flyhigh.app.setupComplete"), commandPanel.state == .hidden {
            setup()
        }
        // After setup's window, so that an answered question brings it back to the front.
        shell.screenRecording.idle = { [weak self] in self?.commandPanel.state == .hidden }
        shell.screenRecording.start()
        // Once launching is through, so it delays neither the menu bar item nor setup.
        DispatchQueue.main.async { [commandPanel] in commandPanel.prepareFirstOpening() }
    }

    func menuWillOpen(_ menu: NSMenu) {
        guard menu === statusItem.menu, let window, window.isVisible, !tasks.worksElsewhere else { return }
        window.orderFrontRegardless()
    }

    func menuDidClose(_ menu: NSMenu) {
        guard menu === statusItem.menu else { return }
        // An item's action comes right after this, in the same turn: the bar keeps the keyboard
        // it took for "Type a command" only when that was chosen.
        DispatchQueue.main.async { [weak self] in self?.commandPanel.cancelTypingPreparation() }
        guard let window, window.isVisible else { return }
        Task { @MainActor [weak self, weak window] in
            guard let self, let window, window.isVisible, commandPanel.state != .typing else { return }
            window.comeBack()
        }
    }

    // The menu sends an item's action only after it has flashed the item and faded, about a
    // third of a second, and keys typed meanwhile, or as it closed, were lost or went to the
    // app in front (FLY-55). So the bar takes the keyboard while "Type a command" is
    // highlighted, before it is chosen, and keeps what is typed until it opens.
    func menu(_ menu: NSMenu, willHighlight item: NSMenuItem?) {
        guard menu === statusItem.menu, let item, item.isEnabled, item.action == #selector(typeCommand) else { return }
        commandPanel.prepareForTyping()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func add(_ title: String, _ action: Selector?, key: String = "") {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
            item.target = self
        }
        menu.autoenablesItems = false
        add(shell.shortcut.label.isEmpty ? "FlyHigh" : "FlyHigh · " + shell.shortcut.label, nil)
        menu.items.last?.isEnabled = false
        add(String(localized: "Type a command"), #selector(typeCommand))
        menu.items.last?.isEnabled = commandPanel.canCompose
        add(String(localized: "Start listening"), #selector(listen))
        menu.items.last?.isEnabled = commandPanel.canCompose && commandPanel.canListen && shell.voice?.enabled == true
        add(String(localized: "Resume paused task"), #selector(resume))
        menu.items.last?.isEnabled = commandPanel.canResume
        switch commandPanel.state {
        case .working(_, let compact):
            add(compact ? String(localized: "Expand") : String(localized: "Shrink"), #selector(shrink))
            add(String(localized: "Pause"), #selector(pause))
        case .confirm:
            add(String(localized: "Now"), #selector(confirm))
        case .confirmSend:
            add(String(localized: "Send"), #selector(confirm))
        default: break
        }
        if !commandPanel.canCompose { add(String(localized: "Cancel"), #selector(stopTask)) }
        add(String(localized: "Show pointer"), #selector(togglePointer))
        menu.items.last?.state = tasks.showsPointer ? .on : .off
        add(String(localized: "On-screen notes"), #selector(toggleNotes))
        menu.items.last?.state = tasks.showsNotes ? .on : .off
        menu.addItem(.separator())
        add(String(localized: "Settings…"), #selector(settings), key: ",")
        add(String(localized: "Run setup…"), #selector(setup))
        menu.addItem(.separator())
        menu.addItem(withTitle: String(localized: "Quit FlyHigh"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }

    @objc private func typeCommand() { commandPanel.show(.typing) }
    @objc private func listen() { commandPanel.driver?.listen() }
    @objc private func pause() { commandPanel.driver?.pause() }
    @objc private func shrink() { commandPanel.shrink() }
    @objc private func stopTask() { commandPanel.cancel() }
    @objc private func confirm() {
        switch commandPanel.state {
        case .confirm, .confirmSend: commandPanel.driver?.confirmNow()
        default: break
        }
    }
    @objc private func resume() { commandPanel.driver?.resume() }
    @objc private func togglePointer() { tasks.showsPointer.toggle() }
    @objc private func toggleNotes() { tasks.showsNotes.toggle() }
    @objc private func settings() { present(setup: false) }
    @objc private func setup() { present(setup: true) }

    private func present(setup: Bool, step: Int = 0) {
        shell.permissionHelper.close()
        shell.setup = setup
        shell.step = step
        shell.tab = 0
        if window == nil {
            let panel = ShellWindow(shell: shell)
            panel.delegate = self
            window = panel
            shell.permissionHelper.setupWindow = panel
            shell.screenRecording.setupWindow = panel
            shell.practice.window = panel
        }
        window?.fit(shell.windowSize, animate: false)
        window?.title = setup ? String(localized: "FlyHigh Setup") : String(localized: "FlyHigh Settings")
        window?.bringForward()
    }

    func applicationWillTerminate(_ notification: Notification) {
        shell.permissionHelper.close()
    }

    func windowWillClose(_ notification: Notification) {
        shell.shortcut.stop()
        shell.permissionHelper.close()
        window?.stopMotion()
        shell.resize = nil
        window = nil
    }

    // A menu-bar app has no main menu from a storyboard to route editing shortcuts.
    private func installEditingMenu() {
        let main = NSMenu()
        let edit = NSMenu(title: String(localized: "Edit"))
        let app = NSMenu(title: "FlyHigh")
        main.addItem(withTitle: "FlyHigh", action: nil, keyEquivalent: "").submenu = app
        app.delegate = self
        main.addItem(withTitle: edit.title, action: nil, keyEquivalent: "").submenu = edit
        edit.addItem(withTitle: String(localized: "Cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: String(localized: "Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: String(localized: "Paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: String(localized: "Select All"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        NSApp.mainMenu = main
    }
}
