package jp.co.pendako.siop.applied

import android.os.Build
import android.util.Log
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import java.io.ByteArrayInputStream
import java.io.File
import java.net.URLEncoder
import java.security.cert.CertificateFactory
import java.security.cert.X509Certificate
import java.util.Base64
import java.util.UUID
import jp.co.pendako.siop.PublicJwk
import jp.co.pendako.siop.SelfIssuedIdTokenValidator
import jp.co.pendako.siop.SigningAlgorithm
import jp.co.pendako.siop.SiopIdentityStore
import jp.co.pendako.siop.app.AuthenticationSession
import jp.co.pendako.siop.app.FileIdentityRecords
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import org.junit.runner.RunWith

/**
 * A fresh throwaway key is attested by the keystore for each response, which
 * carries that attestation as applied/README.md defines it. Run through the
 * pure app's session, as the app runs it.
 */
@RunWith(AndroidJUnit4::class)
class AttestedIdentityTest {
    private val context = InstrumentationRegistry.getInstrumentation().targetContext
    private val directory = File(context.cacheDir, "identities-${UUID.randomUUID()}")
    private val prefix = "jp.co.pendako.siop.applied.test.${UUID.randomUUID()}"
    private val store = SiopIdentityStore(FileIdentityRecords(directory), jp.co.pendako.siop.app.AndroidKeystoreIdentityKeys(), prefix)

    @After
    fun removeWhatWasMade() {
        runCatching { store.allIdentities().forEach(store::delete) }
        directory.deleteRecursively()
    }

    private class Issued(val idToken: String, val claims: JsonObject, val chain: List<X509Certificate>)

    /** Answers a request for [aud] as a new identity, and checks the token as a pure RP would. */
    private fun issue(aud: String, nonce: String, algorithm: SigningAlgorithm,
                      identity: jp.co.pendako.siop.SiopIdentity? = null): Issued {
        val url = "openid://?response_type=id_token&scope=openid" +
            "&nonce=" + URLEncoder.encode(nonce, "UTF-8") +
            "&client_id=" + URLEncoder.encode(aud, "UTF-8") +
            "&registration=" + URLEncoder.encode("""{"id_token_signed_response_alg":"${algorithm.name}"}""", "UTF-8")
        val session = AuthenticationSession(store, KeyAttestation.responseClaims())
        session.receive(url)
        val consent = session.phase as AuthenticationSession.Phase.Consent
        var redirect: String? = null
        runBlocking { session.approve(consent.request, identity) { redirect = it; true } }

        val idToken = redirect!!.substringAfter("#id_token=").substringBefore("&")
        val claims = SelfIssuedIdTokenValidator.validate(idToken, aud, nonce, algorithm)
        val attestation = claims.getValue(KeyAttestation.CLAIM).jsonObject
        assertEquals("android-key", attestation.getValue("fmt").jsonPrimitive.content)
        val factory = CertificateFactory.getInstance("X.509")
        val chain = (attestation.getValue("x5c") as JsonArray).map {
            factory.generateCertificate(ByteArrayInputStream(Base64.getDecoder().decode(it.jsonPrimitive.content)))
                as X509Certificate
        }
        return Issued(idToken, claims, chain)
    }

    private fun checkAttestation(issued: Issued, aud: String) {
        val leaf = issued.chain.first()
        org.junit.Assert.assertNotEquals(
            "throwaway key must differ from the identity key",
            issued.claims.getValue("sub").jsonPrimitive.content,
            PublicJwk.from(leaf.publicKey).thumbprint(),
        )
        // Each certificate is signed by the next, up to a self-signed root.
        issued.chain.zipWithNext().forEach { (child, parent) -> child.verify(parent.publicKey) }
        issued.chain.last().verify(issued.chain.last().publicKey)

        val description = KeyDescription.of(leaf)
        assertArrayEquals("チャレンジが契約の値ではない", KeyAttestation.challenge(aud, issued.claims.getValue("sub").jsonPrimitive.content, issued.claims.getValue("nonce").jsonPrimitive.content), description.attestationChallenge)
        assertTrue(
            "attestationApplicationId にこのアプリが無い",
            String(description.raw, Charsets.ISO_8859_1).contains(context.packageName),
        )
    }

    @Test
    fun anEs256ResponseCarriesAFreshAttestation() {
        val aud = "https://rp.example.com/clip/callback"
        checkAttestation(issue(aud, "n1", SigningAlgorithm.ES256), aud)
    }

    @Test
    fun anRs256ResponseCarriesAFreshEcAttestation() {
        val aud = "https://client.example.org/cb"
        checkAttestation(issue(aud, "n1", SigningAlgorithm.RS256), aud)
    }

