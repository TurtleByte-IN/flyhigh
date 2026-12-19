// The fixture app: a text field, a button and a result label. It reports every input it handles
// on standard output, stamped on the uptime clock, so the speed bench can time real input
// without depending on a real app. Test tooling only.

import AppKit
import Clocks
import FixtureWire

@MainActor
func emit(_ event: FixtureEvent) {
    guard var line = try? JSONEncoder().encode(event) else { return }
    line.append(0x0A)
    FileHandle.standardOutput.write(line)
}

final class FocusReportingField: NSTextField {
    override func becomeFirstResponder() -> Bool {
        let at = Instant.now
        let became = super.becomeFirstResponder()
        if became { emit(.focus(at: at)) }
        if became, let busy = busyAfterFocus {
            busyAfterFocus = nil
            // Answers nothing meanwhile, the accessibility call that gave the focus included.
            Thread.sleep(forTimeInterval: busy)
        }
        return became
    }

    // Take the click that brings the window forward, instead of spending it on activation.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

final class FirstMouseButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
final class FixtureDelegate: NSObject, NSApplicationDelegate, NSTextFieldDelegate, NSWindowDelegate {
    private let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 420, height: 180),
        styleMask: [.titled],
        backing: .buffered,
        defer: false
    )
    private let field = FocusReportingField(frame: NSRect(x: 20, y: 84, width: 260, height: 24))
    private let button = FirstMouseButton(frame: NSRect(x: 292, y: 80, width: 108, height: 32))
    private let label = NSTextField(labelWithString: "Nothing submitted yet")
    // Controls the bench only looks at through the live map: a password field and a button
    // that cannot be pressed.
    private let password = NSSecureTextField(frame: NSRect(x: 20, y: 134, width: 260, height: 24))
    private let disabled = NSButton(frame: NSRect(x: 292, y: 130, width: 108, height: 32))

    func applicationDidFinishLaunching(_ notification: Notification) {
        field.placeholderString = "Type here"
        field.delegate = self
        // `--send-button` names it Send, so the rules take a press of it for sending a message.
        button.title = CommandLine.arguments.contains("--send-button") ? "Send" : "Submit"
        button.bezelStyle = .rounded
        button.target = self
        button.action = #selector(submit)
        label.frame = NSRect(x: 20, y: 24, width: 380, height: 20)
        password.placeholderString = "Password"
        // Reported like the field's text, so a check can see what reached a password field.
        password.delegate = self
        disabled.title = "Locked"
        disabled.bezelStyle = .rounded
        disabled.isEnabled = false

        let content = NSView(frame: window.contentLayoutRect)
        content.addSubview(field)
        content.addSubview(button)
        content.addSubview(label)
        content.addSubview(password)
        content.addSubview(disabled)
        window.contentView = content
        window.title = "FlyHigh Fixture"
        window.delegate = self
        window.isMovable = false
        // Stay above other windows so a run is never clicked into whatever covers the fixture.
        if !opensBehind { window.level = .floating }
        // Text fields take cmd+A, cmd+C and the like from the Edit menu; without one they do nothing.
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        let editItem = NSMenuItem(title: "Edit", action: nil, keyEquivalent: "")
        editItem.submenu = edit
        let mainMenu = NSMenu()
        mainMenu.addItem(NSMenuItem(title: "Fixture", action: nil, keyEquivalent: ""))
        mainMenu.addItem(editItem)
        NSApp.mainMenu = mainMenu
        window.center()
        reportRawInput()
        if let late = showsLate {
            Task {
                try? await Task.sleep(for: late)
                showWindow()
            }
        } else {
            showWindow()
        }

        // AppKit has ordered the window in, but the window server may not have put it on
        // screen yet, and a click posted before it has lands on whatever is underneath. So
        // `ready` waits until the window server lists the window.
        let number = window.windowNumber
        Task {
            do {
                try await WindowOnScreen.wait(timeout: .seconds(5)) {
                    WindowOnScreen.windowNumbers(ownedBy: getpid()).contains(number)
                }
            } catch {
                FileHandle.standardError.write(Data("flyhigh-fixture: \(error)\n".utf8))
                exit(1)
            }
            emit(.ready(field: globalRect(of: field), button: globalRect(of: button), label: globalRect(of: label)))
        }
    }

    private func showWindow() {
        if opensBehind {
            // On screen, behind everything, and never taking the keyboard.
            window.orderBack(nil)
        } else {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()
        }
        // Only the keyboard-only overlay bench starts focused. It never moves the mouse.
        window.makeFirstResponder(CommandLine.arguments.contains("--focus-field") ? field : nil)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        emit(.active(true, at: .now))
    }

    func windowDidResignKey(_ notification: Notification) {
        emit(.active(false, at: .now))
    }

    func controlTextDidChange(_ notification: Notification) {
        let at = Instant.now
        emit(.text(value: (notification.object as? NSTextField)?.stringValue ?? field.stringValue, at: at))
    }

    @objc private func submit() {
        let at = Instant.now
        let value = field.stringValue
        label.stringValue = value.isEmpty ? "Submitted nothing" : "Submitted: \(value)"
        field.stringValue = ""
        window.makeFirstResponder(nil)
        emit(.button(value: value, at: at))
    }

    /// AppKit measures from the bottom left of the primary screen; input events from its top left.
    private func globalRect(of view: NSView) -> CGRect {
        let onScreen = window.convertToScreen(view.convert(view.bounds, to: nil))
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        return CGRect(
            x: onScreen.minX, y: primaryHeight - onScreen.maxY, width: onScreen.width, height: onScreen.height
        )
    }

    /// Reports raw events as they reach the app, before any control handles them.
    private func reportRawInput() {
        let mask: NSEvent.EventTypeMask = [
            .keyDown, .flagsChanged, .leftMouseDown, .leftMouseUp, .leftMouseDragged, .rightMouseDown,
            .otherMouseDown, .scrollWheel,
        ]
        NSEvent.addLocalMonitorForEvents(matching: mask) { event in
            let at = Instant.now
            switch event.type {
            case .keyDown:
                emit(.input(kind: "keyDown", detail: Self.chord(event), at: at))
            case .flagsChanged:
                emit(.input(kind: "flagsChanged", detail: Self.modifiers(event).joined(separator: "+"), at: at))
            case .leftMouseDown:
                emit(.input(kind: "leftMouseDown", detail: String(event.clickCount), at: at))
            case .leftMouseUp:
                emit(.input(kind: "leftMouseUp", detail: String(event.clickCount), at: at))
            case .leftMouseDragged:
                emit(.input(kind: "leftMouseDragged", detail: "", at: at))
            case .rightMouseDown:
                emit(.input(kind: "rightMouseDown", detail: String(event.clickCount), at: at))
            case .otherMouseDown:
                emit(.input(kind: "otherMouseDown", detail: String(event.clickCount), at: at))
            case .scrollWheel:
                let detail = "\(Int(event.scrollingDeltaY.rounded())),\(Int(event.scrollingDeltaX.rounded()))"
                emit(.input(kind: "scrollWheel", detail: detail, at: at))
            default:
                break
            }
            return event
        }
    }

    private static func modifiers(_ event: NSEvent) -> [String] {
        var names: [String] = []
        if event.modifierFlags.contains(.control) { names.append("ctrl") }
        if event.modifierFlags.contains(.option) { names.append("option") }
        if event.modifierFlags.contains(.shift) { names.append("shift") }
        if event.modifierFlags.contains(.command) { names.append("cmd") }
        return names
    }

    private static func chord(_ event: NSEvent) -> String {
        let named: [UInt16: String] = [36: "enter", 48: "tab", 49: "space", 51: "delete", 53: "escape", 123: "left",
                                       124: "right", 125: "down", 126: "up"]
        let key = named[event.keyCode] ?? event.charactersIgnoringModifiers?.lowercased() ?? "?"
        return (modifiers(event) + [key]).joined(separator: "+")
    }
}

