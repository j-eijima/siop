package jp.co.pendako.siop.applied

import java.util.Base64
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Test

class KeyAttestationTest {
    /** The vector applied/README.md's other implementations pin too. */
    @Test
    fun theChallengeIsTheSharedVector() {
        val challenge = KeyAttestation.challenge("https://rp.example.com/clip/callback")

        assertEquals(
            "25471e402eed664f2a63bff272d4e449ae3ec0b3618b75cc9ab7da78904935bf",
            challenge.joinToString("") { "%02x".format(it) },
        )
    }

    @Test
    fun theClaimIsTheChainInBase64LeafFirst() {
        // Bytes whose base64 and base64url differ, and whose length needs padding.
        val leaf = byteArrayOf(0xfb.toByte(), 0xff.toByte())
        val root = byteArrayOf(0x3e, 0x3f, 0x00, 0x01)

        val claim = KeyAttestation.claim(listOf(leaf, root))

        assertEquals(setOf("https://github.com/j-eijima/siop/claims/attestation"), claim.keys)
        val value = claim.getValue(KeyAttestation.CLAIM).jsonObject
        assertEquals(setOf("fmt", "x5c"), value.keys)
        assertEquals("android-key", value.getValue("fmt").jsonPrimitive.content)
        val x5c = (value.getValue("x5c") as JsonArray).map { it.jsonPrimitive.content }
        assertEquals(listOf("+/8=", "Pj8AAQ=="), x5c)
        assertEquals(listOf(leaf.toList(), root.toList()), x5c.map { Base64.getDecoder().decode(it).toList() })
    }
}
