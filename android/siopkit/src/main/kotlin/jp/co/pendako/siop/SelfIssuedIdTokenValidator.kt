package jp.co.pendako.siop

import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive

/** RP-side validation of a self-issued ID Token (OpenID Connect Core 1.0 Section 7.5). */
object SelfIssuedIdTokenValidator {
    fun validate(
        idToken: String,
        expectedAudience: String,
        expectedNonce: String? = null,
        /** What the request registered as `id_token_signed_response_alg`; RS256 when it registered none. */
        expectedAlgorithm: SigningAlgorithm = SigningAlgorithm.DEFAULT,
        nowEpochSeconds: Long = System.currentTimeMillis() / 1000,
    ): JsonObject {
        val jws = Jws.decode(idToken)

        // Only the algorithm the request asked for: accepting whichever the
        // token names would let it choose how it is checked.
        if (jws.header.string("alg") != expectedAlgorithm.name) {
            throw SiopError.InvalidToken("alg must be ${expectedAlgorithm.name}")
        }
        // 7.5 rule 2
        if (jws.payload.string("iss") != SelfIssuedIdToken.ISSUER) {
            throw SiopError.InvalidToken("iss must be ${SelfIssuedIdToken.ISSUER}")
        }

        // 7.5 rule 3
        val subJwk = jws.payload["sub_jwk"]?.jsonObject
            ?: throw SiopError.InvalidToken("sub_jwk missing")
        val jwk = publicJwk(subJwk, expectedAlgorithm)

        // 7.5 rule 4: binding the identifier to the key is what makes the
        // subject unforgeable without it.
        if (jws.payload.string("sub") != jwk.thumbprint()) {
            throw SiopError.InvalidToken("sub does not match sub_jwk thumbprint")
        }

        val audiences = jws.payload["aud"]?.let { element ->
            runCatching { element.jsonArray.map { it.jsonPrimitive.content } }
                .getOrElse { listOfNotNull(jws.payload.string("aud")) }
        } ?: emptyList()
        if (!audiences.contains(expectedAudience)) throw SiopError.InvalidToken("aud mismatch")

        if (expectedNonce != null && jws.payload.string("nonce") != expectedNonce) {
            throw SiopError.InvalidToken("nonce mismatch")
        }

        val exp = jws.payload.string("exp")?.toLongOrNull()
            ?: throw SiopError.InvalidToken("exp is missing")
        if (nowEpochSeconds >= exp) throw SiopError.InvalidToken("token expired")

        // 7.5 rule 5
        val verified = try {
            jwk.verify(jws.signingInput, jws.signature)
        } catch (cause: Exception) {
            throw SiopError.InvalidToken("sub_jwk is not a usable key")
        }
        if (!verified) throw SiopError.InvalidToken("signature verification failed")

        return jws.payload
    }

    /** `sub_jwk`, accepted only as the type of key that signs [algorithm]. */
    private fun publicJwk(subJwk: JsonObject, algorithm: SigningAlgorithm): PublicJwk = when (algorithm) {
        SigningAlgorithm.RS256 -> {
            if (subJwk.string("kty") != "RSA") throw SiopError.InvalidToken("sub_jwk is not an RSA key")
            RsaPublicJwk(
                n = subJwk.string("n") ?: throw SiopError.InvalidToken("sub_jwk has no n"),
                e = subJwk.string("e") ?: throw SiopError.InvalidToken("sub_jwk has no e"),
            )
        }
        SigningAlgorithm.ES256 -> {
            if (subJwk.string("kty") != "EC" || subJwk.string("crv") != EcPublicJwk.CURVE) {
                throw SiopError.InvalidToken("sub_jwk is not an EC P-256 key")
            }
            EcPublicJwk(
                x = subJwk.string("x") ?: throw SiopError.InvalidToken("sub_jwk has no x"),
                y = subJwk.string("y") ?: throw SiopError.InvalidToken("sub_jwk has no y"),
            )
        }
    }

    private fun JsonObject.string(name: String): String? =
        this[name]?.let { runCatching { it.jsonPrimitive.content }.getOrNull() }
}
