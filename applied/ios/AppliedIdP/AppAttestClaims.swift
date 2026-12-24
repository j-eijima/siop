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
/// identity answers one RP. The key is attested over the attestation
/// client data hash, and the key ID and attestation object are kept in the
/// Keychain under the identity's id; every response then carries both, with a
/// fresh assertion over the assertion client data hash. Certificates nearing expiry
/// cause only this App Attest key to rotate, never the identity signing key.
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
            ? "\(AttestationClaim.format): App Attest assertion over aud, sub and nonce, with an attestation renewed before expiry for this identity"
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
        if let stored = try keys.key(identityID: identity.id),
           !AttestationExpiry.needsRotation(stored.attestation) {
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


/// Reads only stored App Attest CBOR and X.509 validity. Unreadable data is
/// renewed rather than reused. Trust/signature validation remains the RP's job.
enum AttestationExpiry {
    static func needsRotation(_ attestation: Data, now: Date = Date(), margin: TimeInterval = 86400) -> Bool {
        do {
            var reader = ByteReader(bytes: Array(attestation))
            guard let object = try reader.cbor() as? [String: Any], reader.remaining == 0,
                  let statement = object["attStmt"] as? [String: Any],
                  let certificates = statement["x5c"] as? [Data], !certificates.isEmpty else { return true }
            for certificate in certificates {
                let validity = try dates(certificate)
                if validity.0 > now || validity.1 <= now.addingTimeInterval(margin) { return true }
            }
            return false
        } catch { return true }
    }

    private static func dates(_ certificate: Data) throws -> (Date, Date) {
        var input = ByteReader(bytes: Array(certificate))
        var outer = ByteReader(bytes: try input.der(0x30))
        guard input.remaining == 0 else { throw ParseError.invalid }
        var tbs = ByteReader(bytes: try outer.der(0x30))
        if tbs.bytes.first == 0xa0 { _ = try tbs.der(0xa0) }
        _ = try tbs.der(0x02) // serial
        _ = try tbs.der(0x30) // signature algorithm
        _ = try tbs.der(0x30) // issuer
        var validity = ByteReader(bytes: try tbs.der(0x30))
        let before = try validity.time()
        let after = try validity.time()
        guard validity.remaining == 0 else { throw ParseError.invalid }
        return (before, after)
    }

    private enum ParseError: Error { case invalid }

    private struct ByteReader {
        let bytes: [UInt8]
        var offset = 0
        var remaining: Int { bytes.count - offset }

        mutating func take(_ count: Int) throws -> [UInt8] {
            guard count >= 0, count <= remaining else { throw ParseError.invalid }
            defer { offset += count }
            return Array(bytes[offset..<offset + count])
        }

        mutating func byte() throws -> UInt8 { try take(1)[0] }

        mutating func number(_ count: Int) throws -> Int {
            guard count <= 4 else { throw ParseError.invalid }
            return try take(count).reduce(0) { $0 * 256 + Int($1) }
        }

        mutating func der(_ tag: UInt8) throws -> [UInt8] {
            guard try byte() == tag else { throw ParseError.invalid }
            let first = try byte()
            let count = Int(first & 0x7f)
            if first >= 128 && count == 0 { throw ParseError.invalid }
            let length = first < 128 ? Int(first) : try number(count)
            return try take(length)
        }

        mutating func time() throws -> Date {
            guard remaining > 0 else { throw ParseError.invalid }
            let tag = bytes[offset]
            guard tag == 0x17 || tag == 0x18 else { throw ParseError.invalid }
            let raw = try der(tag)
            guard raw.count == (tag == 0x17 ? 13 : 15), raw.last == 90,
                  raw.dropLast().allSatisfy({ (48...57).contains($0) }),
                  var text = String(bytes: raw, encoding: .ascii) else { throw ParseError.invalid }
            if tag == 0x17 {
                let year = Int(text.prefix(2))!
                text = (year < 50 ? "20" : "19") + text
            }
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = "yyyyMMddHHmmss'Z'"
            formatter.isLenient = false
            guard let date = formatter.date(from: text), formatter.string(from: date) == text else {
                throw ParseError.invalid
            }
            return date
        }

        mutating func cbor(depth: Int = 0) throws -> Any {
            guard depth < 16 else { throw ParseError.invalid }
            let head = try byte()
            let info = Int(head & 31)
            let length: Int
            if info < 24 { length = info }
            else if info <= 26 { length = try number(1 << (info - 24)) }
            else { throw ParseError.invalid }
            switch head >> 5 {
            case 0: return length
            case 2: return Data(try take(length))
            case 3:
                guard let value = String(bytes: try take(length), encoding: .utf8) else { throw ParseError.invalid }
                return value
            case 4:
                guard length <= remaining else { throw ParseError.invalid }
                return try (0..<length).map { _ in try cbor(depth: depth + 1) }
            case 5:
                guard length <= remaining / 2 else { throw ParseError.invalid }
                var map: [String: Any] = [:]
                for _ in 0..<length {
                    guard let key = try cbor(depth: depth + 1) as? String, map[key] == nil else { throw ParseError.invalid }
                    map[key] = try cbor(depth: depth + 1)
                }
                return map
            default: throw ParseError.invalid
            }
        }
    }
}
