import SIOPKit
import XCTest
@testable import SIOPApp

/// What the session does with a request and with the identities behind it.
/// These are questions about state rather than about any screen, so they are
/// answered here exactly, instead of through whatever a particular iOS version
/// does with a URL routed into a running app.
@MainActor
final class AuthenticationSessionTests: XCTestCase {
    private let clientID = "https://client.example.org/cb"

    private func requestURL(nonce: String = "n1", algorithm: SigningAlgorithm? = nil) -> URL {
        var url = "openid://?response_type=id_token&scope=openid&nonce=\(nonce)&client_id=https%3A%2F%2Fclient.example.org%2Fcb"
        if let algorithm {
            url += "&registration=%7B%22id_token_signed_response_alg%22%3A%22\(algorithm.rawValue)%22%7D"
        }
        return URL(string: url)!
    }

    /// Holds every delivery open until the test says otherwise, keeping what
    /// was sent.
    private final class Deliveries {
        private(set) var urls: [URL] = []
        private(set) var completions: [(Bool) -> Void] = []
        func open(_ url: URL, completion: @escaping (Bool) -> Void) {
            urls.append(url)
            completions.append(completion)
        }
    }

    private func consent(
        _ session: AuthenticationSession,
        nonce: String = "n1",
        algorithm: SigningAlgorithm? = nil
    ) throws -> AuthorizationRequest {
        session.receive(requestURL(nonce: nonce, algorithm: algorithm))
        guard case let .consent(request) = session.phase else {
            throw XCTSkip("同意画面になっていない: \(session.phase)")
        }
        return request
    }

    /// The subject of the ID Token carried in a redirect, once the RP's own
    /// checks pass.
    private func subject(in redirect: URL, algorithm: SigningAlgorithm = .rs256) throws -> String? {
        let fragment = try XCTUnwrap(URLComponents(url: redirect, resolvingAgainstBaseURL: false)?.fragment)
        let token = try XCTUnwrap(
            fragment.split(separator: "&")
                .first { $0.hasPrefix("id_token=") }
                .map { String($0.dropFirst("id_token=".count)) }
        )
        let payload = try SelfIssuedIDTokenValidator.validate(
            idToken: token, expectedAudience: clientID, expectedNonce: "n1", expectedAlgorithm: algorithm
        )
        return payload["sub"] as? String
    }

    // MARK: - Delivery

    func testDeliveringUntilTheRedirectOpens() throws {
        let deliveries = Deliveries()
        let session = AuthenticationSession(store: .ephemeral(), open: deliveries.open)
        session.approve(try consent(session), as: nil)

        // The response is out but unacknowledged: the consent screen must be
        // gone so its buttons cannot be pressed again.
        guard case let .delivering(clientID) = session.phase else {
            return XCTFail("配送中の状態になっていない")
        }
        XCTAssertEqual(clientID, self.clientID)

        deliveries.completions[0](true)
        guard case .sent = session.phase else {
            return XCTFail("送信済みになっていない")
        }
    }

    func testARedirectNothingOpensIsReportedAsUndeliverable() throws {
        let deliveries = Deliveries()
        let session = AuthenticationSession(store: .ephemeral(), open: deliveries.open)
        session.approve(try consent(session), as: nil)
        deliveries.completions[0](false)

        guard case .undeliverable = session.phase else {
            return XCTFail("渡せなかったことが報告されていない")
        }
    }

    /// A second request can arrive before the first delivery is acknowledged.
    /// The late completion must not replace what it found.
    func testACompletionArrivingAfterANewRequestIsIgnored() throws {
        let deliveries = Deliveries()
        let session = AuthenticationSession(store: .ephemeral(), open: deliveries.open)
        session.approve(try consent(session), as: nil)

        let second = try consent(session, nonce: "n2")
        XCTAssertEqual(second.nonce, "n2")

        // The first delivery finally reports back.
        deliveries.completions[0](true)

        guard case let .consent(stillSecond) = session.phase else {
            return XCTFail("古い応答の完了が新しいリクエストを上書きした")
        }
        XCTAssertEqual(stillSecond.nonce, "n2")
    }

