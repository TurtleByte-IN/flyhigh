import CryptoKit
import Foundation
import Security
import Synchronization
import Testing

@testable import Model

// MARK: Support

/// A key store in memory.
final class MemoryKeys: ModelKeyStore, Sendable {
    private let items = Mutex<[String: String]>([:])
    func read(provider: String) throws -> String? { items.withLock { $0[provider] } }
    func save(_ key: String, provider: String) throws { items.withLock { $0[provider] = key } }
    func delete(provider: String) throws { items.withLock { $0[provider] = nil } }
}

/// Signs ID tokens as OpenAI does (RS256), with a key made for the test and held in memory only.
struct TestSigner {
    let kid = "test-key-1"
    private let key: SecKey

    init() throws {
        let attributes: [String: Any] = [kSecAttrKeyType as String: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits as String: 2048]
        key = try #require(SecKeyCreateRandomKey(attributes as CFDictionary, nil))
    }

    /// The public key as OpenAI publishes its own: a JSON Web Key set.
    var published: String {
        get throws {
            let publicKey = try #require(SecKeyCopyPublicKey(key))
            // PKCS #1: SEQUENCE { INTEGER modulus, INTEGER exponent }.
            let der = [UInt8](try #require(SecKeyCopyExternalRepresentation(publicKey, nil)) as Data)
            var index = 0
            func field(_ tag: UInt8) throws -> ArraySlice<UInt8> {
                try #require(der[index] == tag)
                var length = Int(der[index + 1])
                index += 2
                if length & 0x80 != 0 {
                    let count = length & 0x7F
                    length = der[index..<index + count].reduce(0) { $0 << 8 | Int($1) }
                    index += count
                }
                defer { if tag == 0x02 { index += length } }
                return der[index..<index + length]
            }
            _ = try field(0x30)
            let modulus = Data(try field(0x02)).base64URL
            let exponent = Data(try field(0x02)).base64URL
            return #"{"keys":[{"kid":"\#(kid)","kty":"RSA","alg":"RS256","use":"sig","n":"\#(modulus)","e":"\#(exponent)"}]}"#
        }
    }

    func token(_ claims: [String: Any]) throws -> String {
        let header = try JSONSerialization.data(withJSONObject: ["alg": "RS256", "typ": "JWT", "kid": kid]).base64URL
        let payload = try JSONSerialization.data(withJSONObject: claims).base64URL
        let signature = try #require(SecKeyCreateSignature(
            key, .rsaSignatureMessagePKCS1v15SHA256, Data("\(header).\(payload)".utf8) as CFData, nil
        )) as Data
        return "\(header).\(payload).\(signature.base64URL)"
    }
}

/// Plays the browser: records the page FlyHigh opened and returns to the loopback callback.
final class TestBrowser: Sendable {
    private let opened = Mutex<[URL]>([])
    /// What the browser sends back, from the opened page's query. `nil` never returns.
    private let answer: @Sendable ([String: String]) -> [String: String]?

    init(answer: @escaping @Sendable ([String: String]) -> [String: String]?) {
        self.answer = answer
    }

    var pages: [[String: String]] { opened.withLock { $0.map(Self.query) } }

    static func query(of url: URL) -> [String: String] {
        var query: [String: String] = [:]
        for item in URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [] { query[item.name] = item.value }
        return query
    }

