package jp.co.pendako.siop.app

import jp.co.pendako.siop.AuthorizationRequest
import jp.co.pendako.siop.InMemoryIdentityKeys
import jp.co.pendako.siop.InMemoryIdentityRecords
import jp.co.pendako.siop.SelfIssuedIdTokenValidator
import jp.co.pendako.siop.SigningAlgorithm
import jp.co.pendako.siop.SiopError
import jp.co.pendako.siop.SiopIdentity
import jp.co.pendako.siop.SiopIdentityKeys
import jp.co.pendako.siop.SiopIdentityRecords
import jp.co.pendako.siop.SiopIdentityStore
import jp.co.pendako.siop.SiopKeyProvider
import jp.co.pendako.siop.SiopKeyStore
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * What the session does with a request and with the identities behind it.
 * These are questions about state rather than about any screen, so they are
 * answered here exactly, on the JVM.
 */
class AuthenticationSessionTest {
    private val clientId = "https://client.example.org/cb"

    private fun requestUrl(nonce: String = "n1") =
        "openid://?response_type=id_token&scope=openid&nonce=$nonce&client_id=https%3A%2F%2Fclient.example.org%2Fcb"

    /** Every redirect handed to the RP, answering whether it could be opened. */
    private class Deliveries(private val opens: Boolean = true) {
        val urls = mutableListOf<String>()
        fun deliver(url: String): Boolean {
            urls += url
            return opens
        }
    }

    private fun consent(session: AuthenticationSession, nonce: String = "n1"): AuthorizationRequest {
        session.receive(requestUrl(nonce))
        val phase = session.phase
        assertTrue("同意画面になっていない: $phase", phase is AuthenticationSession.Phase.Consent)
        return (phase as AuthenticationSession.Phase.Consent).request
    }

    /** The subject of the ID Token carried in a redirect, once the RP's own checks pass. */
    private fun subjectIn(redirect: String): String {
        val token = redirect.substringAfter("#id_token=").substringBefore("&")
        return SelfIssuedIdTokenValidator.validate(token, clientId, "n1").getValue("sub").jsonPrimitive.content
    }

    // Identities

    /** `client_id` comes from whoever sent the request, so a request alone must not cost a key. */
    @Test
    fun receivingARequestCreatesNoIdentity() {
        val session = AuthenticationSession(SiopIdentityStore.ephemeral())
        consent(session)
        assertTrue("リクエストを受け取っただけで識別子を作っている", session.identities.isEmpty())
    }

    @Test
    fun decliningCreatesNoIdentity() {
        val deliveries = Deliveries()
        val session = AuthenticationSession(SiopIdentityStore.ephemeral())
        session.decline(consent(session), deliveries::deliver)

        assertTrue("拒否したのに識別子を作っている", session.identities.isEmpty())
        assertTrue(deliveries.urls.single().contains("error=access_denied"))
        assertTrue(session.phase is AuthenticationSession.Phase.Declined)
    }

    @Test
    fun theFirstAnswerToAnRpCreatesOneIdentityAndSignsAsIt() {
        val deliveries = Deliveries()
        val session = AuthenticationSession(SiopIdentityStore.ephemeral())
        runBlocking { session.approve(consent(session), null, deliveries::deliver) }

        val identity = session.identities.single()
        assertEquals(clientId, identity.clientId)
        assertEquals(session.subjectOf(identity), subjectIn(deliveries.urls.single()))
        assertTrue(session.phase is AuthenticationSession.Phase.Sent)
    }

    @Test
    fun theResponseIsSignedAsTheChosenIdentity() {
        val deliveries = Deliveries()
        val session = AuthenticationSession(SiopIdentityStore.ephemeral())
        val personal = session.createIdentity(clientId, SigningAlgorithm.RS256, "個人用", "")!!
        val testing = session.createIdentity(clientId, SigningAlgorithm.RS256, "テスト用", "")!!

        runBlocking { session.approve(consent(session), testing, deliveries::deliver) }

        assertEquals(session.subjectOf(testing), subjectIn(deliveries.urls.single()))
        assertNotEquals(session.subjectOf(personal), session.subjectOf(testing))
        assertEquals("選んだ識別子があるのに新しく作っている", 2, session.identities.size)
    }