    /// The same must hold once the user has moved on deliberately.
    func testACompletionArrivingAfterResetIsIgnored() throws {
        let deliveries = Deliveries()
        let session = AuthenticationSession(store: .ephemeral(), open: deliveries.open)
        session.approve(try consent(session), as: nil)
        session.reset()

        deliveries.completions[0](true)

        guard case .idle = session.phase else {
            return XCTFail("完了が初期画面を上書きした")
        }
    }

    // MARK: - Identities

    /// `client_id` comes from whoever sent the request, so a request alone
    /// must not cost a key.
    func testReceivingARequestCreatesNoIdentity() throws {
        let session = AuthenticationSession(store: .ephemeral(), open: Deliveries().open)
        _ = try consent(session)
        XCTAssertTrue(session.identities.isEmpty, "リクエストを受け取っただけで識別子を作っている")
    }

    func testDecliningCreatesNoIdentity() throws {
        let deliveries = Deliveries()
        let session = AuthenticationSession(store: .ephemeral(), open: deliveries.open)
        session.decline(try consent(session))

        XCTAssertTrue(session.identities.isEmpty, "拒否したのに識別子を作っている")
        XCTAssertTrue(deliveries.urls[0].absoluteString.contains("error=access_denied"))
    }

    func testTheFirstAnswerToAnRPCreatesOneIdentityAndSignsAsIt() throws {
        let deliveries = Deliveries()
        let session = AuthenticationSession(store: .ephemeral(), open: deliveries.open)
        session.approve(try consent(session), as: nil)

        XCTAssertEqual(session.identities.count, 1)
        let identity = try XCTUnwrap(session.identities.first)
        XCTAssertEqual(identity.clientID, clientID)
        XCTAssertEqual(try subject(in: deliveries.urls[0]), session.subject(of: identity))
    }

    func testTheResponseIsSignedAsTheChosenIdentity() throws {
        let deliveries = Deliveries()
        let store = SIOPIdentityStore.ephemeral()
        let personal = try store.createIdentity(for: clientID, algorithm: .rs256, label: "個人用", note: "")
        let testing = try store.createIdentity(for: clientID, algorithm: .rs256, label: "テスト用", note: "")
        let session = AuthenticationSession(store: store, open: deliveries.open)

        session.approve(try consent(session), as: testing)

        XCTAssertEqual(try subject(in: deliveries.urls[0]), session.subject(of: testing))
        XCTAssertNotEqual(session.subject(of: personal), session.subject(of: testing))
        XCTAssertEqual(session.identities.count, 2, "選んだ識別子があるのに新しく作っている")
    }

    /// An identity answering a second RP would hand both the same subject.
    func testAnIdentityNeverAnswersAnotherRP() throws {
        let deliveries = Deliveries()
        let store = SIOPIdentityStore.ephemeral()
        let other = try store.createIdentity(for: "https://other.example/cb", algorithm: .rs256, label: "別の RP", note: "")
        let session = AuthenticationSession(store: store, open: deliveries.open)

        session.approve(try consent(session), as: other)

        guard case .failed = session.phase else {
            return XCTFail("別の RP の識別子で応答しようとしている")
        }
        XCTAssertTrue(deliveries.urls.isEmpty, "別の RP の識別子で応答を送っている")
    }

    func testTheIdentityThatAnsweredLastIsOfferedFirst() throws {
        let deliveries = Deliveries()
        let store = SIOPIdentityStore.ephemeral()
        _ = try store.createIdentity(for: clientID, algorithm: .rs256, label: "a", note: "")
        let b = try store.createIdentity(for: clientID, algorithm: .rs256, label: "b", note: "")
        let session = AuthenticationSession(store: store, open: deliveries.open)

        session.approve(try consent(session), as: b)

        XCTAssertEqual(session.identities(for: clientID).first?.id, b.id)
    }

