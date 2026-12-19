import SwiftUI
import QuartzCore

/// Animate the actual frame, not a scaled snapshot. A reversal starts where the last refresh left it.
final class ShellWindow: NSWindow {
    private var link: CADisplayLink?
    private var resize: ShellResize?
    private var start = 0.0

    init(shell: Shell) {
        let size = shell.windowSize
        super.init(contentRect: NSRect(origin: .zero, size: size),
                   styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
                   backing: .buffered, defer: false)
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isReleasedWhenClosed = false
        let host = NSHostingView(rootView: ShellView(shell: shell).ignoresSafeArea())
        host.sizingOptions = []
        contentView = host
        shell.resize = { [weak self] size, animate in self?.fit(size, animate: animate) }
        if let bounds = NSScreen.main?.visibleFrame {
            setFrameOrigin(NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2))
        }
    }

    /// Whether a task works in another app now. Set by the app delegate from the task loop.
    static var taskWorksElsewhere: @MainActor () -> Bool = { false }

    /// Brings the window back by itself, after FlyHigh's menu, a visit to System Settings or
    /// macOS's question closed. Never while a task works in another app: the window would take
    /// the keyboard from the app the task acts in (FLY-83). A window the person asks for comes
    /// with `bringForward()`.
    func comeBack() {
        guard !Self.taskWorksElsewhere() else { return }
        bringForward(unlessTaskWorks: true)
    }

    /// Menu tracking can hand activation back to the previously active app.
    /// Order immediately, then make this same window key after workspace activation.
    func bringForward() { bringForward(unlessTaskWorks: false) }

    private func bringForward(unlessTaskWorks: Bool) {
        if isMiniaturized { deminiaturize(nil) }
        orderFrontRegardless()
        if NSApp.isActive {
            makeKeyAndOrderFront(nil)
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) {
            [weak self] _, _ in
            Task { @MainActor in
                guard let self, self.isVisible, !(unlessTaskWorks && Self.taskWorksElsewhere()) else { return }
                self.makeKeyAndOrderFront(nil)
            }
        }
    }

    func fit(_ size: CGSize, animate: Bool) {
        stopMotion()
        let bounds = screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? frame
        let target = CGSize(width: min(size.width, bounds.width), height: min(size.height, bounds.height))
        let transition = ShellResize(from: frame, to: target,
                                     reduced: !animate || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        guard transition.duration > 0, let contentView else {
            setFrame(transition.frame(at: transition.duration), display: true)
            return
        }
        resize = transition
        start = CACurrentMediaTime()
        let timer = contentView.displayLink(target: self, selector: #selector(refresh(_:)))
        timer.add(to: .main, forMode: .common)
        link = timer
    }

    @objc private func refresh(_ timer: CADisplayLink) {
        guard let resize else { return }
        let elapsed = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? resize.duration : timer.targetTimestamp - start
        setFrame(resize.frame(at: elapsed), display: true)
        if elapsed >= resize.duration { stopMotion() }
    }

    func stopMotion() {
        link?.invalidate()
        link = nil
        resize = nil
    }
}