    /** An identity answering a second RP would hand both the same subject. */
    @Test
    fun anIdentityNeverAnswersAnotherRp() {
        val deliveries = Deliveries()
        val session = AuthenticationSession(SiopIdentityStore.ephemeral())
        val other = session.createIdentity("https://other.example/cb", SigningAlgorithm.RS256, "別の RP", "")!!

        runBlocking { session.approve(consent(session), other, deliveries::deliver) }

        assertTrue("別の RP の識別子で応答しようとしている", session.phase is AuthenticationSession.Phase.Failed)
        assertTrue("別の RP の識別子で応答を送っている", deliveries.urls.isEmpty())
    }

    @Test
    fun theIdentityThatAnsweredLastIsOfferedFirst() {
        val session = AuthenticationSession(SiopIdentityStore.ephemeral())
        session.createIdentity(clientId, SigningAlgorithm.RS256, "a", "")!!
        val b = session.createIdentity(clientId, SigningAlgorithm.RS256, "b", "")!!

        runBlocking { session.approve(consent(session), b, Deliveries()::deliver) }

        assertEquals(b.id, session.identitiesFor(clientId).first().id)
    }

    @Test
    fun renamingKeepsTheSubject() {
        val session = AuthenticationSession(SiopIdentityStore.ephemeral())
        val identity = session.createIdentity(clientId, SigningAlgorithm.RS256, "before", "")!!
        val before = session.subjectOf(identity)

        session.relabel(identity, "after", "メモ")

        val renamed = session.identities.single()
        assertEquals("after", renamed.label)
        assertEquals("メモ", renamed.note)
        assertEquals(before, session.subjectOf(renamed))
    }

    /** A screen can hold the identity from before a rename; answering must not put the old name back. */
    @Test
    fun answeringAsAnIdentityRenamedSinceKeepsTheNewName() {
        val session = AuthenticationSession(SiopIdentityStore.ephemeral())
        val stale = session.createIdentity(clientId, SigningAlgorithm.RS256, "before", "")!!
        session.relabel(stale, "after", "")

        runBlocking { session.approve(consent(session), stale, Deliveries()::deliver) }

        assertEquals("after", session.identities.single().label)
    }

    @Test
    fun aKeyPerRpKeyIsOfferedWhenItsRpAsks() {
        val keys = InMemoryIdentityKeys()
        val perRp = keys.createKey(SiopKeyStore.alias("test", clientId), SigningAlgorithm.RS256, clientId)
        val store = SiopIdentityStore(InMemoryIdentityRecords(), keys, "test", adoptsPerRpKeys = true)
        val session = AuthenticationSession(store)

        consent(session)

        val adopted = session.identitiesFor(clientId).single()
        assertEquals("旧版の鍵の sub が引き継がれていない", perRp.publicJwk().thumbprint(), session.subjectOf(adopted))
    }

    /** Keys that cannot be read at all, as when the keystore refuses. */
    private class UnreadableKeys : SiopIdentityKeys {
        override fun key(alias: String): SiopKeyProvider? = throw SiopError.Storage("keystore refused")
        override fun createKey(alias: String, algorithm: SigningAlgorithm, clientId: String): SiopKeyProvider =
            InMemoryIdentityKeys().createKey(alias, algorithm, clientId)
        override fun removeKey(alias: String) {}
    }

    /** Keys that exist, but stop being readable once told to. Keys made afterwards stay readable. */
    private class ForgetfulKeys : SiopIdentityKeys {
        private val base = InMemoryIdentityKeys()
        private val made = mutableListOf<String>()
        private val forgotten = mutableSetOf<String>()
        fun forget() { forgotten += made }
        override fun key(alias: String): SiopKeyProvider? = if (alias in forgotten) null else base.key(alias)
        override fun createKey(alias: String, algorithm: SigningAlgorithm, clientId: String) =
            base.createKey(alias, algorithm, clientId).also { made += alias }
        override fun removeKey(alias: String) = base.removeKey(alias)
    }

