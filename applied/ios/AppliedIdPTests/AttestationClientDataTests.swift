import XCTest
@testable import SIOPAppliedIdP

/// The shared test vector: every implementation of the claim must agree on
/// these (applied/README.md).
final class AttestationClientDataTests: XCTestCase {
    private let aud = "https://rp.example.com/clip/callback"
    private let sub = "NzbLsXh8uDCcd-6MNwXF4W_7noWXFZAfHkxZsRGC9Xs"
    private let nonce = "n-0S6_WzA2Mj"

    private func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    func testTheAttestationClientDataHashMatchesTheVector() {
        XCTAssertEqual(
            hex(AttestationClaim.attestationClientDataHash(aud: aud, sub: sub)),
            "898f3a6d1d32980fafb60f6fd498b2421679ff61b8d5d6f01a91c6bda3be8d4c"
        )
    }

    func testTheAssertionClientDataHashMatchesTheVector() {
        XCTAssertEqual(
            hex(AttestationClaim.assertionClientDataHash(aud: aud, sub: sub, nonce: nonce)),
            "b030305b63de2e4549fa186267d18e136c4f9be0f891cc9f9713bd18eaa51b4f"
        )
    }

    func testTheClaimHasTheContractsMembers() {
        let value = AttestationClaim.value(keyID: "a2V5", attestation: Data([0xfb, 0xff]), assertion: Data([0xfe]))
        XCTAssertEqual(AttestationClaim.name, "https://github.com/j-eijima/siop/claims/attestation")
        XCTAssertEqual(Set(value.keys), ["fmt", "key_id", "attestation", "assertion"])
        XCTAssertEqual(value["fmt"] as? String, "apple-appattest")
        XCTAssertEqual(value["key_id"] as? String, "a2V5")
        XCTAssertEqual(value["attestation"] as? String, "-_8")
        XCTAssertEqual(value["assertion"] as? String, "_g")
    }

    func testAStoredKeyRoundTripsAndIsForgotten() throws {
        let store = AttestedKeyStore(service: "jp.co.pendako.siop.applied.appattest.tests")
        let id = UUID().uuidString
        let key = AttestedKey(keyID: "a2V5", attestation: Data([1, 2, 3]))
        XCTAssertNil(try store.key(identityID: id))
        try store.save(key, identityID: id)
        XCTAssertEqual(try store.key(identityID: id), key)
        try store.remove(identityID: id)
        XCTAssertNil(try store.key(identityID: id))
    }
}
