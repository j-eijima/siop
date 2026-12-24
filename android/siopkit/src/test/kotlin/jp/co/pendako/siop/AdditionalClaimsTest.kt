package jp.co.pendako.siop

import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put
import kotlinx.serialization.json.putJsonArray
import kotlinx.serialization.json.putJsonObject
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertTrue

// Section 7.4 lets a Self-Issued ID Token carry claims beyond the required
// ones. An app adds its own through `additionalClaims`; the claims the token
// sets itself cannot be replaced.

class AdditionalClaimsTest {
    private val clientId = "https://client.example.org/cb"
    private val request = AuthorizationRequest.parse(
        "openid://?response_type=id_token&scope=openid&nonce=n1&client_id=https%3A%2F%2Fclient.example.org%2Fcb"
    )

    private val extra = buildJsonObject {
        putJsonObject("https://example.com/claims/extra") {
            put("fmt", "test")
            putJsonArray("x5c") { add(kotlinx.serialization.json.JsonPrimitive("AAEC")) }
        }
    }

    @Test
    fun `additional claims are signed into the token`() {
        val key = KeyPairProvider.generate()

        val token = SelfIssuedOp.respond(request, key, extra).idToken
        val claims = SelfIssuedIdTokenValidator.validate(token, clientId, "n1")

        assertEquals(extra.getValue("https://example.com/claims/extra"), claims.getValue("https://example.com/claims/extra"))
        assertEquals(key.publicJwk().thumbprint(), claims.getValue("sub").jsonPrimitive.content)
    }

    @Test
    fun `without additional claims the token is as before`() {
        val token = SelfIssuedIdToken.issue(request, KeyPairProvider.generate(), nowEpochSeconds = 1_000)
        val payload = kotlinx.serialization.json.Json.parseToJsonElement(
            String(Base64Url.decode(token.split(".")[1]))
        ).jsonObject

        assertEquals(SelfIssuedIdToken.ISSUED_CLAIMS, payload.keys)
    }

    @Test
    fun `no claim the token sets can be replaced`() {
        val key = KeyPairProvider.generate()
        for (name in listOf("iss", "sub", "sub_jwk", "aud", "nonce", "iat", "exp")) {
            val overriding = JsonObject(mapOf(name to kotlinx.serialization.json.JsonPrimitive("x")))
            assertFailsWith<IllegalArgumentException>(name) { SelfIssuedOp.respond(request, key, overriding) }
        }
        assertTrue(SelfIssuedIdToken.ISSUED_CLAIMS.size == 7)
    }
}
