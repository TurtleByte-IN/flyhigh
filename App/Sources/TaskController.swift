import AppKit
import Capture
import Hands
import Hearing
import Loop

/// Joins the command bar to the task loop: starts a task, typed or spoken, shows where it
/// stands, and passes on Pause, Resume, Cancel and Now. The loop decides everything; this only
/// presents it.
@MainActor @Observable final class TaskController: CommandDriver, VoiceControls, PracticeDriver {
    private let panel: CommandPanel
    private var hands: RealHands?
    private var showing: OverlayShowing?
    private var loop: TaskLoop?
    private var feeds: [Task<Void, Never>] = []
    private let ears = RealEars()

    /// Settings, under Voice: whether FlyHigh listens at all. The microphone button and the
    /// feather menu's Start listening follow it.
    var enabled = UserDefaults.standard.object(forKey: "flyhigh.app.voice") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(enabled, forKey: "flyhigh.app.voice")
            panel.canListen = enabled
        }
    }
    /// The practice tasks of setup: a loop of their own, on the sample, made when first needed.
    private var practiceLoop: TaskLoop?
    private var practiceHands: PracticeHands?
    private weak var practiceSample: PracticeSample?
    /// Setup stopped the practice (Back, Skip practice, another sample): the bar goes away
    /// with it.
    private var practiceDismissed = false
    /// Loops whose task was stopped because another task replaced it: the bar shows the new
    /// task, not the old one's stop.
    private var replaced: Set<ObjectIdentifier> = []
    /// Whether a typed or spoken task works in another app now, from the moment it is sent to
    /// its end. FlyHigh's own windows then stay where they are (FLY-83). A practice task works
    /// in setup's own window, so it does not count.
    private(set) var worksElsewhere = false

    private static func worksElsewhere(_ state: TaskState) -> Bool {
        if case .listening = state { return false }
        return !state.isFinal
    }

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

    init(panel: CommandPanel) {
        self.panel = panel
        panel.canListen = enabled
    }

    /// What the user chose to share, in Settings under Privacy. With no app chosen, FlyHigh
    /// looks at the app the task works in, as setup and Settings promise.
    private nonisolated static func sharing() -> ScreenEyes.Sharing {
        let defaults = UserDefaults.standard
        let app = defaults.string(forKey: "flyhigh.app.application") ?? ""
        let whole = defaults.bool(forKey: "flyhigh.app.wholeScreen")
        return ScreenEyes.Sharing(
            settings: CaptureSettings(defaults: defaults),
            scope: whole ? .everything : app.isEmpty ? .appInFront : .application(bundleIdentifier: app)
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
            eyes: ScreenEyes(sharing: { Self.sharing() }), hands: hands, showing: showing, ears: ears
        ))
        self.hands = hands
        self.showing = showing
        self.loop = loop
        feeds.append(Task { [weak self] in
            for await state in loop.states {
                self?.worksElsewhere = Self.worksElsewhere(state)
                guard self?.isReplaced(loop, state) == false else { continue }
                self?.show(state)
            }
        })
        feeds.append(Task { [weak self] in
            for await commands in loop.commands {
                let listening = await loop.isListening
                self?.showCommands(commands, listening: listening)
            }
        })
        feeds.append(Task { [weak self] in
            for await event in events {
                await loop.noteUser(event)
                // A loop that runs no task ignores it.
                await self?.practiceLoop?.noteUser(event)
            }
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
        guard let loop = ready() else { return }
        let ears = ears, voice = enabled
        Task {
            await applySettings()
            await loop.prepare()
            // The microphone's audio engine and the speech model take most of a second the
            // first time; the bar opening is the moment to pay it, not the first word.
            if voice { await ears.prepare() }
        }
    }

    func standDown() {
        guard let loop else { return }
        Task { await loop.standDown() }
    }

    private(set) var lastAskedBySpeech = false

    func submit(_ text: String) {
        lastAskedBySpeech = false
        guard let loop = ready() else {
            panel.show(.error(String(localized: "FlyHigh needs the Accessibility permission. Allow it in System Settings, under Privacy & Security.")))
            return
        }
        worksElsewhere = true
        panel.show(.working("", compact: false))
        replaced.remove(ObjectIdentifier(loop))
        let practice = practiceLoop
        Task {
            await replace(practice)
            await applySettings()
            await loop.start(text)
        }
    }

    func listen() {
        guard enabled, panel.canCompose else { return }
        lastAskedBySpeech = true
        guard let loop = ready() else {
            panel.show(.error(String(localized: "FlyHigh needs the Accessibility permission. Allow it in System Settings, under Privacy & Security.")))
            return
        }
        Task {
            // Whatever voice still needs is settled now, at the press, never in a task.
            guard await readyToListen() else { return }
            panel.show(.listening(""))
            await applySettings()
            await loop.listen()
        }
    }

    /// Asks macOS for the microphone when the person has never been asked, which brings up
    /// macOS's question at once, before any listening. Fetches the speech model when it is not
    /// on this Mac yet, with the bar's working line saying so. `false` when voice cannot be had;
    /// the bar then says why.
    private func readyToListen() async -> Bool {
        if MicrophonePermission.state == .undecided {
            _ = await MicrophonePermission.request()
        }
        guard MicrophonePermission.isGranted else {
            panel.show(.error(String(localized: "Allow the microphone for FlyHigh in System Settings, under Privacy & Security.")))
            return false
        }
        let settings = HearingSettings.load()
        guard let language = try? await SpeechLanguages.language(pinned: settings.language, engine: settings.engine) else {
            panel.show(.error(String(localized: "FlyHigh cannot understand speech in your language. Type the task instead.")))
            return false
        }
        // The language is one the transcriber reads. Anything but installed is fetched: the
        // system also answers "unsupported" when it would not say, before a reservation.
        switch await SpeechLanguages.state(language: language, engine: settings.engine) {
        case .installed:
            return true
        case .downloadable, .unsupported:
            panel.show(.working(String(localized: "Downloading the speech model"), compact: false))
            do {
                try await SpeechLanguages.download(language: language, engine: settings.engine)
            } catch {
                panel.show(.error(String(localized: "Could not download the speech model. Check your connection.")))
                return false
            }
            // The person may have cancelled while it downloaded.
            guard case .working = panel.state else { return false }
            await ears.prepare()
            return true
        }
    }

    /// Run, while listening: the request is over.
    func finishSpeaking() {
        guard let loop else { return }
        Task { await loop.endTalking() }
    }

    /// Stops the task of another loop before a new task starts.
    private func replace(_ other: TaskLoop?) async {
        guard let other, await other.isRunning else { return }
        replaced.insert(ObjectIdentifier(other))
        await other.stop(.stopButton)
    }

    private func isReplaced(_ loop: TaskLoop, _ state: TaskState) -> Bool {
        guard state == .stopped else { return false }
        return replaced.remove(ObjectIdentifier(loop)) != nil
    }

    func pause() {
        for loop in [loop, practiceLoop].compactMap(\.self) { Task { await loop.pause() } }
    }

    func resume() {
        for loop in [loop, practiceLoop].compactMap(\.self) { Task { await loop.resume() } }
    }

    func cancel() {
        for loop in [loop, practiceLoop].compactMap(\.self) { Task { await loop.stop(.stopButton) } }
    }

    func confirmNow() {
        for loop in [loop, practiceLoop].compactMap(\.self) { Task { await loop.confirmNow() } }
    }

    // MARK: - PracticeDriver

    /// Carries out a practice task in setup's sample through the task loop, as a real task:
    /// the user's model and rules, FlyHigh's pointer and notes, the command bar with Pause,
    /// Cancel and Now. Only the eyes and hands differ: they know nothing but the sample.
    func practice(_ sample: PracticeSample) {
        // Watching the user's own input, for Escape and taking over, needs the real loop's parts.
        guard let main = ready(), let showing else {
            panel.show(.error(String(localized: "FlyHigh needs the Accessibility permission. Allow it in System Settings, under Privacy & Security.")))
            return
        }
        let settings = HandsSettings(defaults: .standard)
        let practice: TaskLoop
        if let practiceLoop, let practiceHands {
            practice = practiceLoop
            practiceHands.use(settings.cursorSpeed)
        } else {
            let hands = PracticeHands(
                surface: sample, sample: SeenApp(
                    processIdentifier: getpid(), bundleIdentifier: "in.turtlebyte.flyhigh.practice",
                    name: String(localized: "Sample app")
                ),
                speed: settings.cursorSpeed, pointer: InputPoster.pointerLocation
            )
            showing.follow(hands.pointer)
            practice = TaskLoop(parts: .practice(surface: sample, hands: hands, showing: showing))
            feeds.append(Task { [weak self] in
                for await state in practice.states { self?.showPractice(state) }
            })
            practiceHands = hands
            practiceLoop = practice
        }
        practiceSample = sample
        practiceDismissed = false
        sample.began()
        let request = sample.request
        panel.show(.working("", compact: false))
        replaced.remove(ObjectIdentifier(practice))
        Task {
            // One task at a time: a real one still running is stopped first.
            await replace(main)
            // Setup may have stopped it meanwhile: the task does not start then.
            guard sample.running else { return }
            // The practice hands never move the Mac's pointer, so none is to be hidden.
            showing.systemCursor = false
            await practice.start(request)
        }
    }

    func stopPractice() {
        guard let practiceLoop, practiceSample?.running == true else { return }
        practiceDismissed = true
        Task {
            if await practiceLoop.isRunning {
                await practiceLoop.stop(.stopButton)
            } else {
                // Stopped before the loop began it.
                showPractice(.stopped)
            }
        }
    }

    private func showPractice(_ state: TaskState) {
        if state.isFinal { practiceSample?.ended(state) }
        guard let practiceLoop, !isReplaced(practiceLoop, state) else { return }
        if state == .stopped, practiceDismissed {
            practiceDismissed = false
            panel.show(.hidden)
            return
        }
        show(state)
    }

    // MARK: - Showing where the task stands

    private func show(_ state: TaskState) {
        switch state {
        case .listening(let heard):
            panel.show(.listening(heard))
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
        case .askingToSend:
            // No countdown: the loop sends only on Send or a spoken yes. The bar names no
            // recipient: the loop cannot know one for sure, and a wrong name would be trusted.
            panel.show(.confirmSend(to: nil))
        case .waitingForPrompt(let reason, let words):
            // The prompt's own first line, so the user knows which one to answer.
            let line = words?.split(whereSeparator: \.isNewline).first.map { String($0.prefix(80)) }
            panel.show(.working(line.map { "\(reason) “\($0)”" } ?? reason, compact: false))
        case .takenOver:
            panel.show(.paused(""))
        case .finished(let summary):
            panel.draft = ""
            afterSpoken { [panel] in
                panel.show(.finished(summary.isEmpty ? String(localized: "Done") : summary), briefly: true)
            }
        case .failed(let failure):
            // A failure the person must act on stays until they do or dismiss it; the bar keeps
            // the task's text either way, for Try again or the next time it opens.
            if failure.kind == .missingKey {
                panel.show(.missingKey)
            } else {
                panel.show(.error(failure.message), briefly: !failure.kind.needsPerson)
            }
        case .stopped:
            afterSpoken { [panel] in
                // Cancel already took the bar away; a stop from the keyboard has not.
                if !panel.canCompose { panel.show(.hidden) }
            }
        }
    }

    // MARK: - Spoken commands

    /// The running command and the corrections it took, to tell a correction in the next list.
    private var spokenRunning: (id: Int, corrections: Int)?

    /// A task of the listening ended. While listening goes on (a command done, or "stop"
    /// said), the bar shows FlyHigh still listening; the loop ends listening after its quiet,
    /// and the bar then goes. Otherwise the task's end shows as for a typed one.
    private func afterSpoken(otherwise: @escaping @MainActor () -> Void) {
        guard let loop else { return otherwise() }
        Task { [panel] in
            guard await loop.isListening else {
                panel.showVoiceQueue(current: nil, waiting: [], listening: false)
                otherwise()
                return
            }
            // The next command may have started meanwhile: its own state shows it.
            guard !(await loop.isRunning) else { return }
            panel.show(.listening(""))
            panel.showVoiceQueue(current: nil, waiting: [], listening: true)
        }
    }

    /// The listening's commands, as the bar shows them: the one running and those waiting, by
    /// short labels, never a message dictated in them (FLY-70).
    private func showCommands(_ commands: [SpokenCommand], listening: Bool) {
        guard listening else {
            spokenRunning = nil
            panel.showVoiceQueue(current: nil, waiting: [], listening: false)
            return
        }
        // Before the first command the bar keeps its own listening look, with Run for push to talk.
        guard !commands.isEmpty else { return }
        let running = commands.filter { $0.status == .running }
        let current = running.first
        let corrected = current.map { now in
            spokenRunning.map { $0.id == now.id && now.corrections > $0.corrections } ?? false
        } ?? false
        spokenRunning = current.map { ($0.id, $0.corrections) }
        // The always-listening engine takes commands said during a task into it: they show
        // after the running one, as next.
        let next = running.dropFirst() + commands.filter { $0.status == .queued }
        let label = current.map(\.label).flatMap { $0.isEmpty ? nil : $0 }
        panel.showVoiceQueue(
            current: label ?? (current == nil ? nil : String(localized: "Working")),
            waiting: next.map(\.label).filter { !$0.isEmpty }, corrected: corrected, listening: true
        )
    }
}