    /// Calls the callback as a browser would, and returns the HTTP status it got.
    @discardableResult
    static func visit(_ redirect: String, _ fields: [String: String]) async throws -> Int {
        var components = try #require(URLComponents(string: redirect))
        components.queryItems = fields.map { URLQueryItem(name: $0, value: $1) }
        let (_, response) = try await URLSession.shared.data(from: try #require(components.url))
        return try #require(response as? HTTPURLResponse).statusCode
    }

    func open(_ url: URL) async -> Bool {
        opened.withLock { $0.append(url) }
        let page = Self.query(of: url)
        if let fields = answer(page), let redirect = page["redirect_uri"] {
            Task { _ = try? await Self.visit(redirect, fields) }
        }
        return true
    }
}

private let fixedNow = Date(timeIntervalSince1970: 1_800_000_000)
private let planScopes = "chatgpt.tokens.use.direct email offline_access openid profile resource.invoke"

private func plan(
    _ keys: MemoryKeys, _ transport: ScriptedTransport, browser: TestBrowser? = nil, timeout: Duration = .seconds(20)
) -> ChatGPTPlan {
    ChatGPTPlan(
        keys: keys, transport: transport, openBrowser: { url in await browser?.open(url) ?? false },
        timeout: timeout, now: { fixedNow }
    )
}

/// Starts a sign-in and waits for how it ends: the first state that is not `.signingIn`.
private func started(_ plan: ChatGPTPlan, _ target: ChatGPTPlan.SignIn = .lastOrNew) -> Task<ChatGPTPlanState, Never> {
    // The state is `.signingIn` from this call on, so the task below cannot see an older one.
    plan.startSignIn(target)
    return Task {
        for await state in plan.states() where state != .signingIn { return state }
        return .signingIn
    }
}

private func tokenAnswer(access: String = "access-token-1", refresh: String = "refresh-token-1", id: String?, scope: String = planScopes) -> String {
    var fields: [String: Any] = [
        "access_token": access, "refresh_token": refresh, "token_type": "Bearer", "expires_in": 3600, "scope": scope,
    ]
    if let id { fields["id_token"] = id }
    return String(decoding: try! JSONSerialization.data(withJSONObject: fields), as: UTF8.self)
}

private func form(_ request: URLRequest) -> [String: String] {
    var components = URLComponents()
    components.percentEncodedQuery = request.httpBody.map { String(decoding: $0, as: UTF8.self) }
    var fields: [String: String] = [:]
    for item in components.queryItems ?? [] { fields[item.name] = item.value }
    return fields
}

/// A registry with one account, signed in, whose access token ends `seconds` from now.
private func seeded(_ keys: MemoryKeys, expiresIn seconds: TimeInterval = 3600, scopes: String = planScopes) throws {
    var registry = PlanRegistry(hostID: "urn:uuid:11111111-2222-4333-8444-555555555555")
    registry.registrations = [PlanRegistration(
        clientID: "oaiapp_saved", subject: "subject-1", email: "alex+work@example.com", name: "Alex Morgan",
        idToken: "saved-id-token", accessToken: "access-token-old",
        refreshToken: "refresh-token-old", scopes: scopes.split(separator: " ").map(String.init),
        expiresAt: fixedNow.addingTimeInterval(seconds)
    )]
    registry.activeClientID = "oaiapp_saved"
    try registry.save(to: keys)
}

private func saved(_ keys: MemoryKeys) throws -> PlanRegistry {
    try #require(try PlanRegistry.load(from: keys))
}

private func planEngine(_ keys: MemoryKeys, _ transport: ScriptedTransport, _ change: (inout ModelSettings) -> Void = { _ in }) throws -> TurnEngine {
    var settings = settings(.terra, change)
    settings.openAIAuthentication = .chatGPTPlan
    return try TurnEngine(settings: settings, keys: keys, transport: transport, plan: plan(keys, transport))
}

// MARK: Signing in

@Suite struct ChatGPTSignInTests {
    @Test func aFirstSignInRegistersAClientValidatesTheIdentityAndSavesTheTokens() async throws {
        let signer = try TestSigner()
        let keys = MemoryKeys()
        // The browser returns only when the test says so: the ID token must be signed for the
        // nonce the page was opened with, so OpenAI's answer is written after the page is seen.
        let browser = TestBrowser { _ in nil }
        let transport = ScriptedTransport(.answer(body: "placeholder"), .answer(body: try signer.published))
        let plan = plan(keys, transport, browser: browser)
        #expect(await plan.currentState() == .signedOut)

        let exchange = started(plan)
        while browser.pages.isEmpty { await Task.yield() }
        let page = browser.pages[0]
        transport.replaceFirst(with: .answer(body: tokenAnswer(id: try signer.token([
            "iss": "https://auth.openai.com", "aud": ["oaiapp_issued"], "sub": "subject-1", "nonce": page["nonce"] ?? "",
            "email": "alex@example.com", "name": "Alex Morgan",
            "exp": fixedNow.timeIntervalSince1970 + 3600, "iat": fixedNow.timeIntervalSince1970,
        ]))))
        try await TestBrowser.visit(try #require(page["redirect_uri"]), [
            "code": "auth-code-1", "state": page["state"] ?? "", "client_id": "oaiapp_issued", "scope": planScopes,
        ])
        let state = await exchange.value

