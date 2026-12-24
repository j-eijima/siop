import Foundation

/// Self-Issued ID Token issuance (OpenID Connect Core 1.0 Section 7.4).
public enum SelfIssuedIDToken {
    /// Section 7.4: the issuer of a self-issued ID Token.
    public static let issuer = "https://self-issued.me"

    /// How long an issued token stays valid, unless the caller says otherwise.
    public static let lifetime: TimeInterval = 600

    /// The claims `issue` sets itself. `additionalClaims` may not name any
    /// of them: each is what Section 7.4 says it is, and nothing else.
    public static let reservedClaims: Set<String> = ["iss", "sub", "sub_jwk", "aud", "nonce", "iat", "exp"]

    /// Refuses a key whose algorithm is not the one the request registered.
    /// The RP said what it can verify, and an identity answers only requests
    /// for its own algorithm (docs/decisions/0017).
    ///
    /// `additionalClaims` go into the token beside the ones Section 7.4
    /// requires, and are signed with them; Section 7.4 allows other claims.
    /// One that would replace a claim set here is refused, not dropped.
    public static func issue(
        for request: AuthorizationRequest,
        key: SIOPKeyProvider,
        additionalClaims: [String: Any] = [:],
        expiresIn: TimeInterval = lifetime,
        now: Date = Date()
    ) throws -> String {
        guard key.algorithm == request.idTokenSigningAlgorithm else {
            throw SIOPError.algorithmMismatch(requested: request.idTokenSigningAlgorithm, key: key.algorithm)
        }
        if let reserved = additionalClaims.keys.filter(reservedClaims.contains).sorted().first {
            throw SIOPError.reservedClaim(reserved)
        }
        let jwk = try key.publicJWK()
        var claims: [String: Any] = [
            "iss": issuer,
            "sub": jwk.thumbprint(),
            "sub_jwk": jwk.jsonObject,
            "aud": request.clientID,
            "nonce": request.nonce,
            "iat": Int(now.timeIntervalSince1970),
            "exp": Int(now.addingTimeInterval(expiresIn).timeIntervalSince1970),
        ]
        claims.merge(additionalClaims) { own, _ in own }
        return try JWS.sign(payload: claims, key: key)
    }
}