    /** Records that cannot be read, as when one no longer decodes. */
    private class UnreadableRecords : SiopIdentityRecords {
        override fun loadAll(): List<SiopIdentity> = throw SiopError.UnreadableRecord()
        override fun save(identity: SiopIdentity) {}
        override fun remove(id: String) {}
    }

    /** A record that does not decode must stop the request: skipping it would make its RP look new. */
    @Test
    fun aRequestStopsWhenARecordCannotBeRead() {
        val deliveries = Deliveries()
        val store = SiopIdentityStore(UnreadableRecords(), InMemoryIdentityKeys(), "test")
        val session = AuthenticationSession(store)

        session.receive(requestUrl())

        assertTrue("記録を読めないのに同意画面へ進んでいる", session.phase is AuthenticationSession.Phase.Failed)
        assertTrue(deliveries.urls.isEmpty())
    }

    /**
     * If the identities cannot be read, an RP this device has answered would
     * look new, and answering it would make a different subject.
     */
    @Test
    fun aRequestStopsWhenIdentitiesCannotBeRead() {
        val store = SiopIdentityStore(InMemoryIdentityRecords(), UnreadableKeys(), "test", adoptsPerRpKeys = true)
        val session = AuthenticationSession(store)

        session.receive(requestUrl())

        assertTrue("識別子を読めないのに同意画面へ進んでいる", session.phase is AuthenticationSession.Phase.Failed)
        assertTrue(session.identities.isEmpty())
    }

    /** An identity that exists but cannot sign gets no stand-in: that would answer as someone else. */
    @Test
    fun anIdentityThatCannotSignIsNotReplacedUnasked() {
        val keys = ForgetfulKeys()
        val deliveries = Deliveries()
        val session = AuthenticationSession(SiopIdentityStore(InMemoryIdentityRecords(), keys, "test"))
        session.createIdentity(clientId, SigningAlgorithm.RS256, "established", "")!!
        keys.forget()

        val request = consent(session)
        assertNull("読めない鍵の識別子に sub が付いている", session.subjectOf(session.identities.single()))

        runBlocking { session.approve(request, null, deliveries::deliver) }

        assertTrue("読めない識別子の代わりに新しい識別子で応答しようとしている", session.phase is AuthenticationSession.Phase.Failed)
        assertEquals("代わりの識別子を作っている", 1, session.identities.size)
        assertTrue(deliveries.urls.isEmpty())
    }

    @Test
    fun deletingRemovesTheIdentity() {
        val session = AuthenticationSession(SiopIdentityStore.ephemeral())
        val identity = session.createIdentity(clientId, SigningAlgorithm.RS256, "gone", "")!!

        session.delete(identity)

        assertTrue(session.identities.isEmpty())
        assertNull(session.subjectOf(identity))
    }

    // The algorithm the RP registered (docs/decisions/0017)

    private val es256Url = requestUrl() + "&registration=%7B%22id_token_signed_response_alg%22%3A%22ES256%22%7D"

    private fun es256Consent(session: AuthenticationSession): AuthorizationRequest {
        session.receive(es256Url)
        return (session.phase as AuthenticationSession.Phase.Consent).request
    }

    /** RS256 identities are shown to an ES256 request but cannot answer it. */
    @Test
    fun identitiesOfAnotherAlgorithmAreNotOffered() {
        val session = AuthenticationSession(SiopIdentityStore.ephemeral())
        val rs = session.createIdentity(clientId, SigningAlgorithm.RS256, "RSA", "")!!
        val es = session.createIdentity(clientId, SigningAlgorithm.ES256, "EC", "")!!

        val request = es256Consent(session)

        assertEquals(SigningAlgorithm.ES256, request.signingAlgorithm)
        assertEquals(listOf(rs.id, es.id).sorted(), session.identitiesFor(clientId).map { it.id }.sorted())
        assertEquals(listOf(es.id), session.identitiesAnswering(request).map { it.id })
        assertEquals(listOf(rs.id), session.identitiesAnswering(consent(session)).map { it.id })
    }

