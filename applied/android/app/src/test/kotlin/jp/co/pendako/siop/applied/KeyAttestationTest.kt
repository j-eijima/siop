package jp.co.pendako.siop.applied

import java.util.Base64
import jp.co.pendako.siop.SiopIdentityStore
import jp.co.pendako.siop.SelfIssuedIdTokenValidator
import jp.co.pendako.siop.app.AuthenticationSession
import jp.co.pendako.siop.app.ResponseClaims
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertTrue
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Test

class KeyAttestationTest {
    @Test
    fun previewExposesAttestationBeforeApprovalWithoutKeystoreWork() {
        val provider = KeyAttestation.responseClaims()
        val session = AuthenticationSession(SiopIdentityStore.ephemeral(), provider)
        session.receive("openid://?response_type=id_token&scope=openid&nonce=n1&client_id=https%3A%2F%2Frp.example%2Fcb")
        val request = (session.phase as AuthenticationSession.Phase.Consent).request
        // Resource resolution is injected so this JVM test needs no Android runtime.
        val descriptions = mapOf(
            R.string.attestation_preview to "Localized challenge disclosure",
            R.string.attestation_chain_preview to "Localized certificate chain disclosure",
        )

        assertEquals(
            listOf(
                ResponseClaims.PreviewRow(KeyAttestation.CLAIM, descriptions.getValue(R.string.attestation_preview)),
                ResponseClaims.PreviewRow("${KeyAttestation.CLAIM}.fmt", "android-key"),
                ResponseClaims.PreviewRow("${KeyAttestation.CLAIM}.x5c", descriptions.getValue(R.string.attestation_chain_preview)),
            ),
            session.responseClaims.preview(request, descriptions::getValue),
        )
        assertTrue(session.identities.isEmpty())
        assertTrue(session.phase is AuthenticationSession.Phase.Consent)
        assertTrue(ResponseClaims.NONE.preview(request) { error("No strings needed") }.isEmpty())
        val claimsOnly = ResponseClaims { _, _, _ -> kotlinx.serialization.json.JsonObject(emptyMap()) }
        assertTrue(claimsOnly.preview(request) { error("No strings needed") }.isEmpty())
    }

    @Test
    fun suspendedClaimsDeliverAfterGatheringOrAreDiscardedAfterReset() = runBlocking {
        for (reset in listOf(false, true)) {
            val started = CompletableDeferred<Unit>()
            val release = CompletableDeferred<Unit>()
            val expected = KeyAttestation.claim(listOf(byteArrayOf(1, 2, 3)))
            val session = AuthenticationSession(SiopIdentityStore.ephemeral(), ResponseClaims { _, _, _ ->
                started.complete(Unit)
                release.await()
                expected
            })
            session.receive("openid://?response_type=id_token&scope=openid&nonce=n1&client_id=https%3A%2F%2Frp.example%2Fcb")
            val request = (session.phase as AuthenticationSession.Phase.Consent).request
            val deliveries = mutableListOf<String>()
            val approval = launch { session.approve(request, null) { deliveries += it; true } }
            try {
                withTimeout(5000) { started.await() }
                assertTrue(session.phase is AuthenticationSession.Phase.Delivering)
                assertTrue(deliveries.isEmpty())
                if (reset) session.reset()
                release.complete(Unit)
                withTimeout(5000) { approval.join() }
                if (reset) {
                    assertEquals(AuthenticationSession.Phase.Idle, session.phase)
                    assertTrue(deliveries.isEmpty())
                } else {
                    val token = deliveries.single().substringAfter("#id_token=").substringBefore("&")
                    val claims = SelfIssuedIdTokenValidator.validate(token, request.clientId, request.nonce)
                    assertEquals(expected[KeyAttestation.CLAIM], claims[KeyAttestation.CLAIM])
                }
            } finally {
                release.complete(Unit)
                approval.cancel()
            }
        }
    }

    /** The vector applied/README.md's other implementations pin too. */
    @Test
    fun theChallengeIsTheSharedVector() {
        val challenge = KeyAttestation.challenge("https://rp.example.com/clip/callback",
            "NzbLsXh8uDCcd-6MNwXF4W_7noWXFZAfHkxZsRGC9Xs", "n-0S6_WzA2Mj")

        assertEquals(
            "b030305b63de2e4549fa186267d18e136c4f9be0f891cc9f9713bd18eaa51b4f",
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
