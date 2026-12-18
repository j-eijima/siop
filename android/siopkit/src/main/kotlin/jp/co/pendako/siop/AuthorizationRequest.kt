package jp.co.pendako.siop

import java.net.URI
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive

/** Self-Issued OpenID Provider Request (OpenID Connect Core 1.0 Section 7.3). */
data class AuthorizationRequest(
    val responseType: String,
    val scope: List<String>,
    /** Section 7.2: the client_id is the RP's redirect URI. */
    val clientId: String,
    val nonce: String,
    val state: String?,
    val idTokenHint: String?,
    /** Raw JSON of the claims parameter, if any (Section 5.5). */
    val claims: String?,
    /** Raw JSON of the registration parameter, if any (Section 7.2.1). */
    val registration: String?,
    /**
     * The algorithm the response is to be signed with: what `registration`
     * names as `id_token_signed_response_alg`, RS256 when it names none
     * (docs/decisions/0017).
     */
    val signingAlgorithm: SigningAlgorithm = SigningAlgorithm.DEFAULT,
    /**
     * Every query parameter as it arrived, in order, so that a screen can show
     * what was actually sent rather than what was parsed out of it.
     */
    val receivedParameters: List<Pair<String, String>> = emptyList(),
) {
    companion object {
        fun parse(url: String): AuthorizationRequest {
            val received = queryParameters(url)
            val params = received.toMap()

            val responseType = params["response_type"]
                ?: throw SiopError.InvalidRequest("response_type is required")
            if (responseType != "id_token") throw SiopError.UnsupportedResponseType(responseType)

            val scope = (params["scope"] ?: "").split(" ").filter { it.isNotEmpty() }
            if (!scope.contains("openid")) throw SiopError.InvalidScope()

            val clientId = params["client_id"]?.takeIf { it.isNotEmpty() }
                ?: throw SiopError.InvalidRequest("client_id is required")
            runCatching { URI(clientId) }.getOrNull()?.scheme
                ?: throw SiopError.InvalidRequest("client_id must be the RP redirect URI")
            params["redirect_uri"]?.let {
                if (it != clientId) throw SiopError.InvalidRequest("redirect_uri must equal client_id")
            }

            // response_type=id_token is the implicit flow, so nonce is required
            // (Section 3.2.2.1).
            val nonce = params["nonce"]?.takeIf { it.isNotEmpty() }
                ?: throw SiopError.InvalidRequest("nonce is required")

            val registration = params["registration"]
            val signingAlgorithm = registration?.let(::requestedAlgorithm) ?: SigningAlgorithm.DEFAULT

            return AuthorizationRequest(
                responseType = responseType,
                scope = scope,
                clientId = clientId,
                nonce = nonce,
                state = params["state"],
                idTokenHint = params["id_token_hint"],
                claims = params["claims"],
                registration = registration,
                signingAlgorithm = signingAlgorithm,
                receivedParameters = received,
            )
        }

        /**
         * The `id_token_signed_response_alg` of the registration metadata
         * (Section 7.2.1), or null when it names none. Metadata that is not a
         * JSON object, or an algorithm this OP does not sign with, makes the
         * request invalid: answering with another algorithm would hand the RP
         * a token it said it cannot check.
         */
        private fun requestedAlgorithm(registration: String): SigningAlgorithm? {
            val metadata = runCatching { Json.parseToJsonElement(registration) }.getOrNull() as? JsonObject
                ?: throw SiopError.InvalidRequest("registration must be a JSON object")
            val alg = metadata["id_token_signed_response_alg"] ?: return null
            val name = (alg as? JsonPrimitive)?.takeIf { it.isString }?.content
            return name?.let(SigningAlgorithm::named)
                ?: throw SiopError.InvalidRequest("id_token_signed_response_alg must be RS256 or ES256")
        }

        private fun queryParameters(url: String): List<Pair<String, String>> {
            val query = url.substringAfter('?', "").substringBefore('#')
            if (query.isEmpty()) throw SiopError.InvalidRequest("no query parameters")
            return query.split("&").mapNotNull { pair ->
                if (pair.isEmpty()) return@mapNotNull null
                val name = pair.substringBefore('=')
                val value = pair.substringAfter('=', "")
                name.percentDecoded() to value.percentDecoded()
            }
        }

        private fun String.percentDecoded(): String =
            java.net.URLDecoder.decode(this, Charsets.UTF_8)
    }
}
