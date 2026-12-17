import CryptoKit
import Foundation

/// The requests of Sign in with ChatGPT for an open-source app, and how their answers are read.
///
/// Sources, read 17 December 2026 (one export of every page: https://developers.openai.com/siwc/llms-full.txt):
/// - "Registration and sign-in": the authorize parameters, the callback, the code exchange.
/// - "Accounts and sessions": refreshing, signing in again, ending the session.
/// - "Token reference": the token response and its lifetimes.
/// - "Errors and recovery": which refresh errors mean the sign-in is over.
/// - The endpoints are the ones https://auth.openai.com/.well-known/openid-configuration lists.
///
/// No client secret and no key of ours is involved: "This direct flow needs neither a client
/// secret nor a partner API key." OpenAI registers a client for each user during their first
/// sign-in, so the app's publisher registers nothing.
enum PlanAuth {
    static let authorize = URL(string: "https://auth.openai.com/api/accounts/authorize")!
    static let token = URL(string: "https://auth.openai.com/api/accounts/oauth/token")!
    static let discovery = URL(string: "https://auth.openai.com/.well-known/openid-configuration")!
    /// The `revocation_endpoint` the discovery document listed on 17 December 2026, used when the
    /// document cannot be fetched at sign-out.
    static let knownRevocation = URL(string: "https://auth.openai.com/api/accounts/oauth/revoke")!
    static let signingKeys = URL(string: "https://auth.openai.com/.well-known/jwks.json")!
    static let models = URL(string: "https://api.openai.com/v1/models")!
    static let resource = "https://api.openai.com/v1"

    /// "`dynamic_agent_client` is the first-time registration entrypoint, not the client ID to
    /// save or use for token exchange."
    static let registrationClientID = "dynamic_agent_client"
    /// "Your app's actual name… Use it consistently across installations."
    static let appName = "FlyHigh"
    static let planScope = "chatgpt.tokens.use.direct"
    /// "Identity scopes: `openid profile email`. ChatGPT plan usage scopes: `offline_access
    /// resource.invoke chatgpt.tokens.use.direct`."
    static let scope = "openid profile email offline_access resource.invoke \(planScope)"

    /// Refresh errors after which the tokens are of no use: "Clear unusable tokens and repeat
    /// OAuth with the saved issued client ID."
    static let endedSessionCodes: Set<String> = [
        "invalid_grant", "invalid_refresh_token", "token_expired", "refresh_token_expired",
        "refresh_token_invalidated", "refresh_token_reused",
    ]

    /// The fresh random values of one sign-in attempt.
    struct Attempt: Sendable {
        let state = random()
        let nonce = random()
        let verifier = random()
        /// "The base64url-encoded SHA-256 digest of the PKCE verifier, without padding."
        var challenge: String { Data(SHA256.hash(data: Data(verifier.utf8))).base64URL }

        private static func random() -> String {
            var generator = SystemRandomNumberGenerator()
            return Data((0..<32).map { _ in UInt8.random(in: .min ... .max, using: &generator) }).base64URL
        }
    }

    /// The page the browser is opened at. `saved` is the account signing in again; `nil`
    /// registers a new client.
    static func authorizeURL(
        attempt: Attempt, redirectURI: String, hostID: String, saved: PlanRegistration?
    ) -> URL {
        var fields: [(String, String)] = [
            ("response_type", "code"),
            ("client_id", saved?.clientID ?? registrationClientID),
            ("redirect_uri", redirectURI),
            ("scope", scope),
            ("resource", resource),
            ("ext_agent_host_id", hostID),
            ("state", attempt.state),
            ("nonce", attempt.nonce),
            ("code_challenge_method", "S256"),
            ("code_challenge", attempt.challenge),
        ]
        if let saved {
            // "Omit your app's `agent_name_hint` from reauthorization requests."
            if let idToken = saved.idToken { fields.append(("id_token_hint", idToken)) }
            if let email = saved.email { fields.append(("login_hint", email)) }
            // The person signed in before without allowing plan usage and now asks for it again:
            // "repeat OAuth with the saved client ID and the complete requested scope set…
            // the existing OAuth `prompt=consent` mechanism remains supported" ("Errors and
            // recovery", "ChatGPT plan use isn't enabled").
            if saved.isSignedIn, !saved.allowsPlanUsage { fields.append(("prompt", "consent")) }
        } else {
            fields.append(("agent_name_hint", appName))
        }
        var components = URLComponents(url: authorize, resolvingAgainstBaseURL: false)!
        components.percentEncodedQuery = encoded(fields)
        return components.url!
    }

