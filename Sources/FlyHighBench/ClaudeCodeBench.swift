import Foundation
import Model

/// The model bench's part for Claude through the user's Claude Code (`--provider claude-code`).
/// It is asked twice, so the cost of the second program can be read off the table:
///
/// - "started with the request": Claude Code is started by the turn itself, as on the first
///   turn after FlyHigh opens when nothing warmed it up. The times include starting it.
/// - "started ahead": Claude Code was started `startAheadSeconds` before the turn, as the app
///   does between turns. The times are what a turn pays with the program kept open.
///
/// Every request is billed to the Claude sign-in of whoever runs the bench.
extension ModelBench {
    /// How long before a turn the program is started in the "started ahead" rows. Claude Code
    /// is ready 130 to 500 ms after it starts; this leaves it time to spare.
    static let startAheadSeconds = 2.0

    static func claudeCodeConfigurations(model: String, reasoning: ModelSettings.Reasoning) -> [Configuration] {
        var settings = ModelSettings()
        settings.choice = ModelChoice(.claudeCode, model: model)
        settings.reasoning = reasoning
        let name = "\(ProviderID.claudeCode.rawValue) \(model)"
        return [
            Configuration(name: "\(name), started with the request", settings: settings),
            Configuration(name: "\(name), started ahead", settings: settings, startAheadSeconds: startAheadSeconds),
        ]
    }

    /// One line saying what was found, and for a state that cannot be timed, what to do.
    static func describe(_ status: ClaudeCodeStatus) -> String {
        switch status {
        case .notInstalled:
            "Claude Code: not installed (\(ClaudeCode.installPage.absoluteString))"
        case .outdated(let found, let needs):
            "Claude Code: \(found.version) at \(found.path) is too old; this route needs \(needs)"
        case .signedOut(let found):
            "Claude Code: \(found.version) at \(found.path), signed out. Sign in with: \(ClaudeCode.signInCommand)"
        case .ready(let found):
            "Claude Code: \(found.version) at \(found.path), signed in"
        }
    }
}
