package jp.co.pendako.siop

import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import kotlinx.serialization.json.putJsonObject

/** Self-Issued ID Token issuance (OpenID Connect Core 1.0 Section 7.4). */
object SelfIssuedIdToken {
    /** Section 7.4: the issuer of a self-issued ID Token. */
    const val ISSUER = "https://self-issued.me"

    /** How long a token is valid for, as the consent screen tells the user. */
    const val LIFETIME_SECONDS = 600L

    fun issue(
        request: AuthorizationRequest,
        key: SiopKeyProvider,
        expiresInSeconds: Long = LIFETIME_SECONDS,
        nowEpochSeconds: Long = System.currentTimeMillis() / 1000,
    ): String {
        // An RP that registered one algorithm may accept no other
        // (docs/decisions/0017), so a key of another type is not used at all.
        if (key.algorithm != request.signingAlgorithm) {
            throw SiopError.InvalidKey("this key signs ${key.algorithm}, the request asks for ${request.signingAlgorithm}")
        }
        val jwk = key.publicJwk()
        val claims = buildJsonObject {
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
