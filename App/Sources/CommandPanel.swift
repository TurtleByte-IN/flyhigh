import SwiftUI
import QuartzCore
import Clocks

/// The loop owns authorization, expiry, and execution. The panel only presents its deadline.
@MainActor protocol CommandDriver: AnyObject {
    /// The command field opened: get ready, so the first turn does not wait for it.
    func warmUp()
    /// The bar was hidden with no task running.
    func standDown()
    func submit(_ text: String)
    func listen()
    /// Run, while listening: the spoken request is over.
    func finishSpeaking()
    /// The last task, or the last try to listen, was spoken rather than typed.
    var lastAskedBySpeech: Bool { get }
    func pause()
    func resume()
    func cancel()
    func confirmNow()
}

private final class FloatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    /// The person clicked elsewhere, or another window took the keyboard.
    var onResignKey: (() -> Void)?

    override func resignKey() {
        super.resignKey()
        onResignKey?()
    }

    private var link: CADisplayLink?
    private var update: ((Double) -> Void)?
    /// When the frame being prepared will be on the display, in `CACurrentMediaTime` seconds.
    private(set) var frameTime: CFTimeInterval = 0

    func animate(duration: Double, update: @escaping (Double) -> Void) {
        link?.invalidate()
        link = nil
        self.update = nil
        guard let contentView, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            frameTime = CACurrentMediaTime()
            update(1)
            return
        }
        let start = CACurrentMediaTime()
        self.update = { [weak self] time in
            let fraction = min(1, max(0, (time - start) / duration))
            if fraction == 1 {
                self?.link?.invalidate()
                self?.link = nil
                self?.update = nil
            }
            update(fraction)
        }
        let timer = contentView.displayLink(target: self, selector: #selector(tick(_:)))
        link = timer
        timer.add(to: .main, forMode: .common)
    }

    @objc private func tick(_ timer: CADisplayLink) {
        frameTime = timer.targetTimestamp
        update?(timer.targetTimestamp)
    }
}

@MainActor @Observable final class CommandPanel {
    private let panel = FloatingPanel(
        contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true
    )
    var driver: (any CommandDriver)?
    var models: Models?
    var openModels: (() -> Void)?
    /// Whether a listener is connected: the microphone button does nothing without one.
    var canListen = false
    var draft = ""
    private(set) var state: CommandState = .hidden
    private(set) var displayed: CommandState = .hidden
    private(set) var voice: VoiceQueue?
    @ObservationIgnored private var receiptTimer: Task<Void, Never>?

