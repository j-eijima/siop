package jp.co.pendako.siop.app

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import jp.co.pendako.siop.AuthenticationErrorResponse
import jp.co.pendako.siop.AuthorizationRequest
import jp.co.pendako.siop.PublicJwk
import jp.co.pendako.siop.SelfIssuedOp
import jp.co.pendako.siop.SigningAlgorithm
import jp.co.pendako.siop.SiopIdentity
import jp.co.pendako.siop.SiopIdentityStore
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.JsonObject

/**
 * Drives one authentication request from arrival through consent to the
 * response handed back to the RP (OpenID Connect Core 1.0 Sections 7.3-7.4),
 * and keeps the identities the user answers as. Call its operations from the
 * UI thread; only the injected claims provider runs on a worker dispatcher.
 *
 * @param onPendingChange told the URL of the request awaiting the user's
 *   answer whenever that changes, and null once it is answered or dropped, so
 *   that it can be kept for when the app's process is ended while it waits.
 * @param responseClaims the claims, beyond the ones Section 7.4 requires, to
 *   sign into each response. None by default.
 */
class AuthenticationSession(
    private val store: SiopIdentityStore,
    val responseClaims: ResponseClaims = ResponseClaims.NONE,
    private val onPendingChange: (String?) -> Unit = {},
) {

    sealed interface Phase {
        data object Idle : Phase
        data class Delivering(val clientId: String) : Phase
        data class Consent(val request: AuthorizationRequest) : Phase
        data class Sent(val clientId: String, val redirectUrl: String) : Phase
        data class Declined(val clientId: String) : Phase
        /** The response was built but could not be delivered to the RP. */
        data class Undeliverable(val clientId: String, val redirectUrl: String) : Phase
        data class Failed(val failure: Failure) : Phase
    }

    var phase: Phase by mutableStateOf(Phase.Idle)
        private set

    /** Every identity on the device, in the order they are offered. */
    var identities: List<SiopIdentity> by mutableStateOf(emptyList())
        private set

    /**
     * The public key of each identity whose key could be read, by identity id.
     * An identity missing from here is still listed, but cannot answer.
     */
    var publicKeys: Map<String, PublicJwk> by mutableStateOf(emptyMap())
        private set

    /** An identity operation that failed, to be shown and then cleared. */
    var problem: Failure? by mutableStateOf(null)

    init {
        refresh()
    }

    private var generation = 0L

    /** Moves on, telling [onPendingChange] whether a request is left waiting. */
    private fun enter(next: Phase, requestUrl: String? = null) {
        generation++
        phase = next
        // Gathering has not answered the request yet; keep its saved URL.
        if (next !is Phase.Delivering) {
            onPendingChange(if (next is Phase.Consent) requestUrl else null)
        }
    }

    // Identities

    /** The identities that answer [clientId], in the order to offer them. */
    fun identitiesFor(clientId: String): List<SiopIdentity> = identities.filter { it.clientId == clientId }

    /**
     * The identities that can answer [request]: its RP's, signing the
     * algorithm it asks for. The RP's others are shown but cannot be chosen;
     * when there are none, the request is answered as by a new identity, as
     * for an RP never answered (docs/decisions/0017).
     */
    fun identitiesAnswering(request: AuthorizationRequest): List<SiopIdentity> =
        identities.filter { it.canAnswer(request) }

    fun subjectOf(identity: SiopIdentity): String? = publicKeys[identity.id]?.thumbprint()

    /** Makes a key, so only ever at the user's explicit request. */
    fun createIdentity(clientId: String, algorithm: SigningAlgorithm, label: String, note: String): SiopIdentity? = try {
        store.createIdentity(clientId, algorithm, label, note).also { refresh() }
    } catch (cause: Exception) {
        problem = Failure.CouldNotCreate(Failure.of(cause))
        null
    }

    fun relabel(identity: SiopIdentity, label: String, note: String) {
        try {
            store.relabel(current(identity), label, note)
            refresh()
        } catch (cause: Exception) {
            problem = Failure.CouldNotSave(Failure.of(cause))
        }
    }

    fun delete(identity: SiopIdentity) {
        try {
            store.delete(current(identity))
            refresh()
        } catch (cause: Exception) {
            problem = Failure.CouldNotDelete(Failure.of(cause))
        }
    }

    /**
     * The record as it stands now. A screen can hold one from before a rename,
     * and saving from that would put the old names back.
     */
    private fun current(identity: SiopIdentity): SiopIdentity =
        identities.firstOrNull { it.id == identity.id } ?: identity

    private fun refresh() {
        try {
            reload()
        } catch (cause: Exception) {
            problem = Failure.CouldNotLoad(Failure.of(cause))
        }
    }

    /**
     * Reads every identity and the public key behind each. An identity whose
     * key cannot be read is kept without one, so it is shown as unusable.
     */
    private fun reload() {
        val all = store.allIdentities()
        identities = all
        publicKeys = all.mapNotNull { identity ->
            runCatching { store.publicJwk(identity) }.getOrNull()?.let { identity.id to it }
        }.toMap()
    }

    // Request handling

    fun receive(url: String) {
        val request = try {
            AuthorizationRequest.parse(url)
        } catch (cause: Exception) {
            enter(Phase.Failed(Failure.of(cause)))
            return
        }
        try {
            // Takes over the key the key-per-RP version made for this RP, if
            // there is one, so it is offered. Creates no key: nobody has
            // answered anything yet.
            store.identitiesFor(request.clientId)
            reload()
        } catch (cause: Exception) {
            // Fail closed. Carrying on would show an RP this device has
            // answered as a new one, and answering it would make a new key —
            // a different subject, and to the RP a different person.
            enter(Phase.Failed(Failure.CouldNotLoad(Failure.of(cause))))
            return
        }
        enter(Phase.Consent(request), url)
    }

    /**
     * Signs as [identity], or — when there is none to sign as — as a new
     * identity for this RP, made now because the user has just said to answer
     * (docs/decisions/0004). Hands the response to [deliver], which reports
     * whether the redirect URI could actually be opened.
     */
    suspend fun approve(request: AuthorizationRequest, identity: SiopIdentity?, deliver: (String) -> Boolean) {
        if ((phase as? Phase.Consent)?.request != request) return
        if (identity != null && identity.clientId != request.clientId) {
            // Two RPs answered by one identity would be handed one subject.
            enter(Phase.Failed(Failure.AnswersOnly(identity.clientId)))
            return
        }
        if (identity != null && identity.algorithm != request.signingAlgorithm) {
            // The RP asked for one algorithm and may check no other.
            enter(Phase.Failed(Failure.SignsOnly(identity.algorithm.name, request.signingAlgorithm.name)))
            return
        }
        if (identity == null && identitiesAnswering(request).isNotEmpty()) {
            // A new identity is made only when none can answer. One whose
            // identity exists but cannot sign right now gets no stand-in:
            // that would answer as someone else.
            enter(Phase.Failed(Failure.NoStandIn))
            return
        }
        enter(Phase.Delivering(request.clientId))
        val approvalGeneration = generation
        val redirectUrl = try {
            // The record is durable before the response is built, so the
            // subject an RP is about to learn is never one this device forgets.
            val signer = identity?.let(::current) ?: store.createIdentity(request.clientId, request.signingAlgorithm)
            // Publish the durable identity even if preparing the response fails or is cancelled.
            if (identity == null) refresh()
            val key = store.keyProvider(signer)
            // Gathered before signing, since they are signed with the rest.
            val subject = key.publicJwk().thumbprint()
            val claims = if (responseClaims === ResponseClaims.NONE) {
                JsonObject(emptyMap())
            } else {
                withContext(Dispatchers.IO) { responseClaims.claims(request, signer, subject) }
            }
            if (generation != approvalGeneration) return
            val response = SelfIssuedOp.respond(request, key, claims)
            runCatching { store.markUsed(signer) }
            refresh()
            response.redirectUrl
        } catch (cause: CancellationException) {
            // Keep the pending URL so a new session can offer consent again.
            throw cause
        } catch (cause: Exception) {
            if (generation != approvalGeneration) return
            enter(Phase.Failed(Failure.of(cause)))
            return
        }
        // Section 7.2 lets client_id name any scheme, including one no
        // installed app handles, so failing to reach the RP is an outcome to
        // report, not an impossible one.
        enter(
            if (deliver(redirectUrl)) {
                Phase.Sent(request.clientId, redirectUrl)
            } else {
                Phase.Undeliverable(request.clientId, redirectUrl)
            }
        )
    }

    /** Section 3.1.2.6: tell the RP the user declined rather than leaving it waiting. */
    fun decline(request: AuthorizationRequest, deliver: (String) -> Boolean) {
        val redirectUrl = AuthenticationErrorResponse(request).redirectUrl
        enter(
            if (deliver(redirectUrl)) {
                Phase.Declined(request.clientId)
            } else {
                Phase.Undeliverable(request.clientId, redirectUrl)
            }
        )
    }

    fun reset() {
        enter(Phase.Idle)
    }
}

/**
 * Claims to add to a response, beyond the ones Section 7.4 requires, which
 * that section allows. Asked for each response just before it is signed,
 * with the request, the identity answering it and that identity's `sub`. It
 * cannot replace a claim the token sets itself. claims() runs on Dispatchers.IO;
 * implementations must not touch UI/session state. Approval resumes on the
 * caller (UI) coroutine, and discards results after any session transition.
 */
fun interface ResponseClaims {
    enum class Origin { RP, Device }

    data class PreviewRow(val name: String, val value: String, val origin: Origin = Origin.Device)

    /**
     * Describes additions before approval, without creating keys or gathering claims.
     * Called on the UI thread; must be quick and side-effect free. [string] resolves
     * provider-owned string resources in the screen's locale; protocol values stay literal.
     */
    fun preview(request: AuthorizationRequest, string: (Int) -> String): List<PreviewRow> = emptyList()

    suspend fun claims(request: AuthorizationRequest, identity: SiopIdentity, subject: String): JsonObject

    companion object {
        /** Nothing added: a pure self-issued ID Token. */
        val NONE = ResponseClaims { _, _, _ -> JsonObject(emptyMap()) }
    }
}
