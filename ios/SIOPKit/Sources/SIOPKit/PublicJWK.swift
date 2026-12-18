import CryptoKit
import Foundation
import Security

/// A public key as a JWK (RFC 7517), as embedded in the `sub_jwk` claim.
///
/// One case per signing algorithm the OP supports: RSA for RS256, EC P-256
/// for ES256 (docs/decisions/0017). Coordinates and moduli are kept
/// base64url-encoded, exactly as they travel.
public enum PublicJWK: Equatable {
    case rsa(n: String, e: String)
    /// `crv` is always P-256: it is the only curve ES256 uses (RFC 7518
    /// Section 3.4).
    case ec(x: String, y: String)

    public static let p256 = "P-256"

    public var kty: String {
        switch self {
        case .rsa: return "RSA"
        case .ec: return "EC"
        }
    }

    /// The algorithm this key signs with.
    public var algorithm: SigningAlgorithm {
        switch self {
        case .rsa: return .rs256
        case .ec: return .es256
        }
    }

    /// The required members in the lexicographic order RFC 7638 Section 3.2
    /// hashes them, which is also the order a screen shows them in.
    public var members: [(name: String, value: String)] {
        switch self {
        case let .rsa(n, e): return [("e", e), ("kty", kty), ("n", n)]
        case let .ec(x, y): return [("crv", Self.p256), ("kty", kty), ("x", x), ("y", y)]
        }
    }

    public var jsonObject: [String: String] {
        Dictionary(uniqueKeysWithValues: members.map { ($0.name, $0.value) })
    }

    /// Reads `sub_jwk` as it arrived. Only the members RFC 7638 names are
    /// read; nil when the key is of a type or curve this OP does not use.
    public init?(jsonObject: [String: Any]) {
        switch jsonObject["kty"] as? String {
        case "RSA":
            guard let n = jsonObject["n"] as? String, let e = jsonObject["e"] as? String else { return nil }
            self = .rsa(n: n, e: e)
        case "EC":
            guard jsonObject["crv"] as? String == Self.p256,
                  let x = jsonObject["x"] as? String,
                  let y = jsonObject["y"] as? String
            else { return nil }
            self = .ec(x: x, y: y)
        default:
            return nil
        }
    }

    /// The members RFC 7638 hashes, in the order it requires and without
    /// whitespace — the exact input to `thumbprint()`. Base64url values need
    /// no escaping.
    public var canonicalJSON: String {
        "{" + members.map { "\"\($0.name)\":\"\($0.value)\"" }.joined(separator: ",") + "}"
    }

    /// RFC 7638 JWK thumbprint (SHA-256, base64url) — used as the `sub` claim
    /// value of a self-issued ID Token (OpenID Connect Core 1.0 Section 7.4).
    public func thumbprint() -> String {
        let digest = SHA256.hash(data: Data(canonicalJSON.utf8))
        return Base64URL.encode(Data(digest))
    }

    /// Reconstructs a Security-framework public key, e.g. for signature verification.
    public func secKey() throws -> SecKey {
        let data: Data
        let attributes: [String: Any]
        switch self {
        case let .rsa(n, e):
            guard let nData = Base64URL.decode(n), let eData = Base64URL.decode(e) else {
                throw SIOPError.invalidKey
            }
            data = DER.encodeRSAPublicKey(n: nData, e: eData)
            attributes = [
                kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
                kSecAttrKeyClass as String: kSecAttrKeyClassPublic,
            ]
        case let .ec(x, y):
            // The Security framework's form of an EC public key is the
            // uncompressed point of SEC 1 Section 2.3.3: 0x04 ‖ X ‖ Y.
            guard let xData = Base64URL.decode(x), let yData = Base64URL.decode(y),
                  xData.count == 32, yData.count == 32
            else {
                throw SIOPError.invalidKey
            }
            data = Data([0x04]) + xData + yData
            attributes = [
                kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
                kSecAttrKeyClass as String: kSecAttrKeyClassPublic,
                kSecAttrKeySizeInBits as String: 256,
            ]
        }
        var error: Unmanaged<CFError>?
        guard let key = SecKeyCreateWithData(data as CFData, attributes as CFDictionary, &error) else {
            throw SIOPError.invalidKey
        }
        return key
    }

    /// The JWK of a Security-framework public key, RSA or EC P-256.
    static func from(publicKey: SecKey) throws -> PublicJWK {
        var error: Unmanaged<CFError>?
        guard let external = SecKeyCopyExternalRepresentation(publicKey, &error) as Data? else {
            throw SIOPError.invalidKey
        }
        switch try SigningAlgorithm(of: publicKey) {
        case .rs256:
            let (n, e) = try DER.parseRSAPublicKey(external)
            return .rsa(n: Base64URL.encode(n), e: Base64URL.encode(e))
        case .es256:
            // 0x04 ‖ X ‖ Y, each coordinate 32 bytes for P-256.
            guard external.count == 65, external.first == 0x04 else { throw SIOPError.invalidKey }
            let bytes = [UInt8](external)
            return .ec(x: Base64URL.encode(Data(bytes[1..<33])), y: Base64URL.encode(Data(bytes[33..<65])))
        }
    }
}

extension SigningAlgorithm {
    /// The algorithm a Security-framework key signs with, from its type and
    /// size. Anything other than RSA or EC P-256 is not a key this OP made.
    init(of key: SecKey) throws {
        guard let attributes = SecKeyCopyAttributes(key) as? [String: Any],
              let type = attributes[kSecAttrKeyType as String] as? String
        else {
            throw SIOPError.invalidKey
        }
        if type == kSecAttrKeyTypeRSA as String {
            self = .rs256
        } else if type == kSecAttrKeyTypeECSECPrimeRandom as String,
                  (attributes[kSecAttrKeySizeInBits as String] as? Int) == 256 {
            self = .es256
        } else {
            throw SIOPError.invalidKey
        }
    }
}
