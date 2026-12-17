import Foundation
import Safety
import Testing

private let settingsApp = "com.apple.systempreferences"
private let privacy = "com.apple.settings.privacyAndSecurity"
private let appearance = "com.apple.settings.appearance"
private let refusal = Verdict.refuse(
    reason: "Privacy & Security in System Settings is off limits until you allow it in FlyHigh's settings."
)
private let unknownRefusal = Verdict.refuse(
    reason: "FlyHigh cannot tell which part of System Settings is showing, so it treats it as Privacy & Security, "
        + "which is off limits until you allow it in FlyHigh's settings."
)

private let rules = LocalRules()

/// A click in System Settings while `part` is showing.
private func click(showing part: String?, opens: String? = nil, name: String = "Dark") -> ProposedAction {
    ProposedAction(
        kind: .pointerClick, targetBundleIdentifier: settingsApp, targetRole: "AXButton", targetName: name,
        frontBundleIdentifier: settingsApp, targetPart: part, frontPart: part, opensPart: opens
    )
}

private func open(_ target: String) -> ProposedAction {
    ProposedAction(kind: .openApp, targetAppName: target)
}

@Suite struct OffLimitsPartsTests {
    // MARK: An everyday page

    @Test func anEverydayPageOfSystemSettingsIsAllowedFromTheStart() {
        #expect(rules.verdict(for: click(showing: appearance)) == .allow)
        #expect(rules.verdict(for: click(showing: "com.apple.settings.general")) == .allow)
        let typing = ProposedAction(
            kind: .typeText, text: "dark mode", frontBundleIdentifier: settingsApp, frontPart: appearance
        )
        #expect(rules.verdict(for: typing) == .allow)
        let scroll = ProposedAction(kind: .scroll, frontBundleIdentifier: settingsApp, frontPart: appearance)
        #expect(rules.verdict(for: scroll) == .allow)
    }

    @Test func openingSystemSettingsItselfIsAllowed() {
        for name in ["System Settings", "com.apple.systempreferences", "/System/Applications/System Settings.app"] {
            #expect(rules.verdict(for: open(name)) == .allow)
        }
        #expect(rules.verdict(for: ProposedAction(kind: .openApp, targetBundleIdentifier: settingsApp)) == .allow)
        // The page it opens on is judged at the next action, not here.
        #expect(rules.verdict(for: open("x-apple.systempreferences:")) == .allow)
    }

    // MARK: Each way in

    @Test func anActionAimedAtSystemSettingsWhilePrivacyAndSecurityShowsIsRefused() {
        #expect(rules.verdict(for: click(showing: privacy)) == refusal)
        // The identifier is the app's own; its case does not matter.
        #expect(rules.verdict(for: click(showing: privacy.uppercased())) == refusal)
        for kind in [ProposedAction.Kind.pointerHold, .scroll, .other, .pointerMove] {
            let action = ProposedAction(kind: kind, targetBundleIdentifier: settingsApp, targetPart: privacy)
            #expect(rules.verdict(for: action) == refusal)
        }
    }

    @Test func keysAreRefusedWhilePrivacyAndSecurityHasTheKeyboardWhateverTheTarget() {
        for kind in [ProposedAction.Kind.typeText, .keyPress, .hotkey] {
            let action = ProposedAction(
                kind: kind, targetBundleIdentifier: "com.apple.Safari", text: "a", keys: ["tab"],
                frontBundleIdentifier: settingsApp, frontPart: privacy
            )
            #expect(rules.verdict(for: action) == refusal)
        }
    }

    @Test func anActionWithNoTargetLandsInThePartInFront() {
        for kind in [ProposedAction.Kind.pointerClick, .pointerHold, .scroll, .other] {
            let action = ProposedAction(kind: kind, frontBundleIdentifier: settingsApp, frontPart: privacy)
            #expect(rules.verdict(for: action) == refusal)
        }
    }

    @Test func aPartKnownForOneSideOfTheSameAppCountsForTheOther() {
        let action = ProposedAction(
            kind: .pointerClick, targetBundleIdentifier: settingsApp, frontBundleIdentifier: settingsApp,
            frontPart: appearance
        )
        #expect(rules.verdict(for: action) == .allow)
        let keys = ProposedAction(
            kind: .keyPress, targetBundleIdentifier: settingsApp, keys: ["tab"], frontBundleIdentifier: settingsApp,
            targetPart: privacy
        )
        #expect(rules.verdict(for: keys) == refusal)
    }

