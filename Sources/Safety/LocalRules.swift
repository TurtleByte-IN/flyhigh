/// FlyHigh's rules, decided on the Mac with no model call: macOS's permission prompts,
/// off-limits apps and parts of apps, dangerous typed text, and the five pauses.
///
/// The rules read an action and the user's settings, and change neither. Nothing in an action
/// (a control's name, typed text, an app's name) is ever treated as an instruction, so text on
/// the screen cannot lift a rule, allow an app or change a setting.
///
/// A missing field never makes an action safer: an unknown target falls back to the front app,
/// unknown unsaved changes count as unsaved, and an app with an off-limits part whose showing
/// part is not known counts as showing that part.
public struct LocalRules: SafetyRules {
    public let settings: SafetySettings

    public init(settings: SafetySettings = SafetySettings()) {
        self.settings = settings
    }

    public func verdict(for action: ProposedAction) -> Verdict {
        // First, and lifted by no setting: FlyHigh never answers a permission prompt.
        if let reason = PermissionPrompts.reason(blocking: action) { return .refuse(reason: reason) }
        if let reason = offLimitsReason(action) { return .refuse(reason: reason) }
        if let danger = dangerousText(action) { return .refuse(reason: danger.reason) }
        if let pause = pause(for: action) {
            guard pause == .sending else {
                return .confirm(reason: Self.reason(for: pause), milliseconds: settings.pauseMilliseconds)
            }
            // Typed text sends only through its line break, in an app where Return sends: the
            // message would go out with the text, before anyone could see the draft.
            if action.kind == .typeText { return .refuse(reason: Self.lineBreakSendsReason) }
            return .askToSend(reason: Self.reason(for: pause))
        }
        return .allow
    }

    // MARK: Off-limits apps and parts

    static let blockedByUserReason = "You blocked this app in FlyHigh's settings."

    static func offLimitsReason(for app: OffLimitsApp) -> String {
        "\(app.name) is off limits until you allow it in FlyHigh's settings."
    }

    static func offLimitsReason(for part: OffLimitsPart) -> String {
        "\(part.name) in \(part.appName) is off limits until you allow it in FlyHigh's settings."
    }

    static func unknownPartReason(for part: OffLimitsPart) -> String {
        "FlyHigh cannot tell which part of \(part.appName) is showing, so it treats it as \(part.name), "
            + "which is off limits until you allow it in FlyHigh's settings."
    }

    private static func isTyped(_ kind: ProposedAction.Kind) -> Bool {
        kind == .typeText || kind == .keyPress || kind == .hotkey
    }

    /// What is known of the part an app is showing when an action lands in it.
    private enum Showing {
        /// The action only brings the app forward: whatever shows is judged at the next action.
        case notTouched
        /// The part Hands reported, or `nil` when it could not tell.
        case part(String?)
    }

    /// Why the action may not run where it lands, or `nil`.
    ///
    /// An action lands in the app it is aimed at. Keys also land in the front app, whatever the
    /// action says it is aimed at. An action with no known target lands in the front app, except
    /// a pointer move, which touches nothing, and opening an app.
    ///
    /// In an app with an off-limits part, the action is refused while that part is showing or
    /// cannot be told, and when it would open the part: a control known to lead there, or a
    /// link or path to it that is opened or typed.
    private func offLimitsReason(_ action: ProposedAction) -> String? {
        if let part = partOpened(by: action) { return Self.offLimitsReason(for: part) }

        let opening = action.kind == .openApp
        let sameApp = action.targetBundleIdentifier?.lowercased() == action.frontBundleIdentifier?.lowercased()
        let targetShowing = Showing.part(action.targetPart ?? (sameApp ? action.frontPart : nil))
        if let target = action.targetBundleIdentifier {
            let reason = reason(forIdentifier: target, showing: opening ? .notTouched : targetShowing, opens: action.opensPart)
            if let reason { return reason }
        } else if let name = action.targetAppName {
            let reason = reason(forAppNamed: name, showing: opening ? .notTouched : targetShowing, opens: action.opensPart)
            if let reason { return reason }
        }
        guard !opening, let front = action.frontBundleIdentifier else { return nil }
        let frontCounts = Self.isTyped(action.kind)
            || (action.targetBundleIdentifier == nil && action.targetAppName == nil && action.kind != .pointerMove)
        guard frontCounts else { return nil }
        let frontShowing = Showing.part(action.frontPart ?? (sameApp ? action.targetPart : nil))
        return reason(forIdentifier: front, showing: frontShowing, opens: action.opensPart)
    }

    /// The off-limits part that a link or path in the action leads to: what `open` is given, or
    /// text about to be typed, which an address bar or a launcher would follow.
    private func partOpened(by action: ProposedAction) -> OffLimitsPart? {
        let texts: [String?]
        switch action.kind {
        case .openApp: texts = [action.targetAppName, action.targetBundleIdentifier]
        case .typeText: texts = [action.text]
        default: return nil
        }
        for case let text? in texts {
            for part in OffLimitsParts.starting where !isAllowed(part) && part.isOpened(by: text) { return part }
        }
        return nil
    }

    private func reason(forIdentifier identifier: String, showing: Showing, opens: String?) -> String? {
        let identifier = identifier.lowercased()
        if settings.blockedApps.contains(identifier) { return Self.blockedByUserReason }
        if let app = OffLimitsApps.byIdentifier[identifier], !isAllowed(app) { return Self.offLimitsReason(for: app) }
        if let part = OffLimitsParts.byProcess[identifier], !isAllowed(part) { return Self.offLimitsReason(for: part) }
        return reason(forParts: OffLimitsParts.byApp[identifier], showing: showing, opens: opens)
    }