    /// The loop owns the microphone and quiet period. Only the acknowledgements expire here.
    func showVoiceQueue(current: String?, waiting: [String], corrected: Bool = false, listening: Bool = true) {
        guard listening || current != nil || !waiting.isEmpty else {
            clearVoice()
            return
        }
        var snapshot = voice ?? VoiceQueue()
        let added = waiting.count > snapshot.waiting.count
        snapshot.update(current: current, waiting: waiting, corrected: corrected)
        voice = snapshot
        if listening || !waiting.isEmpty { leaving?.cancel() }
        guard added || corrected else { return }
        receiptTimer?.cancel()
        receiptTimer = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(corrected ? 1800 : 1200))
            guard !Task.isCancelled else { return }
            self?.voice?.receipt = nil
        }
    }

    private func clearVoice() {
        receiptTimer?.cancel()
        receiptTimer = nil
        voice = nil
    }
    private(set) var reveal: CGFloat = 0
    private(set) var editorWidth = ComposerLayout.narrow
    private var targetWidth = ComposerLayout.narrow
    private var anchor = CGPoint.zero
    fileprivate private(set) var availableHeight: CGFloat = 0
    /// The size the bar's view last asked for: a kept view is fitted to it when it opens again.
    @ObservationIgnored private var contentSize = CGSize.zero
    /// The field of the view built for typing, while there is one.
    @ObservationIgnored fileprivate weak var editor: NSTextView?
    /// Takes a result away once it has been on screen for `BarPresence.readingTime`.
    private var leaving: Task<Void, Never>?

    // No key typed for the bar is lost (FLY-55). The feather menu sends "Type a command" only
    // after it has flashed the item and faded, and the keyboard then went back to the app in
    // front until the bar asked for it. So the bar takes the keyboard while that item is
    // highlighted, and holds the keys that reach it before its editor does: those typed while
    // the menu closes, and those typed before SwiftUI has put the editor in. They are put in,
    // in order, once the editor has the keyboard.
    @ObservationIgnored private var heldKeys: [NSEvent] = []
    @ObservationIgnored private var releasing = false
    @ObservationIgnored private var replaying = false
    @ObservationIgnored private var preparing = false
    @ObservationIgnored private var preparedHidden = false

    /// "Type a command" is highlighted in the feather menu: take the keyboard now, while the
    /// menu still has it. A hidden bar stays transparent until it is shown.
    func prepareForTyping() {
        guard state != .typing, !panel.isKeyWindow else { return }
        if !panel.isVisible {
            panel.alphaValue = reveal
            preparedHidden = true
        }
        panel.makeKeyAndOrderFront(nil)
        preparing = true
    }

    /// The menu closed without "Type a command": give the keyboard back to the app in front.
    func cancelTypingPreparation() {
        guard preparing else { return }
        preparing = false
        heldKeys.removeAll()
        guard state != .typing, panel.isKeyWindow else { return }
        panel.orderOut(nil)
        if state != .hidden { panel.orderFrontRegardless() }
        preparedHidden = false
    }

    private var editorHasKeyboard: Bool { panel.firstResponder is NSTextView }

    /// Whether the event goes on to the app: false when it is held for the editor.
    private func passes(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, !replaying, state == .typing || preparing, event.window === panel,
              !editorHasKeyboard || !heldKeys.isEmpty else { return true }
        heldKeys.append(event)
        releaseHeldKeys()
        return false
    }

    /// Puts the held keys in once the editor has the keyboard. From inside a SwiftUI update or
    /// an event monitor it waits for the next turn of the main loop, which typing must not
    /// reenter; `now` puts them in at once.
    fileprivate func releaseHeldKeys(now: Bool = false) {
        guard !heldKeys.isEmpty else { return }
        guard now else {
            guard !releasing else { return }
            releasing = true
            DispatchQueue.main.async { [self] in
                releasing = false
                releaseHeldKeys(now: true)
            }
            return
        }
        guard state == .typing, panel.isKeyWindow, editorHasKeyboard else { return }
        let keys = heldKeys
        heldKeys.removeAll()
        replaying = true
        for key in keys { NSApp.sendEvent(key) }
        replaying = false
    }

    fileprivate func fit(_ size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        contentSize = size
        let frame = CGRect(x: anchor.x - size.width / 2, y: anchor.y - size.height,
                           width: size.width, height: size.height)
        if panel.frame != frame { panel.setFrame(frame, display: false) }
    }

    fileprivate func widen(to width: CGFloat) {
        guard width != targetWidth, state == .typing else { return }
        targetWidth = width
        move(duration: 0.32)
    }

    // Drive the live host on display ticks. A SwiftUI transition alone can be
    // coalesced into its first layout or clipped by the old panel bounds.
    private func move(duration: Double) {
        let from = reveal, width = editorWidth
        let hiding = state == .hidden
        panel.animate(duration: duration) { [weak self] t in
            guard let self else { return }
            let p = BarMotion.progress(t, hiding: hiding)
            reveal = from + ((hiding ? 0 : 1) - from) * p
            editorWidth = width + (targetWidth - width) * p
            panel.alphaValue = reveal
            if !hiding {
                let shown = BarTiming.instant(mediaTime: panel.frameTime)
                BarTiming.note(.firstFrame, at: shown)
                if t == 1 { BarTiming.drawn(at: shown) }
            }
            if hiding && t == 1 {
                panel.orderOut(nil)
                // The bar stays built, ready for typing but without the keyboard: the next
                // opening only lays it out where it opens (FLY-65). The draft stays too: text
                // typed but not sent is there when the bar opens again.
                panel.makeFirstResponder(nil)
                displayed = .typing
                editorWidth = ComposerLayout.narrow
                targetWidth = ComposerLayout.narrow
                panel.contentView?.layoutSubtreeIfNeeded()
            }
        }
    }

    var canCompose: Bool {
        switch state {
        case .working, .paused, .confirm, .confirmSend, .listening: false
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
        // The panel lives as long as the app, so the monitor is never removed.
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            MainActor.assumeIsolated { self?.passes(event) ?? true } ? event : nil
        }
        panel.onResignKey = { [weak self] in
            guard let self, BarPresence.hidesWhenLeft(state) else { return }
            show(.hidden)
        }
    }

    /// Builds the bar for typing right after launch, unseen and without the keyboard, so the
    /// first opening finds it ready as every later one does (FLY-65).
    func prepareFirstOpening() {
        guard state == .hidden, panel.contentView == nil else { return }
        displayed = .typing
        build()
        panel.contentView?.layoutSubtreeIfNeeded()
    }

    private func build() {
        let host = NSHostingView(rootView: Pill(bar: self).fixedSize())
        let size = host.fittingSize
        host.sizingOptions = []
        panel.contentView = host
        fit(size)
    }

    func toggle() {
        switch state {
        case .hidden: show(.typing)
        case .working: shrink()
        case .paused, .confirm, .confirmSend: panel.orderFrontRegardless()
        case .listening: cancel()
        default: show(.hidden)
        }
    }

    /// Shows `next`. `briefly`: a result that goes by itself after `BarPresence.readingTime`;
    /// anything else stays until the person or the task moves the bar on.
    func show(_ next: CommandState, briefly: Bool = false) {
        leaving?.cancel()
        leaving = nil
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if next == .typing || next == .hidden { clearVoice() }
        if next == .hidden {
            guard state != .hidden else { return }
            state = .hidden
            BarTiming.abandon()
            heldKeys.removeAll()
            panel.ignoresMouseEvents = true
            move(duration: 0.24)
            driver?.standDown()
            return
        }
        let appearing = state == .hidden
        if state == .hidden {
            let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
            guard let frame = screen?.visibleFrame else { return }
            let top = min(frame.maxY - 7, (screen?.frame.maxY ?? frame.maxY) - 42)
            anchor = CGPoint(x: frame.midX, y: top + 10)
            availableHeight = anchor.y - frame.minY
        }
        state = next
        if next == .typing {
            // After the bar is on screen: making the task loop the first time takes a moment,
            // and the bar must not wait for it.
            Task { @MainActor [weak self] in
                guard let self, state == .typing else { return }
                driver?.warmUp()
            }
        }
        preparing = false
        panel.ignoresMouseEvents = false
        let rebuild = panel.contentView == nil || !panel.isVisible || preparedHidden
        preparedHidden = false
        if next == .typing, rebuild {
            // Take the keyboard before building the bar, which takes a frame or two the first
            // time: keys typed meanwhile went to the app in front (FLY-55). Still transparent.
            panel.alphaValue = reveal
            panel.makeKeyAndOrderFront(nil)
            BarTiming.note(.windowKey)
        }
        if rebuild {
            panel.alphaValue = reveal
            if let host = panel.contentView, displayed == next, next == .typing, let editor {
                // Built and kept since the bar last hid or FlyHigh started: laid out where it
                // opens now, and given what a new field starts with.
                host.layoutSubtreeIfNeeded()
                fit(contentSize)
                targetWidth = ComposerLayout(draft: draft).width
                editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
                editor.enclosingScrollView?.contentView.scroll(to: .zero)
                panel.makeFirstResponder(editor)
            } else {
                displayed = next
                build()
            }
            panel.contentView?.layoutSubtreeIfNeeded()
            BarTiming.note(.viewBuilt)
        } else {
            withAnimation(reduced ? nil : .timingCurve(0.2, 0.8, 0.2, 1, duration: 0.32)) { displayed = next }
        }
        if next == .typing {
            panel.makeKeyAndOrderFront(nil)
            releaseHeldKeys(now: true)
        } else {
            heldKeys.removeAll()
            if panel.isKeyWindow { panel.orderOut(nil) }
            panel.orderFrontRegardless()
        }
        if appearing {
            move(duration: 0.4)
            BarTiming.note(.shown)
            if next == .typing, panel.isKeyWindow, editorHasKeyboard { BarTiming.note(.takesKeys) }
        }
        if briefly, voice == nil {
            leaving = Task { @MainActor [weak self] in
                try? await Task.sleep(for: BarPresence.readingTime)
                guard let self, !Task.isCancelled, state == next else { return }
                show(.hidden)
            }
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
        show(.hidden)
    }

    func run() {
        if case .listening = state, let driver {
            driver.finishSpeaking()
            return
        }
        // Try again, after a task that was spoken: listen again.
        if case .error = state, let driver, driver.lastAskedBySpeech {
            driver.listen()
            return
        }
        guard !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { show(.typing); return }
        guard let driver else {
            Task {
                await models?.perform(.load)
                guard state == .typing || !draft.isEmpty && canCompose else { return }
                if let models, !models.ready, models.settings.choice.providerID != .local {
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

private extension ComposerLayout {
    @MainActor static let font = NSFont.systemFont(ofSize: 13, weight: .semibold)

    /// The layout the field takes for `draft`.
    @MainActor init(draft: String) {
        self.init(textWidth: (draft as NSString).size(withAttributes: [.font: Self.font]).width,
                  lineBreak: draft.contains(where: \.isNewline))
    }
}

/// Keep one native editor as the bar widens. A field editor can keep the width
/// it had when it became key, clipping a line after the bar has already expanded.
private struct CommandEditor: NSViewRepresentable {
    let bar: CommandPanel
    let font: NSFont

    final class Scroll: NSScrollView {
        weak var bar: CommandPanel?

        /// Built while the bar is hidden, the field waits for the bar to open to take the keyboard.
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window, bar?.state != .hidden, window.makeFirstResponder(documentView) {
                BarTiming.note(.takesKeys)
                bar?.releaseHeldKeys()
            }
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
            case #selector(NSResponder.cancelOperation(_:)):
                switch BarPresence.escape(draft: bar.draft) {
                case .clear: bar.draft = ""
                case .hide: bar.show(.hidden)
                }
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
        scroll.bar = bar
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
        bar.editor = editor
        return scroll
    }

    func updateNSView(_ scroll: Scroll, context: Context) {
        guard let editor = scroll.documentView as? NSTextView, editor.string != bar.draft else { return }
        editor.string = bar.draft
    }
}

/// The host asks for an ideal size. Capping the reported width alone leaves
/// the height measured at the unwrapped width. Propose the actual width first.
private struct TaskRow: Layout {
    let maximumHeight: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let row = subviews[0]
        let width = min(row.sizeThatFits(.unspecified).width, ComposerLayout.wide)
        return row.sizeThatFits(ProposedViewSize(width: width, height: maximumHeight))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

private struct Pill: View {
    @Bindable var bar: CommandPanel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var multilineAnswer = false

    // Reserve window padding, the gap and the other row's minimum height.
    private var rowHeight: CGFloat { max(36, bar.availableHeight - 28 - 6 - 28) }

    private var resize: Animation? {
        reduced ? nil : .timingCurve(0.2, 0.8, 0.2, 1, duration: 0.32)
    }

    var body: some View {
        VStack(spacing: 6) {
            switch bar.displayed {
            case .hidden: EmptyView()
            case .typing: composer
            case .confirmSend(let recipient):
                voicePane(bar.voice ?? VoiceQueue(), sending: true) {
                    message(recipient.map { String(localized: "Send to \($0)?") } ?? String(localized: "Send this message?"))
                    cancel
                    Button("Send") { bar.driver?.confirmNow() }
                }
            case _ where bar.voice != nil:
                if let voice = bar.voice { spoken(voice) }
            case .listening(let phrase): listening(phrase)
            default:
                TaskRow(maximumHeight: rowHeight) {
                    HStack(spacing: 6) {
                        Image("MenuBarQuill").resizable().scaledToFit().frame(width: 18, height: 18)
                            .foregroundStyle(scheme == .dark ? Color(red: 0.77, green: 0.81, blue: 1) : Color.current)
                            .accessibilityHidden(true)
                        controls
                    }
                    .padding(6).padding(.leading, compact ? 2 : 6)
                    .frame(minWidth: compact ? 0 : ComposerLayout.narrow, minHeight: 36)
                }
                .modifier(PillSurface())
                TaskRow(maximumHeight: rowHeight - 8) {
                    status.font(.system(size: 11, weight: .semibold))
                        .padding(.horizontal, 12).padding(.vertical, 7).frame(minHeight: 28)
                }
                .modifier(PillSurface(radius: 14))
            }
        }
        .font(.system(size: 13, weight: .semibold))
        .buttonStyle(PillButton())
        .foregroundStyle(scheme == .dark ? .white : Color(red: 0.09, green: 0.094, blue: 0.216))
        .contentTransition(.opacity)
        .padding(.horizontal, 20).padding(.top, 10).padding(.bottom, 18)
        .onGeometryChange(for: CGSize.self, of: { $0.size }) { bar.fit($0) }
        .scaleEffect(x: 0.68 + 0.32 * bar.reveal, y: 0.52 + 0.48 * bar.reveal, anchor: .top)
        .offset(y: -48 * (1 - bar.reveal))
        .onExitCommand { bar.toggle() }
    }

    private var placeholderColor: Color {
        scheme == .dark ? Color(red: 0.94, green: 0.945, blue: 1) : Color(red: 0.188, green: 0.2, blue: 0.341)
    }

    private var compact: Bool {
        if case .working(_, true) = bar.displayed { return true }
        return false
    }

    private var composer: some View {
        let font = ComposerLayout.font
        let layout = ComposerLayout(draft: bar.draft)
        let stack = layout.multiline
            ? AnyLayout(VStackLayout(alignment: .trailing, spacing: 4))
            : AnyLayout(HStackLayout(spacing: 10))
        let lines = layout.multiline ? wrappedLines(font: font) : 1
        return stack {
            CommandEditor(bar: bar, font: font)
                .overlay(alignment: .leading) {
                    if bar.draft.isEmpty { Text("Ask FlyHigh").foregroundStyle(placeholderColor).allowsHitTesting(false) }
                }
                .padding(.horizontal, 2)
                .frame(width: bar.editorWidth - (layout.multiline ? 28 : 82),
                       height: layout.editorHeight(lines: lines), alignment: .leading)
                .padding(.trailing, layout.multiline ? 10 : 0)
            HStack(spacing: 6) { mic; runButton }
        }
        .padding(.leading, 12).padding(.trailing, 6)
        .padding(.top, layout.multiline ? 8 : 6).padding(.bottom, 6)
        .frame(width: bar.editorWidth)
        .onChange(of: layout.width, initial: true) { _, width in bar.widen(to: width) }
        .modifier(PillSurface(radius: layout.multiline ? 22 : 18, focused: true))
        .animation(resize, value: layout.multiline)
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

    private var accent: Color {
        scheme == .dark ? Color(red: 0.77, green: 0.81, blue: 1) : .current
    }

    private var stopVoice: some View {
        Button("Stop and clear all", systemImage: "stop.fill") { bar.cancel() }
            .labelStyle(.iconOnly).buttonStyle(FlightAction())
    }

    @ViewBuilder private func spoken(_ voice: VoiceQueue) -> some View {
        if case .listening = bar.displayed, voice.current == nil, voice.waiting.isEmpty {
            HStack(spacing: 8) {
                Circle().fill(accent).frame(width: 6, height: 6)
                Text(voice.isQuiet ? "Still listening" : "Listening").font(.system(size: 11, weight: .semibold))
                Spacer(minLength: 0)
                stopVoice
            }
            .padding(.leading, 12).padding(.trailing, 6).frame(width: 156, height: 36)
            .modifier(PillSurface())
        } else {
            voicePane(voice) {
                if let label = voice.lastCommand { message(label) }
                switch bar.displayed {
                case .working, .listening:
                    if !compact { shrinkButton }
                    pause
                    if compact { expandButton }
                case .paused: Button("Resume") { bar.driver?.resume() }
                case .confirm: countdown; nowButton
                case .error: Button("Try again") { bar.run() }
                case .missingKey: Button("Add key") { bar.openModels?() }
                default: EmptyView()
                }
                stopVoice
            }
        }
    }

    private func voicePane<Line: View>(_ voice: VoiceQueue, sending: Bool = false,
                                      @ViewBuilder line: () -> Line) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image("MenuBarQuill").resizable().scaledToFit().frame(width: 18, height: 18)
                    .foregroundStyle(accent).accessibilityHidden(true)
                line()
            }.frame(minHeight: 24)
            VStack(alignment: .leading, spacing: 2) {
                if !sending {
                    voiceDetail(voice).padding(.top, 2).padding(.bottom, 4)
                }
                if !voice.waiting.isEmpty {
                    Divider().padding(.vertical, 4)
                    HStack {
                        Text("Up next · \(voice.waiting.count)")
                        Spacer()
                        if voice.receipt == .queued { Label("Queued", systemImage: "checkmark") }
                    }.foregroundStyle(accent)
                    ForEach(voice.waiting.indices, id: \.self) { index in
                        let received = voice.receipt == .queued && index == voice.waiting.count - 1
                        HStack(alignment: .firstTextBaseline, spacing: 0) {
                            Text("\(index + 1)").monospacedDigit().foregroundStyle(accent)
                                .frame(minWidth: 18, alignment: .leading)
                            Text(voice.waiting[index]).font(.system(size: 12, weight: received ? .semibold : .medium))
                                .foregroundStyle(received ? accent : Color.secondary)
                        }.padding(.vertical, 3)
                    }
                }
            }
            .font(.system(size: 11, weight: .semibold))
            .padding(.leading, 24).padding(.trailing, 6)
        }
        .padding(6).padding(.leading, 6)
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: sending ? ComposerLayout.wide : compact ? 264 : voiceWidth(voice), alignment: .leading)
        .modifier(PillSurface())
    }

    private func voiceWidth(_ voice: VoiceQueue) -> CGFloat {
        let font = ComposerLayout.font
        func width(_ text: String) -> CGFloat {
            (text as NSString).size(withAttributes: [.font: font]).width
        }
        var needed = width(voice.lastCommand ?? "") + 144
        if needed < ComposerLayout.wide {
            for command in voice.waiting {
                needed = max(needed, width(command) + 66)
                if needed >= ComposerLayout.wide { break }
            }
        }
        return min(ComposerLayout.wide, max(360, ceil(needed)))
    }

    @ViewBuilder private func voiceDetail(_ voice: VoiceQueue) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            switch bar.displayed {
            case .paused: Text("You took over")
            case .confirm(let prompt, _): message(prompt)
            case .error(let reason): message(reason)
            case .finished(let result): message(result)
            default: EmptyView()
            }
        }.font(.system(size: 13, weight: .semibold))
        if case .listening = bar.displayed {
            Text("Working").foregroundStyle(.secondary)
        } else if voice.receipt == .updated, case .working = bar.displayed {
            Label("Updated", systemImage: "checkmark").foregroundStyle(accent)
        } else {
            status.foregroundStyle(.secondary)
        }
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
            case .hidden, .typing, .listening, .confirmSend: EmptyView()
            case .working(let text, _):
                if reduced { Image(systemName: "clock") } else { ProgressView().controlSize(.small) }
                if text.isEmpty { Text("Working") } else { message(text) }
            case .paused(let text):
                if text.isEmpty { Label("FlyHigh paused", systemImage: "pause") } else { message(text) }
            case .confirm: Label("Waiting for confirmation", systemImage: "clock")
            case .finished:
                if multilineAnswer { Text("Done") } else { Label("Finished", systemImage: "checkmark") }
            case .error: Label("Command failed", systemImage: "exclamationmark.triangle")
            case .missingKey: Label("No account connected", systemImage: "key")
            }
        }
    }

    private var close: some View {
        Button("Hide command bar", systemImage: "xmark") { bar.show(.hidden) }.labelStyle(.iconOnly)
    }

    private var mic: some View {
        Button("Listen", systemImage: "mic") { bar.driver?.listen() }
            .labelStyle(.iconOnly).font(.system(size: 14)).disabled(!bar.canListen)
            .help("Voice requires a connected listener.")
    }

    @ViewBuilder private var controls: some View {
        switch bar.displayed {
        case .hidden, .typing, .listening, .confirmSend: EmptyView()
        case .working(_, true):
            Text("Working…")
            Spacer()
            pause
            expandButton
        case .working(_, false):
            Text("Working…")
            Spacer()
            shrinkButton
            pause
            cancel
        case .paused:
            Text("You took over")
            Spacer()
            cancel
            Button("Resume") { bar.driver?.resume() }
        case .confirm(let prompt, _):
            message(prompt)
            countdown
            cancel
            nowButton
        case .finished(let result):
            Image(systemName: "checkmark").accessibilityLabel("Finished")
            message(result)
                .onGeometryChange(for: Bool.self, of: { $0.size.height > 24 }) { multilineAnswer = $0 }
            close
        case .error(let problem):
            message(problem)
            cancel
            Button("Try again") { bar.run() }
        case .missingKey:
            Text("No account connected.")
            Spacer()
            Button("Open Settings") { bar.openModels?() }
            close
        }
    }

    private var countdown: some View {
        TimelineView(.periodic(from: .now, by: 0.2)) { _ in
            let seconds = bar.state.seconds(at: .now)
            Text("\(seconds)s").monospacedDigit().frame(minWidth: 32)
                .accessibilityLabel("\(seconds) seconds remaining")
        }
    }

    private var nowButton: some View { Button("Now") { bar.driver?.confirmNow() } }

    private var shrinkButton: some View {
        Button("Shrink", systemImage: "arrow.down.right.and.arrow.up.left") { bar.shrink() }.labelStyle(.iconOnly)
    }

    private var expandButton: some View {
        Button("Expand", systemImage: "arrow.up.left.and.arrow.down.right") { bar.shrink() }
            .labelStyle(.iconOnly).buttonStyle(FlightAction())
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
        let label = Text(text).fixedSize(horizontal: false, vertical: true)
        return ViewThatFits(in: .vertical) {
            label
            ScrollView { label.frame(maxWidth: .infinity, alignment: .leading) }
                .id(text)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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
        let high = contrast == .increased
        let rim = dark ? Color(red: 0.776, green: 0.863, blue: 1).opacity(0.78) : .white.opacity(0.93)
        let tint = LinearGradient(colors: [
            dark ? Color(red: 0.39, green: 0.56, blue: 1).opacity(0.27) : Color(red: 0.77, green: 0.93, blue: 1).opacity(0.29),
            .clear, Color(red: 0.62, green: 0.57, blue: 1).opacity(0.25)
        ], startPoint: UnitPoint(x: 0, y: 0.3), endPoint: UnitPoint(x: 1, y: 0.7))
        content.background {
            shape.fill(.ultraThinMaterial)
                .overlay(shape.fill(pane.opacity(high ? 1 : dark ? 0.82 : 0.78)))
                .overlay(shape.fill(tint).opacity(high ? 0 : 1))
                .overlay(shape.strokeBorder(high ? Color.primary : rim, lineWidth: high ? 1.5 : 1))
                .shadow(color: .black.opacity(0.18), radius: 2, y: 2)
                .shadow(color: Color(red: 0.067, green: 0.075, blue: 0.25).opacity(0.32), radius: 10, y: 7)
        }.overlay {
            if focused {
                shape.inset(by: -1).stroke(dark ? Color(red: 0.855, green: 0.86, blue: 1)
                    : Color(red: 0.2, green: 0.173, blue: 0.596), lineWidth: 2)
            }
        }
    }
}

private struct FlightAction: ButtonStyle {
    @Environment(\.colorScheme) private var scheme
    func makeBody(configuration: Configuration) -> some View {
        let dark = scheme == .dark
        configuration.label.frame(width: 24, height: 24)
            .foregroundStyle(dark ? Color(red: 0.14, green: 0.13, blue: 0.36) : .white)
            .background(LinearGradient(colors: dark ? [Color(red: 0.88, green: 0.906, blue: 1)]
                : [Color(red: 0.41, green: 0.39, blue: 0.93), .current, Color(red: 0.19, green: 0.15, blue: 0.55)],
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
