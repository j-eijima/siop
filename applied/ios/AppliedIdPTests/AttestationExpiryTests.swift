import XCTest
@testable import SIOPAppliedIdP

final class AttestationExpiryTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_798_070_400) // 2026-12-24 UTC

    // Synthetic DER certificate envelope: only the validity fields are read.
    private func certificate(_ after: String, before: String = "261223000000Z") -> [UInt8] {
        func tlv(_ tag: UInt8, _ value: [UInt8]) -> [UInt8] { [tag, UInt8(value.count)] + value }
        let validity = tlv(0x30, [before, after].flatMap {
            tlv($0.count == 13 ? 0x17 : 0x18, Array($0.utf8))
        })
        return tlv(0x30, tlv(0x30, [0xa0, 3, 2, 1, 2, 2, 1, 1, 0x30, 0, 0x30, 0] + validity))
    }

    private func attestation(_ certs: [[UInt8]]) -> Data {
        var bytes: [UInt8] = [0xa1, 0x67]
        bytes += Array("attStmt".utf8)
        bytes += [0xa1, 0x63] + Array("x5c".utf8)
        bytes += [0x80 + UInt8(certs.count)]
        for cert in certs { bytes += [0x58, UInt8(cert.count)] + cert }
        return Data(bytes)
    }

    func testValidChainCanBeReused() {
        XCTAssertFalse(AttestationExpiry.needsRotation(attestation([certificate("261226000001Z"), certificate("20500101000000Z")]), now: now))
    }

    func testExpiredAndSafetyMarginIncludingBoundaryRotate() {
        for end in ["261223000000Z", "261224120000Z", "261225000000Z"] {
            XCTAssertTrue(AttestationExpiry.needsRotation(attestation([certificate(end)]), now: now), end)
        }
    }

    func testIntermediateExpiryAlsoRotates() {
        XCTAssertTrue(AttestationExpiry.needsRotation(attestation([certificate("261226000001Z"), certificate("261223000000Z")]), now: now))
    }

    func testNotYetValidAndMalformedDataRotate() {
        XCTAssertTrue(AttestationExpiry.needsRotation(attestation([certificate("261227000000Z", before: "261225000000Z")]), now: now))
        XCTAssertTrue(AttestationExpiry.needsRotation(attestation([]), now: now))
        XCTAssertTrue(AttestationExpiry.needsRotation(attestation([[0x30, 0xff]]), now: now))
        XCTAssertTrue(AttestationExpiry.needsRotation(Data([0xa1]), now: now))
    }
}