        guard case .signedIn(let account) = state else {
            Issue.record("not signed in: \(state)")
            return
        }
        #expect(account.id == "oaiapp_issued")
        #expect(account.email == "alex@example.com")
        #expect(account.allowsPlanUsage)

        // What the browser was sent, as "Registration and sign-in" lists it.
        #expect(page["client_id"] == "dynamic_agent_client")
        #expect(page["agent_name_hint"] == "FlyHigh")
        #expect(page["response_type"] == "code")
        #expect(page["scope"] == "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct")
        #expect(page["resource"] == "https://api.openai.com/v1")
        #expect(page["code_challenge_method"] == "S256")
        #expect(page["id_token_hint"] == nil)
        let redirect = try #require(page["redirect_uri"])
        #expect(redirect.wholeMatch(of: /http:\/\/127\.0\.0\.1:\d+\/auth\/callback/) != nil)
        let hostID = try #require(page["ext_agent_host_id"])
        #expect(hostID.hasPrefix("urn:uuid:"))

        // The code exchange: the issued client, never the registration one, and the PKCE verifier.
        let sent = form(transport.requests[0])
        #expect(transport.requests[0].url?.absoluteString == "https://auth.openai.com/api/accounts/oauth/token")
        #expect(sent["grant_type"] == "authorization_code")
        #expect(sent["client_id"] == "oaiapp_issued")
        #expect(sent["code"] == "auth-code-1")
        #expect(sent["redirect_uri"] == redirect)
        #expect(sent["resource"] == "https://api.openai.com/v1")
        let verifier = try #require(sent["code_verifier"])
        #expect(Data(SHA256.hash(data: Data(verifier.utf8))).base64URL == page["code_challenge"])

        let registry = try saved(keys)
        #expect(registry.hostID == hostID)
        #expect(registry.active?.accessToken == "access-token-1")
        #expect(registry.active?.refreshToken == "refresh-token-1")
        #expect(registry.active?.expiresAt == fixedNow.addingTimeInterval(3600))
        #expect(await plan.accounts().map(\.id) == ["oaiapp_issued"])
        #expect(try await plan.accessToken() == "access-token-1")
    }

    @Test func aCallbackWithAnotherStateIsRefusedAndADeclineStopsWithoutAnExchange() async throws {
        let keys = MemoryKeys()
        let browser = TestBrowser { _ in nil }
        let transport = ScriptedTransport()
        let plan = plan(keys, transport, browser: browser)
        let result = started(plan)
        while browser.pages.isEmpty { await Task.yield() }
        let page = browser.pages[0]
        let redirect = try #require(page["redirect_uri"])

        // Another page on this Mac calling the port does not end the sign-in.
        #expect(try await TestBrowser.visit(redirect, ["code": "stolen", "state": "not-the-state"]) == 400)
        #expect(try await TestBrowser.visit(redirect.replacingOccurrences(of: "/auth/callback", with: "/favicon.ico"), [:]) == 404)
        #expect(try await TestBrowser.visit(redirect, ["error": "access_denied", "state": page["state"] ?? ""]) == 200)

        #expect(await result.value == .failed(.declined))
        #expect(transport.requests.isEmpty)
        // The host id was saved before the browser opened; no account was.
        #expect(try saved(keys).registrations.isEmpty)
        #expect(try saved(keys).hostID == page["ext_agent_host_id"])
    }

    @Test func aSignInNobodyFinishesTimesOutAndACancelledOneLeavesNoFailure() async throws {
        let browser = TestBrowser { _ in nil }
        let slow = plan(MemoryKeys(), ScriptedTransport(), browser: browser, timeout: .milliseconds(150))
        let result = started(slow)
        #expect(await result.value == .failed(.timedOut))

        let cancelled = plan(MemoryKeys(), ScriptedTransport(), browser: browser)
        let after = started(cancelled)
        while browser.pages.count < 2 { await Task.yield() }
        cancelled.cancelSignIn()
        #expect(await after.value == .signedOut)
    }

