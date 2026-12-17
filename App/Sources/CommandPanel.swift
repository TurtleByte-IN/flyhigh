import SwiftUI

/// The loop owns authorization, expiry, and execution. The panel only presents its deadline.
@MainActor protocol CommandDriver: AnyObject {
    func submit(_ text: String)
    func listen()
    func pause()
    func resume()
    func cancel()
    func confirmNow()
}

private final class FloatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor @Observable final class CommandPanel {
    private let panel = FloatingPanel(
        contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true
    )
    var driver: (any CommandDriver)?
    var models: Models?
    var openModels: (() -> Void)?
    var draft = ""
    private(set) var state: CommandState = .hidden

    var canCompose: Bool {
        switch state {
        case .working, .paused, .confirm, .listening: false
        default: true
        }
    }

    var canResume: Bool {
        if case .paused = state { return true }
        return false
    }

    init() {
        panel.title = String(localized: "FlyHigh command bar")
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isReleasedWhenClosed = false
    }

    func toggle() {
        switch state {
        case .hidden: show(.idle)
        case .working: shrink()
        case .paused, .confirm: panel.orderFrontRegardless()
        case .listening: cancel()
        default: show(.hidden)
        }
    }

    func show(_ next: CommandState) {
        state = next
        guard next != .hidden else {
            panel.orderOut(nil)
            panel.contentView = nil
            draft = ""
            return
        }
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        guard let frame = screen?.visibleFrame else { return }
        let host = NSHostingView(rootView: Pill(bar: self).fixedSize())
        panel.contentView = host
        let size = host.fittingSize
        panel.setFrame(NSRect(x: frame.midX - size.width / 2, y: frame.maxY - size.height - 4,
                              width: size.width, height: size.height), display: true)
        if next == .typing {
            panel.makeKeyAndOrderFront(nil)
        } else {
            if panel.isKeyWindow { panel.orderOut(nil) }
            panel.orderFrontRegardless()
        }
    }

    func shrink() {
        var next = state
        next.shrink()
        show(next)
    }

    func cancel() {
        driver?.cancel()
        draft = ""
        show(.idle)
    }

    func run() {
        if case .listening(let phrase) = state { draft = phrase }
        guard !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { show(.typing); return }
        guard let driver else {
            Task {
                await models?.perform(.load)
                guard state == .typing || !draft.isEmpty && canCompose else { return }
                if let models, case .empty = models.status, models.settings.choice.providerID != .local {
                    show(.missingKey)
                } else {
                    show(.error(String(localized: "Task control isn’t connected yet.")))
                }
            }
            return
        }
        driver.submit(draft)
    }
}

private struct Pill: View {
    @Bindable var bar: CommandPanel
    @FocusState private var typing: Bool
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 10) {
                Image("MenuBarQuill").resizable().scaledToFit().frame(width: 20, height: 20)
                    .foregroundStyle(Color(red: 0.67, green: 0.67, blue: 1)).accessibilityHidden(true)
                controls
            }
            .font(.custom("AvenirNext-Medium", size: 14))
            .padding(.horizontal, 12).padding(.vertical, 6)
            .buttonStyle(PillButton())
            .modifier(PillSurface(contrast: contrast))
            if case .working(let status, false) = bar.state, !status.isEmpty {
                Text(status).font(.system(size: 13)).frame(maxWidth: 480).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12).padding(.vertical, 4).modifier(PillSurface(contrast: contrast))
            }
        }
        .foregroundStyle(.white).padding(8)
        .environment(\.colorScheme, .dark)
        .onExitCommand { bar.toggle() }
    }

    private var close: some View {
        Button("Hide command bar", systemImage: "xmark") { bar.show(.hidden) }.labelStyle(.iconOnly)
    }

    private var mic: some View {
        Button("Listen", systemImage: "mic") { bar.driver?.listen() }
            .labelStyle(.iconOnly).disabled(bar.driver == nil).help("Voice requires a connected listener.")
    }

    @ViewBuilder private var controls: some View {
        switch bar.state {
        case .hidden: EmptyView()
        case .idle:
            Button("Type a command") { bar.show(.typing) }
            mic
            close
        case .typing:
            Text("Type")
            TextField("Command", text: $bar.draft).textFieldStyle(.plain).frame(width: 260)
                .focused($typing).onAppear { typing = true }.onSubmit { bar.run() }
            Button("Run") { bar.run() }
            mic
            close
        case .listening(let text):
            Label("Listening", systemImage: "waveform")
            message(text)
            Button("Run") { bar.run() }
            cancel
        case .working(_, true):
            Button("Expand", systemImage: "waveform") { bar.shrink() }
        case .working(_, false):
            Text("Working")
            Button("Shrink") { bar.shrink() }
            Button("Pause") { bar.driver?.pause() }
        case .paused:
            Text("You took over")
            Button("Resume") { bar.driver?.resume() }
            cancel
        case .confirm(let prompt, _):
            message(prompt)
            TimelineView(.periodic(from: .now, by: 0.2)) { _ in
                let seconds = bar.state.seconds(at: .now)
                Text("\(seconds)s").monospacedDigit().frame(minWidth: 32)
                    .accessibilityLabel("\(seconds) seconds remaining")
            }
            cancel
            Button("Now") { bar.driver?.confirmNow() }
        case .finished(let result):
            Image(systemName: "checkmark").accessibilityLabel("Finished")
            message(result)
            close
        case .error(let problem):
            message(problem)
            Button("Try again") { bar.run() }
            cancel
        case .missingKey:
            Text("Provider key missing.")
            Button("Add a key") { bar.openModels?() }
            close
        }
    }

    private var cancel: some View { Button("Cancel") { bar.cancel() }.keyboardShortcut(.cancelAction) }
    private func message(_ text: String) -> some View {
        Text(text).frame(maxWidth: 360).fixedSize(horizontal: false, vertical: true)
    }
}

private struct PillSurface: ViewModifier {
    let contrast: ColorSchemeContrast
    func body(content: Content) -> some View {
        content.background(Color(red: 0.098, green: 0.106, blue: 0.125), in: Capsule())
            .overlay(Capsule().stroke(.white.opacity(contrast == .increased ? 1 : 0.38)))
            .shadow(color: .black.opacity(0.22), radius: 5, y: 3)
    }
}

private struct PillButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.fixedSize().padding(.horizontal, 9).padding(.vertical, 4)
            .background(.white.opacity(configuration.isPressed ? 0.3 : 0.14), in: Capsule())
            .opacity(enabled ? 1 : 0.6)
    }
}