    @Test
    fun responsesKeepTheIdentityButReplaceAndDeleteAttestationKeys() {
        val aud = "https://rp.example.com/clip/callback"
        val first = issue(aud, "n1", SigningAlgorithm.ES256)
        val identity = store.allIdentities().single()
        val second = issue(aud, "n2", SigningAlgorithm.ES256, identity)
        assertEquals(first.claims.getValue("sub"), second.claims.getValue("sub"))
        org.junit.Assert.assertFalse(first.chain.first().publicKey.encoded.contentEquals(second.chain.first().publicKey.encoded))
        checkAttestation(first, aud)
        checkAttestation(second, aud)
        val keyStore = java.security.KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        val aliases = keyStore.aliases().toList()
        assertTrue(aliases.contains(identity.keyAlias))
        org.junit.Assert.assertFalse(aliases.any { it.startsWith("jp.co.pendako.siop.applied.attestation.") })
    }

    /**
     * A real token for the RP's verifier to test against, written where
     * `adb shell run-as` can read it and to the log. Only when asked:
     * `-e fixture true` (applied/android/README.md).
     */
    @Test
    fun exportsAnIssuedTokenAsAFixture() {
        assumeTrue(InstrumentationRegistry.getArguments().getString("fixture") == "true")
        val aud = "https://rp.example.com/clip/callback"
        val nonce = "n-0S6_WzA2Mj"
        val issued = issue(aud, nonce, SigningAlgorithm.ES256)
        checkAttestation(issued, aud)

        val root = issued.chain.last()
        val level = when (KeyDescription.of(issued.chain.first()).attestationSecurityLevel) {
            0 -> "Software"
            1 -> "TrustedEnvironment"
            2 -> "StrongBox"
            else -> "unknown"
        }
        val rootName = root.subjectX500Principal.name
        // The emulator's keystore chains to a test root of Google's; a real
        // device's chains to one of Google's attestation roots, which this
        // test does not hold, so it only says which it is not.
        val rootKind = if ("Droid Unregistered Device CA" in rootName) {
            "a Google test root the emulator uses, not a Google attestation root"
        } else {
            "not the emulator's test root; check it against Google's attestation roots"
        }
        val validUntil = issued.chain.minOf { it.notAfter.toInstant() }
        val note = "Issued by ${context.packageName} (debug signing key) on ${Build.MANUFACTURER} ${Build.MODEL}" +
            " (${Build.PRODUCT}), API ${Build.VERSION.SDK_INT}. Chain of ${issued.chain.size}, root" +
            " \"$rootName\": $rootKind. attestationSecurityLevel $level." +
            " The chain is valid until $validUntil, so a verifier checks it at the token's iat."
        val fixture = buildJsonObject {
            put("perResponseAttestation", true)
            put("id_token", issued.idToken)
            put("sub", issued.claims.getValue("sub").jsonPrimitive.content)
            put("aud", aud)
            put("nonce", nonce)
            put("note", note)
        }.toString()

        File(context.filesDir, "android-key-emulator.json").writeText(fixture)
        fixture.chunked(3000).forEachIndexed { index, part -> Log.i("SiopFixture", "$index $part") }
    }
}

/**
 * The parts of the Key Attestation extension (OID 1.3.6.1.4.1.11129.2.1.17)
 * this test reads: KeyDescription's security level and challenge.
 */
private class KeyDescription(val raw: ByteArray, val attestationSecurityLevel: Int, val attestationChallenge: ByteArray) {
    companion object {
        const val OID = "1.3.6.1.4.1.11129.2.1.17"

        fun of(certificate: X509Certificate): KeyDescription {
            // getExtensionValue gives the extnValue OCTET STRING, around the DER of KeyDescription.
            val wrapped = certificate.getExtensionValue(OID) ?: error("no attestation extension")
            val raw = Der(wrapped).read(0x04)
            val fields = Der(Der(raw).read(0x30))
            fields.read(0x02) // attestationVersion
            val securityLevel = fields.read(0x0a).fold(0) { acc, b -> (acc shl 8) or (b.toInt() and 0xff) }
            fields.read(0x02) // keyMintVersion
            fields.read(0x0a) // keyMintSecurityLevel
            return KeyDescription(raw, securityLevel, fields.read(0x04))
        }
    }

    private class Der(private val bytes: ByteArray) {
        private var at = 0

        /** The contents of the next element, which must have [tag]. */
        fun read(tag: Int): ByteArray {
            val found = bytes[at++].toInt() and 0xff
            check(found == tag) { "expected tag $tag, found $found" }
            var length = bytes[at++].toInt() and 0xff
            if (length and 0x80 != 0) {
                val count = length and 0x7f
                length = 0
                repeat(count) { length = (length shl 8) or (bytes[at++].toInt() and 0xff) }
            }
            return bytes.copyOfRange(at, at + length).also { at += length }
        }
    }
}