    @Test func aBrowserThatDoesNotOpenIsAFailure() async throws {
        let plan = plan(MemoryKeys(), ScriptedTransport())
        let result = started(plan)
        #expect(await result.value == .failed(.browserDidNotOpen))
    }

    @Test(arguments: ["nonce", "audience", "signature", "expired"])
    func anIdentityTokenThatFailsValidationSavesNothing(fault: String) async throws {
        let signer = try TestSigner()
        let keys = MemoryKeys()
        let browser = TestBrowser { _ in nil }
        let transport = ScriptedTransport(.answer(body: "placeholder"), .answer(body: try signer.published))
        let plan = plan(keys, transport, browser: browser)
        let result = started(plan)
        while browser.pages.isEmpty { await Task.yield() }
        var token = try signer.token([
            "iss": "https://auth.openai.com", "aud": fault == "audience" ? "oaiapp_other" : "oaiapp_issued",
            "sub": "subject-1", "nonce": fault == "nonce" ? "another-nonce" : browser.pages[0]["nonce"] ?? "",
            "exp": fixedNow.timeIntervalSince1970 + (fault == "expired" ? -60 : 3600),
        ])
        if fault == "signature" {
            // The same token signed by somebody else's key.
            token = token.split(separator: ".").prefix(2).joined(separator: ".") + "."
                + String(try TestSigner().token(["sub": "x"]).split(separator: ".")[2])
        }
        transport.replaceFirst(with: .answer(body: tokenAnswer(id: token)))
        try await TestBrowser.visit(try #require(browser.pages[0]["redirect_uri"]), [
            "code": "auth-code-1", "state": browser.pages[0]["state"] ?? "", "client_id": "oaiapp_issued",
        ])

