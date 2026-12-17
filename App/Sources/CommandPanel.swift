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
    private(set) var displayed: CommandState = .idle
    private(set) var revealed = false
    private var anchor = CGPoint.zero

    fileprivate func fit(_ size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        let frame = CGRect(x: anchor.x - size.width / 2, y: anchor.y - size.height,
                           width: size.width, height: size.height)
        if panel.frame != frame { panel.setFrame(frame, display: false) }
    }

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
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if next == .hidden {
            guard state != .hidden else { return }
            state = .hidden
            panel.ignoresMouseEvents = true
            withAnimation(reduced ? nil : .easeIn(duration: 0.24)) {
                revealed = false
            } completion: { [weak self] in
                guard let self, state == .hidden else { return }
                panel.orderOut(nil)
                panel.contentView = nil
                draft = ""
            }
            return
        }
        if state == .hidden {
            let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
            guard let frame = screen?.visibleFrame else { return }
            anchor = CGPoint(x: frame.midX, y: frame.maxY)
        }
        state = next
        panel.ignoresMouseEvents = false
        if panel.contentView == nil || !panel.isVisible {
            displayed = next
            let host = NSHostingView(rootView: Pill(bar: self).fixedSize())
            let size = host.fittingSize
            host.sizingOptions = []
            panel.contentView = host
            fit(size)
            host.layoutSubtreeIfNeeded()
        } else {
            withAnimation(reduced ? nil : .timingCurve(0.2, 0.8, 0.2, 1, duration: 0.32)) { displayed = next }
        }
        if next == .typing {
            panel.makeKeyAndOrderFront(nil)
        } else {
            if panel.isKeyWindow { panel.orderOut(nil) }
            panel.orderFrontRegardless()
        }
        withAnimation(reduced ? nil : .timingCurve(0.2, 0.8, 0.2, 1, duration: 0.4)) { revealed = true }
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
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduced

    private var compact: Bool {
        if case .working(_, true) = bar.displayed { return true }
        return false
    }

    var body: some View {
        VStack(spacing: 26) {
            HStack(spacing: 10) {
                Image("MenuBarQuill").resizable().scaledToFit().frame(width: 34, height: 34)
                    .foregroundStyle(scheme == .dark ? Color(red: 0.77, green: 0.81, blue: 1) : Color.current)
                    .accessibilityHidden(true)
                controls
            }
            .font(.system(size: 18, weight: .medium))
            .padding(.leading, 20).padding(.trailing, 10).padding(.vertical, 10)
            .frame(width: compact ? 288 : 640).frame(minHeight: 68)
            .buttonStyle(PillButton())
            .modifier(PillSurface(tab: true))
            .animation(reduced ? nil : .timingCurve(0.2, 0.8, 0.2, 1, duration: 0.4), value: compact)
            status.font(.system(size: 14, weight: .medium))
                .padding(.horizontal, 15).padding(.vertical, 6).frame(minHeight: 36)
                .modifier(PillSurface(tab: false))
                .frame(maxWidth: compact ? 288 : 640)
        }
        .foregroundStyle(scheme == .dark ? .white : Color(red: 0.09, green: 0.094, blue: 0.216))
        .contentTransition(.opacity)
        .padding(.horizontal, 20).padding(.top, 10).padding(.bottom, 18)
        .onGeometryChange(for: CGSize.self, of: { $0.size }) { bar.fit($0) }
        .scaleEffect(x: bar.revealed ? 1 : 0.68, y: bar.revealed ? 1 : 0.52, anchor: .top)
        .offset(y: bar.revealed ? 0 : -48)
        .opacity(bar.revealed ? 1 : 0)
        .onExitCommand { bar.toggle() }
    }

    @ViewBuilder private var status: some View {
        HStack(spacing: 8) {
            switch bar.displayed {
            case .hidden: EmptyView()
            case .idle: Label("FlyHigh ready", systemImage: "circle.fill")
            case .typing: Label("Type a command", systemImage: "circle.fill")
            case .listening: Label("Listening", systemImage: "mic")
            case .working(let text, _):
                if reduced { Image(systemName: "clock") } else { ProgressView().controlSize(.small) }
                if text.isEmpty { Text("Working") } else { Text(text) }
            case .paused(let text):
                if text.isEmpty { Label("FlyHigh paused", systemImage: "pause") } else { Text(text) }
            case .confirm: Label("Waiting for confirmation", systemImage: "clock")
            case .finished: Label("Finished", systemImage: "checkmark")
            case .error: Label("Command failed", systemImage: "exclamationmark.triangle")
            case .missingKey: Label("No account connected", systemImage: "key")
            }
        }.fixedSize(horizontal: false, vertical: true)
    }

    private var close: some View {
        Button("Hide command bar", systemImage: "xmark") { bar.show(.hidden) }.labelStyle(.iconOnly)
    }

    private var mic: some View {
        Button("Listen", systemImage: "mic") { bar.driver?.listen() }
            .labelStyle(.iconOnly).disabled(bar.driver == nil).help("Voice requires a connected listener.")
    }

    @ViewBuilder private var controls: some View {
        switch bar.displayed {
        case .hidden: EmptyView()
        case .idle:
            Button { bar.show(.typing) } label: {
                Text("Ask FlyHigh…").foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }.buttonStyle(.plain)
            mic
            runButton
        case .typing:
            TextField("Ask FlyHigh…", text: $bar.draft).textFieldStyle(.plain)
                .focused($typing).onAppear { typing = true }.onSubmit { bar.run() }
            mic
            runButton
        case .listening(let text):
            Image(systemName: "waveform").symbolEffect(.variableColor.iterative, options: .repeating, isActive: !reduced)
                .accessibilityLabel("Listening")
            message(text)
            cancel
            runButton
        case .working(_, true):
            Text("Working…")
            Spacer()
            pause
            Button("Expand", systemImage: "arrow.up.left.and.arrow.down.right") { bar.shrink() }
                .labelStyle(.iconOnly).buttonStyle(FlightAction())
        case .working(_, false):
            Text("Working…")
            Spacer()
            Button("Shrink", systemImage: "arrow.down.right.and.arrow.up.left") { bar.shrink() }.labelStyle(.iconOnly)
            pause
            cancel
        case .paused:
            Text("You took over")
            Spacer()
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
            Spacer()
            Button("Add a key") { bar.openModels?() }
            close
        }
    }

    private var pause: some View {
        Button("Pause", systemImage: "pause.fill") { bar.driver?.pause() }.labelStyle(.iconOnly)
    }

    private var runButton: some View {
        Button("Run", systemImage: "paperplane.fill") { bar.run() }
            .labelStyle(.iconOnly).buttonStyle(FlightAction())
    }

    private var cancel: some View { Button("Cancel") { bar.cancel() }.keyboardShortcut(.cancelAction) }
    private func message(_ text: String) -> some View {
        Text(text).frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
    }
}

