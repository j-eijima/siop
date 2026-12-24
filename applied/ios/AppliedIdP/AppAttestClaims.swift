import DeviceCheck
import Foundation
import os
import Security
import SIOPKit

/// Adds the `apple-appattest` attestation claim to every ID Token
/// (applied/README.md, docs/decisions/0018).
///
/// App Attest cannot attest the Secure Enclave key the token is signed with,
/// so each identity gets an App Attest key of its own — never shared, since an
/// identity answers one RP. The key is attested once, over the attestation
/// client data hash, and the key ID and attestation object are kept in the
/// Keychain under the identity's id; every response then carries both, with a
/// fresh assertion over the assertion client data hash.
///
/// Where App Attest is not supported (the simulator, say) the claim is left
/// out and the consent screen says so: the token is then a pure self-issued
/// ID Token, which an RP that requires the claim rejects.
final class AppAttestClaims: AdditionalClaimsProvider {
    private static let log = Logger(subsystem: "jp.co.pendako.siop.applied", category: "AppAttest")

    private let service: DCAppAttestService
    private let keys: AttestedKeyStore

    init(service: DCAppAttestService = .shared, keys: AttestedKeyStore = AttestedKeyStore()) {
        self.service = service
        self.keys = keys
    }

    func claims(for request: AuthorizationRequest, identity: SIOPIdentity, subject: String) async throws -> [String: Any] {
        guard service.isSupported else {
            Self.log.notice("App Attest is not supported on this device; the attestation claim is omitted")
            return [:]
        }
        let aud = request.clientID
        let assertionHash = AttestationClaim.assertionClientDataHash(aud: aud, sub: subject, nonce: request.nonce)
        var key = try await attestedKey(for: identity, aud: aud, sub: subject)
        let assertion: Data
        do {
            assertion = try await service.generateAssertion(key.keyID, clientDataHash: assertionHash)
        } catch DCError.invalidKey {
            // The key is gone from App Attest though its record is not — the
            // app was reinstalled, say, and the Keychain outlived it. Attest a
            // new one, once.
            Self.log.notice("App Attest key for an identity is no longer valid; attesting a new one")
            try keys.remove(identityID: identity.id)
            key = try await attestedKey(for: identity, aud: aud, sub: subject)
            assertion = try await service.generateAssertion(key.keyID, clientDataHash: assertionHash)
        }
        return [AttestationClaim.name: AttestationClaim.value(keyID: key.keyID, attestation: key.attestation, assertion: assertion)]
    }

    func preview(for request: AuthorizationRequest) -> [(name: String, value: String)] {
        let value = service.isSupported
            ? "\(AttestationClaim.format): App Attest assertion over aud, sub and nonce, with the attestation made once for this identity"
            : "Omitted: App Attest is not supported on this device"
        return [(AttestationClaim.name, value)]
    }

    func forget(_ identity: SIOPIdentity) {
        // App Attest has no call to delete a key; dropping the record is all
        // there is, and the key is never used again.
        do {
            try keys.remove(identityID: identity.id)
        } catch {
            Self.log.error("Could not remove the App Attest record of a deleted identity: \(String(describing: error))")
        }
    }

    /// The identity's App Attest key, made and attested now if it has none.
    private func attestedKey(for identity: SIOPIdentity, aud: String, sub: String) async throws -> AttestedKey {
        if let stored = try keys.key(identityID: identity.id) {
            return stored
        }
        let keyID = try await service.generateKey()
        let attestation = try await service.attestKey(
            keyID, clientDataHash: AttestationClaim.attestationClientDataHash(aud: aud, sub: sub)
        )
        let key = AttestedKey(keyID: keyID, attestation: attestation)
        try keys.save(key, identityID: identity.id)
        return key
    }
}

struct AttestedKey: Codable, Equatable {
    /// Base64, as `DCAppAttestService.generateKey` returns it.
    let keyID: String
    /// The attestation object, sent with every response so the RP needs no state.
    let attestation: Data
}

/// One generic-password item per identity, its account the identity's id.
/// Kept on this device only: App Attest keys do not move to another one.
struct AttestedKeyStore {
    var service = "jp.co.pendako.siop.applied.appattest"

    func key(identityID: String) throws -> AttestedKey? {
        var query = baseQuery(identityID)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else {
            throw SIOPError.keyStore(status)
        }
        guard let key = try? JSONDecoder().decode(AttestedKey.self, from: data) else {
            throw SIOPError.unreadableRecord
        }
        return key
    }

    func save(_ key: AttestedKey, identityID: String) throws {
        try remove(identityID: identityID)
        var item = baseQuery(identityID)
        item[kSecValueData as String] = try JSONEncoder().encode(key)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw SIOPError.keyStore(status) }
    }

    func remove(identityID: String) throws {
        let status = SecItemDelete(baseQuery(identityID) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw SIOPError.keyStore(status)
        }
    }

    private func baseQuery(_ identityID: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: identityID,
        ]
    }
}
