/// FlyHigh's rules, decided on the Mac with no model call: off-limits apps, dangerous typed
/// text, and the five pauses.
///
/// The rules read an action and the user's settings, and change neither. Nothing in an action
/// (a control's name, typed text, an app's name) is ever treated as an instruction, so text on
/// the screen cannot lift a rule, allow an app or change a setting.
///
/// A missing field never makes an action safer: an unknown target falls back to the front app,
/// and unknown unsaved changes count as unsaved.
public struct LocalRules: SafetyRules {
    public let settings: SafetySettings

    public init(settings: SafetySettings = SafetySettings()) {
        self.settings = settings
    }

    public func verdict(for action: ProposedAction) -> Verdict {
        if let reason = offLimitsReason(action) { return .refuse(reason: reason) }
        if let danger = dangerousText(action) { return .refuse(reason: danger.reason) }
        if let pause = pause(for: action) {
            return .confirm(reason: Self.reason(for: pause), milliseconds: settings.pauseMilliseconds)
        }
        return .allow
    }

    // MARK: Off-limits apps

    static let blockedByUserReason = "You blocked this app in FlyHigh's settings."

    static func offLimitsReason(for app: OffLimitsApp) -> String {
        "\(app.name) is off limits until you allow it in FlyHigh's settings."
    }

    private static func isTyped(_ kind: ProposedAction.Kind) -> Bool {
        kind == .typeText || kind == .keyPress || kind == .hotkey
    }

    /// Why the action may not run in the app it lands in, or `nil`.
    ///
    /// An action lands in the app it is aimed at. Keys also land in the front app, whatever the
    /// action says it is aimed at. An action with no known target lands in the front app, except
    /// a pointer move, which touches nothing, and opening an app.
    private func offLimitsReason(_ action: ProposedAction) -> String? {
        if let target = action.targetBundleIdentifier {
            if let reason = reason(forIdentifier: target) { return reason }
        } else if let name = action.targetAppName {
            if let reason = reason(forAppNamed: name) { return reason }
        }
        guard action.kind != .openApp, let front = action.frontBundleIdentifier else { return nil }
        let frontCounts = Self.isTyped(action.kind)
            || (action.targetBundleIdentifier == nil && action.targetAppName == nil && action.kind != .pointerMove)
        return frontCounts ? reason(forIdentifier: front) : nil
    }

    private func reason(forIdentifier identifier: String) -> String? {
        let identifier = identifier.lowercased()
        if settings.blockedApps.contains(identifier) { return Self.blockedByUserReason }
        guard let app = OffLimitsApps.byIdentifier[identifier], !isAllowed(app) else { return nil }
        return Self.offLimitsReason(for: app)
    }

    private func reason(forAppNamed name: String) -> String? {
        let name = Wording.appName(name)
        if settings.blockedApps.contains(name) { return Self.blockedByUserReason }
        guard let app = OffLimitsApps.byName[name] ?? OffLimitsApps.byIdentifier[name], !isAllowed(app) else {
            return nil
        }
        return Self.offLimitsReason(for: app)
    }

    private func isAllowed(_ app: OffLimitsApp) -> Bool {
        app.bundleIdentifiers.contains { settings.allowedApps.contains($0.lowercased()) }
    }

    // MARK: Dangerous typed text

    /// Typing into a terminal is refused above unless the user allowed that terminal. In an
    /// allowed one, text that deletes, formats, escalates or downloads and runs is still refused.
    private func dangerousText(_ action: ProposedAction) -> DangerousText.Danger? {
        guard action.kind == .typeText, let text = action.text else { return nil }
        let isTerminal = { (identifier: String?) in
            identifier.flatMap { OffLimitsApps.byIdentifier[$0.lowercased()] }?.group == .terminal
        }
        guard isTerminal(action.targetBundleIdentifier) || isTerminal(action.frontBundleIdentifier) else { return nil }
        return DangerousText.danger(in: text)
    }

    // MARK: The five pauses

    static func reason(for pause: SafetySettings.Pause) -> String {
        switch pause {
        case .sending: "This looks like sending a message, so FlyHigh waits first."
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
