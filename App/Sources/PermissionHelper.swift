import SwiftUI

/// A drop can add an app to a list. Only the permission owner can say whether it is allowed.
@MainActor final class PermissionHelper {
    private var panel: NSPanel?
    private var target: URL?
    weak var setupWindow: ShellWindow?
    private var requested = false
    private var launchedSettings: NSRunningApplication?
    private var opening: Task<Void, Never>?
    private var visit = SettingsVisit()
    private var openedAt: TimeInterval = 0

    func open(_ url: URL, granted: Bool) {
        close()
        let alreadyRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.systempreferences").isEmpty
        requested = !granted
        opening = Task { [weak self] in
            do {
                let app = try await NSWorkspace.shared.open(url, configuration: .init())
                guard !Task.isCancelled else { return }
                if !alreadyRunning, app.bundleIdentifier == "com.apple.systempreferences" {
                    self?.launchedSettings = app
                }
            } catch {
                if !Task.isCancelled { self?.close() }
            }
        }
        target = url
        openedAt = ProcessInfo.processInfo.systemUptime
        visit = SettingsVisit()
        guard !granted else { return }
        let report = PermissionReport.current
        guard url == report.screenRecording.settingsUrl || url == report.accessibility.settingsUrl else { return }
        let window = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: true)
        window.level = .floating
        window.isFloatingPanel = true
        window.hidesOnDeactivate = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.isMovableByWindowBackground = true
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let view = PermissionCard(screen: url == report.screenRecording.settingsUrl) { [weak self] in self?.dismissCard() }
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        window.contentView = host
        panel = window
    }

    func close() {
        opening?.cancel()
        opening = nil
        launchedSettings = nil
        target = nil
        lastWindow = nil
        dismissCard()
    }

    private func dismissCard() {
        panel?.orderOut(nil)
        panel = nil
    }

    private var lastWindow: CGRect?

    func refresh(_ report: PermissionReport) -> Bool {
        guard let target, let primary = NSScreen.screens.first else { return false }
        let granted = report.entries.contains { $0.settingsUrl == target && $0.granted }
        let settings = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.systempreferences").first
        let frames = settings.map { Self.settingsFrames(pid: $0.processIdentifier, top: primary.frame.maxY) } ?? []
        let rect = frames.first
        let action = visit.onGrant(requested: requested, granted: granted,
                                   launchedHere: launchedSettings != nil && launchedSettings == settings,
                                   windows: frames.count)
        if action != .wait {
            // Never quit an existing Settings session or one with multiple windows.
            if action == .closeAndReturn { _ = launchedSettings?.terminate() }
            close()
            if setupWindow?.isVisible == true { setupWindow?.bringForward() }
            return true
        }
        let elapsed = ProcessInfo.processInfo.systemUptime - openedAt
        if visit.finished(windowVisible: rect != nil, elapsed: elapsed) {
            close()
            if setupWindow?.isVisible == true { setupWindow?.bringForward() }
            return false
        }
        guard let panel, let rect, rect != lastWindow || !panel.isVisible else { return false }
        lastWindow = rect
        let screen = NSScreen.screens.first { screen in
            screen.frame.contains(CGPoint(x: rect.midX, y: rect.midY))
        } ?? primary
        let bounds = screen.visibleFrame
        panel.setFrame(HelperPlacement.frame(beside: rect, in: bounds), display: true)
        if !panel.isVisible { panel.orderFrontRegardless() }
        return false
    }

    // Window metadata only. Convert the window server's top-left origin into AppKit points.
    private static func settingsFrames(pid: pid_t, top: CGFloat) -> [CGRect] {
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] else { return [] }
        var frames: [CGRect] = []
        for info in windows where info[kCGWindowOwnerPID as String] as? pid_t == pid && info[kCGWindowLayer as String] as? Int == 0 {
            guard let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds), frame.width > 320 else { continue }
            frames.append(CGRect(x: frame.minX, y: top - frame.maxY, width: frame.width, height: frame.height))
        }
        return frames
    }
}

private struct PermissionCard: View {
    let screen: Bool
    let close: () -> Void
    @State private var shown = false
    @State private var added = false
    @State private var copied = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(screen ? "Screen Recording" : "Accessibility").bold()
                Spacer()
                Button("Close helper", systemImage: "xmark", action: close).labelStyle(.iconOnly).keyboardShortcut(.cancelAction)
            }
            HStack {
                Image(nsImage: AppMark.icon).resizable().frame(width: 56, height: 56)
                Text("FlyHigh").bold()
                Spacer()
                Image(systemName: added ? "checkmark" : "circle.grid.2x3.fill")
            }.padding(8).background(.thinMaterial, in: RoundedRectangle(cornerRadius: 14))
                .overlay { DragSource { withAnimation(reduced ? nil : .easeOut(duration: 0.30)) { added = true } } }
                .accessibilityElement(children: .ignore).accessibilityLabel("Drag FlyHigh into the permission list")
            if copied {
                Text("Click + in System Settings. Press ⇧⌘G, paste the path and press Return. Then turn on FlyHigh.")
            } else if added {
                Text("If FlyHigh is listed, turn on its switch in System Settings.")
            } else {
                Text(screen ? "Drag FlyHigh into Screen & System Audio Recording, then turn it on." : "Drag FlyHigh into Accessibility, then turn it on.")
            }
            Spacer(minLength: 0)
            Button("Copy app path to add without dragging") {
                NSPasteboard.general.clearContents()
                copied = NSPasteboard.general.setString(Bundle.main.bundlePath, forType: .string)
            }
        }.font(.system(size: 14)).padding(16).frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { SetupGlass() }.clipShape(RoundedRectangle(cornerRadius: 22))
            .offset(x: shown ? 0 : -28).opacity(shown ? 1 : 0)
            .onAppear { withAnimation(reduced ? nil : .easeOut(duration: 0.32)) { shown = true } }
    }
}

private struct DragSource: NSViewRepresentable {
    let dropped: () -> Void
    func makeNSView(context: Context) -> Source { Source() }
    func updateNSView(_ view: Source, context: Context) { view.dropped = dropped }

    final class Source: NSView, NSDraggingSource {
        var dropped: (() -> Void)?
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) {
            let item = NSDraggingItem(pasteboardWriter: Bundle.main.bundleURL as NSURL)
            item.setDraggingFrame(NSRect(x: 8, y: 8, width: 56, height: 56), contents: AppMark.icon)
            beginDraggingSession(with: [item], event: event, source: self)
        }
        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            context == .outsideApplication ? [.copy, .link, .generic] : []
        }
        func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            if !operation.isEmpty { dropped?() }
        }
    }
}
