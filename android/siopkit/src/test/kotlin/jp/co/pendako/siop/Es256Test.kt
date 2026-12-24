package jp.co.pendako.siop

import java.net.URLEncoder
import java.security.KeyPairGenerator
import java.security.interfaces.ECPublicKey
import java.security.spec.ECGenParameterSpec
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertIs
import kotlin.test.assertNotEquals
import kotlin.test.assertNull
import kotlin.test.assertTrue

// ES256 when the RP registers it, RS256 otherwise (docs/decisions/0017).

private const val CLIENT_ID = "https://client.example.org/cb"

private fun requestUrl(registration: String? = null) =
    "openid://?response_type=id_token&scope=openid&nonce=n1&client_id=https%3A%2F%2Fclient.example.org%2Fcb" +
        (registration?.let { "&registration=" + URLEncoder.encode(it, "UTF-8") } ?: "")

private val ES256_REQUEST = """{"id_token_signed_response_alg":"ES256"}"""

private fun claimsOf(token: String): JsonObject =
    kotlinx.serialization.json.Json.parseToJsonElement(String(Base64Url.decode(token.split(".")[1]))) as JsonObject

private fun headerOf(token: String): JsonObject =
    kotlinx.serialization.json.Json.parseToJsonElement(String(Base64Url.decode(token.split(".")[0]))) as JsonObject

class RegistrationTest {
    private fun algorithmOf(registration: String?) = AuthorizationRequest.parse(requestUrl(registration)).signingAlgorithm

    @Test
    fun `no registration asks for RS256`() {
        assertEquals(SigningAlgorithm.RS256, algorithmOf(null))
    }

    @Test
    fun `registration without the member asks for RS256`() {
        assertEquals(SigningAlgorithm.RS256, algorithmOf("{}"))
        assertEquals(SigningAlgorithm.RS256, algorithmOf("""{"client_name":"Example"}"""))
    }

    @Test
    fun `registration names RS256 or ES256`() {
        assertEquals(SigningAlgorithm.RS256, algorithmOf("""{"id_token_signed_response_alg":"RS256"}"""))
        assertEquals(SigningAlgorithm.ES256, algorithmOf(ES256_REQUEST))
    }

    @Test
    fun `registration that is not a JSON object is an invalid request`() {
        for (registration in listOf("ES256", "[]", "\"ES256\"", "{not json", "")) {
            assertFailsWith<SiopError.InvalidRequest>(registration) { algorithmOf(registration) }
        }
    }

    @Test
    fun `any other algorithm is an invalid request`() {
        for (alg in listOf("\"HS256\"", "\"none\"", "\"es256\"", "\"PS256\"", "256", "null", "[\"ES256\"]")) {
            assertFailsWith<SiopError.InvalidRequest>(alg) { algorithmOf("""{"id_token_signed_response_alg":$alg}""") }
        }
    }
}

class EcThumbprintTest {
    // RFC 7517 Appendix A.1's EC key. Its RFC 7638 thumbprint is the one JOSE
    // libraries publish for it.
    private val jwk = EcPublicJwk(
        x = "MKBCTNIcKUSDii11ySs3526iDZ8AiTo7Tu6KPAqv7D4",
        y = "4Etl6SRW2YiLUrN5vfvVHuhp7x8PxltmWWlbbM4IFyM",
    )

    @Test
    fun `canonical JSON is crv, kty, x, y`() {
        assertEquals(
            """{"crv":"P-256","kty":"EC","x":"MKBCTNIcKUSDii11ySs3526iDZ8AiTo7Tu6KPAqv7D4",""" +
                """"y":"4Etl6SRW2YiLUrN5vfvVHuhp7x8PxltmWWlbbM4IFyM"}""",
            jwk.canonicalJson,
        )
        assertEquals("cn-I_WNMClehiVp51i_0VpOENW1upEerA8sEam5hn-s", jwk.thumbprint())
    }

    @Test
    fun `the key round-trips through the platform`() {
        assertEquals(jwk, PublicJwk.from(jwk.toPublicKey()))
    }

    /** A coordinate whose first byte is zero must still be 32 bytes, or the thumbprint changes. */
    @Test
    fun `coordinates are left-padded to 32 bytes`() {
        val generator = KeyPairGenerator.getInstance("EC").apply { initialize(ECGenParameterSpec("secp256r1")) }
        val short = generateSequence { generator.generateKeyPair().public as ECPublicKey }
            .first { it.w.affineX.bitLength() <= 248 }

        val encoded = EcPublicJwk.from(short)

        assertEquals(32, Base64Url.decode(encoded.x).size)
        assertEquals(0, Base64Url.decode(encoded.x)[0].toInt())
        assertEquals(32, Base64Url.decode(encoded.y).size)
        assertEquals(short, encoded.toPublicKey())
    }

