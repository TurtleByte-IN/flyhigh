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
            let top = min(frame.maxY - 7, (screen?.frame.maxY ?? frame.maxY) - 42)
            anchor = CGPoint(x: frame.midX, y: top + 10)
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

/// Keep one native editor as the bar widens. A field editor can keep the width
/// it had when it became key, clipping a line after the bar has already expanded.
private struct CommandEditor: NSViewRepresentable {
    let bar: CommandPanel
    let font: NSFont

    final class Scroll: NSScrollView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { window.makeFirstResponder(documentView) }
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        let bar: CommandPanel
        init(_ bar: CommandPanel) { self.bar = bar }

        func textDidChange(_ notification: Notification) {
            guard let editor = notification.object as? NSTextView else { return }
            bar.draft = editor.string
        }

        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)):
                if NSApp.currentEvent?.modifierFlags.contains(.shift) == true {
                    textView.insertText("\n", replacementRange: textView.selectedRange())
                } else {
                    bar.run()
                }
            case #selector(NSResponder.cancelOperation(_:)): bar.show(.hidden)
            case #selector(NSResponder.insertTab(_:)): textView.window?.selectNextKeyView(nil)
            case #selector(NSResponder.insertBacktab(_:)): textView.window?.selectPreviousKeyView(nil)
            default: return false
            }
            return true
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(bar) }

    func makeNSView(context: Context) -> Scroll {
        let scroll = Scroll()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        let editor = NSTextView()
        editor.isRichText = false
        editor.drawsBackground = false
        editor.isHorizontallyResizable = false
        editor.isVerticallyResizable = true
        editor.autoresizingMask = [.width]
        editor.textContainer?.widthTracksTextView = true
        editor.textContainer?.lineFragmentPadding = 0
        editor.textContainerInset = .zero
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = 20
        paragraph.maximumLineHeight = 20
        editor.defaultParagraphStyle = paragraph
        editor.font = font
        editor.string = bar.draft
        editor.typingAttributes = [.font: font, .paragraphStyle: paragraph, .foregroundColor: NSColor.labelColor]
        editor.setAccessibilityLabel(String(localized: "Ask FlyHigh"))
        editor.delegate = context.coordinator
        scroll.documentView = editor
        return scroll
    }

    func updateNSView(_ scroll: Scroll, context: Context) {
        guard let editor = scroll.documentView as? NSTextView, editor.string != bar.draft else { return }
        editor.string = bar.draft
    }
}

private struct Pill: View {
    @Bindable var bar: CommandPanel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduced

    private var resize: Animation? {
        reduced ? nil : .timingCurve(0.2, 0.8, 0.2, 1, duration: 0.32)
    }

    var body: some View {
        VStack(spacing: 6) {
            switch bar.displayed {
            case .hidden: EmptyView()
            case .idle:
                HStack(spacing: 10) {
                    Button { bar.show(.typing) } label: {
                        Text("Ask FlyHigh").foregroundStyle(.secondary).padding(.leading, 2)
                            .frame(width: 188, height: 20, alignment: .leading).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    mic
                }
                .padding(6).padding(.leading, 6)
                .modifier(PillSurface())
            case .typing: composer
            case .listening(let phrase): listening(phrase)
            default:
                HStack(spacing: 6) {
                    Image("MenuBarQuill").resizable().scaledToFit().frame(width: 18, height: 18)
                        .foregroundStyle(scheme == .dark ? Color(red: 0.77, green: 0.81, blue: 1) : Color.current)
                        .accessibilityHidden(true)
                    controls
                }
                .padding(6).padding(.leading, compact ? 2 : 6)
                .frame(minWidth: compact ? 0 : ComposerLayout.narrow, maxWidth: ComposerLayout.wide, minHeight: 36)
                .fixedSize(horizontal: true, vertical: true)
                .modifier(PillSurface())
                status.font(.system(size: 11, weight: .semibold))
                    .padding(.horizontal, 12).frame(maxWidth: ComposerLayout.wide, minHeight: 28)
                    .fixedSize(horizontal: true, vertical: true)
                    .modifier(PillSurface(radius: 14))
            }
        }
        .font(.system(size: 13, weight: .semibold))
        .buttonStyle(PillButton())
        .foregroundStyle(scheme == .dark ? .white : Color(red: 0.09, green: 0.094, blue: 0.216))
        .contentTransition(.opacity)
        .padding(.horizontal, 20).padding(.top, 10).padding(.bottom, 18)
        .onGeometryChange(for: CGSize.self, of: { $0.size }) { bar.fit($0) }
        .scaleEffect(x: bar.revealed ? 1 : 0.68, y: bar.revealed ? 1 : 0.52, anchor: .top)
        .offset(y: bar.revealed ? 0 : -48)
        .opacity(bar.revealed ? 1 : 0)
        .onExitCommand { bar.toggle() }
    }

    private var compact: Bool {
        if case .working(_, true) = bar.displayed { return true }
        return false
    }

    private var composer: some View {
        let font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        let text = bar.draft as NSString
        let attributes: [NSAttributedString.Key: Any] = [.font: font]
        let layout = ComposerLayout(textWidth: text.size(withAttributes: attributes).width,
                                    lineBreak: bar.draft.contains(where: \.isNewline))
        let stack = layout.multiline
            ? AnyLayout(VStackLayout(alignment: .trailing, spacing: 4))
            : AnyLayout(HStackLayout(spacing: 10))
        let lines = layout.multiline ? wrappedLines(font: font) : 1
        return stack {
            CommandEditor(bar: bar, font: font)
                .overlay(alignment: .leading) {
                    if bar.draft.isEmpty { Text("Ask FlyHigh").foregroundStyle(.secondary).allowsHitTesting(false) }
                }
                .padding(.horizontal, 2)
                .frame(width: layout.multiline ? layout.width - 28 : layout.width - 82,
                       height: layout.editorHeight(lines: lines), alignment: .leading)
                .padding(.trailing, layout.multiline ? 10 : 0)
            HStack(spacing: 6) { mic; runButton }
        }
        .padding(.leading, 12).padding(.trailing, 6)
        .padding(.top, layout.multiline ? 8 : 6).padding(.bottom, 6)
        .frame(width: layout.width)
        .modifier(PillSurface(radius: layout.multiline ? 22 : 18, focused: true))
        .animation(resize, value: layout)
        .animation(resize, value: lines)
    }

    private func wrappedLines(font: NSFont) -> Int {
        // Measure the final empty line too; the editor scrolls beyond the visible eight.
        let text = (bar.draft.last?.isNewline == true ? bar.draft + "\u{200b}" : bar.draft) as NSString
        let advance = ("A" as NSString).size(withAttributes: [.font: font]).height
        let rect = text.boundingRect(with: CGSize(width: ComposerLayout.wide - 32, height: advance * 9),
                                     options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font])
        return Int((rect.height / advance).rounded())
    }

