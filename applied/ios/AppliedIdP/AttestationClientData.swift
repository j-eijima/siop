import CryptoKit
import Foundation

/// The claim this app adds to the ID Token, and the client data hashes its
/// App Attest results are made over, as applied/README.md defines them.
enum AttestationClaim {
    /// A URI, so that it cannot collide with a registered claim.
    static let name = "https://github.com/j-eijima/siop/claims/attestation"
    static let format = "apple-appattest"

    /// `H( H("siop-attestation") ‖ H(aud) ‖ H(sub) )`: binds the App Attest
    /// key to this identity at this RP.
    static func attestationClientDataHash(aud: String, sub: String) -> Data {
        chain(["siop-attestation", aud, sub])
    }

    /// `H( H("siop-assertion") ‖ H(aud) ‖ H(sub) ‖ H(nonce) )`: binds the
    /// assertion to this response.
    static func assertionClientDataHash(aud: String, sub: String, nonce: String) -> Data {
        chain(["siop-assertion", aud, sub, nonce])
    }

    /// The claim's value. `keyID` is base64 as `DCAppAttestService` returns
    /// it; the two App Attest objects are base64url.
    static func value(keyID: String, attestation: Data, assertion: Data) -> [String: Any] {
        [
            "fmt": format,
            "key_id": keyID,
            "attestation": base64URL(attestation),
            "assertion": base64URL(assertion),
        ]
    }

    /// SHA-256 over the concatenated 32-byte SHA-256 digests of each UTF-8 part.
    private static func chain(_ parts: [String]) -> Data {
        var digests = Data()
        for part in parts {
            digests.append(contentsOf: SHA256.hash(data: Data(part.utf8)))
        }
        return Data(SHA256.hash(data: digests))
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