    /** With none that signs ES256, the RP is answered as for the first time: by a new ES256 identity. */
    @Test
    fun anEs256RequestWithOnlyRs256IdentitiesCreatesAnEs256One() {
        val deliveries = Deliveries()
        val session = AuthenticationSession(SiopIdentityStore.ephemeral())
        val rs = session.createIdentity(clientId, SigningAlgorithm.RS256, "RSA", "")!!

        runBlocking { session.approve(es256Consent(session), null, deliveries::deliver) }

        assertTrue(session.phase is AuthenticationSession.Phase.Sent)
        val created = session.identities.single { it.id != rs.id }
        assertEquals(SigningAlgorithm.ES256, created.algorithm)
        val token = deliveries.urls.single().substringAfter("#id_token=").substringBefore("&")
        val sub = SelfIssuedIdTokenValidator.validate(token, clientId, "n1", SigningAlgorithm.ES256)
            .getValue("sub").jsonPrimitive.content
        assertEquals(session.subjectOf(created), sub)
        assertNotEquals(session.subjectOf(rs), sub)
    }

    @Test
    fun anIdentityOfAnotherAlgorithmCannotAnswer() {
        val deliveries = Deliveries()
        val session = AuthenticationSession(SiopIdentityStore.ephemeral())
        val rs = session.createIdentity(clientId, SigningAlgorithm.RS256, "RSA", "")!!

        runBlocking { session.approve(es256Consent(session), rs, deliveries::deliver) }

        assertEquals(AuthenticationSession.Phase.Failed(Failure.SignsOnly("RS256", "ES256")), session.phase)
        assertTrue(deliveries.urls.isEmpty())
        assertEquals(1, session.identities.size)
    }

    /** An identity that cannot answer this request anyway does not stop a new one being made for it. */
    @Test
    fun anUnreadableIdentityOfAnotherAlgorithmDoesNotBlock() {
        val keys = ForgetfulKeys()
        val session = AuthenticationSession(SiopIdentityStore(InMemoryIdentityRecords(), keys, "test"))
        session.createIdentity(clientId, SigningAlgorithm.RS256, "RSA", "")!!
        keys.forget()

        runBlocking { session.approve(es256Consent(session), null, Deliveries()::deliver) }

        assertTrue(session.phase is AuthenticationSession.Phase.Sent)
    }

    @Test
    fun aRegistrationNamingAnotherAlgorithmIsAnInvalidRequest() {
        val session = AuthenticationSession(SiopIdentityStore.ephemeral())
        session.receive(requestUrl() + "&registration=%7B%22id_token_signed_response_alg%22%3A%22HS256%22%7D")

        val phase = session.phase
        assertTrue("不正な registration で同意画面へ進んでいる", phase is AuthenticationSession.Phase.Failed)
        assertTrue((phase as AuthenticationSession.Phase.Failed).failure is Failure.InvalidRequest)
    }

    // What is kept for when the process is ended

    /**
     * A request waiting for the user is reported, so it can be kept past the
     * process being ended, and dropped once answered, so an answered request
     * is never offered again.
     */
    @Test
    fun theRequestWaitingForAnAnswerIsReportedUntilItIsAnswered() {
        val kept = mutableListOf<String?>()
        val session = AuthenticationSession(SiopIdentityStore.ephemeral()) { kept += it }

        val request = consent(session)
        assertEquals(requestUrl(), kept.last())

        runBlocking {
            session.approve(request, null) {
                assertEquals("The request must remain pending until redirect handoff", requestUrl(), kept.last())
                true
            }
        }
        assertNull("応答済みのリクエストを残している", kept.last())

        session.receive(requestUrl(nonce = "n2"))
        session.reset()
        assertNull("閉じたリクエストを残している", kept.last())

        session.receive("openid://?response_type=code&client_id=https%3A%2F%2Fc.example%2Fcb&scope=openid&nonce=n1")
        assertNull("処理できなかったリクエストを残している", kept.last())
    }

