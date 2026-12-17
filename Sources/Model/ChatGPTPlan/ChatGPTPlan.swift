import AppKit
import Foundation
import Synchronization

/// A ChatGPT account FlyHigh was signed in to on this Mac.
public struct ChatGPTAccount: Sendable, Equatable, Identifiable {
    /// Names this account's registration on this Mac. Opaque; not for display.
    public let id: String
    /// The account's email address, when OpenAI gave one. Two registrations can share an address
    /// (one per workspace), so it helps a person recognise an account and identifies nothing.
    public let email: String?
    public let name: String?
    /// Whether its tokens are held. A signed-out account stays listed so signing in again is
    /// one step.
    public let isSignedIn: Bool
    /// Whether the person allowed FlyHigh to use their ChatGPT plan. `false` means they signed
    /// in and declined that permission: requests cannot run on the plan until they sign in again
    /// and allow it, or choose an API key.
    public let allowsPlanUsage: Bool

    init(_ registration: PlanRegistration) {
        id = registration.clientID
        email = registration.email
        name = registration.name
        isSignedIn = registration.isSignedIn
        allowsPlanUsage = registration.allowsPlanUsage
    }
}

/// Why a sign-in did not end signed in. Texts are scrubbed: they never hold a token.
public enum ChatGPTSignInFailure: Error, Sendable, Equatable {
    /// The person said no in the browser.
    case declined
    /// Nobody finished in the browser in time.
    case timedOut
    /// The browser could not be opened.
    case browserDidNotOpen
    /// No port on this Mac could be listened on for the browser's return.
    case couldNotListen
    /// The browser came back signed in to another account than the saved one that was chosen.
    case differentAccount
    /// `SignIn.saved` named an account that is not saved.
    case unknownAccount
    /// OpenAI's answer was refused: an error from OpenAI, or an answer that failed validation.
    case refused(String)
    /// OpenAI could not be reached.
    case network(String)
    /// The Keychain refused.
    case keychain(String)
    /// A saved sign-in stopped working (revoked, expired, or disconnected in ChatGPT's
    /// settings). The person has to sign in again.
    case sessionEnded
}

/// Where the plan route stands.
public enum ChatGPTPlanState: Sendable, Equatable {
    case signedOut
    /// The browser is open and FlyHigh is waiting for it to return.
    case signingIn
    case signedIn(ChatGPTAccount)
    case failed(ChatGPTSignInFailure)
}

/// A model the signed-in account may use on its plan.
public struct ChatGPTPlanModel: Sendable, Equatable, Identifiable {
    /// What goes into `ModelChoice.model`.
    public let id: String
    public let displayName: String
}

/// How signing out ended.
public enum ChatGPTSignOut: Sendable, Equatable {
    /// OpenAI ended the session and the tokens are gone from this Mac.
    case signedOut
    /// The tokens are gone from this Mac, but OpenAI could not be told. The person can
    /// disconnect FlyHigh in ChatGPT's settings to be sure.
    case signedOutLocallyOnly
    /// The tokens could not be removed from the Keychain.
    case keychainRefused(String)
}

/// Sign in with ChatGPT, for running OpenAI models on the person's ChatGPT plan instead of an
/// API key (https://developers.openai.com/siwc/token-sharing-open-source).
///
/// The person approves once in their browser. The tokens live in the Keychain, are refreshed
/// here, and never leave this module except towards OpenAI. Requests run on the plan when
/// `ModelSettings.openAIAuthentication` is `.chatGPTPlan`.
///
/// Use one instance per key store: it keeps what it read from the Keychain in memory, so the
/// turn path never waits for the Keychain. The app uses `shared`.
public final class ChatGPTPlan: Sendable {
    /// Which account a sign-in is for.
    public enum SignIn: Sendable, Equatable {
        /// The account last used on this Mac, or a new one when there is none. What a
        /// "Continue with ChatGPT" button starts.
        case lastOrNew
        /// A saved account, from `accounts()`.
        case saved(ChatGPTAccount.ID)
        /// Another account or workspace, registered beside the saved ones.
        case new
    }

    /// The app's instance: the Keychain and the network.
    public static let shared = ChatGPTPlan()

    /// Where a person reviews what FlyHigh used of their plan and sets its limits. OpenAI gives
    /// apps no usage figures: "Link from your tool's usage-tracking pages to ChatGPT Settings →
    /// Usage" (https://developers.openai.com/siwc, "Accounts and sessions", "Tracking usage").
    public static let usageSettingsURL = URL(string: "https://chatgpt.com/settings/usage")!

