import AppKit

/// The placeholder command field: a system panel holding a system text field, with no styling of
/// our own. The real interface is designed in Open Design first and replaces this.
@MainActor
final class CommandPanel {
    private let panel = NSPanel(
        contentRect: NSRect(x: 0, y: 0, width: 480, height: 64),
        styleMask: [.titled, .closable],
        backing: .buffered,
        defer: true
    )
    private let field = NSTextField(frame: NSRect(x: 20, y: 20, width: 440, height: 24))

    init() {
        field.placeholderString = "Tell FlyHigh what to do (placeholder, does nothing yet)"
        panel.title = "FlyHigh"
        panel.contentView?.addSubview(field)
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
    }

    func toggle() {
        if panel.isVisible {
            panel.orderOut(nil)
        } else {
            panel.center()
            NSApp.activate()
            panel.makeKeyAndOrderFront(nil)
            panel.makeFirstResponder(field)
        }
    }
}
