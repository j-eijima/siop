import SIOPKit
import SwiftUI
import UIKit

/// Claims an app built on this one adds to every ID Token, beside the ones
/// Section 7.4 requires; Section 7.4 allows others. The pure app has none.
/// They are gathered before signing and signed inside the token, so they can
/// be bound to the identity and the response (docs/decisions/0018).
protocol AdditionalClaimsProvider {
    /// The claims for the response `identity` is about to sign for `request`,
    /// whose `sub` will be `subject`. Throwing stops the response.
    func claims(for request: AuthorizationRequest, identity: SIOPIdentity, subject: String) async throws -> [String: Any]
    /// What the consent screen shows for each claim before it exists.
    func preview(for request: AuthorizationRequest) -> [(name: String, value: String)]
    /// `identity` has been deleted; anything kept for it can go.
    func forget(_ identity: SIOPIdentity)
}

extension AdditionalClaimsProvider {
    func preview(for request: AuthorizationRequest) -> [(name: String, value: String)] { [] }
    func forget(_ identity: SIOPIdentity) {}
}

/// Drives one authentication request through consent to the response
/// delivered back to the RP (OpenID Connect Core 1.0 Section 7.3-7.4), and
/// keeps the identities the user answers as.
@MainActor
final class AuthenticationSession: ObservableObject {
    enum Phase {
        case idle
        case consent(AuthorizationRequest)
        /// Preparing the response or opening its redirect.
        case delivering(clientID: String)
        case sent(clientID: String, redirectURL: URL)
        case declined(clientID: String)
        /// The response was built but could not be delivered to the RP.
        case undeliverable(clientID: String, redirectURL: URL)
        case failed(String)
    }

    /// Shared with the key-per-RP version, so that the keys it made for each
    /// RP are found and taken over as identities.
    private static let tagPrefix = "jp.co.pendako.siop.key"

    @Published private(set) var phase: Phase = .idle
    /// Every identity on the device, in the order they are offered.
    @Published private(set) var identities: [SIOPIdentity] = []
    /// The public key of each identity whose key could be read. An identity
    /// missing from here is still listed, but cannot answer.
    @Published private(set) var publicKeys: [SIOPIdentity.ID: PublicJWK] = [:]
    /// An identity operation that failed, to be shown and then cleared.
    @Published var problem: String?

    private let store: SIOPIdentityStore
    private let openURL: (URL, @escaping (Bool) -> Void) -> Void
    /// Nil in the pure app, which signs only what Section 7.4 defines.
    let additionalClaims: AdditionalClaimsProvider?

    /// Opening a redirect completes asynchronously. Anything that moves on from
    /// the request in flight bumps this, so a completion that lands afterwards
    /// cannot overwrite whatever replaced it.
    private var requestGeneration = 0

    /// `open` delivers the response to the RP, reporting whether anything
    /// could handle the URL. Injected so the delivery race can be tested
    /// without a real redirect.
    init(
        store: SIOPIdentityStore? = nil,
        additionalClaims: AdditionalClaimsProvider? = nil,
        open: @escaping (URL, @escaping (Bool) -> Void) -> Void = { url, completion in
            UIApplication.shared.open(url, completionHandler: completion)
        }
    ) {
        openURL = open
        self.additionalClaims = additionalClaims
        // Always the Keychain, even when it cannot be read. Falling back to a
        // store in memory would answer an RP this device knows as a stranger,
        // with a key lost at the next launch. A store that cannot be read
        // stops each request instead, and says why (receive).
        self.store = store ?? .keychain(tagPrefix: Self.tagPrefix)
        refresh()
    }

    // MARK: - Identities

    /// The identities of `clientID`, in the order to offer them. Not all of
    /// them may answer a given request: `SIOPIdentity.canAnswer(_:)` says
    /// which sign the algorithm it registered.
    func identities(for clientID: String) -> [SIOPIdentity] {
        identities.filter { $0.clientID == clientID }
    }

    /// The identities that may answer `request`: the RP's, signing the
    /// algorithm it registered (docs/decisions/0017).
    func identities(answering request: AuthorizationRequest) -> [SIOPIdentity] {
        identities.filter { $0.canAnswer(request) }
    }

    func subject(of identity: SIOPIdentity) -> String? {
        publicKeys[identity.id]?.thumbprint()
    }