    @Test
    fun cancelledGatheringKeepsTheRequestForRestoredConsent() = runBlocking {
        val started = CompletableDeferred<Unit>()
        val release = CompletableDeferred<Unit>()
        val kept = mutableListOf<String?>()
        val store = SiopIdentityStore.ephemeral()
        val session = AuthenticationSession(store, ResponseClaims { _, _, _ ->
            started.complete(Unit)
            release.await()
            JsonObject(emptyMap())
        }) { kept += it }
        val deliveries = Deliveries()
        val request = consent(session)
        var cancellationRethrown = false
        val approval = launch {
            try {
                session.approve(request, null, deliveries::deliver)
            } catch (cause: CancellationException) {
                cancellationRethrown = true
                throw cause
            }
        }
        try {
            withTimeout(5000) { started.await() }
            assertEquals(listOf(requestUrl()), kept)
            withTimeout(5000) { approval.cancelAndJoin() }

            assertTrue(cancellationRethrown)
            assertEquals(AuthenticationSession.Phase.Delivering(clientId), session.phase)
            assertEquals(listOf(requestUrl()), kept)
            assertTrue(deliveries.urls.isEmpty())

            val restored = AuthenticationSession(store)
            restored.receive(requireNotNull(kept.last()))
            assertEquals(AuthenticationSession.Phase.Consent(request), restored.phase)
            restored.approve(request, restored.identities.single(), deliveries::deliver)
            assertEquals(1, deliveries.urls.size)
            assertTrue(restored.phase is AuthenticationSession.Phase.Sent)
        } finally {
            approval.cancelAndJoin()
        }
    }

    // Delivery

    /** Section 7.2 lets client_id name a scheme no app handles; the token is issued but never arrives. */
    @Test
    fun aRedirectNothingOpensIsReportedAsUndeliverable() {
        val session = AuthenticationSession(SiopIdentityStore.ephemeral())
        runBlocking { session.approve(consent(session), null, Deliveries(opens = false)::deliver) }

        assertTrue("渡せなかったことが報告されていない", session.phase is AuthenticationSession.Phase.Undeliverable)
    }

    @Test
    fun anUnsupportedResponseTypeIsRejected() {
        val session = AuthenticationSession(SiopIdentityStore.ephemeral())
        session.receive("openid://?response_type=code&client_id=https%3A%2F%2Fc.example%2Fcb&scope=openid&nonce=n1")

        assertEquals(
            AuthenticationSession.Phase.Failed(Failure.UnsupportedResponseType("code")),
            session.phase,
        )
    }

    // Claims added to the response

    /** Asked for with the identity that signs and its subject, and signed with the rest. */
    @Test
    fun responseClaimsAreSignedIntoTheResponse() {
        val asked = mutableListOf<Pair<SiopIdentity, String>>()
        val session = AuthenticationSession(SiopIdentityStore.ephemeral(), ResponseClaims { request, identity, subject ->
            asked += identity to subject
            buildJsonObject { put("https://example.com/claims/nonce-seen", request.nonce) }
        })
        val deliveries = Deliveries()

        runBlocking { session.approve(consent(session), null, deliveries::deliver) }

        val token = deliveries.urls.single().substringAfter("#id_token=").substringBefore("&")
        val claims = SelfIssuedIdTokenValidator.validate(token, clientId, "n1")
        assertEquals("n1", claims.getValue("https://example.com/claims/nonce-seen").jsonPrimitive.content)
        val (identity, subject) = asked.single()
        assertEquals(session.identitiesFor(clientId).single().id, identity.id)
        assertEquals(claims.getValue("sub").jsonPrimitive.content, subject)
    }