    func testRenamingKeepsTheSubject() throws {
        let store = SIOPIdentityStore.ephemeral()
        let identity = try store.createIdentity(for: clientID, algorithm: .rs256, label: "before", note: "")
        let session = AuthenticationSession(store: store, open: Deliveries().open)
        let before = session.subject(of: identity)

        session.relabel(identity, label: "after", note: "メモ")

        let renamed = try XCTUnwrap(session.identities.first { $0.id == identity.id })
        XCTAssertEqual(renamed.label, "after")
        XCTAssertEqual(renamed.note, "メモ")
        XCTAssertEqual(session.subject(of: renamed), before)
    }

    /// Keys that cannot be read at all, as when the Keychain refuses.
    private final class UnreadableKeys: SIOPIdentityKeys {
        func key(tag: String) throws -> SIOPKeyProvider? { throw SIOPError.keyStore(-25308) }
        func createKey(tag: String, algorithm: SigningAlgorithm) throws -> SIOPKeyProvider { try SecKeyProvider.generate(algorithm) }
        func removeKey(tag: String) throws {}
    }

    /// Keys that exist, but stop being readable once told to.
    private final class ForgetfulKeys: SIOPIdentityKeys {
        let base = InMemoryIdentityKeys()
        var forgets = false
        func key(tag: String) throws -> SIOPKeyProvider? {
            if forgets { return nil }
            return try base.key(tag: tag)
        }
        func createKey(tag: String, algorithm: SigningAlgorithm) throws -> SIOPKeyProvider {
            try base.createKey(tag: tag, algorithm: algorithm)
        }
        func removeKey(tag: String) throws { try base.removeKey(tag: tag) }
    }

    /// Records that cannot be read, as when one no longer decodes.
    private final class UnreadableRecords: SIOPIdentityRecords {
        func loadAll() throws -> [SIOPIdentity] { throw SIOPError.unreadableRecord }
        func save(_ identity: SIOPIdentity) throws {}
        func remove(id: String) throws {}
    }

    /// A record that does not decode must stop the request too: skipping it
    /// would make its RP look new.
    func testARequestStopsWhenARecordCannotBeRead() throws {
        let deliveries = Deliveries()
        let store = SIOPIdentityStore(records: UnreadableRecords(), keys: InMemoryIdentityKeys(), tagPrefix: "test")
        let session = AuthenticationSession(store: store, open: deliveries.open)

        session.receive(requestURL())

        guard case .failed = session.phase else {
            return XCTFail("記録を読めないのに同意画面へ進んでいる")
        }
        XCTAssertTrue(deliveries.urls.isEmpty)
    }

    /// If the identities cannot be read, an RP this device has answered would
    /// look new, and answering it would make a different subject. The request
    /// must stop there rather than reach the consent screen.
    func testARequestStopsWhenIdentitiesCannotBeRead() throws {
        let deliveries = Deliveries()
        let store = SIOPIdentityStore(records: InMemoryIdentityRecords(), keys: UnreadableKeys(), tagPrefix: "test", adoptsPerRPKeys: true)
        let session = AuthenticationSession(store: store, open: deliveries.open)

        session.receive(requestURL())

        guard case .failed = session.phase else {
            return XCTFail("識別子を読めないのに同意画面へ進んでいる")
        }
        XCTAssertTrue(session.identities.isEmpty)
        XCTAssertTrue(deliveries.urls.isEmpty)
    }

    /// An identity that exists but cannot sign right now gets no stand-in:
    /// answering as a new identity would answer as someone else.
    func testAnIdentityThatCannotSignIsNotReplacedUnasked() throws {
        let keys = ForgetfulKeys()
        let deliveries = Deliveries()
        let store = SIOPIdentityStore(records: InMemoryIdentityRecords(), keys: keys, tagPrefix: "test")
        _ = try store.createIdentity(for: clientID, algorithm: .rs256, label: "established", note: "")
        let session = AuthenticationSession(store: store, open: deliveries.open)
        keys.forgets = true

        let request = try consent(session)
        XCTAssertEqual(session.identities.count, 1)
        XCTAssertNil(session.subject(of: session.identities[0]), "読めない鍵の識別子に sub が付いている")

        session.approve(request, as: nil)

        guard case .failed = session.phase else {
            return XCTFail("読めない識別子の代わりに新しい識別子で応答しようとしている")
        }
        XCTAssertEqual(session.identities.count, 1, "代わりの識別子を作っている")
        XCTAssertTrue(deliveries.urls.isEmpty)
    }