        guard case .failed(.refused(let text)) = await result.value else {
            Issue.record("the token was accepted")
            return
        }
        #expect(text.contains(fault))
        #expect(!text.contains("eyJ"))
        #expect(try saved(keys).registrations.isEmpty)
    }

    @Test func aRefusedCodeExchangeIsReportedWithoutTheCode() async throws {
        let browser = TestBrowser { page in ["code": "auth-code-secret-1", "state": page["state"] ?? "", "client_id": "oaiapp_issued"] }
        let transport = ScriptedTransport(.answer(
            status: 400, body: #"{"error":"invalid_grant","error_description":"The code auth-code-secret-1 was already used."}"#
        ))
        let plan = plan(MemoryKeys(), transport, browser: browser)
        let result = started(plan)
        #expect(await result.value == .failed(.refused("invalid_grant: The code [key] was already used.")))
    }

    @Test func signingOutEndsTheSessionKeepsTheAccountAndTheNextSignInReusesItsClient() async throws {
        let signer = try TestSigner()
        let keys = MemoryKeys()
        try seeded(keys)
        let browser = TestBrowser { _ in nil }
        let transport = ScriptedTransport(
            .answer(body: #"{"revocation_endpoint":"https://auth.openai.com/api/accounts/oauth/revoke"}"#),
            .answer(body: ""),
            .answer(body: "placeholder"), .answer(body: try signer.published)
        )
        let plan = plan(keys, transport, browser: browser)
        guard case .signedIn = await plan.currentState() else {
            Issue.record("the saved sign-in was not found")
            return
        }

        #expect(await plan.signOut() == .signedOut)
        #expect(await plan.currentState() == .signedOut)
        let revoke = form(transport.requests[1])
        #expect(transport.requests[1].url?.absoluteString == "https://auth.openai.com/api/accounts/oauth/revoke")
        #expect(revoke == ["token": "refresh-token-old", "token_type_hint": "refresh_token", "client_id": "oaiapp_saved"])
        var registry = try saved(keys)
        #expect(registry.registrations.count == 1)
        #expect(registry.active?.accessToken == nil && registry.active?.refreshToken == nil && registry.active?.idToken == nil)
        await #expect(throws: ModelError.planSignInNeeded) { try await plan.accessToken() }

        // Signing in again: the saved client, the email as a hint, no name hint, no ID token hint.
        let result = started(plan)
        while browser.pages.isEmpty { await Task.yield() }
        let page = browser.pages[0]
        #expect(page["client_id"] == "oaiapp_saved")
        #expect(page["login_hint"] == "alex+work@example.com")
        #expect(page["agent_name_hint"] == nil)
        #expect(page["id_token_hint"] == nil)
        #expect(page["ext_agent_host_id"] == registry.hostID)
        transport.replaceFirst(with: .answer(body: tokenAnswer(access: "access-token-2", refresh: "refresh-token-2", id: try signer.token([
            "iss": "https://auth.openai.com", "aud": "oaiapp_saved", "sub": "subject-1", "nonce": page["nonce"] ?? "",
            "exp": fixedNow.timeIntervalSince1970 + 3600,
        ]))))
        try await TestBrowser.visit(try #require(page["redirect_uri"]), ["code": "auth-code-2", "state": page["state"] ?? ""])
        guard case .signedIn(let account) = await result.value else {
            Issue.record("not signed in again")
            return
        }
        #expect(account.id == "oaiapp_saved")
        #expect(form(transport.requests[2])["client_id"] == "oaiapp_saved")
        registry = try saved(keys)
        #expect(registry.registrations.count == 1)
        #expect(registry.active?.refreshToken == "refresh-token-2")
        // The email of the saved account is kept when the new token carries none.
        #expect(registry.active?.email == "alex+work@example.com")
    }

    @Test func comingBackAsAnotherAccountIsRefusedAndTheSavedAccountIsLeftAlone() async throws {
        let signer = try TestSigner()
        let keys = MemoryKeys()
        try seeded(keys)
        let browser = TestBrowser { _ in nil }
        let transport = ScriptedTransport(
            .answer(status: 400, body: #"{"error":"invalid_grant"}"#),
            .answer(body: "placeholder"), .answer(body: try signer.published)
        )
        let plan = plan(keys, transport, browser: browser)
        // The saved session is over, which is found out when it is refreshed.
        await #expect(throws: ModelError.planSignInNeeded) { try await plan.accessToken(forceRefresh: true) }
        #expect(await plan.currentState() == .failed(.sessionEnded))

        let result = started(plan)
        while browser.pages.isEmpty { await Task.yield() }
        transport.replaceFirst(with: .answer(body: tokenAnswer(id: try signer.token([
            "iss": "https://auth.openai.com", "aud": "oaiapp_saved", "sub": "somebody-else",
            "nonce": browser.pages[0]["nonce"] ?? "", "exp": fixedNow.timeIntervalSince1970 + 3600,
        ]))))
        try await TestBrowser.visit(
            try #require(browser.pages[0]["redirect_uri"]), ["code": "auth-code-3", "state": browser.pages[0]["state"] ?? ""]
        )
        #expect(await result.value == .failed(.differentAccount))
        #expect(try saved(keys).active?.subject == "subject-1")
        #expect(try saved(keys).active?.accessToken == nil)
    }

    @Test func revocationThatCannotBeConfirmedStillSignsOutOnThisMac() async throws {
        let keys = MemoryKeys()
        try seeded(keys)
        // The discovery document and every attempt to revoke fail.
        let plan = plan(keys, ScriptedTransport())
        #expect(await plan.signOut() == .signedOutLocallyOnly)
        #expect(try saved(keys).active?.refreshToken == nil)
        #expect(await plan.currentState() == .signedOut)
    }

    @Test func catalogLimitOpensUsageRecoveryInsteadOfGenericRetry() async throws {
        let keys = MemoryKeys()
        try seeded(keys)
        let limited = ScriptedTransport(.answer(status: 429, body: """
            {"error":{"code":"subscription_sharing_usage_limit_exceeded","message":"Usage limit reached."}}
            """))
        await #expect(throws: ModelError.planUsageLimitReached) {
            _ = try await plan(keys, limited).models()
        }
    }

    @Test func theModelsOfTheAccountAreListedInOpenAIsOrder() async throws {
        let keys = MemoryKeys()
        try seeded(keys)
        let transport = ScriptedTransport(.answer(body: """
            {"models":[{"slug":"gpt-6.2-sol","display_name":"GPT-6.2 Sol","visibility":"list"},\
            {"slug":"internal-router","display_name":"Router","visibility":"hide"},\
            {"slug":"gpt-6.1-terra","display_name":"GPT-6.1 Terra","visibility":"list"}]}
            """))
        let models = try await plan(keys, transport).models()
        #expect(models.map(\.id) == ["gpt-6.2-sol", "gpt-6.1-terra"])
        #expect(models.map(\.displayName) == ["GPT-6.2 Sol", "GPT-6.1 Terra"])
        #expect(transport.requests[0].url?.absoluteString == "https://api.openai.com/v1/models")
        #expect(transport.requests[0].value(forHTTPHeaderField: "Authorization") == "Bearer access-token-old")
    }
}

// MARK: Requests on a plan

@Suite struct ChatGPTPlanRequestTests {
    @Test func aRequestOnAPlanHasTheShapeAPlanAcceptsAndEveryTurnCarriesTheConversation() async throws {
        let keys = MemoryKeys()
        try seeded(keys)
        let transport = ScriptedTransport(.answer(body: try stream("openai-terra")), .answer(body: try stream("openai-terra")))
        let engine = try planEngine(keys, transport) { $0.openAIServiceTier = .fast }

        let first = try await collect(engine.respond(to: TurnInput(instruction: "say hello", frame: frame())))
        #expect(first.lines == ["click #12", "text hello world", "press enter", "done"])
        // A reply on a plan is not billed by the token.
        #expect(first.usage?.estimatedCostUSD == nil)
        #expect(first.usage?.outputTokens == 14)
        _ = try await collect(engine.respond(to: TurnInput(instruction: "and again")))

        for index in 0...1 {
            let request = transport.requests[index]
            #expect(request.url?.absoluteString == "https://api.openai.com/v1/responses")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer access-token-old")
            let body = try transport.body(index)
            #expect(body["store"] as? Bool == false)
            #expect(body["stream"] as? Bool == true)
            #expect(body["model"] as? String == "gpt-6.1-terra")
            // The fields "Preview limitations" says to omit.
            for field in [
                "max_output_tokens", "previous_response_id", "background", "conversation", "max_tool_calls", "metadata",
                "moderation", "multi_agent", "prompt", "prompt_cache_retention", "safety_identifier", "temperature",
                "top_logprobs", "top_p", "truncation", "user", "tools",
            ] {
                #expect(body[field] == nil, "\(field) was sent")
            }
            // A plan refuses a service tier, so the Fast mode setting sends none.
            #expect(body["service_tier"] == nil)
            let input = try #require(body["input"] as? [[String: Any]])
            // No `system` item: the instructions go in a developer message.
            #expect(input.first?["role"] as? String == "developer")
            #expect(!input.contains { $0["role"] as? String == "system" })
        }
        // The second request holds the first turn and its reply: nothing is stored to continue from.
        let second = try #require(try transport.body(1)["input"] as? [[String: Any]])
        #expect(second.map { $0["role"] as? String } == ["developer", "user", "assistant", "user"])
        #expect(second[2]["content"] as? String == "click #12\ntext hello world\npress enter\ndone")
    }

    @Test func theKeyPathIsUntouchedByThePlanSetting() async throws {
        let keys = MemoryKeys()
        try seeded(keys)
        try keys.save("test-key-0123456789", provider: "openai")
        let transport = ScriptedTransport(.answer(body: try stream("openai-terra")), .answer(body: try stream("openai-terra")))
        let engine = try TurnEngine(settings: settings(.terra), keys: keys, transport: transport)
        _ = try await collect(engine.respond(to: TurnInput(instruction: "say hello")))
        _ = try await collect(engine.respond(to: TurnInput(instruction: "and again")))

        #expect(transport.requests[0].value(forHTTPHeaderField: "Authorization") == "Bearer test-key-0123456789")
        #expect(try transport.body(0)["store"] as? Bool == true)
        #expect(try transport.body(0)["max_output_tokens"] as? Int == 1024)
        #expect(try transport.body(1)["previous_response_id"] as? String == "resp_001")
    }

    @Test func aTokenNearItsEndIsRefreshedFirstAndTheRotatedTokensAreSaved() async throws {
        let keys = MemoryKeys()
        try seeded(keys, expiresIn: 120)
        let transport = ScriptedTransport(
            .answer(body: tokenAnswer(access: "access-token-new", refresh: "refresh-token-new", id: nil)),
            .answer(body: try stream("openai-terra"))
        )
        let reply = try await collect(try planEngine(keys, transport).respond(to: TurnInput(instruction: "say hello")))
        #expect(reply.end == .completed)

        #expect(transport.requests[0].url?.absoluteString == "https://auth.openai.com/api/accounts/oauth/token")
        #expect(form(transport.requests[0]) == [
            "grant_type": "refresh_token", "client_id": "oaiapp_saved", "refresh_token": "refresh-token-old",
            "resource": "https://api.openai.com/v1",
        ])
        #expect(transport.requests[1].value(forHTTPHeaderField: "Authorization") == "Bearer access-token-new")
        let registration = try #require(try saved(keys).active)
        #expect(registration.accessToken == "access-token-new")
        #expect(registration.refreshToken == "refresh-token-new")
        #expect(registration.expiresAt == fixedNow.addingTimeInterval(3600))
        // The ID token is kept for the next sign-in's hint when a refresh returns none.
        #expect(registration.idToken != nil)
    }

    @Test func manyRequestsAtOnceRefreshOnce() async throws {
        let keys = MemoryKeys()
        try seeded(keys, expiresIn: 10)
        let transport = ScriptedTransport(.answer(body: tokenAnswer(access: "access-token-new", refresh: "refresh-token-new", id: nil)))
        let plan = plan(keys, transport)
        let tokens = try await withThrowingTaskGroup(of: String.self) { group in
            for _ in 0..<8 { group.addTask { try await plan.accessToken() } }
            return try await group.reduce(into: Set<String>()) { $0.insert($1) }
        }
        #expect(tokens == ["access-token-new"])
        #expect(transport.requests.count == 1)
    }

    @Test func aRefreshThatFailsForNowKeepsTheSignInAndUsesTheTokenWhileItLasts() async throws {
        let keys = MemoryKeys()
        try seeded(keys, expiresIn: 120)
        let transport = ScriptedTransport(.answer(status: 503, body: #"{"error":"temporarily_unavailable"}"#))
        #expect(try await plan(keys, transport).accessToken() == "access-token-old")
        #expect(try saved(keys).active?.refreshToken == "refresh-token-old")
    }

    @Test func aSessionThatEndedAsksForANewSignInAndClearsTheTokens() async throws {
        let keys = MemoryKeys()
        try seeded(keys, expiresIn: -60)
        let transport = ScriptedTransport(.answer(status: 400, body: #"{"error":"refresh_token_reused"}"#))
        let plan = plan(keys, transport)
        var settings = settings(.terra)
        settings.openAIAuthentication = .chatGPTPlan
        let engine = try TurnEngine(settings: settings, keys: keys, transport: transport, plan: plan)

        await #expect(throws: ModelError.planSignInNeeded) {
            _ = try await collect(engine.respond(to: TurnInput(instruction: "say hello")))
        }
        // No request went to the model.
        #expect(transport.requests.count == 1)
        #expect(try saved(keys).active?.accessToken == nil)
        #expect(try saved(keys).active?.clientID == "oaiapp_saved")
        #expect(await plan.currentState() == .failed(.sessionEnded))
    }

    @Test func nobodySignedInIsItsOwnError() async throws {
        let transport = ScriptedTransport()
        await #expect(throws: ModelError.planSignInNeeded) {
            _ = try await collect(try planEngine(MemoryKeys(), transport).respond(to: TurnInput(instruction: "say hello")))
        }
        #expect(transport.requests.isEmpty)
    }

    @Test func aSignInWithoutThePlanPermissionCannotRunRequestsAndAsksForConsentAgain() async throws {
        let keys = MemoryKeys()
        try seeded(keys, scopes: "email offline_access openid profile")
        let browser = TestBrowser { _ in nil }
        let plan = plan(keys, ScriptedTransport(), browser: browser)
        guard case .signedIn(let account) = await plan.currentState() else {
            Issue.record("not signed in")
            return
        }
        #expect(!account.allowsPlanUsage)
        await #expect(throws: ModelError.planUnavailable("This ChatGPT sign-in does not allow FlyHigh to use the plan.")) {
            try await plan.accessToken()
        }
        plan.startSignIn()
        while browser.pages.isEmpty { await Task.yield() }
        #expect(browser.pages[0]["prompt"] == "consent")
        #expect(browser.pages[0]["scope"]?.contains("chatgpt.tokens.use.direct") == true)
        plan.cancelSignIn()
    }

    @Test func aRefusedTokenIsRefreshedAndTheRequestAskedOnceMore() async throws {
        let keys = MemoryKeys()
        try seeded(keys)
        let transport = ScriptedTransport(
            .answer(status: 401, body: #"{"detail":"The signed identity was not accepted."}"#),
            .answer(body: tokenAnswer(access: "access-token-new", refresh: "refresh-token-new", id: nil)),
            .answer(body: try stream("openai-terra"))
        )
        let reply = try await collect(try planEngine(keys, transport).respond(to: TurnInput(instruction: "say hello")))
        #expect(reply.lines.count == 4)
        #expect(transport.requests[2].value(forHTTPHeaderField: "Authorization") == "Bearer access-token-new")
    }

    @Test func aUsageLimitIsItsOwnErrorBeforeAndInsideTheStreamAndIsNotAskedAgain() async throws {
        let keys = MemoryKeys()
        try seeded(keys)
        let refused = ScriptedTransport(.answer(status: 429, body: """
            {"error":{"code":"subscription_sharing_usage_limit_exceeded","message":"Usage limit reached.","param":null}}
            """))
        await #expect(throws: ModelError.planUsageLimitReached) {
            _ = try await collect(try planEngine(keys, refused).respond(to: TurnInput(instruction: "say hello")))
        }
        #expect(refused.requests.count == 1)

        let failed = ScriptedTransport(.answer(body: try stream("openai-plan-limit")), .answer(body: try stream("openai-terra")))
        await #expect(throws: ModelError.planUsageLimitReached) {
            _ = try await collect(try planEngine(keys, failed).respond(to: TurnInput(instruction: "say hello")))
        }
        #expect(failed.requests.count == 1)
    }

    @Test func anAccountThatMayNotUseItsPlanIsToldWhy() async throws {
        let keys = MemoryKeys()
        try seeded(keys)
        let transport = ScriptedTransport(.answer(status: 403, body: """
            {"error":{"code":"subscription_sharing_user_not_eligible","message":"Not available for this workspace."}}
            """))
        await #expect(throws: ModelError.planUnavailable("Not available for this workspace.")) {
            _ = try await collect(try planEngine(keys, transport).respond(to: TurnInput(instruction: "say hello")))
        }
    }

    @Test func anErrorThatEchoesTheAccessTokenIsScrubbed() async throws {
        let keys = MemoryKeys()
        try seeded(keys)
        let transport = ScriptedTransport(.answer(status: 400, body: """
            {"error":{"code":"invalid_request","message":"Bad bearer access-token-old and eyJhbGciOiJSUzI1NiJ9.eyJzdWIiOiJ4In0.c2ln"}}
            """))
        await #expect(throws: ModelError.rejected(status: 400, message: "Bad bearer [key] and [key]")) {
            _ = try await collect(try planEngine(keys, transport).respond(to: TurnInput(instruction: "say hello")))
        }
    }

    @Test func settingsSavedBeforeThePlanExistedStillLoadAndThePlanSettingSurvivesSaving() throws {
        let old = try JSONDecoder().decode(ModelSettings.self, from: Data(#"{"framesKept":5}"#.utf8))
        #expect(old.openAIAuthentication == .apiKey)
        var settings = ModelSettings()
        settings.openAIAuthentication = .chatGPTPlan
        let again = try JSONDecoder().decode(ModelSettings.self, from: try JSONEncoder().encode(settings))
        #expect(again.openAIAuthentication == .chatGPTPlan)
    }
}
