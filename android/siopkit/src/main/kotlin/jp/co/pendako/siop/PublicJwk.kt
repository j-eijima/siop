package jp.co.pendako.siop

import java.math.BigInteger
import java.security.AlgorithmParameters
import java.security.KeyFactory
import java.security.MessageDigest
import java.security.PublicKey
import java.security.Signature
import java.security.interfaces.ECPublicKey
import java.security.interfaces.RSAPublicKey
import java.security.spec.ECGenParameterSpec
import java.security.spec.ECParameterSpec
import java.security.spec.ECPoint
import java.security.spec.ECPublicKeySpec
import java.security.spec.RSAPublicKeySpec

/**
 * A public key as a JWK (RFC 7517), as carried in the `sub_jwk` claim: RSA
 * for RS256, EC P-256 for ES256.
 */
sealed interface PublicJwk {
    val kty: String

    /** The one algorithm this key signs with. */
    val algorithm: SigningAlgorithm

    /** The JSON the thumbprint is taken over: the required members, in order, with no whitespace. */
    val canonicalJson: String

    /**
     * JWK thumbprint (RFC 7638): SHA-256 over the canonical JSON of the
     * required members in lexicographic order. This is the `sub` of a
     * self-issued ID Token (OpenID Connect Core 1.0 Section 7.4).
     */
    fun thumbprint(): String {
        val digest = MessageDigest.getInstance("SHA-256").digest(canonicalJson.toByteArray())
        return Base64Url.encode(digest)
    }

    /** The members as they travel in `sub_jwk`. */
    fun toJsonObject(): Map<String, String>

    fun toPublicKey(): PublicKey

    /** Whether [signature], a JWS signature of [algorithm], is this key's over [signingInput]. */
    fun verify(signingInput: ByteArray, signature: ByteArray): Boolean {
        val native = when (algorithm) {
            SigningAlgorithm.RS256 -> signature
            SigningAlgorithm.ES256 -> EcdsaSignature.rawToDer(signature) ?: return false
        }
        return Signature.getInstance(algorithm.jcaSignature).run {
            initVerify(toPublicKey())
            update(signingInput)
            verify(native)
        }
    }

    companion object {
        fun from(key: PublicKey): PublicJwk = when (key) {
            is RSAPublicKey -> RsaPublicJwk.from(key)
            is ECPublicKey -> EcPublicJwk.from(key)
            else -> throw SiopError.InvalidKey("${key.algorithm} keys are not supported")
        }
    }
}

/** RSA public key as a JWK. Signs RS256. */
data class RsaPublicJwk(val n: String, val e: String) : PublicJwk {
    override val kty: String get() = "RSA"
    override val algorithm: SigningAlgorithm get() = SigningAlgorithm.RS256

    override val canonicalJson: String get() = """{"e":"$e","kty":"$kty","n":"$n"}"""

    override fun toJsonObject(): Map<String, String> = mapOf("kty" to kty, "n" to n, "e" to e)

    override fun toPublicKey(): PublicKey {
        val modulus = BigInteger(1, Base64Url.decode(n))
        val exponent = BigInteger(1, Base64Url.decode(e))
        return KeyFactory.getInstance("RSA").generatePublic(RSAPublicKeySpec(modulus, exponent))
    }

    companion object {
        fun from(key: RSAPublicKey): RsaPublicJwk = RsaPublicJwk(
            n = Base64Url.encode(key.modulus.toUnsignedBytes()),
            e = Base64Url.encode(key.publicExponent.toUnsignedBytes()),
        )
    }
}

/**
 * EC P-256 public key as a JWK. Signs ES256.
 *
 * `x` and `y` are always 32 bytes, left-padded with zeros (RFC 7518 Section
 * 6.2.1.2): the thumbprint is taken over them as text, so a coordinate that
 * happened to start with a zero byte must not come out shorter.
 */
data class EcPublicJwk(val x: String, val y: String) : PublicJwk {
    val crv: String get() = CURVE
    override val kty: String get() = "EC"
    override val algorithm: SigningAlgorithm get() = SigningAlgorithm.ES256

    override val canonicalJson: String get() = """{"crv":"$crv","kty":"$kty","x":"$x","y":"$y"}"""

    override fun toJsonObject(): Map<String, String> = mapOf("kty" to kty, "crv" to crv, "x" to x, "y" to y)

    override fun toPublicKey(): PublicKey {
        val xBytes = Base64Url.decode(x)
        val yBytes = Base64Url.decode(y)
        if (xBytes.size != COORDINATE_BYTES || yBytes.size != COORDINATE_BYTES) {
            throw SiopError.InvalidKey("P-256 coordinates are 32 bytes")
        }
        val point = ECPoint(BigInteger(1, xBytes), BigInteger(1, yBytes))
        if (!isOnCurve(point)) throw SiopError.InvalidKey("the point is not on P-256")
        return KeyFactory.getInstance("EC").generatePublic(ECPublicKeySpec(point, P256))
    }