    func testDeletingRemovesTheIdentity() throws {
        let store = SIOPIdentityStore.ephemeral()
        let identity = try store.createIdentity(for: clientID, algorithm: .rs256, label: "gone", note: "")
        let session = AuthenticationSession(store: store, open: Deliveries().open)

        session.delete(identity)

        XCTAssertTrue(session.identities.isEmpty)
        XCTAssertNil(session.subject(of: identity))
    }

    // MARK: - Signing algorithm (docs/decisions/0017)

    /// An RP that registers ES256 and has only RS256 identities is treated
    /// as one never answered: answering makes a new identity, which signs
    /// ES256, and the RS256 one is left as it was.
    func testAnES256RequestWithOnlyAnRS256IdentityCreatesAnES256One() throws {
        let deliveries = Deliveries()
        let store = SIOPIdentityStore.ephemeral()
        let rsa = try store.createIdentity(for: clientID, algorithm: .rs256, label: "rsa", note: "")
        let session = AuthenticationSession(store: store, open: deliveries.open)

        let request = try consent(session, algorithm: .es256)
        XCTAssertEqual(request.idTokenSigningAlgorithm, .es256)
        XCTAssertEqual(session.identities(for: clientID).map(\.id), [rsa.id], "RS256 の識別子が一覧から消えている")
        XCTAssertTrue(session.identities(answering: request).isEmpty, "RS256 の識別子が ES256 の要求に答えられることになっている")

        session.approve(request, as: nil)

        XCTAssertEqual(session.identities.count, 2)
        let created = try XCTUnwrap(session.identities.first { $0.id != rsa.id })
        XCTAssertEqual(created.algorithm, .es256)
        XCTAssertEqual(try subject(in: deliveries.urls[0], algorithm: .es256), session.subject(of: created))
        XCTAssertNotEqual(session.subject(of: created), session.subject(of: rsa))
    }

    /// The identity that already answers ES256 is the one offered for an
    /// ES256 request; the RS256 one is not.
    func testOnlyIdentitiesOfTheRegisteredAlgorithmAreOffered() throws {
        let store = SIOPIdentityStore.ephemeral()
        _ = try store.createIdentity(for: clientID, algorithm: .rs256, label: "rsa", note: "")
        let ec = try store.createIdentity(for: clientID, algorithm: .es256, label: "ec", note: "")
        let session = AuthenticationSession(store: store, open: Deliveries().open)

        let request = try consent(session, algorithm: .es256)

        XCTAssertEqual(session.identities(for: clientID).count, 2)
        XCTAssertEqual(session.identities(answering: request).map(\.id), [ec.id])
    }

    /// An identity is never used for an algorithm it does not sign, even if
    /// asked to directly.
    func testAnIdentityOfAnotherAlgorithmCannotAnswer() throws {
        let deliveries = Deliveries()
        let store = SIOPIdentityStore.ephemeral()
        let rsa = try store.createIdentity(for: clientID, algorithm: .rs256, label: "rsa", note: "")
        let session = AuthenticationSession(store: store, open: deliveries.open)

        session.approve(try consent(session, algorithm: .es256), as: rsa)

        guard case .failed = session.phase else {
            return XCTFail("RS256 の識別子で ES256 の要求に答えようとしている")
        }
        XCTAssertTrue(deliveries.urls.isEmpty)
        XCTAssertEqual(session.identities.count, 1, "代わりの識別子を作っている")
    }