    private func reason(forAppNamed name: String, showing: Showing, opens: String?) -> String? {
        let name = Wording.appName(name)
        if settings.blockedApps.contains(name) { return Self.blockedByUserReason }
        if let app = OffLimitsApps.byName[name] ?? OffLimitsApps.byIdentifier[name], !isAllowed(app) {
            return Self.offLimitsReason(for: app)
        }
        if let part = OffLimitsParts.byProcess[name], !isAllowed(part) { return Self.offLimitsReason(for: part) }
        return reason(forParts: OffLimitsParts.byAppName[name] ?? OffLimitsParts.byApp[name], showing: showing, opens: opens)
    }

    /// Why an action in an app with these off-limits parts may not run, or `nil`.
    private func reason(forParts parts: [OffLimitsPart]?, showing: Showing, opens: String?) -> String? {
        guard let parts else { return nil }
        for part in parts where !isAllowed(part) {
            if let opens, part.isNamed(by: opens) { return Self.offLimitsReason(for: part) }
            guard case .part(let shown) = showing else { continue }
            guard let shown else { return Self.unknownPartReason(for: part) }
            if part.isNamed(by: shown) { return Self.offLimitsReason(for: part) }
        }
        return nil
    }

    private func isAllowed(_ app: OffLimitsApp) -> Bool {
        app.bundleIdentifiers.contains { settings.allowedApps.contains($0.lowercased()) }
    }

    /// Only the part's own allowance counts: allowing the app it belongs to does not open it.
    private func isAllowed(_ part: OffLimitsPart) -> Bool {
        settings.allowedParts.contains(part.identifier.lowercased())
    }

    // MARK: Dangerous typed text

    /// Typing into a terminal is refused above unless the user allowed that terminal. In an
    /// allowed one, text that deletes, formats, escalates, downloads and runs, or changes
    /// permissions is still refused.
    private func dangerousText(_ action: ProposedAction) -> DangerousText.Danger? {
        guard action.kind == .typeText, let text = action.text else { return nil }
        let isTerminal = { (identifier: String?) in
            identifier.flatMap { OffLimitsApps.byIdentifier[$0.lowercased()] }?.group == .terminal
        }
        guard isTerminal(action.targetBundleIdentifier) || isTerminal(action.frontBundleIdentifier) else { return nil }
        return DangerousText.danger(in: text)
    }

    // MARK: The five pauses

    static let lineBreakSendsReason =
        "In this app a line break sends the message. Type the message without line breaks; FlyHigh asks the user before it is sent."

    static func reason(for pause: SafetySettings.Pause) -> String {
        switch pause {
        case .sending: "This sends a message, so FlyHigh waits for your yes."
        case .deleting: "This looks like deleting something for good, so FlyHigh waits first."
        case .paying: "This looks like a payment, so FlyHigh waits first."
        case .passwordField: "This types into a password field, so FlyHigh waits first."
        case .closingUnsaved: "This may quit an app or close a window with unsaved work, so FlyHigh waits first."
        }
    }

    private func pause(for action: ProposedAction) -> SafetySettings.Pause? {
        let role = action.targetRole.map(Wording.role)
        let kind = action.kind

        // Typing or pressing keys in a password field.
        if kind == .typeText || kind == .keyPress,
           action.targetIsSecureField == true || role == "securetextfield" {
            return .passwordField
        }

        let chord: Set<String> = kind == .keyPress || kind == .hotkey ? Keys.chord(action.keys ?? []) : []
        let isTextEntry = role.map(Wording.textEntryRoles.contains) ?? false

        // A control is activated by a click, by another action on it, or by Return or Space
        // while it is known to be the control with the keyboard.
        let activates: Bool
        switch kind {
        case .pointerClick, .pointerHold, .other: activates = !isTextEntry
        case .keyPress: activates = role != nil && !isTextEntry && (chord == ["enter"] || chord == ["space"])
        default: activates = false
        }
        let name = activates ? action.targetName.flatMap(ControlName.init) : nil

        if let name, PauseSignals.paying.matches(name) { return .paying }

        if let name, PauseSignals.deleting.matches(name) { return .deleting }
        if PauseSignals.deletingChords.contains(chord) { return .deleting }

        if settings.isOn(.sending), sends(action, chord: chord, role: role, name: name) { return .sending }

        // Unknown counts as unsaved.
        if settings.isOn(.closingUnsaved), action.windowHasUnsavedChanges != false {
            if let name, PauseSignals.closing.matches(name) { return .closingUnsaved }
            if activates, role == PauseSignals.closeButtonRole { return .closingUnsaved }
            if PauseSignals.closingChords.contains(chord) { return .closingUnsaved }
        }
        return nil
    }

    private func sends(_ action: ProposedAction, chord: Set<String>, role: String?, name: ControlName?) -> Bool {
        if let name, PauseSignals.sending.matches(name) { return true }
        if PauseSignals.sendingChords.contains(chord) { return true }

        let isIn = { (apps: (String) -> Bool) in
            [action.frontBundleIdentifier, action.targetBundleIdentifier].contains { $0.map { apps($0.lowercased()) } ?? false }
        }
        if chord == PauseSignals.mailSendingChord, isIn({ $0 == PauseSignals.mailApp }) { return true }

        // Return alone sends in a messaging app, typed as a key or as a line break in the text.
        let returns: Bool
        switch action.kind {
        case .keyPress:
            returns = chord == ["enter"] && role != "searchfield" && (role == nil || Wording.textEntryRoles.contains(role!))
        case .typeText:
            returns = action.text?.contains(where: \.isNewline) ?? false
        default:
            returns = false
        }
        return returns && isIn(PauseSignals.messagingApps.contains)
    }
}
