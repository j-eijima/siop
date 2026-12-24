package jp.co.pendako.siop.applied

import java.io.IOException
import java.security.GeneralSecurityException
import java.security.KeyStore
import java.security.MessageDigest
import java.security.ProviderException
import java.util.Base64
import jp.co.pendako.siop.SiopError
import jp.co.pendako.siop.SiopIdentityKeys
import jp.co.pendako.siop.app.AndroidKeystoreIdentityKeys
import jp.co.pendako.siop.app.ResponseClaims
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import kotlinx.serialization.json.putJsonArray
import kotlinx.serialization.json.putJsonObject

/**
 * Key Attestation of the identity's own signing key, as the claim
 * `fmt: "android-key"` that applied/README.md defines.
 *
 * The keystore attests the key when it makes it, over a challenge bound to the
 * RP the key will answer; the claim is the key's certificate chain, so nothing
 * is made per response: the ID Token's own signature covers `nonce`
 * (docs/decisions/0018).
 */
object KeyAttestation {
    /** The claim's name: a URI, so it cannot collide with a registered one (RFC 7519 Section 4.2). */
    const val CLAIM = "https://github.com/j-eijima/siop/claims/attestation"

    const val FORMAT = "android-key"

    /**
     * `H( H("siop-attestation") ‖ H(aud) )`, where `H` is SHA-256 and `aud`
     * the UTF-8 `client_id` the key will answer. The key does not exist yet, so
     * `sub` cannot be in it.
     */
    fun challenge(aud: String): ByteArray =
        sha256(sha256("siop-attestation".toByteArray()) + sha256(aud.toByteArray()))

    /** The claim for a chain of DER certificates, leaf first: each base64, not base64url. */
    fun claim(chain: List<ByteArray>): JsonObject = buildJsonObject {
        putJsonObject(CLAIM) {
            put("fmt", FORMAT)
            putJsonArray("x5c") { chain.forEach { add(JsonPrimitive(Base64.getEncoder().encodeToString(it))) } }
        }
    }

    /** Keys in the Android Keystore, as the pure app makes them, each attested over [challenge]. */
    fun identityKeys(): SiopIdentityKeys = AndroidKeystoreIdentityKeys { clientId ->
        setAttestationChallenge(challenge(clientId))
    }

    /** The claim for the key of the identity answering. */
    fun responseClaims(): ResponseClaims = ResponseClaims { _, identity, _ -> claim(chain(identity.keyAlias)) }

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
