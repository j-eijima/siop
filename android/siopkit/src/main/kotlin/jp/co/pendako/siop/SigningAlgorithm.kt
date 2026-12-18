package jp.co.pendako.siop

/**
 * The JWS algorithms this OP signs with (OpenID Connect Core 1.0 Section 7.5:
 * RS256 by default, ES256 also allowed). The constant's name is the `alg`
 * value as it travels.
 *
 * An identity has one, fixed when its key is made: the subject is the
 * thumbprint of the key, and an RSA key cannot sign ES256
 * (docs/decisions/0017).
 */
enum class SigningAlgorithm(
    /** The JWK `kty` of a key that signs with this algorithm. */
    val keyType: String,
    /** The JCA name of the signature, over the raw signing input. */
    internal val jcaSignature: String,
) {
    RS256("RSA", "SHA256withRSA"),
    ES256("EC", "SHA256withECDSA"),
    ;

    companion object {
        /** The default of `id_token_signed_response_alg` (OpenID Connect Dynamic Client Registration 1.0 Section 2). */
        val DEFAULT = RS256

        /** The algorithm `alg` names, or null for one this OP does not sign with. */
        fun named(alg: String): SigningAlgorithm? = entries.firstOrNull { it.name == alg }
    }
}