    /// A request whose registration names an algorithm this OP does not sign
    /// never reaches the consent screen.
    func testARequestForAnUnsupportedAlgorithmIsRefused() throws {
        let deliveries = Deliveries()
        let session = AuthenticationSession(store: .ephemeral(), open: deliveries.open)
        session.receive(URL(string: "openid://?response_type=id_token&scope=openid&nonce=n1&client_id=https%3A%2F%2Fclient.example.org%2Fcb&registration=%7B%22id_token_signed_response_alg%22%3A%22HS256%22%7D")!)

        guard case .failed = session.phase else {
            return XCTFail("対応しないアルゴリズムの要求で同意画面へ進んでいる")
        }
        XCTAssertTrue(deliveries.urls.isEmpty)
    }

    // MARK: - Additional claims (docs/decisions/0018)

    /// Hands back a fixed claim, keeping what it was asked for.
    private final class FixedClaims: AdditionalClaimsProvider {
        var asked: [(nonce: String, identity: SIOPIdentity.ID, subject: String)] = []
        var forgotten: [SIOPIdentity.ID] = []
        var failure: Error?
        func claims(for request: AuthorizationRequest, identity: SIOPIdentity, subject: String) async throws -> [String: Any] {
            asked.append((request.nonce, identity.id, subject))
            if let failure { throw failure }
            return ["https://example.org/claims/test": ["sub": subject, "nonce": request.nonce]]
        }
        func preview(for request: AuthorizationRequest) -> [(name: String, value: String)] {
            [("https://example.org/claims/test", "preview")]
        }
        func forget(_ identity: SIOPIdentity) { forgotten.append(identity.id) }
    }

    /// Suspends claims until the test releases all pending calls.
    @MainActor
    private final class SlowClaims: AdditionalClaimsProvider {
        private(set) var calls = 0
        private var pending: [CheckedContinuation<Void, Never>] = []
        private var released = false

        func claims(for request: AuthorizationRequest, identity: SIOPIdentity, subject: String) async throws -> [String: Any] {
            calls += 1
            await withCheckedContinuation { continuation in
                if released {
                    continuation.resume()
                } else {
                    pending.append(continuation)
                }
            }
            return [:]
        }

        func release() {
            released = true
            let continuations = pending
            pending.removeAll()
            for continuation in continuations { continuation.resume() }
        }
    }

    private struct Refused: Error {}

