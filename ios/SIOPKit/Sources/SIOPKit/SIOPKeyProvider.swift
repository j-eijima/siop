import CryptoKit
import Foundation
import Security

/// Abstraction over the OP's key pair: signing, and the public key as a JWK.
public protocol SIOPKeyProvider {
    /// Fixed by the key's type: RS256 for RSA, ES256 for EC P-256.
    var algorithm: SigningAlgorithm { get }
    func publicJWK() throws -> PublicJWK
    /// The JWS signature over `data`, in the form `algorithm` puts in a JWS —
    /// for ES256 the 64-byte `r ‖ s` of RFC 7518 Section 3.4, not DER.
    func sign(_ data: Data) throws -> Data
}

/// Key provider backed by a Security-framework key pair, RSA or EC P-256.
public final class SecKeyProvider: SIOPKeyProvider {
    public let privateKey: SecKey
    public let publicKey: SecKey
    public let algorithm: SigningAlgorithm

    public init(privateKey: SecKey) throws {
        guard let publicKey = SecKeyCopyPublicKey(privateKey) else {
            throw SIOPError.invalidKey
        }
        self.privateKey = privateKey
        self.publicKey = publicKey
        self.algorithm = try SigningAlgorithm(of: publicKey)
    }

    /// Generates an ephemeral (non-persisted) key pair, always in software:
    /// nothing that is thrown away at the end of the process needs hardware.
    public static func generate(_ algorithm: SigningAlgorithm = .rs256) throws -> SecKeyProvider {
        var error: Unmanaged<CFError>?
        guard let key = SecKeyCreateRandomKey(keyAttributes(algorithm) as CFDictionary, &error) else {
            throw SIOPError.keyGenerationFailed(describe(error))
        }
        return try SecKeyProvider(privateKey: key)
    }

    /// The key stored under `tag`, or nil when there is none. Creates nothing.
    ///
    /// Not restricted to one key type: a tag holds an RSA key or a P-256 key
    /// depending on the algorithm its identity was made with, and the key
    /// itself says which.
    public static func load(tag: String) throws -> SecKeyProvider? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassKey,
            kSecAttrApplicationTag as String: Data(tag.utf8),
            kSecAttrKeyClass as String: kSecAttrKeyClassPrivate,
            kSecReturnRef as String: true,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecSuccess, let item {
            return try SecKeyProvider(privateKey: item as! SecKey)
        }
        guard status == errSecItemNotFound else {
            throw SIOPError.keyGenerationFailed("keychain error \(status)")
        }
        return nil
    }

    /// Loads the key pair stored under `tag` in the Keychain, generating and
    /// persisting one on first use. Persisting the key keeps `sub` stable
    /// across authentications from the same device.
    public static func loadOrCreate(tag: String, algorithm: SigningAlgorithm = .rs256) throws -> SecKeyProvider {
        if let existing = try load(tag: tag) { return existing }
        return try create(tag: tag, algorithm: algorithm)
    }

    /// Generates a key pair and stores it permanently under `tag`.
    ///
    /// An ES256 key is made in the Secure Enclave when the device has one, so
    /// that it cannot leave the device (docs/decisions/0017). Where there is
    /// none — the simulator, a Mac without one — it is an ordinary Keychain
    /// key. A device that has a Secure Enclave and fails to make a key in it
    /// reports the failure rather than quietly settling for less.
    public static func create(tag: String, algorithm: SigningAlgorithm = .rs256) throws -> SecKeyProvider {
        var privateAttributes: [String: Any] = [
            kSecAttrIsPermanent as String: true,
            kSecAttrApplicationTag as String: Data(tag.utf8),
        ]
        var attributes = keyAttributes(algorithm)
        if algorithm == .es256, secureEnclaveIsAvailable {
            var error: Unmanaged<CFError>?
            guard let access = SecAccessControlCreateWithFlags(
                nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, .privateKeyUsage, &error
            ) else {
                throw SIOPError.keyGenerationFailed(describe(error))
            }
            privateAttributes[kSecAttrAccessControl as String] = access
            attributes[kSecAttrTokenID as String] = kSecAttrTokenIDSecureEnclave
        }
        attributes[kSecPrivateKeyAttrs as String] = privateAttributes

        var error: Unmanaged<CFError>?
        guard let key = SecKeyCreateRandomKey(attributes as CFDictionary, &error) else {
            throw SIOPError.keyGenerationFailed(describe(error))
        }
        return try SecKeyProvider(privateKey: key)
    }

    /// Removes the key stored under `tag`, whatever its type. Nothing to
    /// remove is not an error.
    public static func delete(tag: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassKey,
            kSecAttrApplicationTag as String: Data(tag.utf8),
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw SIOPError.keyStore(status)
        }
    }

    public func publicJWK() throws -> PublicJWK {
        try PublicJWK.from(publicKey: publicKey)
    }

    public func sign(_ data: Data) throws -> Data {
        var error: Unmanaged<CFError>?
        guard let signature = SecKeyCreateSignature(
            privateKey, Self.secKeyAlgorithm(algorithm), data as CFData, &error
        ) as Data? else {
            throw SIOPError.signingFailed(Self.describe(error))
        }
        switch algorithm {
        case .rs256:
            return signature
        case .es256:
            // The Security framework gives ECDSA signatures as DER
            // (SEQUENCE { r, s }); a JWS carries r ‖ s, each 32 bytes.
            return try ECDSASignature.raw(fromDER: signature)
        }
    }

    /// The Security-framework algorithm behind each JWS algorithm. Both hash
    /// the message with SHA-256 themselves.
    static func secKeyAlgorithm(_ algorithm: SigningAlgorithm) -> SecKeyAlgorithm {
        switch algorithm {
        case .rs256: return .rsaSignatureMessagePKCS1v15SHA256
        case .es256: return .ecdsaSignatureMessageX962SHA256
        }
    }

    private static func keyAttributes(_ algorithm: SigningAlgorithm) -> [String: Any] {
        switch algorithm {
        case .rs256:
            return [
                kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
                kSecAttrKeySizeInBits as String: 2048,
            ]
        case .es256:
            return [
                kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
                kSecAttrKeySizeInBits as String: 256,
            ]
        }
    }

    /// Whether this device can hold a key in the Secure Enclave. Never on the
    /// simulator, which reports none.
    private static var secureEnclaveIsAvailable: Bool {
#if targetEnvironment(simulator)
        return false
#else
        return SecureEnclave.isAvailable
#endif
    }

    private static func describe(_ error: Unmanaged<CFError>?) -> String? {
        error.map { String(describing: $0.takeRetainedValue()) }
    }
}

/// Converts ECDSA P-256 signatures between the DER form the Security
/// framework uses and the fixed-width `r ‖ s` a JWS carries (RFC 7518
/// Section 3.4). CryptoKit does the parsing, so no ASN.1 is hand-rolled here.
enum ECDSASignature {
    static let rawLength = 64

    static func raw(fromDER der: Data) throws -> Data {
        do {
            return try P256.Signing.ECDSASignature(derRepresentation: der).rawRepresentation
        } catch {
            throw SIOPError.signingFailed("ECDSA signature is not DER")
        }
    }

    static func der(fromRaw raw: Data) throws -> Data {
        guard raw.count == rawLength,
              let signature = try? P256.Signing.ECDSASignature(rawRepresentation: raw)
        else {
            throw SIOPError.invalidToken("ES256 signature must be 64 bytes")
        }
        return signature.derRepresentation
    }
}