/// `--behind` opens the window behind every other and takes no keyboard focus: for a test that
/// only watches the fixture start, in a session somebody is working in.
let opensBehind = CommandLine.arguments.contains("--behind")

/// `--show-late MS` orders the window in only after that many milliseconds, standing in for a
/// window server that is slow to put it on screen: `ready` must still wait for the window.
let showsLate: Duration? = CommandLine.arguments.firstIndex(of: "--show-late").flatMap { index in
    CommandLine.arguments.dropFirst(index + 1).first.flatMap(Int.init).map { .milliseconds($0) }
}

/// `--busy-after-focus SECONDS`: the first time the text field takes the keyboard focus, the
/// fixture answers nothing for that long, as an app in the virtual Mac did for about five
/// seconds after its field was given the focus by accessibility (FLY-83).
var busyAfterFocus: TimeInterval? = CommandLine.arguments.firstIndex(of: "--busy-after-focus").flatMap { index in
    CommandLine.arguments.dropFirst(index + 1).first.flatMap(TimeInterval.init)
}

if CommandLine.arguments.contains("--exit-with-parent") {
    // The bench holds the other end of standard input; when it goes away, so does the fixture.
    FileHandle.standardInput.readabilityHandler = { handle in
        if handle.availableData.isEmpty { exit(0) }
    }
}

let delegate = FixtureDelegate()
let application = NSApplication.shared
application.delegate = delegate
application.setActivationPolicy(opensBehind ? .accessory : .regular)
application.run()