    @Test
    fun `a point off the curve is refused`() {
        val off = EcPublicJwk(x = jwk.x, y = Base64Url.encode(ByteArray(32) { 1 }))
        assertFailsWith<SiopError.InvalidKey> { off.toPublicKey() }
    }
}

class EcdsaSignatureTest {
    @Test
    fun `DER and r-s convert both ways, keeping leading zeros`() {
        val raw = ByteArray(64).also {
            it[31] = 7 // r = 7: a one-byte INTEGER
            it[32] = 0x80.toByte() // s has its top bit set: DER adds a zero byte
        }
        val der = EcdsaSignature.rawToDer(raw)!!
        assertEquals(0x30, der[0].toInt())
        assertContentEquals(raw, EcdsaSignature.derToRaw(der))
    }

    @Test
    fun `only 64 bytes are an ES256 signature`() {
        assertNull(EcdsaSignature.rawToDer(ByteArray(63)))
        assertNull(EcdsaSignature.rawToDer(ByteArray(72)))
    }

    @Test
    fun `an ES256 key signs the 64-byte r-s, not DER`() {
        val key = KeyPairProvider.generate(SigningAlgorithm.ES256)
        repeat(20) { assertEquals(64, key.sign("input $it".toByteArray()).size) }
    }
}

class Es256IssueTest {
    private val es256 = AuthorizationRequest.parse(requestUrl(ES256_REQUEST))
    private val rs256 = AuthorizationRequest.parse(requestUrl())

    @Test
    fun `an ES256 token validates, with an EC sub_jwk and its thumbprint as sub`() {
        val key = KeyPairProvider.generate(SigningAlgorithm.ES256)
        val token = SelfIssuedOp.respond(es256, key).idToken

        assertEquals("ES256", headerOf(token).getValue("alg").jsonPrimitive.content)
        assertEquals(64, Base64Url.decode(token.split(".")[2]).size)
        val claims = SelfIssuedIdTokenValidator.validate(token, CLIENT_ID, "n1", SigningAlgorithm.ES256)
        val subJwk = claims.getValue("sub_jwk").jsonObject
        assertEquals(setOf("kty", "crv", "x", "y"), subJwk.keys)
        assertEquals("EC", subJwk.getValue("kty").jsonPrimitive.content)
        assertEquals("P-256", subJwk.getValue("crv").jsonPrimitive.content)
        assertEquals(key.publicJwk().thumbprint(), claims.getValue("sub").jsonPrimitive.content)
    }

    @Test
    fun `a key of the other type does not answer`() {
        assertFailsWith<SiopError.InvalidKey> { SelfIssuedOp.respond(es256, KeyPairProvider.generate()) }
        assertFailsWith<SiopError.InvalidKey> {
            SelfIssuedOp.respond(rs256, KeyPairProvider.generate(SigningAlgorithm.ES256))
        }
    }

    @Test
    fun `the verifier holds the token to the algorithm the request registered`() {
        val es = SelfIssuedOp.respond(es256, KeyPairProvider.generate(SigningAlgorithm.ES256)).idToken
        val rs = SelfIssuedOp.respond(rs256, KeyPairProvider.generate()).idToken

        assertEquals("alg must be RS256", assertFailsWith<SiopError.InvalidToken> {
            SelfIssuedIdTokenValidator.validate(es, CLIENT_ID, "n1")
        }.reason)
        assertEquals("alg must be ES256", assertFailsWith<SiopError.InvalidToken> {
            SelfIssuedIdTokenValidator.validate(rs, CLIENT_ID, "n1", SigningAlgorithm.ES256)
        }.reason)
    }

    @Test
    fun `an ES256 header over an RSA sub_jwk is refused`() {
        val rs = SelfIssuedOp.respond(rs256, KeyPairProvider.generate()).idToken
        val parts = rs.split(".").toMutableList()
        parts[0] = Base64Url.encode("""{"alg":"ES256","typ":"JWT"}""".toByteArray())

        val error = assertFailsWith<SiopError.InvalidToken> {
            SelfIssuedIdTokenValidator.validate(parts.joinToString("."), CLIENT_ID, "n1", SigningAlgorithm.ES256)
        }
        assertEquals("sub_jwk is not an EC P-256 key", error.reason)
    }

