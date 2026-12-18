import Foundation

/// The JWS algorithm an ID Token is signed with (OpenID Connect Core 1.0
/// Section 7.5: RS256 by default, ES256 allowed).
///
/// An identity's subject is the thumbprint of its key, and an RSA key cannot
/// sign ES256, so the algorithm is fixed when the key is made and is part of
/// what the identity is (docs/decisions/0017).
public enum SigningAlgorithm: String, Codable, CaseIterable, Equatable {
    /// RSASSA-PKCS1-v1_5 with SHA-256 over an RSA-2048 key.
    case rs256 = "RS256"
    /// ECDSA over P-256 with SHA-256 (RFC 7518 Section 3.4). The only curve the
    /// Secure Enclave holds keys on.
    case es256 = "ES256"
}
