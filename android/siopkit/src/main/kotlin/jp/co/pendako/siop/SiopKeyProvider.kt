package jp.co.pendako.siop

import java.security.KeyPair
import java.security.KeyPairGenerator
import java.security.PrivateKey
import java.security.PublicKey
import java.security.Signature
import java.security.spec.ECGenParameterSpec

/** The OP's key pair: signing, and the public key as a JWK. */
interface SiopKeyProvider {
    fun publicJwk(): PublicJwk

    /**
     * The JWS signature over [data] with [algorithm]: PKCS #1 v1.5 for RS256,
     * the 64-byte `r ‖ s` for ES256.
     */
    fun sign(data: ByteArray): ByteArray

    /** The one algorithm this key signs with, which follows from its type. */
    val algorithm: SigningAlgorithm get() = publicJwk().algorithm
}

/**
 * Key provider backed by a JCA key pair, RSA or EC P-256.
 *
 * On Android, pass a key pair held in the Android Keystore so that `sub` stays
 * stable across launches; [generate] produces an ephemeral one for tests.
 */
class KeyPairProvider(private val privateKey: PrivateKey, publicKey: PublicKey) : SiopKeyProvider {
    private val jwk = PublicJwk.from(publicKey)

    constructor(keyPair: KeyPair) : this(keyPair.private, keyPair.public)

    override fun publicJwk(): PublicJwk = jwk

    override fun sign(data: ByteArray): ByteArray {
        val signature = Signature.getInstance(jwk.algorithm.jcaSignature).run {
            initSign(privateKey)
            update(data)
            sign()
        }
        // JCA gives ECDSA signatures in DER; JWS wants r ‖ s.
        return if (jwk.algorithm == SigningAlgorithm.ES256) EcdsaSignature.derToRaw(signature) else signature
    }

    companion object {
        /** A key in memory: RSA-2048 for RS256, P-256 for ES256. */
        fun generate(algorithm: SigningAlgorithm = SigningAlgorithm.RS256): KeyPairProvider {
            val generator = when (algorithm) {
                SigningAlgorithm.RS256 -> KeyPairGenerator.getInstance("RSA").apply { initialize(2048) }
                SigningAlgorithm.ES256 ->
                    KeyPairGenerator.getInstance("EC").apply { initialize(ECGenParameterSpec("secp256r1")) }
            }
            return KeyPairProvider(generator.generateKeyPair())
        }
    }
}