    @Test
    fun slowClaimsShowDeliveringAndResumeOnTheCaller() = runBlocking {
        val started = CompletableDeferred<Unit>()
        val release = CompletableDeferred<Unit>()
        val caller = Thread.currentThread()
        val session = AuthenticationSession(SiopIdentityStore.ephemeral(), ResponseClaims { _, _, _ ->
            assertNotEquals(caller, Thread.currentThread())
            started.complete(Unit)
            release.await()
            JsonObject(emptyMap())
        })
        val deliveries = Deliveries()
        val request = consent(session)
        val approval = launch {
            session.approve(request, null) {
                assertEquals(caller, Thread.currentThread())
                deliveries.deliver(it)
            }
        }
        try {
            withTimeout(5000) { started.await() }
            assertEquals(AuthenticationSession.Phase.Delivering(clientId), session.phase)
            assertTrue(deliveries.urls.isEmpty())
            // Duplicate approval while gathering cannot send a second response.
            session.approve(request, null, deliveries::deliver)
            release.complete(Unit)
            withTimeout(5000) { approval.join() }
            assertEquals(1, deliveries.urls.size)
            assertTrue(session.phase is AuthenticationSession.Phase.Sent)
        } finally {
            release.complete(Unit)
            approval.cancel()
        }
    }

    @Test
    fun movingOnDuringGatheringDiscardsSuccessAndFailure() = runBlocking {
        for (fail in listOf(false, true)) {
            for (replace in listOf(false, true)) {
                val started = CompletableDeferred<Unit>()
                val release = CompletableDeferred<Unit>()
                val store = SiopIdentityStore.ephemeral()
                val session = AuthenticationSession(store, ResponseClaims { _, _, _ ->
                    started.complete(Unit)
                    release.await()
                    if (fail) throw SiopError.Storage("old failure")
                    JsonObject(emptyMap())
                })
                val deliveries = Deliveries()
                val request = consent(session)
                val approval = launch { session.approve(request, null, deliveries::deliver) }
                try {
                    withTimeout(5000) { started.await() }
                    val persisted = store.allIdentities().single()
                    assertEquals(listOf(persisted), session.identities)
                    session.reset()
                    assertEquals(listOf(persisted), session.identities)
                    assertNotNull(session.subjectOf(persisted))
                    if (replace) session.receive(requestUrl("n2"))
                    val expected = session.phase
                    release.complete(Unit)
                    withTimeout(5000) { approval.join() }
                    assertTrue(deliveries.urls.isEmpty())
                    assertEquals(expected, session.phase)
                    assertEquals(listOf(persisted), session.identities)
                } finally {
                    release.complete(Unit)
                    approval.cancel()
                }
            }
        }
    }

    /** No response leaves without the claims it was meant to carry. */
    @Test
    fun aResponseWhoseClaimsCannotBeGatheredIsNotSent() {
        val store = SiopIdentityStore.ephemeral()
        val session = AuthenticationSession(store, ResponseClaims { _, _, _ ->
            throw SiopError.Storage("no chain")
        })
        val deliveries = Deliveries()

        runBlocking { session.approve(consent(session), null, deliveries::deliver) }

        assertTrue(deliveries.urls.isEmpty())
        assertEquals(AuthenticationSession.Phase.Failed(Failure.Storage("no chain")), session.phase)
        val persisted = store.allIdentities().single()
        assertEquals(listOf(persisted), session.identities)
        assertNotNull(session.subjectOf(persisted))
    }

    @Test
    fun responseClaimsCannotReplaceTheSubject() {
        val session = AuthenticationSession(SiopIdentityStore.ephemeral(), ResponseClaims { _, _, _ ->
            JsonObject(mapOf("sub" to JsonPrimitive("someone else")))
        })
        val deliveries = Deliveries()

        runBlocking { session.approve(consent(session), null, deliveries::deliver) }

        assertTrue(deliveries.urls.isEmpty())
        assertTrue(session.phase is AuthenticationSession.Phase.Failed)
    }
}