    private struct Inner {
        var registry: PlanRegistry?
        var isLoaded = false
        var attempts = 0
        var attempt: (number: Int, task: Task<Void, Never>)?
        var failure: ChatGPTSignInFailure?
        var signingKeys: [SigningKey] = []
        var watchers: [Int: AsyncStream<ChatGPTPlanState>.Continuation] = [:]
        var nextWatcher = 0

        var state: ChatGPTPlanState {
            if attempt != nil { return .signingIn }
            if let failure { return .failed(failure) }
            if let active = registry?.active, active.isSignedIn { return .signedIn(ChatGPTAccount(active)) }
            return .signedOut
        }
    }

    private let keys: any ModelKeyStore
    private let transport: any ModelTransport
    private let openBrowser: @Sendable (URL) async -> Bool
    private let timeout: Duration
    private let now: @Sendable () -> Date
    private let inner = Mutex(Inner())
    /// Everything that reads and then writes the saved tokens runs through here, one at a time:
    /// "serialize refreshes for the same session so two processes do not race a rotating token".
    private let gate = SerialGate()

    /// A token this close to its end is refreshed before it is used.
    private static let refreshMargin: TimeInterval = 300

    /// - Parameters:
    ///   - keys: where the tokens are kept.
    ///   - openBrowser: opens the sign-in page; the default asks the system for the default browser.
    public convenience init(
        keys: any ModelKeyStore = KeychainKeyStore(), openBrowser: (@Sendable (URL) async -> Bool)? = nil
    ) {
        self.init(keys: keys, transport: URLSessionTransport.shared, openBrowser: openBrowser)
    }

    init(
        keys: any ModelKeyStore, transport: any ModelTransport,
        openBrowser: (@Sendable (URL) async -> Bool)? = nil,
        timeout: Duration = .seconds(300), now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.keys = keys
        self.transport = transport
        self.openBrowser = openBrowser ?? { NSWorkspace.shared.open($0) }
        self.timeout = timeout
        self.now = now
    }

    // MARK: State

    /// Where sign-in stands now. The first call reads the Keychain, which blocks: never call
    /// this in a way that makes the main thread wait for it.
    public func currentState() async -> ChatGPTPlanState {
        do {
            try await gate.run { _ = try self.loaded() }
        } catch {
            return .failed(.keychain(Self.text(of: error)))
        }
        return inner.withLock { $0.state }
    }

    /// The state now, then every change, until the stream is dropped.
    public func states() -> AsyncStream<ChatGPTPlanState> {
        let (stream, continuation) = AsyncStream.makeStream(of: ChatGPTPlanState.self, bufferingPolicy: .bufferingNewest(8))
        let number = inner.withLock { inner in
            inner.nextWatcher += 1
            inner.watchers[inner.nextWatcher] = continuation
            return inner.nextWatcher
        }
        continuation.onTermination = { [weak self] _ in
            self?.inner.withLock { _ = $0.watchers.removeValue(forKey: number) }
        }
        Task { continuation.yield(await currentState()) }
        return stream
    }

    /// The accounts saved on this Mac, signed in or not, the one in use first.
    public func accounts() async -> [ChatGPTAccount] {
        _ = await currentState()
        return inner.withLock { inner in
            guard let registry = inner.registry else { return [] }
            return registry.registrations
                .sorted { ($0.clientID == registry.activeClientID ? 0 : 1) < ($1.clientID == registry.activeClientID ? 0 : 1) }
                .map(ChatGPTAccount.init)
        }
    }

    private func publish() {
        inner.withLock { inner in
            let state = inner.state
            inner.watchers.values.forEach { $0.yield(state) }
        }
    }

    // MARK: Signing in

    /// Starts a sign-in and returns at once; follow it with `states()`. It opens the browser,
    /// unless the chosen account still has a working sign-in, which is then simply used. A
    /// sign-in already under way is replaced.
    public func startSignIn(_ target: SignIn = .lastOrNew) {
        inner.withLock { inner in
            inner.attempt?.task.cancel()
            inner.attempts += 1
            let number = inner.attempts
            inner.failure = nil
            inner.attempt = (number, Task { await self.signIn(target, attempt: number) })
        }
        publish()
    }

    /// Stops a sign-in under way and stops listening for the browser. The state returns to what
    /// it was before the sign-in started.
    public func cancelSignIn() {
        inner.withLock { inner in
            inner.attempt?.task.cancel()
            inner.attempt = nil
            inner.failure = nil
        }
        publish()
    }

