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
        contentRect: NSRect(x: 0, y: 0, width: 420, height: 130),
        styleMask: [.titled],
        backing: .buffered,
        defer: false
    )
    private let field = FocusReportingField(frame: NSRect(x: 20, y: 84, width: 260, height: 24))
    private let button = FirstMouseButton(frame: NSRect(x: 292, y: 80, width: 108, height: 32))
    private let label = NSTextField(labelWithString: "Nothing submitted yet")

    func applicationDidFinishLaunching(_ notification: Notification) {
        field.placeholderString = "Type here"
        field.delegate = self
        button.title = "Submit"
        button.bezelStyle = .rounded
        button.target = self
        button.action = #selector(submit)
        label.frame = NSRect(x: 20, y: 24, width: 380, height: 20)

        let content = NSView(frame: window.contentLayoutRect)
        content.addSubview(field)
        content.addSubview(button)
        content.addSubview(label)
        window.contentView = content
        window.title = "FlyHigh Fixture"
        window.delegate = self
        window.isMovable = false
        // Stay above other windows so a run is never clicked into whatever covers the fixture.
        window.level = .floating
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        // AppKit focuses the field as the window opens; a run starts with nothing focused.
        window.makeFirstResponder(nil)

        emit(.ready(field: globalRect(of: field), button: globalRect(of: button), label: globalRect(of: label)))
    }

    func windowDidBecomeKey(_ notification: Notification) {
        emit(.active(true, at: .now))
    }

    func windowDidResignKey(_ notification: Notification) {
        emit(.active(false, at: .now))
    }

    func controlTextDidChange(_ notification: Notification) {
        let at = Instant.now
        emit(.text(value: field.stringValue, at: at))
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
application.setActivationPolicy(.regular)
application.run()
