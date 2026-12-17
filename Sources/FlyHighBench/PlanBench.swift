import Foundation
import Model

/// The ChatGPT plan side of the model bench: `flyhigh-bench model --plan`.
///
/// The bench keeps its own sign-in, in a Keychain item apart from the app's, because macOS ties
/// a Keychain item to the program that made it: the app's item would make macOS ask before the
/// bench may read it. The first run opens the browser to sign in; later runs of the same build
/// reuse the sign-in.
enum PlanBench {
    static let plan = ChatGPTPlan(keys: KeychainKeyStore.developerTools)

    /// Signs in when needed, prints what the account offers, and returns the model to time:
    /// the one asked for, else GPT-6.1 Terra when the plan offers it, else the plan's first.
    static func prepare(model: String?) async throws -> String {
        var state = await plan.currentState()
        let ready = if case .signedIn(let account) = state { account.allowsPlanUsage } else { false }
        if !ready {
            print("Opening the browser to sign in with ChatGPT. Approve there; this waits up to five minutes.")
            plan.startSignIn()
            for await next in plan.states() where next != .signingIn {
                state = next
                break
            }
        }
        guard case .signedIn(let account) = state, account.allowsPlanUsage else {
            throw BenchError("the ChatGPT sign-in did not finish: \(state)")
        }
        print("Signed in with ChatGPT\(account.email.map { " as \($0)" } ?? ""). Usage: \(ChatGPTPlan.usageSettingsURL)")

        let models = try await plan.models()
        print("Models this account offers on its plan:")
        models.forEach { print("    \($0.id)  (\($0.displayName))") }
        let terra = ModelChoice.terra.model
        let offersTerra = models.contains { $0.id == terra }
        print("\(terra) is \(offersTerra ? "" : "NOT ")offered on this plan.")
        if let model { return model }
        if offersTerra { return terra }
        guard let first = models.first else { throw BenchError("this account offers no model on its plan") }
        print("Timing \(first.id) instead.")
        return first.id
    }

    static func signOut() async {
        switch await plan.signOut() {
        case .signedOut: print("Signed out of ChatGPT.")
        case .signedOutLocallyOnly:
            print("Signed out on this Mac. OpenAI could not be told: disconnect FlyHigh in ChatGPT's settings to be sure.")
        case .keychainRefused(let reason): print("Could not remove the sign-in from the Keychain: \(reason)")
        }
    }
}
