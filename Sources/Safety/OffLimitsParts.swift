/// A part of an app FlyHigh will not touch until the user allows that part, while the rest of
/// the app is open to it.
public struct OffLimitsPart: Sendable, Equatable {
    /// The name shown to the user in a refusal and in settings.
    public let name: String
    /// What names the part: the identifier Hands reports while it is showing
    /// (`ProposedAction.targetPart`), and what `SafetySettings.allow(part:)` takes. Compared
    /// without regard to case.
    public let identifier: String
    /// What else Hands reports while the part is showing, on other versions of the app.
    let otherIdentifiers: [String]
    /// The app the part belongs to, as shown to the user.
    public let appName: String
    public let appBundleIdentifiers: [String]
    /// Other names an action may give the app.
    public let otherAppNames: [String]
    /// Processes that draw this part and nothing else. An action aimed at one is in the part.
    public let processBundleIdentifiers: [String]
    /// URL schemes that open the app at a page. Lowercase ASCII, as are the two lists below.
    let schemes: [String]
    /// A URL of one of `schemes` leads to the part when it holds one of these words.
    let wordsInLinks: [String]
    /// A path leads to the part when it holds one of these file names.
    let fileNames: [String]

    /// Whether Hands reports this part when it reports `shown`, compared without regard to
    /// case. A suffix after `*` is the app's own and is left out: macOS 26 names some pages
    /// `<process>*<suffix>`.
    func isNamed(by shown: String) -> Bool {
        let base = shown.split(separator: "*", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? shown
        return ([identifier] + otherIdentifiers).contains { $0.caseInsensitiveCompare(base) == .orderedSame }
    }

    /// Whether opening this text, typing it into an address bar or following it as a link lands
    /// in the part.
    func isOpened(by text: String) -> Bool {
        var text = text
        return text.withUTF8 { bytes in
            let holds = { (word: String) in Wording.holds(bytes, lowercaseASCII: word) }
            return fileNames.contains(where: holds) || (schemes.contains(where: holds) && wordsInLinks.contains(where: holds))
        }
    }
}

/// The starting list of off-limits parts of apps: the only place it is written.
///
/// Decided by Tilak on 17 December 2026: the Privacy and Security settings are off limits, the
/// rest of System Settings is not. Allowing System Settings as an app does not open the part;
/// the user allows it by itself (`SafetySettings.allow(part:)`).
///
/// Read on 17 December 2026 on a Mac running macOS 27.2.1, with System Settings hidden and its
/// accessibility tree read while pages were opened by URL:
/// - The sidebar is an outline with the accessibility identifier
///   `com.apple.settings.sidebar.collectionView`. The selected row holds a button whose
///   identifier names the page: `com.apple.settings.privacyAndSecurity`,
///   `com.apple.settings.appearance`, `com.apple.settings.general`, … An accessibility
///   identifier is set by the app's developer and is not translated; the window's title and the
///   row's label are.
/// - Every page under Privacy and Security (Accessibility, Screen Recording, Full Disk Access,
///   Input Monitoring, Microphone, FileVault) leaves that row selected. So one identifier
///   covers them all.
/// - Each page is drawn by its own process. Privacy and Security's is
///   `com.apple.settings.PrivacySecurity.extension`
///   (`/System/Library/ExtensionKit/Extensions/SecurityPrivacyExtension.appex`).
/// - That extension's `Info.plist` (`SettingsExtensionAttributes`) names what else opens it:
///   `allowsXAppleSystemPreferencesURLScheme`, `legacyBundleIdentifier`
///   `com.apple.preference.security` and `legacyPrefPaneBundleName` `Security.prefPane`. Its
///   sub-pages are reached with `?Privacy_…` after either identifier. Every one of these holds
///   the word "security" or "privacy", which is what a link is tested for: a link to a page
///   Apple adds later under the same extension is caught too.
///
/// Read in the virtual Mac on 18 December 2026, macOS 26.6.2 (FLY-33): the sidebar names each
/// page by the process that draws it, so Hands reports Privacy and Security there as
/// `com.apple.settings.PrivacySecurity.extension`, also on its sub-pages.
public enum OffLimitsParts {
    public static let starting: [OffLimitsPart] = [
        OffLimitsPart(
            name: "Privacy & Security",
            identifier: "com.apple.settings.privacyAndSecurity",
            otherIdentifiers: ["com.apple.settings.PrivacySecurity.extension"],
            appName: "System Settings",
            appBundleIdentifiers: ["com.apple.systempreferences"],
            otherAppNames: ["System Preferences"],
            processBundleIdentifiers: ["com.apple.settings.PrivacySecurity.extension"],
            schemes: ["x-apple.systempreferences:"],
            wordsInLinks: ["security", "privacy"],
            fileNames: ["security.prefpane", "securityprivacyextension.appex"]
        ),
    ]

    /// Lowercased bundle identifier of an app → its off-limits parts.
    static let byApp: [String: [OffLimitsPart]] = {
        var table: [String: [OffLimitsPart]] = [:]
        for part in starting {
            for identifier in part.appBundleIdentifiers { table[identifier.lowercased(), default: []].append(part) }
        }
        return table
    }()

    /// Folded app name → its off-limits parts, for an action that names an app without an
    /// identifier.
    static let byAppName: [String: [OffLimitsPart]] = {
        var table: [String: [OffLimitsPart]] = [:]
        for part in starting {
            for name in [part.appName] + part.otherAppNames { table[Wording.folded(name), default: []].append(part) }
        }
        return table
    }()

    /// Lowercased bundle identifier of a process that draws only one part → that part.
    static let byProcess: [String: OffLimitsPart] = {
        var table: [String: OffLimitsPart] = [:]
        for part in starting {
            for identifier in part.processBundleIdentifiers { table[identifier.lowercased()] = part }
        }
        return table
    }()

    /// Bundle identifiers that were whole-app entries of the starting list before parts existed.
    /// A stored allowance for one of them is dropped: see `SafetySettings.init(from:)`.
    static let formerWholeAppIdentifiers: Set<String> = Set(
        starting.flatMap { $0.appBundleIdentifiers + $0.processBundleIdentifiers }.map { $0.lowercased() }
    )
}