    @Test
    fun `a tampered or DER-encoded ES256 signature is refused`() {
        val key = KeyPairProvider.generate(SigningAlgorithm.ES256)
        val token = SelfIssuedOp.respond(es256, key).idToken
        val parts = token.split(".")

        val tampered = parts[0] + "." + Base64Url.encode(
            String(Base64Url.decode(parts[1])).replace("\"n1\"", "\"n2\"").toByteArray()
        ) + "." + parts[2]
        assertEquals("signature verification failed", assertFailsWith<SiopError.InvalidToken> {
            SelfIssuedIdTokenValidator.validate(tampered, CLIENT_ID, expectedAlgorithm = SigningAlgorithm.ES256)
        }.reason)

        val der = EcdsaSignature.rawToDer(Base64Url.decode(parts[2]))!!
        val derToken = parts[0] + "." + parts[1] + "." + Base64Url.encode(der)
        assertEquals("signature verification failed", assertFailsWith<SiopError.InvalidToken> {
            SelfIssuedIdTokenValidator.validate(derToken, CLIENT_ID, "n1", SigningAlgorithm.ES256)
        }.reason)
    }

    /** What siop-issue does: the key store answers ES256 with a P-256 key of the RP's own. */
    @Test
    fun `the key store answers each algorithm with its own key`() {
        val op = SelfIssuedOp(EphemeralKeyStore())
        val token = op.respond(es256).idToken

        val claims = SelfIssuedIdTokenValidator.validate(token, CLIENT_ID, "n1", SigningAlgorithm.ES256)
        assertEquals(op.subject(CLIENT_ID, SigningAlgorithm.ES256), claims.getValue("sub").jsonPrimitive.content)
        assertNotEquals(op.subject(CLIENT_ID, SigningAlgorithm.ES256), op.subject(CLIENT_ID))
    }
}

class Es256IdentityTest {
    private val es256 = AuthorizationRequest.parse(requestUrl(ES256_REQUEST))
    private val rs256 = AuthorizationRequest.parse(requestUrl())

    @Test
    fun `an ES256 identity holds a P-256 key and answers only ES256 requests`() {
        val store = SiopIdentityStore.ephemeral()
        val identity = store.createIdentity(CLIENT_ID, SigningAlgorithm.ES256)

        assertEquals(SigningAlgorithm.ES256, identity.algorithm)
        assertIs<EcPublicJwk>(store.publicJwk(identity))
        assertTrue(identity.canAnswer(es256))
        assertTrue(!identity.canAnswer(rs256))

        val token = SelfIssuedOp.respond(es256, store.keyProvider(identity)).idToken
        val claims = SelfIssuedIdTokenValidator.validate(token, CLIENT_ID, "n1", SigningAlgorithm.ES256)
        assertEquals(store.publicJwk(identity).thumbprint(), claims.getValue("sub").jsonPrimitive.content)
    }

    @Test
    fun `a key of another type than its record is refused`() {
        val keys = InMemoryIdentityKeys()
        val records = InMemoryIdentityRecords()
        val store = SiopIdentityStore(records, keys, "test")
        val identity = store.createIdentity(CLIENT_ID, SigningAlgorithm.RS256)
        records.save(identity.copy(algorithm = SigningAlgorithm.ES256))

        assertFailsWith<SiopError.InvalidKey> { store.keyProvider(records.loadAll().single()) }
    }

    @Test
    fun `a key-per-RP key is taken over as RS256`() {
        val keys = InMemoryIdentityKeys()
        keys.createKey(SiopKeyStore.alias("test", CLIENT_ID), SigningAlgorithm.RS256, CLIENT_ID)
        val store = SiopIdentityStore(InMemoryIdentityRecords(), keys, "test", adoptsPerRpKeys = true)

        assertEquals(SigningAlgorithm.RS256, store.identitiesFor(CLIENT_ID).single().algorithm)
    }

    /** Written before identities had an algorithm, with exactly the fields that version wrote. */
    @Test
    fun `a record from before there was a choice reads as RS256`() {
        val old = """{"id":"id-1","clientId":"https://client.example.org/cb","label":"Personal","note":"",""" +
            """"createdAtEpochMillis":1000,"lastUsedAtEpochMillis":2000,"keyAlias":"test.alias"}"""

        val identity = SiopIdentityRecordFormat.decode(listOf(old)).single()

        assertEquals(SigningAlgorithm.RS256, identity.algorithm)
        assertEquals("test.alias", identity.keyAlias)
        assertEquals(2000L, identity.lastUsedAtEpochMillis)
    }

    @Test
    fun `an ES256 record reads back as ES256`() {
        val identity = SiopIdentity(
            id = "id-2",
            clientId = CLIENT_ID,
            label = "",
            note = "",
            createdAtEpochMillis = 1_000,
            keyAlias = "test.alias",
            algorithm = SigningAlgorithm.ES256,
        )
        val text = SiopIdentityRecordFormat.encode(identity)

        assertTrue(text.contains("\"algorithm\":\"ES256\""), text)
        assertEquals(listOf(identity), SiopIdentityRecordFormat.decode(listOf(text)))
    }
}