    companion object {
        const val CURVE = "P-256"
        private const val COORDINATE_BYTES = 32

        /** The domain parameters of P-256, as the platform names them. */
        val P256: ECParameterSpec = AlgorithmParameters.getInstance("EC").run {
            init(ECGenParameterSpec("secp256r1"))
            getParameterSpec(ECParameterSpec::class.java)
        }

        fun from(key: ECPublicKey): EcPublicJwk {
            if (key.params.order != P256.order) throw SiopError.InvalidKey("only P-256 EC keys are supported")
            return EcPublicJwk(
                x = Base64Url.encode(key.w.affineX.toFixedBytes(COORDINATE_BYTES)),
                y = Base64Url.encode(key.w.affineY.toFixedBytes(COORDINATE_BYTES)),
            )
        }

        /** y² = x³ + ax + b over P-256's prime field. */
        private fun isOnCurve(point: ECPoint): Boolean {
            val curve = P256.curve
            val p = (curve.field as java.security.spec.ECFieldFp).p
            val (x, y) = point.affineX to point.affineY
            if (x >= p || y >= p) return false
            val left = y.multiply(y).mod(p)
            val right = x.pow(3).add(curve.a.multiply(x)).add(curve.b).mod(p)
            return left == right
        }
    }
}

/**
 * ES256 signatures travel as the 64-byte `r ‖ s` of RFC 7518 Section 3.4,
 * while JCA's SHA256withECDSA produces and expects DER, a SEQUENCE of two
 * INTEGERs. This converts between the two.
 */
internal object EcdsaSignature {
    private const val PART_BYTES = 32

    fun derToRaw(der: ByteArray): ByteArray {
        val reader = DerReader(der)
        reader.expect(0x30)
        val sequenceEnd = reader.length() + reader.position
        val r = reader.integer()
        val s = reader.integer()
        if (reader.position != sequenceEnd || sequenceEnd != der.size) {
            throw SiopError.InvalidKey("malformed ECDSA signature")
        }
        return r.toFixedBytes(PART_BYTES) + s.toFixedBytes(PART_BYTES)
    }

    /** Null for anything but 64 bytes, which no ES256 signature verifies as. */
    fun rawToDer(raw: ByteArray): ByteArray? {
        if (raw.size != PART_BYTES * 2) return null
        val r = derInteger(BigInteger(1, raw.copyOfRange(0, PART_BYTES)))
        val s = derInteger(BigInteger(1, raw.copyOfRange(PART_BYTES, raw.size)))
        return byteArrayOf(0x30) + derLength(r.size + s.size) + r + s
    }

    private fun derInteger(value: BigInteger): ByteArray {
        val bytes = value.toByteArray() // minimal two's complement: a leading 0 keeps it positive
        return byteArrayOf(0x02) + derLength(bytes.size) + bytes
    }

    private fun derLength(length: Int): ByteArray =
        if (length < 0x80) byteArrayOf(length.toByte()) else byteArrayOf(0x81.toByte(), length.toByte())

    private class DerReader(private val bytes: ByteArray) {
        var position = 0

        fun expect(tag: Int) {
            if (next() != tag) throw SiopError.InvalidKey("malformed ECDSA signature")
        }

        fun length(): Int {
            val first = next()
            if (first < 0x80) return first
            if (first != 0x81) throw SiopError.InvalidKey("malformed ECDSA signature")
            return next()
        }

        fun integer(): BigInteger {
            expect(0x02)
            val length = length()
            if (length == 0 || position + length > bytes.size) throw SiopError.InvalidKey("malformed ECDSA signature")
            return BigInteger(1, bytes.copyOfRange(position, position + length)).also { position += length }
        }

        private fun next(): Int {
            if (position >= bytes.size) throw SiopError.InvalidKey("malformed ECDSA signature")
            return bytes[position++].toInt() and 0xFF
        }
    }
}

/** Big-endian magnitude without the sign byte BigInteger prepends. */
private fun BigInteger.toUnsignedBytes(): ByteArray {
    val bytes = toByteArray()
    return if (bytes.size > 1 && bytes[0] == 0.toByte()) bytes.copyOfRange(1, bytes.size) else bytes
}

/** Big-endian magnitude left-padded with zeros to exactly [size] bytes. */
private fun BigInteger.toFixedBytes(size: Int): ByteArray {
    val bytes = toUnsignedBytes()
    if (bytes.size > size) throw SiopError.InvalidKey("value does not fit in $size bytes")
    return ByteArray(size - bytes.size) + bytes
}
