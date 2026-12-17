/// An app FlyHigh will not touch until the user allows it.
public struct OffLimitsApp: Sendable, Equatable {
    public enum Group: String, Sendable, CaseIterable {
        case passwordManager
        case keychain
        case privacySettings
        case terminal
    }

    /// The name shown to the user in a refusal and in settings.
    public let name: String
    public let bundleIdentifiers: [String]
    public let group: Group
}

/// The starting list of off-limits apps: the only place it is written.
///
/// Decided by Tilak on 17 December 2026: password managers, Keychain Access, the Privacy and
/// Security settings and Terminal apps. The user allows or blocks any app in `SafetySettings`.
///
/// Every identifier was read on 17 December 2026 from one of three places, named per line:
/// - `Mac`: the app's own `Info.plist` on a Mac running macOS 27.2.
/// - `Store`: the app's record in Apple's App Store (`https://itunes.apple.com/search`, `bundleId`).
/// - `cask`: the app's Homebrew cask (`https://formulae.brew.sh/api/cask/<name>.json`), which
///   names the identifier in the files the app leaves behind.
///
/// Privacy and Security is a pane of System Settings, and an action carries only the app's
/// identifier, not the pane. So all of System Settings is off limits until the user allows it.
public enum OffLimitsApps {
    public static let starting: [OffLimitsApp] = [
        // Password managers
        app("Passwords", .passwordManager, "com.apple.Passwords"),  // Mac
        app("1Password", .passwordManager, "com.1password.1password"),  // Mac, cask
        app("Bitwarden", .passwordManager, "com.bitwarden.desktop"),  // Store, cask
        app("Dashlane", .passwordManager, "com.dashlane.dashlanephonefinal"),  // Store
        app("LastPass", .passwordManager, "com.lastpass.lastpassmacdesktop", "com.lastpass.LastPass"),  // cask
        app("NordPass", .passwordManager, "com.nordsec.nordpass"),  // cask
        app("Proton Pass", .passwordManager, "me.proton.pass.electron"),  // cask
        app("KeePassXC", .passwordManager, "org.keepassxc.keepassxc"),  // cask
        app("Enpass", .passwordManager, "in.sinew.Enpass-Desktop"),  // cask
        app("Strongbox", .passwordManager, "com.markmcguill.strongbox", "com.markmcguill.strongbox.pro"),  // Store
        app(
            "Keeper", .passwordManager,
            "com.keepersecurity.passwordmanager",  // cask
            "com.callpod.keepermac.lite"  // Store
        ),

        // Keychain Access
        app("Keychain Access", .keychain, "com.apple.keychainaccess"),  // Mac

        // Privacy and Security settings
        app(
            "System Settings", .privacySettings,
            "com.apple.systempreferences",  // Mac
            "com.apple.settings.PrivacySecurity.extension"  // Mac: the pane's own process
        ),

        // Terminal apps
        app("Terminal", .terminal, "com.apple.Terminal"),  // Mac
        app("iTerm", .terminal, "com.googlecode.iterm2"),  // cask
        app("Warp", .terminal, "dev.warp.Warp-Stable"),  // cask
        app("kitty", .terminal, "net.kovidgoyal.kitty"),  // cask
        app("WezTerm", .terminal, "com.github.wez.wezterm"),  // cask
        app("Ghostty", .terminal, "com.mitchellh.ghostty"),  // cask
        app("Alacritty", .terminal, "org.alacritty"),  // cask
        app("Hyper", .terminal, "co.zeit.hyper"),  // cask
        app("Tabby", .terminal, "org.tabby"),  // cask
        app("Rio", .terminal, "com.raphaelamorim.rio"),  // cask
        app("Tern", .terminal, "so.stencil.tern"),  // Mac
        app("Termius", .terminal, "com.termius.mac"),  // Store
        app("Prompt", .terminal, "com.panic.prompt.3"),  // Store
    ]

    private static func app(_ name: String, _ group: OffLimitsApp.Group, _ identifiers: String...) -> OffLimitsApp {
        OffLimitsApp(name: name, bundleIdentifiers: identifiers, group: group)
    }

    /// Lowercased bundle identifier → the app.
    static let byIdentifier: [String: OffLimitsApp] = {
        var table: [String: OffLimitsApp] = [:]
        for app in starting {
            for identifier in app.bundleIdentifiers { table[identifier.lowercased()] = app }
        }
        return table
    }()

    /// Folded name → the app, for an action that names an app without an identifier.
    static let byName: [String: OffLimitsApp] = {
        var table: [String: OffLimitsApp] = [:]
        for app in starting { table[Wording.folded(app.name)] = app }
        return table
    }()
}
