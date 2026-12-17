import AppKit
import Capture
import Hands
import Loop

/// Joins the command bar to the task loop: starts a task, shows where it stands, and passes on
/// Pause, Resume, Cancel and Now. The loop decides everything; this only presents it.
@MainActor final class TaskController: CommandDriver {
    private let panel: CommandPanel
    private let privacy: PrivacyChoice
    private var hands: RealHands?
    private var showing: OverlayShowing?
    private var loop: TaskLoop?
    private var feeds: [Task<Void, Never>] = []

    /// The feather menu's "Show pointer" and "On-screen notes".
    var showsPointer = UserDefaults.standard.object(forKey: "flyhigh.app.showPointer") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(showsPointer, forKey: "flyhigh.app.showPointer")
            showing?.showsPointer = showsPointer
        }
    }
    var showsNotes = UserDefaults.standard.object(forKey: "flyhigh.app.showNotes") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(showsNotes, forKey: "flyhigh.app.showNotes")
            showing?.showsNotes = showsNotes
        }
    }

    init(panel: CommandPanel, privacy: PrivacyChoice) {
        self.panel = panel
        self.privacy = privacy
    }

    /// What the user chose to share, in Settings under Privacy.
    private nonisolated static func sharing() -> ScreenEyes.Sharing {
        let defaults = UserDefaults.standard
        let app = defaults.string(forKey: "flyhigh.app.application")
        let whole = defaults.bool(forKey: "flyhigh.app.wholeScreen")
        return ScreenEyes.Sharing(
            settings: CaptureSettings(defaults: defaults),
            scope: whole ? .everything : .application(bundleIdentifier: app ?? "")
        )
    }

    /// The loop, made the first time it is needed: watching the user's own input and posting
    /// input both need the Accessibility permission, which setup may not have yet.
    private func ready() -> TaskLoop? {
        if let loop { return loop }
        guard let hands = try? RealHands(), let events = try? hands.userEvents() else { return nil }
        let showing = OverlayShowing(hands: hands)
        showing.showsPointer = showsPointer
        showing.showsNotes = showsNotes
        let loop = TaskLoop(parts: .live(
            eyes: ScreenEyes(sharing: { Self.sharing() }), hands: hands, showing: showing
        ))
        self.hands = hands
        self.showing = showing
        self.loop = loop
        feeds.append(Task { [weak self] in
            for await state in loop.states { self?.show(state) }
        })
        feeds.append(Task {
            for await event in events { await loop.noteUser(event) }
        })
        return loop
    }

    private func applySettings() async {
        let settings = HandsSettings(defaults: .standard)
        showing?.systemCursor = settings.takesOverPointer
        await hands?.use(settings)
    }

    // MARK: - CommandDriver

    func warmUp() {
        guard !privacyBlocks, let loop = ready() else { return }
        Task {
            await applySettings()
            await loop.prepare()
        }
    }

    func standDown() {
        guard let loop else { return }
        Task { await loop.standDown() }
    }

    /// One-app sharing with no app chosen shares nothing: the task cannot start.
    private var privacyBlocks: Bool {
        !privacy.wholeScreen && (privacy.app ?? "").isEmpty
    }

    func submit(_ text: String) {
        guard !privacyBlocks else {
            panel.show(.error(String(localized: "Choose the app to share in Settings, under Privacy, or share the whole screen.")))
            return
        }
        guard let loop = ready() else {
            panel.show(.error(String(localized: "FlyHigh needs the Accessibility permission. Allow it in System Settings, under Privacy & Security.")))
            return
        }
        panel.show(.working("", compact: false))
        Task {
            await applySettings()
            await loop.start(text)
        }
    }

    func listen() {}

    func pause() {
        guard let loop else { return }
        Task { await loop.pause() }
    }

    func resume() {
        guard let loop else { return }
        Task { await loop.resume() }
    }

    func cancel() {
        guard let loop else { return }
        Task { await loop.stop(.stopButton) }
    }

    func confirmNow() {
        guard let loop else { return }
        Task { await loop.confirmNow() }
    }

    // MARK: - Showing where the task stands

    private func show(_ state: TaskState) {
        switch state {
        case .working(let status):
            if case .working(_, let compact) = panel.state {
                panel.show(.working(status, compact: compact))
            } else {
                panel.show(.working(status, compact: false))
            }
        case .pausing(let reason, let until):
            // The bar counts down to the loop's deadline; the loop alone lets the action run.
            let left = max(0, until.milliseconds(since: .now))
            panel.show(.confirm(reason, ContinuousClock.now + .milliseconds(Int(left))))
        case .waitingForPrompt(let reason, let words):
            // The prompt's own first line, so the user knows which one to answer.
            let line = words?.split(whereSeparator: \.isNewline).first.map { String($0.prefix(80)) }
            panel.show(.working(line.map { "\(reason) “\($0)”" } ?? reason, compact: false))
        case .takenOver:
            panel.show(.paused(""))
        case .finished(let summary):
            panel.draft = ""
            panel.show(.finished(summary.isEmpty ? String(localized: "Done") : summary))
        case .failed(let failure):
            panel.show(failure.kind == .missingKey ? .missingKey : .error(failure.message))
        case .stopped:
            // Cancel already put the bar back; a stop from the keyboard has not.
            if !panel.canCompose { panel.show(.idle) }
        }
    }
}
