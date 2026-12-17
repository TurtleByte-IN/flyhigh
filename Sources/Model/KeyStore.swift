import Foundation
import Security

/// Where the user's model keys live. A key is never written to a file or a log, and never
/// leaves this module except towards its own provider.
public protocol ModelKeyStore: Sendable {
    /// The saved key for a provider name, or `nil` when there is none.
    func read(provider: String) throws -> String?
    /// Saves a key, replacing the one already saved.
    func save(_ key: String, provider: String) throws
    /// Removes a key. Removing one that is not there is not an error.
    func delete(provider: String) throws
}

/// The Keychain refused. `status` is the `OSStatus` it answered with.
public struct KeyStoreError: Error, Equatable, Sendable, CustomStringConvertible {
    public let status: Int32

    public var description: String {
        let text = SecCopyErrorMessageString(status, nil) as String? ?? "unknown error"
        return "The Keychain answered \(status): \(text)"
    }
}

/// The macOS Keychain: one generic password per provider, in the user's login keychain, readable
/// only on this Mac and never synchronised.
///
/// These calls block the calling thread ("SecItemAdd blocks the calling thread, so it can cause
/// your app's UI to hang if called from the main thread",
/// https://developer.apple.com/documentation/security/secitemadd(_:_:)). The engine reads a key
/// off the main thread; a settings screen must save and delete off it too.
///
/// macOS ties a keychain item to the signature of the app that made it. An ad hoc signed build
/// has a new signature on every rebuild, so macOS asks before each new build reads a saved key;
/// a build signed with a stable identity is not asked (AGENTS.md, "Signing").
public struct KeychainKeyStore: ModelKeyStore {
    private let service: String

    public init(service: String = "in.turtlebyte.flyhigh.model-key") {
        self.service = service
    }

    private func query(_ provider: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: provider,
        ]
    }

    public func read(provider: String) throws -> String? {
        var query = query(provider)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else { throw KeyStoreError(status: status) }
        return String(data: data, encoding: .utf8)
    }

    public func save(_ key: String, provider: String) throws {
        let value: [String: Any] = [
            kSecValueData as String: Data(key.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            kSecAttrLabel as String: "FlyHigh model key (\(provider))",
        ]
        var status = SecItemUpdate(query(provider) as CFDictionary, value as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query(provider).merging(value) { $1 } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw KeyStoreError(status: status) }
    }

    public func delete(provider: String) throws {
        let status = SecItemDelete(query(provider) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeyStoreError(status: status) }
    }
}

extension KeychainKeyStore {
    /// Where the bench and the live check keep their own ChatGPT sign-in, apart from the app's
    /// items: macOS asks before one program reads another's Keychain item, and a developer tool
    /// must never be the reason the app's sign-in is touched.
    public static let developerTools = KeychainKeyStore(service: "in.turtlebyte.flyhigh.tools.model-key")
}

/// What a provider said about a key.
public enum KeyVerdict: Sendable, Equatable {
    /// The provider accepted the key.
    case works
    /// The provider refused the key. The text is the provider's reason, with the key removed.
    case refused(String)
    /// The provider could not be asked, or answered with something else. The key may be fine.
    case unknown(String)
}

/// Tests that a key works by listing the provider's models: one small request that costs nothing.
public enum KeyCheck {
    /// - Parameter key: the key to test; `nil` tests a `local` server that needs none.
    public static func check(_ key: String?, for choice: ModelChoice, settings: ModelSettings = .load()) async -> KeyVerdict {
        await check(key, for: choice, settings: settings, transport: URLSessionTransport.shared)
    }

    static func check(
        _ key: String?, for choice: ModelChoice, settings: ModelSettings, transport: any ModelTransport
    ) async -> KeyVerdict {
        do {
            let request = try Providers.provider(named: choice.provider).keyCheck(key: key, settings: settings)
            var body = ""
            let status = try await transport.send(request) { _, line in
                // Only an error's body is wanted; a long list of models is not kept.
                if body.utf8.count < 4096 { body += line }
            }
            let message = Wire.scrub(Wire.errorMessage(in: body) ?? "HTTP \(status)", key: key)
            switch status {
            case 200..<300: return .works
            case 400, 401, 403: return .refused(message)
            default: return .unknown(message)
            }
        } catch let error as ModelError {
            return .unknown("\(error)")
        } catch {
            return .unknown(Wire.scrub(error.localizedDescription, key: key))
        }
    }
}
