import Foundation
import Security

/// RP-side validation of a self-issued ID Token (OpenID Connect Core 1.0 Section 7.5).
public enum SelfIssuedIDTokenValidator {
    /// - Parameter expectedAlgorithm: The algorithm the request registered as
    ///   `id_token_signed_response_alg`, RS256 when it registered none. The
    ///   token's `alg` must be exactly this, and `sub_jwk` the key type that
    ///   signs it: an RP that asked for one algorithm does not take another
    ///   on the token's word (docs/decisions/0017).
    @discardableResult
    public static func validate(
        idToken: String,
        expectedAudience: String,
        expectedNonce: String? = nil,
        expectedAlgorithm: SigningAlgorithm = .rs256,
        now: Date = Date()
    ) throws -> [String: Any] {
        let (header, payload, signature, signingInput) = try JWS.decode(idToken)

        guard header["alg"] as? String == expectedAlgorithm.rawValue else {
            throw SIOPError.invalidToken("alg must be \(expectedAlgorithm.rawValue)")
        }
        // 7.5 rule 2: iss must be https://self-issued.me.
        guard payload["iss"] as? String == SelfIssuedIDToken.issuer else {
            throw SIOPError.invalidToken("iss must be \(SelfIssuedIDToken.issuer)")
        }
        // 7.5 rule 3: sub_jwk must be present, and of the type that signs alg.
        guard let subJWK = payload["sub_jwk"] as? [String: Any],
              let jwk = PublicJWK(jsonObject: subJWK),
              jwk.algorithm == expectedAlgorithm
        else {
            let expected = expectedAlgorithm == .rs256 ? "an RSA key" : "an EC P-256 key"
            throw SIOPError.invalidToken("sub_jwk missing or not \(expected)")
        }
        // 7.5 rule 4: sub must equal the thumbprint of sub_jwk.
        guard payload["sub"] as? String == jwk.thumbprint() else {
            throw SIOPError.invalidToken("sub does not match sub_jwk thumbprint")
        }

        let audMatches: Bool
        switch payload["aud"] {
        case let aud as String: audMatches = aud == expectedAudience
        case let aud as [String]: audMatches = aud.contains(expectedAudience)
        default: audMatches = false
        }
        guard audMatches else {
            throw SIOPError.invalidToken("aud mismatch")
        }

        if let expectedNonce {
            guard payload["nonce"] as? String == expectedNonce else {
                throw SIOPError.invalidToken("nonce mismatch")
            }
        }
        guard let exp = payload["exp"] as? TimeInterval, now.timeIntervalSince1970 < exp else {
            throw SIOPError.invalidToken("token expired")
        }

        // 7.5 rule 5: verify the signature with the key in sub_jwk. An ES256
        // signature travels as r ‖ s (RFC 7518 Section 3.4); the Security
        // framework verifies DER.
        let verifiable: Data
        switch expectedAlgorithm {
        case .rs256: verifiable = signature
        case .es256: verifiable = try ECDSASignature.der(fromRaw: signature)
        }
        let publicKey = try jwk.secKey()
        var error: Unmanaged<CFError>?
        guard SecKeyVerifySignature(
            publicKey, SecKeyProvider.secKeyAlgorithm(expectedAlgorithm),
            signingInput as CFData, verifiable as CFData, &error
        ) else {
            throw SIOPError.invalidToken("signature verification failed")
        }
        return payload
    }
}