    @Test func clickingTheSidebarRowThatOpensPrivacyAndSecurityIsRefusedBeforeItRuns() {
        #expect(rules.verdict(for: click(showing: appearance, opens: privacy, name: "Privacy & Security")) == refusal)
        // A row that opens another page is a click like any other.
        #expect(rules.verdict(for: click(showing: appearance, opens: "com.apple.settings.general")) == .allow)
    }

    @Test func onMacOS26ThePagesAreNamedByTheirProcessAndJudgedTheSame() {
        // macOS 26.6.2 names each page by the process that draws it (FLY-33).
        let privacy26 = "com.apple.settings.PrivacySecurity.extension"
        #expect(rules.verdict(for: click(showing: privacy26)) == refusal)
        #expect(rules.verdict(for: click(showing: privacy26 + "*SomeSubpage")) == refusal)
        #expect(rules.verdict(for: click(showing: appearance, opens: privacy26, name: "Privacy & Security")) == refusal)
        for everyday in [
            "com.apple.Appearance-Settings.extension", "com.apple.systempreferences.GeneralSettings",
            "com.apple.Battery-Settings.extension*BatteryPreferences",
        ] {
            #expect(rules.verdict(for: click(showing: everyday)) == .allow)
            #expect(rules.verdict(for: click(showing: appearance, opens: everyday)) == .allow)
        }
        // Allowing the part allows it under either name.
        var settings = SafetySettings()
        settings.allow(part: privacy)
        #expect(LocalRules(settings: settings).verdict(for: click(showing: privacy26)) == .allow)
    }

    @Test func openingALinkIsJudgedAsTheAppThatOpensIt() {
        // FLY-39: the loop names the app macOS opens a link or a file with.
        let web = ProposedAction(kind: .openApp, targetBundleIdentifier: "com.apple.Safari", targetAppName: "https://example.com")
        #expect(rules.verdict(for: web) == .allow)
        let script = ProposedAction(
            kind: .openApp, targetBundleIdentifier: "com.apple.Terminal", targetAppName: "/Users/me/run.command"
        )
        guard case .refuse = rules.verdict(for: script) else {
            Issue.record("a file that a terminal opens was not refused")
            return
        }
    }

    @Test func returnOnTheFocusedRowThatOpensPrivacyAndSecurityIsRefused() {
        let action = ProposedAction(
            kind: .keyPress, targetRole: "AXRow", keys: ["enter"], frontBundleIdentifier: settingsApp,
            frontPart: appearance, opensPart: privacy
        )
        #expect(rules.verdict(for: action) == refusal)
    }

    @Test(arguments: [
        "x-apple.systempreferences:com.apple.preference.security",
        "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility",
        "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture",
        "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles",
        "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent",
        "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone",
        "x-apple.systempreferences:com.apple.preference.security?FileVault",
        "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension",
        "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Camera",
        "X-APPLE.SYSTEMPREFERENCES:COM.APPLE.PREFERENCE.SECURITY",
        "/System/Library/PreferencePanes/Security.prefPane",
        "/System/Library/ExtensionKit/Extensions/SecurityPrivacyExtension.appex",
        "com.apple.settings.PrivacySecurity.extension",
    ])
    func openingALinkOrPathToPrivacyAndSecurityOrASubPageIsRefused(target: String) {
        #expect(rules.verdict(for: open(target)) == refusal)
        #expect(rules.verdict(for: ProposedAction(kind: .openApp, targetBundleIdentifier: target)) == refusal)
    }

    @Test(arguments: [
        "x-apple.systempreferences:com.apple.Appearance-Settings.extension",
        "x-apple.systempreferences:com.apple.preference.universalaccess",
        "x-apple.systempreferences:com.apple.LoginItems-Settings.extension",
        "/System/Library/PreferencePanes/Displays.prefPane",
    ])
    func openingALinkToAnEverydayPageIsAllowed(target: String) {
        #expect(rules.verdict(for: open(target)) == .allow)
    }