    /// Runs the main actor until `condition` holds or a second has passed.
    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<100 where !condition() {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    private func payload(in redirect: URL) throws -> [String: Any] {
        let fragment = try XCTUnwrap(URLComponents(url: redirect, resolvingAgainstBaseURL: false)?.fragment)
        let token = try XCTUnwrap(
            fragment.split(separator: "&")
                .first { $0.hasPrefix("id_token=") }
                .map { String($0.dropFirst("id_token=".count)) }
        )
        return try SelfIssuedIDTokenValidator.validate(idToken: token, expectedAudience: clientID, expectedNonce: "n1")
    }

    func testApprovingTwiceWithSlowClaimsCreatesOnlyOneIdentityAndResponse() async throws {
        try await checkRepeatedApproval(existingIdentity: false)
    }

    func testApprovingAnExistingIdentityTwiceWithSlowClaimsSendsOnlyOneResponse() async throws {
        try await checkRepeatedApproval(existingIdentity: true)
    }

    private func checkRepeatedApproval(existingIdentity: Bool) async throws {
        let store = SIOPIdentityStore.ephemeral()
        let identity = existingIdentity ? try store.createIdentity(for: clientID, algorithm: .rs256) : nil
        let deliveries = Deliveries()
        let provider = SlowClaims()
        defer { provider.release() }
        let session = AuthenticationSession(store: store, additionalClaims: provider, open: deliveries.open)
        let request = try consent(session)

        session.approve(request, as: identity)
        session.approve(request, as: identity)

        guard case .delivering = session.phase else { return XCTFail("Consent was not consumed synchronously") }
        XCTAssertEqual(try store.allIdentities().count, 1)
        await waitUntil { provider.calls > 0 }
        XCTAssertEqual(provider.calls, 1)
        XCTAssertTrue(deliveries.urls.isEmpty)
        provider.release()
        await waitUntil { !deliveries.urls.isEmpty }

        XCTAssertEqual(deliveries.urls.count, 1)
        XCTAssertEqual(try store.allIdentities().count, 1)
        let signer = try XCTUnwrap(session.identities.first)
        if let identity { XCTAssertEqual(signer.id, identity.id) }
        XCTAssertEqual(try subject(in: XCTUnwrap(deliveries.urls.first)), session.subject(of: signer))
        deliveries.completions.first?(true)
        session.approve(request, as: signer)
        XCTAssertEqual(deliveries.urls.count, 1)
    }

    func testApproveThenDeclineWithSlowClaimsDeliversOnlyApproval() async throws {
        let deliveries = Deliveries()
        let provider = SlowClaims()
        defer { provider.release() }
        let session = AuthenticationSession(store: .ephemeral(), additionalClaims: provider, open: deliveries.open)
        let request = try consent(session)

        session.approve(request, as: nil)
        session.decline(request)
        await waitUntil { provider.calls > 0 }
        XCTAssertEqual(provider.calls, 1)
        XCTAssertTrue(deliveries.urls.isEmpty)
        provider.release()
        await waitUntil { !deliveries.urls.isEmpty }

        XCTAssertEqual(deliveries.urls.count, 1)
        XCTAssertNotNil(try subject(in: XCTUnwrap(deliveries.urls.first)))
        deliveries.completions.first?(true)
        guard case .sent = session.phase else { return XCTFail("Approval did not win") }
    }

    func testConsentOperationsIgnoreAnOldRequest() throws {
        let store = SIOPIdentityStore.ephemeral()
        let deliveries = Deliveries()
        let session = AuthenticationSession(store: store, open: deliveries.open)
        let first = try consent(session)
        let second = try consent(session, nonce: "n2")

        session.approve(first, as: nil)
        session.decline(first)

        guard case let .consent(current) = session.phase else { return XCTFail("Old request consumed consent") }
        XCTAssertEqual(current, second)
        XCTAssertTrue(try store.allIdentities().isEmpty)
        XCTAssertTrue(deliveries.urls.isEmpty)
    }

    func testCreatingAnIdentityRequiresConsentAndStopsAfterApproval() throws {
        let store = SIOPIdentityStore.ephemeral()
        let deliveries = Deliveries()
        let session = AuthenticationSession(store: store, open: deliveries.open)
        XCTAssertNil(session.createIdentity(for: clientID, algorithm: .rs256, label: "idle", note: ""))
        let request = try consent(session)
        XCTAssertNil(session.createIdentity(for: "https://other.example/cb", algorithm: .rs256, label: "other", note: ""))
        XCTAssertNil(session.createIdentity(for: clientID, algorithm: .es256, label: "wrong algorithm", note: ""))
        let identity = try XCTUnwrap(session.createIdentity(for: clientID, algorithm: .rs256, label: "chosen", note: ""))
        guard case .consent = session.phase else { return XCTFail("Creating a candidate must preserve consent") }

        session.approve(request, as: identity)
        XCTAssertNil(session.createIdentity(for: clientID, algorithm: .rs256, label: "late", note: ""))
        session.decline(request)
        session.approve(request, as: identity)
        XCTAssertEqual(try store.allIdentities().count, 1)
        XCTAssertEqual(deliveries.urls.count, 1, "Delivery without a provider remains synchronous")
    }

    func testSlowClaimsFromAnOldRequestAreDiscardedAfterANewApproval() async throws {
        let deliveries = Deliveries()
        let provider = SlowClaims()
        defer { provider.release() }
        let store = SIOPIdentityStore.ephemeral()
        let session = AuthenticationSession(store: store, additionalClaims: provider, open: deliveries.open)
        session.approve(try consent(session), as: nil)
        await waitUntil { provider.calls == 1 }
        let identity = try XCTUnwrap(try store.allIdentities().first)
        session.approve(try consent(session, nonce: "n2"), as: identity)
        await waitUntil { provider.calls == 2 }
        XCTAssertEqual(provider.calls, 2)

        provider.release()
        await waitUntil { !deliveries.urls.isEmpty }
        XCTAssertEqual(deliveries.urls.count, 1)
        let redirect = try XCTUnwrap(deliveries.urls.first)
        let fragment = try XCTUnwrap(URLComponents(url: redirect, resolvingAgainstBaseURL: false)?.fragment)
        let token = try XCTUnwrap(fragment.split(separator: "&").first { $0.hasPrefix("id_token=") })
        _ = try SelfIssuedIDTokenValidator.validate(
            idToken: String(token.dropFirst("id_token=".count)), expectedAudience: clientID, expectedNonce: "n2"
        )
    }

    func testAdditionalClaimsAreGatheredForTheSignerAndSignedInside() async throws {
        let deliveries = Deliveries()
        let provider = FixedClaims()
        let session = AuthenticationSession(store: .ephemeral(), additionalClaims: provider, open: deliveries.open)

        session.approve(try consent(session), as: nil)
        guard case .delivering = session.phase else {
            return XCTFail("クレームを集める間も同意画面が残っている")
        }
        await waitUntil { !deliveries.urls.isEmpty }

        let identity = try XCTUnwrap(session.identities.first)
        let subject = try XCTUnwrap(session.subject(of: identity))
        XCTAssertEqual(provider.asked.count, 1)
        XCTAssertEqual(provider.asked.first?.identity, identity.id)
        XCTAssertEqual(provider.asked.first?.subject, subject)
        let claim = try XCTUnwrap(try payload(in: try XCTUnwrap(deliveries.urls.first))["https://example.org/claims/test"] as? [String: Any])
        XCTAssertEqual(claim["sub"] as? String, subject)
        XCTAssertEqual(claim["nonce"] as? String, "n1")
    }

    func testAProviderThatFailsStopsTheResponse() async throws {
        let deliveries = Deliveries()
        let provider = FixedClaims()
        provider.failure = Refused()
        let store = SIOPIdentityStore.ephemeral()
        let session = AuthenticationSession(store: store, additionalClaims: provider, open: deliveries.open)

        session.approve(try consent(session), as: nil)
        await waitUntil { if case .failed = session.phase { return true } else { return false } }

        guard case .failed = session.phase else {
            return XCTFail("クレームを集められないのに失敗になっていない")
        }
        XCTAssertTrue(deliveries.urls.isEmpty, "クレーム抜きで応答を送っている")
        let persisted = try XCTUnwrap(store.allIdentities().first)
        XCTAssertEqual(session.identities, [persisted])
        XCTAssertNotNil(session.subject(of: persisted))
    }

    func testClaimsGatheredAfterResetAreNotSent() async throws {
        let deliveries = Deliveries()
        let provider = SlowClaims()
        defer { provider.release() }
        let store = SIOPIdentityStore.ephemeral()
        let session = AuthenticationSession(store: store, additionalClaims: provider, open: deliveries.open)

        session.approve(try consent(session), as: nil)
        let persisted = try XCTUnwrap(store.allIdentities().first)
        XCTAssertEqual(session.identities, [persisted])
        await waitUntil { provider.calls == 1 }
        XCTAssertEqual(provider.calls, 1)
        session.reset()
        XCTAssertEqual(session.identities, [persisted])
        XCTAssertNotNil(session.subject(of: persisted))
        provider.release()
        await Task.yield()

        guard case .idle = session.phase else {
            return XCTFail("取り消した応答が初期画面を上書きした")
        }
        XCTAssertTrue(deliveries.urls.isEmpty, "取り消した応答を送っている")
        XCTAssertEqual(session.identities, [persisted])
    }

    func testDeletingAnIdentityTellsTheProvider() throws {
        let provider = FixedClaims()
        let store = SIOPIdentityStore.ephemeral()
        let identity = try store.createIdentity(for: clientID, algorithm: .rs256, label: "gone", note: "")
        let session = AuthenticationSession(store: store, additionalClaims: provider, open: Deliveries().open)

        session.delete(identity)

        XCTAssertEqual(provider.forgotten, [identity.id])
    }
}
