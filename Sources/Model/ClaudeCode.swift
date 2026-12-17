import Foundation

/// Claude on the user's Claude plan, through the Claude Code program they installed and signed
/// in to. The slower route beside a Claude key: a second program sits between seeing and
/// acting, the one decided exception to "one process" (AGENTS.md, "Decisions that bind every
/// change").
///
/// What Anthropic allows and what this route must keep, read 17 December 2026 at
/// https://code.claude.com/docs/en/legal-and-compliance ("Can customers offer Claude Code in
/// their products?" and "Authentication and credential use"):
/// - "The Claude Code binary must not be modified. Claude Code must be installed and run as
///   published by Anthropic, and customers may not remove, disable, or restrict any
///   authentication method built into it". FlyHigh runs the program the user installed, with
///   the user's own environment and settings for signing in, and passes no flag that touches
///   how it signs in.
/// - "Each end user must authenticate with their own" credentials and is "billed directly".
///   FlyHigh has no account of its own in this route and pays for nothing.
/// - Developers "may not collect, store, or intermediate Claude.ai credentials or session
///   tokens — sign-in to a Claude account must complete through Anthropic's own flow". FlyHigh
///   never reads Claude Code's sign-in, never offers one, and asks only `claude auth status`
///   whether the user is signed in. The user signs in in Terminal, with `signInCommand`.
/// - A product "can accurately say, in plain text, that [it] runs Claude Code", but may not use
///   the name or logo as its own feature's name. Screens must follow that.
public enum ClaudeCode {
    /// The oldest Claude Code this route runs with: the first that has `--permission-prompts`
    /// (https://code.claude.com/docs/en/cli-reference, "CLI flags").
    public static let minimumVersion = "2.1.259"

    /// What the user types in Terminal to sign in. FlyHigh never signs in for them.
    public static let signInCommand = "claude auth login"

    /// Where Anthropic says how to install Claude Code.
    public static let installPage = URL(string: "https://code.claude.com/docs/en/setup")!

    /// Finds the user's Claude Code and asks it for its version and whether it is signed in.
    /// It starts the program twice and takes a few hundred milliseconds: never call it on the
    /// main thread's time, and not before every turn.
    public static func status(settings: ModelSettings = .load()) async -> ClaudeCodeStatus {
        await status(settings: settings, launcher: SystemLauncher(), environment: ProcessInfo.processInfo.environment)
    }

    static func status(
        settings: ModelSettings, launcher: any ProgramLauncher, environment: [String: String]
    ) async -> ClaudeCodeStatus {
        guard let path = locate(settings: settings, launcher: launcher, environment: environment) else {
            return .notInstalled
        }
        let executable = URL(fileURLWithPath: path)
        // `claude --version` prints "2.1.351 (Claude Code)".
        guard let printed = try? await launcher.run(executable, arguments: ["--version"]), printed.status == 0,
              let version = printed.output.split(whereSeparator: { $0 == " " || $0 == "\n" }).first.map(String.init),
              version.first?.isNumber == true
        else { return .notInstalled }
        let installation = ClaudeCodeInstallation(path: path, version: version)
        guard isVersion(version, atLeast: minimumVersion) else {
            return .outdated(installation, needs: minimumVersion)
        }
        // "Show authentication status as JSON. ... Exits with code 0 if logged in, 1 if not."
        // Only `loggedIn` is read; the account the output also names is never kept or shown.
        struct Answer: Decodable { let loggedIn: Bool }
        guard let asked = try? await launcher.run(executable, arguments: ["auth", "status"]),
              let answer = try? JSONDecoder().decode(Answer.self, from: Data(asked.output.utf8)), answer.loggedIn
        else { return .signedOut(installation) }
        return .ready(installation)
    }