    static func exchange(code: String, clientID: String, attempt: Attempt, redirectURI: String) -> URLRequest {
        form(token, [
            ("grant_type", "authorization_code"), ("client_id", clientID), ("code", code),
            ("code_verifier", attempt.verifier), ("redirect_uri", redirectURI), ("resource", resource),
        ])
    }

    /// "POST form-encoded `grant_type=refresh_token`, the issued `client_id` saved with this
    /// token set…, the saved `refresh_token`, and `resource`…; omit `scope` to retain the grant."
    static func refresh(_ refreshToken: String, clientID: String) -> URLRequest {
        form(token, [
            ("grant_type", "refresh_token"), ("client_id", clientID),
            ("refresh_token", refreshToken), ("resource", resource),
        ])
    }

    /// "Send a form-encoded `POST` with `token=<REFRESH_TOKEN>`, `token_type_hint=refresh_token`,
    /// and the issued `client_id`."
    static func revoke(_ refreshToken: String, clientID: String, at endpoint: URL) -> URLRequest {
        form(endpoint, [("token", refreshToken), ("token_type_hint", "refresh_token"), ("client_id", clientID)])
    }

    static func form(_ url: URL, _ fields: [(String, String)]) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = Data(encoded(fields).utf8)
        return request
    }

    /// Every value is percent-encoded down to RFC 3986's unreserved characters, so a `+` in an
    /// email address or a `/` in a URL arrives as itself.
    private static func encoded(_ fields: [(String, String)]) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return fields.map { "\($0)=\($1.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }
            .joined(separator: "&")
    }

    /// Sends a small request and returns its whole body.
    static func send(_ request: URLRequest, over transport: any ModelTransport) async throws -> (status: Int, body: String) {
        var body = ""
        let status = try await transport.send(request) { _, line in
            if body.utf8.count < 1 << 20 { body += line + "\n" }
        }
        return (status, body)
    }

    /// The token endpoint's answer: "The token response includes `access_token`, `refresh_token`,
    /// `id_token`, `token_type`, `expires_in`, `scope`, and `earliest_refresh_at`."
    struct TokenResponse: Decodable {
        var accessToken: String?
        var refreshToken: String?
        var idToken: String?
        var expiresIn: Double?
        var scope: String?
        /// The docs name this field and not its type: Unix seconds and ISO 8601 text are both read.
        var earliestRefreshAt: Date?

        private enum Keys: String, CodingKey {
            case accessToken = "access_token"
            case refreshToken = "refresh_token"
            case idToken = "id_token"
            case expiresIn = "expires_in"
            case scope
            case earliestRefreshAt = "earliest_refresh_at"
        }

        init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: Keys.self)
            accessToken = values.lenient(String.self, .accessToken)
            refreshToken = values.lenient(String.self, .refreshToken)
            idToken = values.lenient(String.self, .idToken)
            expiresIn = values.lenient(Double.self, .expiresIn)
            scope = values.lenient(String.self, .scope)
            if let seconds = values.lenient(Double.self, .earliestRefreshAt) {
                earliestRefreshAt = Date(timeIntervalSince1970: seconds)
            } else if let text = values.lenient(String.self, .earliestRefreshAt) {
                earliestRefreshAt = Double(text).map { Date(timeIntervalSince1970: $0) }
                    ?? (try? Date(text, strategy: .iso8601))
            }
        }

        var scopes: [String]? { scope?.split(whereSeparator: { $0 == " " || $0 == "+" }).map(String.init) }

        static func read(_ body: String) -> TokenResponse? {
            try? JSONDecoder().decode(TokenResponse.self, from: Data(body.utf8))
        }
    }

    /// The machine-readable code and the text of an error body. OAuth answers
    /// `{"error": "invalid_grant", "error_description": "…"}`, the API answers
    /// `{"error": {"code": "…", "message": "…"}}`, and admission to plan usage can answer
    /// `{"detail": "…"}` ("Errors and recovery", "Before a stream opens").
    static func failure(in body: String) -> (code: String?, message: String?) {
        guard let object = try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any] else {
            return (nil, nil)
        }
        if let code = object["error"] as? String {
            return (code, object["error_description"] as? String)
        }
        if let error = object["error"] as? [String: Any] {
            return (error["code"] as? String, error["message"] as? String)
        }
        return (nil, object["detail"] as? String)
    }
}