private struct GlassOutline: Shape {
    let tab: Bool
    func path(in rect: CGRect) -> Path {
        var outline = Path(roundedRect: rect, cornerRadius: min(36, rect.height / 2))
        if tab {
            let x = rect.midX, y = rect.maxY
            var lip = Path()
            lip.move(to: CGPoint(x: x - 46, y: y))
            lip.addCurve(to: CGPoint(x: x, y: y + 14), control1: CGPoint(x: x - 23, y: y), control2: CGPoint(x: x - 21, y: y + 14))
            lip.addCurve(to: CGPoint(x: x + 46, y: y), control1: CGPoint(x: x + 21, y: y + 14), control2: CGPoint(x: x + 23, y: y))
            lip.closeSubpath()
            outline = outline.union(lip)
        }
        return outline
    }
}

private struct PillSurface: ViewModifier {
    let tab: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    func body(content: Content) -> some View {
        let dark = scheme == .dark
        let pane = dark ? Color(red: 0.125, green: 0.149, blue: 0.345) : Color(red: 0.91, green: 0.93, blue: 1)
        let shape = GlassOutline(tab: tab)
        content.background {
            shape.fill(.ultraThinMaterial)
                .overlay(shape.fill(pane.opacity(contrast == .increased ? 1 : (tab ? 0.78 : 0.84))))
                .overlay(shape.stroke(contrast == .increased ? Color.primary : .white.opacity(0.84), lineWidth: 1.2))
                .shadow(color: .indigo.opacity(0.23), radius: tab ? 14 : 7, y: 5)
        }.overlay(alignment: .bottom) {
            if tab {
                Image(systemName: "chevron.compact.down").font(.system(size: 16, weight: .medium))
                    .opacity(0.65).offset(y: 11).accessibilityHidden(true)
            }
        }
    }
}

private struct FlightAction: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.frame(width: 48, height: 48).foregroundStyle(.white)
            .background(LinearGradient(colors: [.indigo, .current, Color(red: 0.19, green: 0.15, blue: 0.55)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing), in: Circle())
            .overlay(Circle().stroke(.white.opacity(0.65)))
            .shadow(color: .indigo.opacity(0.33), radius: 3, y: 2)
            .opacity(configuration.isPressed ? 0.72 : 1)
    }
}

private struct PillButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.fixedSize().padding(.horizontal, 9).frame(minWidth: 36, minHeight: 36)
            .background(Color.primary.opacity(configuration.isPressed ? 0.16 : 0.04), in: Capsule())
            .opacity(enabled ? 1 : 0.6)
    }
}
