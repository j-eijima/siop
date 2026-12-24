package jp.co.pendako.siop.applied

import java.io.IOException
import java.security.GeneralSecurityException
import java.security.KeyStore
import java.security.MessageDigest
import java.security.ProviderException
import java.util.UUID
import java.util.Base64
import jp.co.pendako.siop.AuthorizationRequest
import jp.co.pendako.siop.SiopIdentity
import jp.co.pendako.siop.SiopError
import jp.co.pendako.siop.SigningAlgorithm
import jp.co.pendako.siop.app.AndroidKeystoreIdentityKeys
import jp.co.pendako.siop.app.ResponseClaims
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import kotlinx.serialization.json.putJsonArray
import kotlinx.serialization.json.putJsonObject

/** A fresh throwaway attestation key binds each response (ADR 0019). */
object KeyAttestation {
    /** The claim's name: a URI, so it cannot collide with a registered one (RFC 7519 Section 4.2). */
    const val CLAIM = "https://github.com/j-eijima/siop/claims/attestation"

    const val FORMAT = "android-key"

    /** SHA-256 over the four SHA-256 digests of UTF-8 strings. */
    fun challenge(aud: String, sub: String, nonce: String): ByteArray =
        sha256(listOf("siop-assertion", aud, sub, nonce)
            .map { sha256(it.toByteArray(Charsets.UTF_8)) }.reduce { a, b -> a + b })

    /** The claim for a chain of DER certificates, leaf first: each base64, not base64url. */
    fun claim(chain: List<ByteArray>): JsonObject = buildJsonObject {
        putJsonObject(CLAIM) {
            put("fmt", FORMAT)
            putJsonArray("x5c") { chain.forEach { add(JsonPrimitive(Base64.getEncoder().encodeToString(it))) } }
        }
    }

    /** Suspend provider run on Dispatchers.IO by the session; keystore work never blocks consent UI.
     * Reuse the pure generator's P-256 StrongBox fallback, without changing identity keys. */
    fun responseClaims(): ResponseClaims = object : ResponseClaims {
        override fun preview(request: AuthorizationRequest, string: (Int) -> String) = listOf(
            ResponseClaims.PreviewRow(CLAIM, string(R.string.attestation_preview)),
            ResponseClaims.PreviewRow("$CLAIM.fmt", FORMAT),
            ResponseClaims.PreviewRow("$CLAIM.x5c", string(R.string.attestation_chain_preview)),
        )

        override suspend fun claims(
            request: AuthorizationRequest,
            identity: SiopIdentity,
            subject: String,
        ): JsonObject {
            val alias = "jp.co.pendako.siop.applied.attestation.${UUID.randomUUID()}"
            val keys = AndroidKeystoreIdentityKeys { _ ->
                setAttestationChallenge(challenge(request.clientId, subject, request.nonce))
            }
            return try {
                keys.createKey(alias, SigningAlgorithm.ES256, request.clientId)
                claim(chain(alias))
            } finally {
                keys.removeKey(alias)
            }
        }
    }

    /** The certificate chain the keystore holds for [alias], leaf first. */
    fun chain(alias: String): List<ByteArray> = try {
        val keyStore = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        val chain = keyStore.getCertificateChain(alias)
        if (chain.isNullOrEmpty()) throw SiopError.InvalidKey("no certificate chain for $alias")
        chain.map { it.encoded }
    } catch (cause: GeneralSecurityException) {
        throw SiopError.Storage(cause.toString())
    } catch (cause: ProviderException) {
        throw SiopError.Storage(cause.toString())
    } catch (cause: IOException) {
        throw SiopError.Storage(cause.toString())
    }

    private fun sha256(data: ByteArray): ByteArray = MessageDigest.getInstance("SHA-256").digest(data)
}
