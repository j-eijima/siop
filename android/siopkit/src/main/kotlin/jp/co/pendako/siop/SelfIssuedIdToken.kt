package jp.co.pendako.siop

import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import kotlinx.serialization.json.putJsonObject

/** Self-Issued ID Token issuance (OpenID Connect Core 1.0 Section 7.4). */
object SelfIssuedIdToken {
    /** Section 7.4: the issuer of a self-issued ID Token. */
    const val ISSUER = "https://self-issued.me"

    /** How long a token is valid for, as the consent screen tells the user. */
    const val LIFETIME_SECONDS = 600L

    /** The claims [issue] sets itself, which [issue]'s `additionalClaims` cannot replace. */
    val ISSUED_CLAIMS: Set<String> = setOf("iss", "sub", "sub_jwk", "aud", "nonce", "iat", "exp")

    /**
     * Signs a token for [request] with [key].
     *
     * [additionalClaims] are signed with it. Section 7.4 lets a Self-Issued
     * ID Token carry claims beyond the ones it requires, so this is how an
     * app adds its own; none may be one of [ISSUED_CLAIMS], which the token
     * sets from the request and the key.
     */
    fun issue(
        request: AuthorizationRequest,
        key: SiopKeyProvider,
        additionalClaims: JsonObject = JsonObject(emptyMap()),
        expiresInSeconds: Long = LIFETIME_SECONDS,
        nowEpochSeconds: Long = System.currentTimeMillis() / 1000,
    ): String {
        // An RP that registered one algorithm may accept no other
        // (docs/decisions/0017), so a key of another type is not used at all.
        if (key.algorithm != request.signingAlgorithm) {
            throw SiopError.InvalidKey("this key signs ${key.algorithm}, the request asks for ${request.signingAlgorithm}")
        }
        val overriding = additionalClaims.keys intersect ISSUED_CLAIMS
        require(overriding.isEmpty()) { "additional claims cannot replace ${overriding.sorted()}" }
        val jwk = key.publicJwk()
        val claims = buildJsonObject {
            additionalClaims.forEach { (name, value) -> put(name, value) }
            put("iss", ISSUER)
            put("sub", jwk.thumbprint())
            putJsonObject("sub_jwk") {
                jwk.toJsonObject().forEach { (name, value) -> put(name, value) }
            }
            put("aud", request.clientId)
            put("nonce", request.nonce)
            put("iat", nowEpochSeconds)
            put("exp", nowEpochSeconds + expiresInSeconds)
        }
        return Jws.sign(claims, key)
    }
}