    private func listening(_ phrase: String) -> some View {
        VStack(spacing: -6) {
            Button { bar.run() } label: {
                Image("MenuBarQuill").resizable().scaledToFit().frame(width: 30, height: 30)
                    .foregroundStyle(.white).frame(width: 54, height: 54)
                    .background(.indigo.gradient, in: Circle())
                    .phaseAnimator(reduced ? [false] : [false, true]) { view, up in
                        view.offset(y: up ? -2 : 0)
                    } animation: { _ in .easeInOut(duration: 0.72) }
            }.buttonStyle(.plain).accessibilityLabel("Run").accessibilityValue(phrase)
            HStack(spacing: 2) {
                Text("Listening").font(.system(size: 11, weight: .semibold))
                Button("Cancel", systemImage: "stop.circle.fill") { bar.cancel() }
                    .labelStyle(.iconOnly).font(.system(size: 16)).keyboardShortcut(.cancelAction)
            }
            .frame(width: 88, height: 28).modifier(PillSurface(radius: 14))
        }.padding(.top, -7)
    }

    @ViewBuilder private var status: some View {
        HStack(spacing: 6) {
            switch bar.displayed {
            case .hidden, .idle, .typing, .listening: EmptyView()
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
            .labelStyle(.iconOnly).font(.system(size: 14)).disabled(bar.driver == nil)
            .help("Voice requires a connected listener.")
    }

    @ViewBuilder private var controls: some View {
        switch bar.displayed {
        case .hidden, .idle, .typing, .listening: EmptyView()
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
            cancel
            Button("Resume") { bar.driver?.resume() }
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
            cancel
            Button("Try again") { bar.run() }
        case .missingKey:
            Text("Provider key missing.")
            Spacer()
            Button("Open Settings") { bar.openModels?() }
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

private struct PillSurface: ViewModifier {
    var radius: CGFloat = 18
    var focused = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    func body(content: Content) -> some View {
        let dark = scheme == .dark
        let pane = dark ? Color(red: 0.125, green: 0.149, blue: 0.345) : Color(red: 0.91, green: 0.93, blue: 1)
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content.background {
            shape.fill(.ultraThinMaterial)
                .overlay(shape.fill(pane.opacity(contrast == .increased ? 1 : 0.78)))
                .overlay(shape.stroke(contrast == .increased ? Color.primary : .white.opacity(0.84), lineWidth: 1))
                .shadow(color: .indigo.opacity(0.23), radius: 7, y: 4)
        }.overlay {
            if focused { shape.inset(by: -1).stroke(Color.current, lineWidth: 2) }
        }
    }
}

private struct FlightAction: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.frame(width: 24, height: 24).foregroundStyle(.white)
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
        configuration.label.fixedSize().frame(minWidth: 24, minHeight: 24)
            .contentShape(Rectangle())
            .background(Color.primary.opacity(configuration.isPressed ? 0.16 : 0), in: Capsule())
            .opacity(enabled ? 1 : 0.6)
    }
}