    /// Makes a key, so only ever at the user's explicit request. It signs
    /// `algorithm` for good, so this is the algorithm of the request the user
    /// is answering.
    @discardableResult
    func createIdentity(for clientID: String, algorithm: SigningAlgorithm, label: String, note: String) -> SIOPIdentity? {
        guard case let .consent(request) = phase,
              request.clientID == clientID,
              request.idTokenSigningAlgorithm == algorithm else { return nil }
        requestGeneration += 1
        let generation = requestGeneration
        phase = .delivering(clientID: clientID)
        // Creating an identity selects a candidate; it does not approve it.
        // Restore consent after this synchronous operation, unless superseded.
        defer {
            if generation == requestGeneration { phase = .consent(request) }
        }
        do {
            let created = try store.createIdentity(for: clientID, algorithm: algorithm, label: label, note: note)
            refresh()
            return created
        } catch {
            problem = String(localized: "Could not create the identity: \(Self.describe(error))")
            return nil
        }
    }

    func relabel(_ identity: SIOPIdentity, label: String, note: String) {
        let current = identities.first { $0.id == identity.id } ?? identity
        do {
            _ = try store.relabel(current, label: label, note: note)
            refresh()
        } catch {
            problem = String(localized: "Could not save: \(Self.describe(error))")
        }
    }

    func delete(_ identity: SIOPIdentity) {
        do {
            try store.delete(identity)
            additionalClaims?.forget(identity)
            refresh()
        } catch {
            problem = String(localized: "Could not delete: \(Self.describe(error))")
        }
    }

    private func refresh() {
        do {
            try reload()
        } catch {
            problem = String(localized: "Could not load identities: \(Self.describe(error))")
        }
    }

    /// Reads every identity and the public key behind each. An identity whose
    /// key cannot be read is kept without one, so it is shown as unusable.
    private func reload() throws {
        identities = try store.allIdentities()
        var keys: [SIOPIdentity.ID: PublicJWK] = [:]
        for identity in identities {
            keys[identity.id] = try? store.publicJWK(of: identity)
        }
        publicKeys = keys
    }

    // MARK: - Request handling

#if DEBUG
    /// Launch argument used by the UI tests to hand the app a request
    /// directly. `XCUIApplication.open(_:)` does not deliver the URL on every
    /// iOS version, and those tests are about the consent screen and the
    /// response, not about URL routing — `EndToEndRPTests` covers the real
    /// `openid:` route through Safari.
    static let requestLaunchArgument = "-siopRequestURL"

    func receiveLaunchRequestIfProvided() {
        let arguments = ProcessInfo.processInfo.arguments
        guard let flag = arguments.firstIndex(of: Self.requestLaunchArgument),
              arguments.index(after: flag) < arguments.endIndex,
              let url = URL(string: arguments[arguments.index(after: flag)])
        else { return }
        receive(url)
    }
#endif

    func receive(_ url: URL) {
        requestGeneration += 1
        let request: AuthorizationRequest
        do {
            request = try AuthorizationRequest(url: url)
        } catch {
            phase = .failed(Self.describe(error))
            return
        }
        do {
            // Takes over the key the key-per-RP version made for this RP, if
            // there is one, so it is offered. Creates no key: nobody has
            // answered anything yet.
            _ = try store.identities(for: request.clientID)
            try reload()
        } catch {
            // Fail closed. Carrying on would show an RP this device has
            // answered as a new one, and answering it would make a new key —
            // a different subject, and to the RP a different person.
            phase = .failed(String(localized: "Could not load identities: \(Self.describe(error))"))
            return
        }
        phase = .consent(request)
    }

    /// Signs as `identity`, or — when there is none to sign as — as a new
    /// identity for this RP, made now because the user has just said to
    /// answer (docs/decisions/0004). The new identity signs the algorithm the
    /// request registered, as any identity answering it must
    /// (docs/decisions/0017).
    func approve(_ request: AuthorizationRequest, as identity: SIOPIdentity?) {
        guard case let .consent(current) = phase, current == request else { return }
        requestGeneration += 1
        let generation = requestGeneration
        // Consume consent before creating a key or starting asynchronous work.
        phase = .delivering(clientID: request.clientID)
        if let identity, identity.clientID != request.clientID {
            // Two RPs answered by one identity would be handed one subject.
            phase = .failed(String(localized: "This identity answers only \(identity.clientID). It cannot answer another RP."))
            return
        }
        if let identity, identity.algorithm != request.idTokenSigningAlgorithm {
            // The RP said what it can verify. A token in another algorithm
            // would fail there, so it is not sent.
            phase = .failed(String(localized: "This identity signs \(identity.algorithm.rawValue), and this request asks for \(request.idTokenSigningAlgorithm.rawValue)."))
            return
        }
        if identity == nil, !identities(answering: request).isEmpty {
            // A new identity is made only when the RP has none that can
            // answer this request. One whose identity exists but cannot sign
            // right now gets no stand-in: that would answer as someone else.
            phase = .failed(String(localized: "This RP already has an identity, but its key cannot be read. No new one was made in its place."))
            return
        }
        let signer: SIOPIdentity
        let key: SIOPKeyProvider
        do {
            signer = try identity ?? store.createIdentity(for: request.clientID, algorithm: request.idTokenSigningAlgorithm)
            // Publish the durable identity even if preparing the response fails or is cancelled.
            if identity == nil { refresh() }
            key = try store.keyProvider(for: signer)
        } catch {
            phase = .failed(Self.describe(error))
            return
        }
        guard let additionalClaims else {
            sign(request, as: signer, with: key, adding: [:])
            return
        }
        // Claims are signed inside the token. Whatever replaces this operation
        // while they are gathered wins, including a reset or a new request.
        Task {
            let claims: [String: Any]
            do {
                let subject = try key.publicJWK().thumbprint()
                claims = try await additionalClaims.claims(for: request, identity: signer, subject: subject)
            } catch {
                guard generation == requestGeneration else { return }
                phase = .failed(Self.describe(error))
                return
            }
            guard generation == requestGeneration else { return }
            sign(request, as: signer, with: key, adding: claims)
        }
    }

