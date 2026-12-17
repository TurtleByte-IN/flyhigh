import Foundation
import Security

/// One of OpenAI's published signing keys, as a JSON Web Key.
struct SigningKey: Decodable, Sendable, Equatable {
    let kid: String
    let kty: String
    let alg: String?
    let use: String?
    let n: String
    let e: String

    struct Set: Decodable {
        let keys: [SigningKey]
    }
}

/// What a validated ID token says about the account.
struct IDTokenClaims: Sendable, Equatable {
    var subject: String
    var email: String?
    var name: String?
}

/// Validates OpenAI's ID token, as "Validate the ID token" asks: "Verify its signature against
/// OpenAI's published JWKS. Check the issuer, audience against the issued client ID, expiration,
/// and the nonce saved for this attempt" (https://developers.openai.com/siwc, "Registration and
/// sign-in", step 4, read 17 December 2026). The tokens are signed with RS256
/// (https://auth.openai.com/.well-known/openid-configuration); OpenAI's own examples allow five
/// seconds of clock difference.
enum IDToken {
    enum Invalid: Error, Equatable {
        case malformed
        case algorithm
        /// No published key has the token's `kid`. The caller fetches the keys again once.
        case unknownKey
        case signature
        case issuer
        case audience
        case expired
        case nonce
        case subject
    }

    static let issuer = "https://auth.openai.com"
    static let clockTolerance: TimeInterval = 5

    /// The `kid` a token names, read before its signature is checked, to pick the key.
    static func keyID(of token: String) -> String? {
        guard let header = token.split(separator: ".", omittingEmptySubsequences: false).first,
              let data = Data(base64URL: String(header)),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        return object["kid"] as? String
    }

    static func validate(
        _ token: String, keys: [SigningKey], clientID: String, nonce: String, now: Date
    ) throws(Invalid) -> IDTokenClaims {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3,
              let headerData = Data(base64URL: String(parts[0])),
              let payloadData = Data(base64URL: String(parts[1])),
              let signature = Data(base64URL: String(parts[2])),
              let header = try? JSONSerialization.jsonObject(with: headerData) as? [String: Any],
              let payload = try? JSONSerialization.jsonObject(with: payloadData) as? [String: Any]
        else { throw .malformed }

        guard header["alg"] as? String == "RS256" else { throw .algorithm }
        guard let kid = header["kid"] as? String,
              let key = keys.first(where: {
                  $0.kid == kid && $0.kty == "RSA" && ($0.alg ?? "RS256") == "RS256" && ($0.use ?? "sig") == "sig"
              })
        else { throw .unknownKey }
        guard let publicKey = rsaKey(key) else { throw .unknownKey }
        let signed = Data((parts[0] + "." + parts[1]).utf8)
        guard SecKeyVerifySignature(
            publicKey, .rsaSignatureMessagePKCS1v15SHA256, signed as CFData, signature as CFData, nil
        ) else { throw .signature }

        guard payload["iss"] as? String == issuer else { throw .issuer }
        // `aud` is the client id, alone or in a list.
        let audience = (payload["aud"] as? [String]) ?? (payload["aud"] as? String).map { [$0] } ?? []
        guard audience.contains(clientID) else { throw .audience }
        guard let expires = (payload["exp"] as? NSNumber)?.doubleValue,
              now.timeIntervalSince1970 < expires + clockTolerance
        else { throw .expired }
        guard payload["nonce"] as? String == nonce else { throw .nonce }
        guard let subject = payload["sub"] as? String, !subject.isEmpty else { throw .subject }
        return IDTokenClaims(subject: subject, email: payload["email"] as? String, name: payload["name"] as? String)
    }

    /// Security wants an RSA public key as PKCS #1 `RSAPublicKey`: a DER sequence of the two
    /// integers a JSON Web Key carries as `n` and `e`
    /// (https://developer.apple.com/documentation/security/seckeycreatewithdata(_:_:_:)).
    private static func rsaKey(_ key: SigningKey) -> SecKey? {
        guard let modulus = Data(base64URL: key.n), let exponent = Data(base64URL: key.e) else { return nil }
        let der = DER.sequence(DER.integer(modulus) + DER.integer(exponent))
        let attributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass as String: kSecAttrKeyClassPublic,
        ]
        return SecKeyCreateWithData(der as CFData, attributes as CFDictionary, nil)
    }
}

/// The little of DER an RSA public key needs.
enum DER {
    static func integer(_ magnitude: Data) -> Data {
        var bytes = Data(magnitude.drop { $0 == 0 })
        // A set top bit would make the integer negative.
        if bytes.first.map({ $0 & 0x80 != 0 }) ?? true { bytes.insert(0, at: 0) }
        return Data([0x02]) + length(bytes.count) + bytes
    }

    static func sequence(_ content: Data) -> Data {
        Data([0x30]) + length(content.count) + content
    }

    private static func length(_ count: Int) -> Data {
        if count < 0x80 { return Data([UInt8(count)]) }
        var bytes: [UInt8] = []
        var rest = count
        while rest > 0 {
            bytes.insert(UInt8(rest & 0xFF), at: 0)
            rest >>= 8
        }
        return Data([0x80 | UInt8(bytes.count)] + bytes)
    }
}

extension Data {
    /// Base64 as tokens and PKCE use it: `-` and `_`, no padding.
    init?(base64URL text: String) {
        var text = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        text += String(repeating: "=", count: (4 - text.count % 4) % 4)
        self.init(base64Encoded: text)
    }

    var base64URL: String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
