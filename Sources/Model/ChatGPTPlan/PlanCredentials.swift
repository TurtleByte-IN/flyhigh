import Foundation

/// One ChatGPT account this Mac was registered for: the client OpenAI issued for it during
/// sign-in, who it is, and its tokens while it is signed in.
///
/// "Keep a separate protected credential record for each issued client ID and its verified
/// account identity" (https://developers.openai.com/siwc, "Registration and sign-in", step 5,
/// read 17 December 2026). Signing out clears the three tokens and keeps the rest, so the next
/// sign-in reuses the issued client.
struct PlanRegistration: Codable, Sendable, Equatable {
    /// The client OpenAI issued for this account and workspace, such as `oaiapp_…`.
    var clientID: String
    /// The validated ID token's `sub`.
    var subject: String
    var email: String?
    var name: String?
    var idToken: String?
    var accessToken: String?
    var refreshToken: String?
    /// The scopes the token response granted.
    var scopes: [String] = []
    var expiresAt: Date?
    /// OpenAI's `earliest_refresh_at`: a refresh before this is not wanted.
    var earliestRefreshAt: Date?

    var isSignedIn: Bool { accessToken != nil && refreshToken != nil }
    /// A valid ID token alone does not authorize plan usage: this scope does.
    var allowsPlanUsage: Bool { scopes.contains(PlanAuth.planScope) }

    mutating func clearTokens() {
        idToken = nil
        accessToken = nil
        refreshToken = nil
        expiresAt = nil
        earliestRefreshAt = nil
    }
}

/// Everything the plan route keeps, as one Keychain item: this Mac's host id, the registered
/// accounts and which one is in use.
struct PlanRegistry: Codable, Sendable, Equatable {
    /// "Generate and persist a stable `ext_agent_host_id` for each host… before its first
    /// sign-in" (https://developers.openai.com/siwc/token-sharing-open-source). It is an opaque
    /// name for this Mac, not a credential. It lives in the Keychain item because that item
    /// never leaves this Mac, which is exactly the lifetime a host id should have.
    var hostID: String
    /// The account requests run on, or the one last signed out of.
    var activeClientID: String?
    var registrations: [PlanRegistration] = []

    static func new() -> PlanRegistry {
        PlanRegistry(hostID: "urn:uuid:" + UUID().uuidString.lowercased())
    }

    var active: PlanRegistration? {
        registrations.first { $0.clientID == activeClientID }
    }

    mutating func update(_ clientID: String, _ change: (inout PlanRegistration) -> Void) {
        guard let index = registrations.firstIndex(where: { $0.clientID == clientID }) else { return }
        change(&registrations[index])
    }

    /// The name the registry is saved under in a `ModelKeyStore`.
    static let storeName = "openai-chatgpt-plan"

    /// The saved registry, or `nil` when nothing was ever saved.
    static func load(from keys: any ModelKeyStore) throws -> PlanRegistry? {
        guard let text = try keys.read(provider: storeName) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try decoder.decode(PlanRegistry.self, from: Data(text.utf8))
    }

    func save(to keys: any ModelKeyStore) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        try keys.save(String(decoding: try encoder.encode(self), as: UTF8.self), provider: Self.storeName)
    }
}