    private func sign(_ request: AuthorizationRequest, as signer: SIOPIdentity, with key: SIOPKeyProvider, adding claims: [String: Any]) {
        do {
            let response = try SelfIssuedOP.respond(to: request, signingWith: key, additionalClaims: claims)
            _ = try? store.markUsed(signer)
            refresh()
            deliver(response.redirectURL, to: request.clientID) { clientID, url in
                .sent(clientID: clientID, redirectURL: url)
            }
        } catch {
            phase = .failed(Self.describe(error))
        }
    }

    /// Section 3.1.2.6: tell the RP the user declined rather than leaving it hanging.
    func decline(_ request: AuthorizationRequest) {
        guard case let .consent(current) = phase, current == request else { return }
        requestGeneration += 1
        phase = .delivering(clientID: request.clientID)
        do {
            let response = try AuthenticationErrorResponse(request: request)
            deliver(response.redirectURL, to: request.clientID) { clientID, _ in
                .declined(clientID: clientID)
            }
        } catch {
            phase = .failed(Self.describe(error))
        }
    }

    /// Hands the response to the RP, reporting the outcome rather than assuming
    /// one. A `client_id` may name any scheme (Section 7.2), including one no
    /// installed app handles, so the redirect can legitimately fail to open.
    private func deliver(
        _ redirectURL: URL,
        to clientID: String,
        onSuccess: @escaping (String, URL) -> Phase
    ) {
        let generation = requestGeneration
        // Leaving the consent screen up would let the buttons be pressed again
        // while the first response is still on its way.
        phase = .delivering(clientID: clientID)

        openURL(redirectURL) { [weak self] opened in
            guard let self, generation == self.requestGeneration else { return }
            self.phase = opened
                ? onSuccess(clientID, redirectURL)
                : .undeliverable(clientID: clientID, redirectURL: redirectURL)
        }
    }

    func reset() {
        requestGeneration += 1
        phase = .idle
    }

    // MARK: - Errors

    /// Shown to the user, so translated. The reasons SIOPKit gives are
    /// protocol detail — "nonce is required" — and stay as they are.
    private static func describe(_ error: Error) -> String {
        guard let error = error as? SIOPError else {
            return String(describing: error)
        }
        switch error {
        case let .invalidRequest(reason): return String(localized: "Invalid request: \(reason)")
        case let .unsupportedResponseType(type): return String(localized: "Unsupported response_type: \(type)")
        case .invalidScope: return String(localized: "scope does not include openid")
        case let .keyGenerationFailed(reason):
            return String(localized: "Key generation failed: \(reason ?? String(localized: "unknown"))")
        case let .signingFailed(reason):
            return String(localized: "Signing failed: \(reason ?? String(localized: "unknown"))")
        case .derParsingFailed: return String(localized: "Could not parse the key")
        case .invalidKey: return String(localized: "Could not read the key")
        case let .invalidToken(reason): return String(localized: "Invalid ID Token: \(reason)")
        case let .keyStore(status): return String(localized: "Keychain unavailable (OSStatus \(Int(status)))")
        case .unreadableRecord: return String(localized: "An identity record on this device cannot be read")
        case let .algorithmMismatch(requested, key):
            return String(localized: "The key signs \(key.rawValue), and the request asks for \(requested.rawValue)")
        case let .reservedClaim(name):
            return String(localized: "A claim the ID Token sets itself cannot be replaced: \(name)")
        }
    }
}
