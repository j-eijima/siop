import DeviceCheck
import SIOPKit
import XCTest
@testable import SIOPAppliedIdP

/// Makes a real App Attest attestation and assertion and prints the issued ID
/// Token, so the RP's verifier can be run against Apple's own output
/// (applied/rp/test/fixtures/apple-appattest-device.json). App Attest exists
/// only on a device; on a simulator this test skips.
final class AppAttestDeviceTests: XCTestCase {
    func testIssuesAnAttestedTokenOnADevice() async throws {
        try XCTSkipUnless(DCAppAttestService.shared.isSupported, "App Attest needs a real device")

        let aud = "https://rp.example.com/clip/callback"
        let nonce = "n-0S6_WzA2Mj"
        let registration = #"{"id_token_signed_response_alg":"ES256"}"#
        var components = URLComponents(string: "openid://")!
        components.queryItems = [
            URLQueryItem(name: "response_type", value: "id_token"),
            URLQueryItem(name: "scope", value: "openid"),
            URLQueryItem(name: "client_id", value: aud),
            URLQueryItem(name: "nonce", value: nonce),
            URLQueryItem(name: "registration", value: registration),
        ]
        let request = try AuthorizationRequest(url: components.url!)

        let store = SIOPIdentityStore.ephemeral()
        let identity = try store.createIdentity(for: aud, algorithm: .es256)
        let key = try store.keyProvider(for: identity)
        let subject = try key.publicJWK().thumbprint()

        let provider = AppAttestClaims()
        defer { provider.forget(identity) }
        let claims = try await provider.claims(for: request, identity: identity, subject: subject)
        let response = try SelfIssuedOP.respond(to: request, signingWith: key, additionalClaims: claims)

        let fixture: [String: Any] = [
            "id_token": response.idToken,
            "sub": subject,
            "aud": aud,
            "nonce": nonce,
            "note": "Issued by SIOPAppliedIdPTests on \(UIDevice.current.model), iOS \(UIDevice.current.systemVersion), App Attest development environment.",
        ]
        let data = try JSONSerialization.data(withJSONObject: fixture, options: [.sortedKeys])
        let text = String(decoding: data, as: UTF8.self)
        // Printed in pieces between markers, because the test log is the only
        // channel back from the device that needs nothing installed.
        print("SIOP_FIXTURE_BEGIN")
        stride(from: 0, to: text.count, by: 500).forEach { start in
            let lower = text.index(text.startIndex, offsetBy: start)
            let upper = text.index(lower, offsetBy: min(500, text.count - start))
            print("SIOP_FIXTURE_PART \(text[lower..<upper])")
        }
        print("SIOP_FIXTURE_END")
        add(XCTAttachment(string: text))
    }
}