    @Test func typingALinkToPrivacyAndSecurityIsRefusedWhereverItIsTyped() {
        // An address bar, a launcher or a terminal would follow it.
        let link = "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        for app in ["com.apple.Safari", "com.apple.Spotlight", settingsApp] {
            let action = ProposedAction(
                kind: .typeText, targetBundleIdentifier: app, text: "open \"\(link)\"\n", frontBundleIdentifier: app,
                frontPart: appearance
            )
            #expect(rules.verdict(for: action) == refusal)
        }
        let harmless = ProposedAction(
            kind: .typeText, targetBundleIdentifier: "com.apple.Notes", text: "privacy and security matter",
            frontBundleIdentifier: "com.apple.Notes"
        )
        #expect(rules.verdict(for: harmless) == .allow)
    }

    @Test func searchingInsideSystemSettingsIsJudgedByWhatShowsAfterEachStep() {
        // Typing the search on an everyday page runs.
        let typing = ProposedAction(
            kind: .typeText, targetBundleIdentifier: settingsApp, targetRole: "AXTextField", text: "full disk access",
            frontBundleIdentifier: settingsApp, targetPart: appearance, frontPart: appearance
        )
        #expect(rules.verdict(for: typing) == .allow)
        // A result is not known to lead anywhere, so the click on it runs.
        #expect(rules.verdict(for: click(showing: appearance, name: "Full Disk Access")) == .allow)
        // It landed on a page under Privacy & Security: the first action there is refused.
        #expect(rules.verdict(for: click(showing: privacy, name: "FlyHigh")) == refusal)
        // While results are listed and no page is selected, nothing is known.
        #expect(rules.verdict(for: click(showing: nil, name: "Full Disk Access")) == unknownRefusal)
    }

    @Test func aLinkFromAnotherAppIsRefusedAtTheFirstActionAfterArriving() {
        // The click in the other app runs: nothing says where its link leads.
        let link = ProposedAction(
            kind: .pointerClick, targetBundleIdentifier: "com.example.app", targetRole: "AXLink",
            targetName: "Open Privacy & Security", frontBundleIdentifier: "com.example.app"
        )
        #expect(rules.verdict(for: link) == .allow)
        #expect(rules.verdict(for: click(showing: privacy, name: "FlyHigh")) == refusal)
        let keys = ProposedAction(kind: .keyPress, keys: ["space"], frontBundleIdentifier: settingsApp, frontPart: privacy)
        #expect(rules.verdict(for: keys) == refusal)
    }

    @Test func thePanesOwnProcessIsThePartWhateverIsSaidToShow() {
        let action = ProposedAction(
            kind: .pointerClick, targetBundleIdentifier: "com.apple.settings.PrivacySecurity.extension",
            targetPart: appearance
        )
        #expect(rules.verdict(for: action) == refusal)
    }

    // MARK: Not known

    @Test func whenThePartCannotBeToldSystemSettingsIsTreatedAsPrivacyAndSecurity() {
        #expect(rules.verdict(for: click(showing: nil)) == unknownRefusal)
        for kind in [ProposedAction.Kind.typeText, .keyPress, .hotkey, .scroll, .pointerHold, .other] {
            let action = ProposedAction(kind: kind, text: "a", keys: ["a"], frontBundleIdentifier: settingsApp)
            #expect(rules.verdict(for: action) == unknownRefusal)
        }
        // An app named without an identifier is no safer.
        let named = ProposedAction(kind: .pointerClick, targetAppName: "System Settings")
        #expect(rules.verdict(for: named) == unknownRefusal)
        let oldName = ProposedAction(kind: .pointerClick, targetAppName: "System Preferences")
        #expect(rules.verdict(for: oldName) == unknownRefusal)
    }

    @Test func aPointerMoveWithNoTargetStillTouchesNothing() {
        #expect(rules.verdict(for: ProposedAction(kind: .pointerMove, frontBundleIdentifier: settingsApp)) == .allow)
    }

    // MARK: Allowing

    @Test func allowingSystemSettingsAsAnAppDoesNotOpenPrivacyAndSecurity() {
        var settings = SafetySettings()
        settings.allow(app: settingsApp)
        settings.allow(app: "com.apple.settings.PrivacySecurity.extension")
        let rules = LocalRules(settings: settings)
        #expect(rules.verdict(for: click(showing: privacy)) == refusal)
        #expect(rules.verdict(for: click(showing: nil)) == unknownRefusal)
        #expect(rules.verdict(for: click(showing: appearance, opens: privacy)) == refusal)
        #expect(rules.verdict(for: open("x-apple.systempreferences:com.apple.preference.security")) == refusal)
        let process = ProposedAction(
            kind: .pointerClick, targetBundleIdentifier: "com.apple.settings.PrivacySecurity.extension"
        )
        #expect(rules.verdict(for: process) == refusal)
    }

    @Test func theUserAllowsThePartByItself() {
        var settings = SafetySettings()
        settings.allow(part: privacy)
        #expect(settings.allowedParts == [privacy.lowercased()])
        let rules = LocalRules(settings: settings)
        #expect(rules.verdict(for: click(showing: privacy)) == .allow)
        #expect(rules.verdict(for: click(showing: nil)) == .allow)
        #expect(rules.verdict(for: click(showing: appearance, opens: privacy)) == .allow)
        #expect(rules.verdict(for: open("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")) == .allow)
        let process = ProposedAction(
            kind: .pointerClick, targetBundleIdentifier: "com.apple.settings.PrivacySecurity.extension"
        )
        #expect(rules.verdict(for: process) == .allow)

        settings.forget(part: privacy)
        #expect(LocalRules(settings: settings).verdict(for: click(showing: privacy)) == refusal)
    }

    @Test func aBlockOfSystemSettingsWinsOverAnAllowedPart() {
        var settings = SafetySettings()
        settings.allow(part: privacy)
        settings.block(app: settingsApp)
        let rules = LocalRules(settings: settings)
        let blocked = Verdict.refuse(reason: "You blocked this app in FlyHigh's settings.")
        #expect(rules.verdict(for: click(showing: appearance)) == blocked)
        #expect(rules.verdict(for: click(showing: privacy)) == blocked)
    }

    // MARK: The list

    @Test func everyPartNamesItsAppAndIsNotAlsoAWholeApp() {
        #expect(!OffLimitsParts.starting.isEmpty)
        let wholeApps = Set(OffLimitsApps.starting.flatMap(\.bundleIdentifiers).map { $0.lowercased() })
        for part in OffLimitsParts.starting {
            #expect(!part.name.isEmpty && !part.appName.isEmpty && !part.identifier.isEmpty)
            #expect(!part.appBundleIdentifiers.isEmpty)
            for identifier in part.appBundleIdentifiers + part.processBundleIdentifiers {
                #expect(!wholeApps.contains(identifier.lowercased()))
            }
        }
    }

    // MARK: A stored setting from before parts existed

    @Test func anOldAllowanceOfAllOfSystemSettingsIsDroppedAndDoesNotOpenThePart() throws {
        let stored = """
            {"pauseMilliseconds": 3000, "pausesTurnedOff": [], "blockedApps": [],
             "allowedApps": ["com.apple.systempreferences", "com.apple.settings.PrivacySecurity.extension",
                             "com.apple.Terminal"]}
            """
        let settings = try JSONDecoder().decode(SafetySettings.self, from: Data(stored.utf8))
        #expect(settings.allowedApps == ["com.apple.terminal"])
        #expect(settings.allowedParts.isEmpty)
        let rules = LocalRules(settings: settings)
        #expect(rules.verdict(for: click(showing: appearance)) == .allow)
        #expect(rules.verdict(for: click(showing: privacy)) == refusal)
    }

    @Test func anOldBlockOfSystemSettingsIsKept() throws {
        let stored = #"{"blockedApps": ["com.apple.systempreferences"]}"#
        let settings = try JSONDecoder().decode(SafetySettings.self, from: Data(stored.utf8))
        #expect(settings.blockedApps == [settingsApp])
        #expect(isBlocked(LocalRules(settings: settings).verdict(for: click(showing: appearance))))
    }

    @Test func anAllowedPartSurvivesSavingAndLoading() throws {
        let suite = "flyhigh.safety.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var settings = SafetySettings()
        settings.allow(part: privacy)
        settings.allow(app: "com.apple.Terminal")
        try settings.save(to: defaults)
        let loaded = SafetySettings.load(from: defaults)
        #expect(loaded == settings)
        #expect(LocalRules(settings: loaded).verdict(for: click(showing: privacy)) == .allow)
    }
}

private func isBlocked(_ verdict: Verdict) -> Bool {
    verdict == .refuse(reason: "You blocked this app in FlyHigh's settings.")
}