    private func signIn(_ target: SignIn, attempt number: Int) async {
        var failure: ChatGPTSignInFailure?
        do {
            try await authorize(target)
        } catch let error as ChatGPTSignInFailure {
            failure = error
        } catch is CancellationError {
            failure = nil
        } catch let error as KeyStoreError {
            failure = .keychain(error.description)
        } catch {
            failure = .network(Self.text(of: error))
        }
        let isCurrent = inner.withLock { inner in
            guard inner.attempt?.number == number else { return false }
            inner.attempt = nil
            inner.failure = failure
            return true
        }
        if isCurrent { publish() }
    }

    private func authorize(_ target: SignIn) async throws {
        // The host id is chosen and saved here, before the first sign-in leaves this Mac.
        let registry = try await gate.run { try self.loadedOrNew() }
        let saved: PlanRegistration?
        switch target {
        case .new: saved = nil
        case .lastOrNew: saved = registry.active
        case .saved(let id):
            guard let registration = registry.registrations.first(where: { $0.clientID == id }) else {
                throw ChatGPTSignInFailure.unknownAccount
            }
            saved = registration
        }

        // A saved account whose sign-in still works needs no browser.
        if let saved, saved.isSignedIn, saved.allowsPlanUsage {
            do {
                _ = try await gate.run { try await self.token(for: saved.clientID, force: false) }
                try await gate.run { try self.change { $0.activeClientID = saved.clientID } }
                return
            } catch ModelError.planSignInNeeded {
                // Its session ended: go on to the browser, with the saved client.
            } catch let error as ModelError {
                throw ChatGPTSignInFailure.network(String(describing: error))
            }
        }
        let known = try await gate.run { try self.loadedOrNew().registrations.first { $0.clientID == saved?.clientID } }

        let attempt = PlanAuth.Attempt()
        let callback = await LoopbackCallback.start { query in
            guard query["state"] == attempt.state else { return nil }
            return query["error"] == nil && query["code"] != nil ? .signedIn : .notCompleted
        }
        guard let callback else { throw ChatGPTSignInFailure.couldNotListen }
        defer { callback.stop() }
        try Task.checkCancellation()

        let page = PlanAuth.authorizeURL(
            attempt: attempt, redirectURI: callback.redirectURI, hostID: registry.hostID, saved: known
        )
        guard await openBrowser(page) else { throw ChatGPTSignInFailure.browserDidNotOpen }

        let timeout = timeout
        let query = try await withThrowingTaskGroup(of: [String: String]?.self) { group in
            group.addTask {
                for await query in callback.callbacks { return query }
                return nil
            }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw ChatGPTSignInFailure.timedOut
            }
            defer { group.cancelAll() }
            guard let query = try await group.next() ?? nil else { throw CancellationError() }
            return query
        }

        if let error = query["error"] {
            // "If the callback contains `error=access_denied`, validate `state`, stop the attempt,
            // and do not exchange a code."
            if error == "access_denied" { throw ChatGPTSignInFailure.declined }
            throw ChatGPTSignInFailure.refused([error, query["error_description"]].compactMap { $0 }.joined(separator: ": "))
        }
        guard let code = query["code"], !code.isEmpty else {
            throw ChatGPTSignInFailure.refused("The browser returned without a sign-in code.")
        }
        let clientID: String
        if let known {
            // "If the callback supplies a different client ID, reject the result rather than
            // replacing the selected account's registration."
            if let returned = query["client_id"], returned != known.clientID { throw ChatGPTSignInFailure.differentAccount }
            clientID = known.clientID
        } else {
            // "If a new-registration callback does not include an issued ID, treat registration
            // as incomplete."
            guard let issued = query["client_id"], !issued.isEmpty, issued != PlanAuth.registrationClientID else {
                throw ChatGPTSignInFailure.refused("OpenAI did not register FlyHigh for this account.")
            }
            clientID = issued
        }

        let secrets = [code, attempt.verifier]
        let answer = try await PlanAuth.send(
            PlanAuth.exchange(code: code, clientID: clientID, attempt: attempt, redirectURI: callback.redirectURI),
            over: transport
        )
        guard (200..<300).contains(answer.status) else {
            let failure = PlanAuth.failure(in: answer.body)
            let text = [failure.code, failure.message].compactMap { $0 }.joined(separator: ": ")
            throw ChatGPTSignInFailure.refused(Self.scrub(text.isEmpty ? "HTTP \(answer.status)" : text, secrets))
        }
        guard let tokens = PlanAuth.TokenResponse.read(answer.body),
              let accessToken = tokens.accessToken, let refreshToken = tokens.refreshToken, let idToken = tokens.idToken
        else { throw ChatGPTSignInFailure.refused("OpenAI's answer held no tokens.") }