    /// Where Claude Code is: the path in the settings when one is set, otherwise the first
    /// `claude` on the search path, then the places its installers use. An app started from
    /// Finder does not get the shell's search path, so those places are tried by name:
    /// the native installer's launcher is `~/.local/bin/claude`
    /// (https://code.claude.com/docs/en/setup), and Homebrew links into `/opt/homebrew/bin` on
    /// Apple silicon.
    static func locate(
        settings: ModelSettings, launcher: any ProgramLauncher, environment: [String: String]
    ) -> String? {
        if !settings.claudeCodePath.isEmpty {
            let path = (settings.claudeCodePath as NSString).expandingTildeInPath
            return launcher.isExecutable(path) ? path : nil
        }
        let home = environment["HOME"] ?? NSHomeDirectory()
        let folders = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
            + ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"]
        return folders.lazy.map { "\($0)/claude" }.first(where: launcher.isExecutable)
    }

    static func isVersion(_ version: String, atLeast minimum: String) -> Bool {
        func parts(_ text: String) -> [Int] {
            text.split(separator: ".").map { Int($0.prefix(while: \.isNumber)) ?? 0 }
        }
        let (have, need) = (parts(version), parts(minimum))
        for index in 0..<max(have.count, need.count) {
            let (left, right) = (index < have.count ? have[index] : 0, index < need.count ? need[index] : 0)
            if left != right { return left > right }
        }
        return true
    }
}

/// The user's Claude Code, as found.
public struct ClaudeCodeInstallation: Sendable, Hashable {
    /// The program's path.
    public let path: String
    /// What it prints for `--version`, such as `2.1.351`.
    public let version: String

    public init(path: String, version: String) {
        self.path = path
        self.version = version
    }
}

/// Whether Claude can run through the user's Claude Code.
public enum ClaudeCodeStatus: Sendable, Hashable {
    /// No Claude Code was found. `ClaudeCode.installPage` says how to install it.
    case notInstalled
    /// Claude Code is installed and too old for this route: it must be updated to `needs`.
    case outdated(ClaudeCodeInstallation, needs: String)
    /// Claude Code is installed and nobody is signed in. `ClaudeCode.signInCommand` signs in.
    case signedOut(ClaudeCodeInstallation)
    /// Claude Code is installed and signed in.
    case ready(ClaudeCodeInstallation)
}

/// How fast each choice of model has answered on this Mac. Every finished reply adds one time,
/// so a settings screen can show a key and a plan route side by side with real numbers.
public enum RouteSpeed {
    /// What was measured for one choice.
    public struct Measured: Sendable, Equatable {
        /// The middle value of the kept times, in milliseconds, from sending a turn to its
        /// first whole command line: the moment the hands could start.
        public let firstCommandMilliseconds: Double
        /// How many replies that is the middle of, at most `RouteSpeed.kept`.
        public let replies: Int
    }

    /// How many of the newest times are kept per choice.
    public static let kept = 20
    public static let storageKey = "flyhigh.model.speed"

    /// `nil` until a reply through this choice has finished on this Mac.
    public static func measured(for choice: ModelChoice, in defaults: UserDefaults = .standard) -> Measured? {
        guard let times = load(defaults)[name(choice)], !times.isEmpty else { return nil }
        // Nearest rank, as the bench does: always one of the measured values.
        let sorted = times.sorted()
        return Measured(firstCommandMilliseconds: sorted[(sorted.count - 1) / 2], replies: sorted.count)
    }

    /// Forgets every measured time.
    public static func clear(in defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: storageKey)
    }

    static func record(_ milliseconds: Double, for choice: ModelChoice, in defaults: UserDefaults) {
        var all = load(defaults)
        all[name(choice)] = Array(((all[name(choice)] ?? []) + [milliseconds]).suffix(kept))
        defaults.set(all, forKey: storageKey)
    }

    private static func load(_ defaults: UserDefaults) -> [String: [Double]] {
        defaults.dictionary(forKey: storageKey) as? [String: [Double]] ?? [:]
    }

    private static func name(_ choice: ModelChoice) -> String { "\(choice.provider)/\(choice.model)" }
}