        let claims = try await validated(idToken, clientID: clientID, nonce: attempt.nonce)
        // "For a returning account, confirm the new ID token's verified identity matches the
        // selected account before replacing credentials."
        if let known, known.subject != claims.subject { throw ChatGPTSignInFailure.differentAccount }
        try Task.checkCancellation()

        let received = now()
        let registration = PlanRegistration(
            clientID: clientID, subject: claims.subject, email: claims.email ?? known?.email,
            name: claims.name ?? known?.name, idToken: idToken, accessToken: accessToken, refreshToken: refreshToken,
            scopes: tokens.scopes ?? query["scope"]?.split(whereSeparator: { $0 == " " || $0 == "+" }).map(String.init) ?? [],
            expiresAt: received.addingTimeInterval(tokens.expiresIn ?? 3600),
            earliestRefreshAt: tokens.earliestRefreshAt
        )
        try await gate.run {
            try self.change { registry in
                registry.registrations.removeAll { $0.clientID == clientID }
                registry.registrations.append(registration)
                registry.activeClientID = clientID
            }
        }
    }

    /// Checks an ID token against OpenAI's published keys, fetching them when the token names a
    /// key not seen yet: "refresh keys when an unfamiliar `kid` appears".
    private func validated(_ idToken: String, clientID: String, nonce: String) async throws -> IDTokenClaims {
        var signingKeys = inner.withLock { $0.signingKeys }
        if !signingKeys.contains(where: { $0.kid == IDToken.keyID(of: idToken) }) {
            let answer = try await PlanAuth.send(Wire.get(PlanAuth.signingKeys, headers: [:]), over: transport)
            guard (200..<300).contains(answer.status),
                  let fetched = try? JSONDecoder().decode(SigningKey.Set.self, from: Data(answer.body.utf8))
            else { throw ChatGPTSignInFailure.refused("OpenAI's signing keys could not be read.") }
            signingKeys = fetched.keys
            inner.withLock { $0.signingKeys = fetched.keys }
        }
        do {
            return try IDToken.validate(idToken, keys: signingKeys, clientID: clientID, nonce: nonce, now: now())
        } catch {
            throw ChatGPTSignInFailure.refused("OpenAI's identity token did not pass validation (\(error)).")
        }
    }

    // MARK: Signing out

    /// Signs the account in use out: ends the session at OpenAI, then removes its tokens. The
    /// account stays in `accounts()`, so signing in again reuses its registration.
    @discardableResult
    public func signOut() async -> ChatGPTSignOut {
        cancelSignIn()
        let result = await end(forgetting: false, account: nil)
        publish()
        return result
    }

    /// Signs an account out and removes it from this Mac altogether.
    @discardableResult
    public func forget(_ account: ChatGPTAccount.ID) async -> ChatGPTSignOut {
        let result = await end(forgetting: true, account: account)
        publish()
        return result
    }

    private func end(forgetting: Bool, account: ChatGPTAccount.ID?) async -> ChatGPTSignOut {
        do {
            return try await gate.run {
                guard let registry = try self.loaded(),
                      let registration = registry.registrations.first(where: { $0.clientID == account ?? registry.activeClientID })
                else { return .signedOut }
                var revoked = true
                if let refreshToken = registration.refreshToken {
                    revoked = await self.revoke(refreshToken, clientID: registration.clientID)
                }
                try self.change { registry in
                    if forgetting {
                        registry.registrations.removeAll { $0.clientID == registration.clientID }
                        if registry.activeClientID == registration.clientID { registry.activeClientID = nil }
                    } else {
                        registry.update(registration.clientID) { $0.clearTokens() }
                    }
                }
                self.inner.withLock { $0.failure = nil }
                return revoked ? .signedOut : .signedOutLocallyOnly
            }
        } catch {
            return .keychainRefused(Self.text(of: error))
        }
    }

    /// "An empty HTTP `200` is the revocation success response, including for an already-invalid
    /// token… For a network failure or `5xx`, retry with backoff while the refresh token is
    /// still available."
    private func revoke(_ refreshToken: String, clientID: String) async -> Bool {
        var endpoint = PlanAuth.knownRevocation
        if let answer = try? await PlanAuth.send(Wire.get(PlanAuth.discovery, headers: [:]), over: transport),
           (200..<300).contains(answer.status),
           let object = try? JSONSerialization.jsonObject(with: Data(answer.body.utf8)) as? [String: Any],
           let listed = (object["revocation_endpoint"] as? String).flatMap(URL.init(string:)),
           listed.scheme == "https", listed.host() == PlanAuth.knownRevocation.host()
        {
            endpoint = listed
        }
        let request = PlanAuth.revoke(refreshToken, clientID: clientID, at: endpoint)
        for pause in [Duration.zero, .milliseconds(500), .milliseconds(1500)] {
            try? await Task.sleep(for: pause)
            guard let answer = try? await PlanAuth.send(request, over: transport) else { continue }
            if (200..<300).contains(answer.status) { return true }
            if !(500..<600).contains(answer.status) { return false }
        }
        return false
    }

    // MARK: Tokens

    /// The access token for a request on the plan, refreshed when it is near its end. On the
    /// usual turn this takes a lock and nothing else: no Keychain, no network.
    ///
    /// - Parameter forceRefresh: the token was just refused; get a new one whatever its age.
    func accessToken(forceRefresh: Bool = false) async throws(ModelError) -> String {
        if !forceRefresh, let token = inner.withLock({ inner in
            inner.registry?.active.flatMap { self.usable($0, margin: Self.refreshMargin) }
        }) {
            return token
        }
        do {
            return try await gate.run {
                guard let active = try self.loaded()?.activeClientID else { throw ModelError.planSignInNeeded }
                return try await self.token(for: active, force: forceRefresh)
            }
        } catch let error as ModelError {
            throw error
        } catch {
            throw .failed(Self.text(of: error))
        }
    }

    private func usable(_ registration: PlanRegistration, margin: TimeInterval) -> String? {
        guard registration.allowsPlanUsage, let token = registration.accessToken, let expires = registration.expiresAt,
              expires.timeIntervalSince(now()) > margin
        else { return nil }
        return token
    }

    /// Runs inside the gate. Returns an account's access token, refreshing it when it is due.
    private func token(for clientID: String, force: Bool) async throws -> String {
        guard let registration = try loaded()?.registrations.first(where: { $0.clientID == clientID }),
              let refreshToken = registration.refreshToken
        else { throw ModelError.planSignInNeeded }
        guard registration.allowsPlanUsage else {
            throw ModelError.planUnavailable("This ChatGPT sign-in does not allow FlyHigh to use the plan.")
        }
        if !force {
            // Another caller may have refreshed while this one waited at the gate.
            if let token = usable(registration, margin: Self.refreshMargin) { return token }
            // OpenAI names the earliest moment it wants a refresh; until then the token is used as it is.
            if let earliest = registration.earliestRefreshAt, earliest > now(), let token = usable(registration, margin: 5) {
                return token
            }
        }

        let answer: (status: Int, body: String)
        do {
            answer = try await PlanAuth.send(PlanAuth.refresh(refreshToken, clientID: clientID), over: transport)
        } catch {
            // "Do not erase credentials solely because of a temporary network or infrastructure
            // failure": a token that has not run out is still used.
            if !force, let token = usable(registration, margin: 5) { return token }
            throw ModelError.failed(Self.scrub(Self.text(of: error), [refreshToken]))
        }
        let secrets = [refreshToken, registration.accessToken, registration.idToken]
        guard (200..<300).contains(answer.status), let tokens = PlanAuth.TokenResponse.read(answer.body),
              let accessToken = tokens.accessToken
        else {
            let failure = PlanAuth.failure(in: answer.body)
            if let code = failure.code, PlanAuth.endedSessionCodes.contains(code) {
                try change { $0.update(clientID) { $0.clearTokens() } }
                inner.withLock { inner in
                    if inner.registry?.activeClientID == clientID, inner.attempt == nil { inner.failure = .sessionEnded }
                }
                publish()
                throw ModelError.planSignInNeeded
            }
            if !force, (500..<600).contains(answer.status), let token = usable(registration, margin: 5) { return token }
            throw ModelError.rejected(
                status: answer.status,
                message: Self.scrub([failure.code, failure.message].compactMap { $0 }.joined(separator: ": "), secrets)
            )
        }
        // "Replace the access token, expiry, granted scopes, and rotating refresh token together
        // after a successful refresh."
        let received = now()
        try change { registry in
            registry.update(clientID) { registration in
                registration.accessToken = accessToken
                registration.refreshToken = tokens.refreshToken ?? refreshToken
                registration.idToken = tokens.idToken ?? registration.idToken
                registration.scopes = tokens.scopes ?? registration.scopes
                registration.expiresAt = received.addingTimeInterval(tokens.expiresIn ?? 3600)
                registration.earliestRefreshAt = tokens.earliestRefreshAt
            }
        }
        guard try loaded()?.registrations.first(where: { $0.clientID == clientID })?.allowsPlanUsage == true else {
            throw ModelError.planUnavailable("This ChatGPT sign-in does not allow FlyHigh to use the plan.")
        }
        return accessToken
    }

    // MARK: Models

    /// The models the signed-in account may use on its plan, in OpenAI's order: "request the
    /// selected ChatGPT account's model catalog with the same access token you will use for
    /// inference… keep models intended for display (`visibility: "list"`)"
    /// (https://developers.openai.com/siwc, "Models and inference", step 1).
    public func models() async throws(ModelError) -> [ChatGPTPlanModel] {
        struct Catalog: Decodable {
            struct Entry: Decodable {
                let slug: String
                let display_name: String?
                let visibility: String?
            }
            let models: [Entry]
        }
        let token = try await accessToken()
        do {
            let answer = try await PlanAuth.send(
                Wire.get(PlanAuth.models, headers: ["Authorization": "Bearer \(token)"]), over: transport
            )
            guard (200..<300).contains(answer.status) else {
                let failure = PlanAuth.failure(in: answer.body)
                if let error = ModelError.onPlan(code: failure.code, message: Self.scrub(failure.message ?? "", [token])) {
                    throw error
                }
                throw ModelError.rejected(
                    status: answer.status, message: Self.scrub(failure.message ?? failure.code ?? "", [token])
                )
            }
            guard let catalog = try? JSONDecoder().decode(Catalog.self, from: Data(answer.body.utf8)) else {
                throw ModelError.failed("OpenAI's list of models could not be read.")
            }
            return catalog.models.filter { $0.visibility == "list" }
                .map { ChatGPTPlanModel(id: $0.slug, displayName: $0.display_name ?? $0.slug) }
        } catch let error as ModelError {
            throw error
        } catch {
            throw .failed(Self.scrub(Self.text(of: error), [token]))
        }
    }

    // MARK: The saved registry

    /// Runs inside the gate. The registry, read from the Keychain the first time.
    private func loaded() throws -> PlanRegistry? {
        if let known = inner.withLock({ $0.isLoaded ? Optional($0.registry) : nil }) { return known }
        let registry: PlanRegistry?
        do {
            registry = try PlanRegistry.load(from: keys)
        } catch is DecodingError {
            // An item this build cannot read is treated as none: the person signs in again.
            registry = nil
        }
        inner.withLock { inner in
            inner.registry = registry
            inner.isLoaded = true
        }
        return registry
    }

    /// Runs inside the gate. The registry, made and saved with a new host id when there is none.
    private func loadedOrNew() throws -> PlanRegistry {
        if let registry = try loaded() { return registry }
        return try change { _ in }
    }

    /// Runs inside the gate. Changes the registry and saves it; memory follows the Keychain.
    @discardableResult
    private func change(_ change: (inout PlanRegistry) -> Void) throws -> PlanRegistry {
        var registry = try loaded() ?? .new()
        change(&registry)
        try registry.save(to: keys)
        inner.withLock { $0.registry = registry }
        return registry
    }

    // MARK: Text that may leave the module

    private static func text(of error: any Error) -> String {
        if let error = error as? KeyStoreError { return error.description }
        return Wire.scrub(error.localizedDescription, key: nil)
    }

    private static func scrub(_ text: String, _ secrets: [String?]) -> String {
        secrets.compactMap { $0 }.reduce(Wire.scrub(text, key: nil)) { Wire.scrub($0, key: $1) }
    }
}

/// Runs pieces of work one after another, in the order they were asked for. An actor alone does
/// not do this: its methods interleave at every `await`.
actor SerialGate {
    private var last: Task<Void, Never>?

    @discardableResult
    func run<T: Sendable>(_ work: @escaping @Sendable () async throws -> T) async throws -> T {
        let previous = last
        let task = Task {
            await previous?.value
            return try await work()
        }
        last = Task { _ = await task.result }
        return try await task.value
    }
}
