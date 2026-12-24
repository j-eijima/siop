import CryptoKit
import Security
import XCTest
@testable import SIOPKit

final class Base64URLTests: XCTestCase {
    func testEncodeUsesURLSafeAlphabetWithoutPadding() {
        // base64: "+/++AA==" -> base64url: "-_--AA"
        XCTAssertEqual(Base64URL.encode(Data([251, 255, 190, 0])), "-_--AA")
    }

    func testDecodeRestoresPadding() {
        XCTAssertEqual(Base64URL.decode("-_--AA"), Data([251, 255, 190, 0]))
    }
}

final class ThumbprintTests: XCTestCase {
    // Test vector from RFC 7638 Section 3.1.
    func testRFC7638ExampleThumbprint() {
        let jwk = PublicJWK.rsa(
            n: "0vx7agoebGcQSuuPiLJXZptN9nndrQmbXEps2aiAFbWhM78LhWx4cbbfAAtVT86zwu1RK7aPFFxuhDR1L6tSoc_BJECPebWKRXjBZCiFV4n3oknjhMstn64tZ_2W-5JsGY4Hc5n9yBXArwl93lqt7_RN5w6Cf0h4QyQ5v-65YGjQR0_FDW2QvzqY368QQMicAtaSqzs8KJZgnYb9c7d0zgdAZHzu6qMQvRL5hajrn1n91CbOpbISD08qNLyrdkt-bFTWhAI4vMQFh6WeZu0fM4lFd2NcRwr3XPksINHaQ-G_xBniIqbw0Ls1jF44-csFCur-kEgU8awapJzKnqDKgw",
            e: "AQAB"
        )
        XCTAssertEqual(jwk.thumbprint(), "NzbLsXh8uDCcd-6MNwXF4W_7noWXFZAfHkxZsRGC9Xs")
    }

    /// The EC key of RFC 7517 Appendix A.1. RFC 7638 gives no EC example; the
    /// expected value was computed independently (Python's hashlib over the
    /// members crv, kty, x, y in that order) and matches the value other
    /// JOSE libraries publish for this key.
    func testECThumbprintHashesCrvKtyXYInOrder() {
        let jwk = PublicJWK.ec(
            x: "MKBCTNIcKUSDii11ySs3526iDZ8AiTo7Tu6KPAqv7D4",
            y: "4Etl6SRW2YiLUrN5vfvVHuhp7x8PxltmWWlbbM4IFyM"
        )
        XCTAssertEqual(
            jwk.canonicalJSON,
            #"{"crv":"P-256","kty":"EC","x":"MKBCTNIcKUSDii11ySs3526iDZ8AiTo7Tu6KPAqv7D4","y":"4Etl6SRW2YiLUrN5vfvVHuhp7x8PxltmWWlbbM4IFyM"}"#
        )
        XCTAssertEqual(jwk.thumbprint(), "cn-I_WNMClehiVp51i_0VpOENW1upEerA8sEam5hn-s")
    }

    /// sub_jwk is read back by type, and a curve other than P-256 is not a
    /// key ES256 can use.
    func testSubJWKIsReadByType() {
        XCTAssertEqual(PublicJWK(jsonObject: ["kty": "RSA", "n": "n", "e": "AQAB"]), .rsa(n: "n", e: "AQAB"))
        XCTAssertEqual(PublicJWK(jsonObject: ["kty": "EC", "crv": "P-256", "x": "x", "y": "y"]), .ec(x: "x", y: "y"))
        XCTAssertNil(PublicJWK(jsonObject: ["kty": "EC", "crv": "P-384", "x": "x", "y": "y"]))
        XCTAssertNil(PublicJWK(jsonObject: ["kty": "OKP", "crv": "Ed25519", "x": "x"]))
    }
}

final class AuthorizationRequestTests: XCTestCase {
    func testParsesValidRequest() throws {
        let url = URL(string: "openid://?response_type=id_token&client_id=https%3A%2F%2Fclient.example.org%2Fcb&scope=openid%20profile&state=af0ifjsldkj&nonce=n-0S6_WzA2Mj")!
        let request = try AuthorizationRequest(url: url)
        XCTAssertEqual(request.responseType, "id_token")
        XCTAssertEqual(request.scope, ["openid", "profile"])
        XCTAssertEqual(request.clientID, "https://client.example.org/cb")
        XCTAssertEqual(request.nonce, "n-0S6_WzA2Mj")
        XCTAssertEqual(request.state, "af0ifjsldkj")
    }

    func testRejectsScopeWithoutOpenID() {
        let url = URL(string: "openid://?response_type=id_token&client_id=https%3A%2F%2Fc.example%2Fcb&scope=profile&nonce=n1")!
        XCTAssertThrowsError(try AuthorizationRequest(url: url)) { error in
            XCTAssertEqual(error as? SIOPError, .invalidScope)
        }
    }

    func testRejectsUnsupportedResponseType() {
        let url = URL(string: "openid://?response_type=code&client_id=https%3A%2F%2Fc.example%2Fcb&scope=openid&nonce=n1")!
        XCTAssertThrowsError(try AuthorizationRequest(url: url)) { error in
            XCTAssertEqual(error as? SIOPError, .unsupportedResponseType("code"))
        }
    }

    func testRejectsMissingNonce() {
        let url = URL(string: "openid://?response_type=id_token&client_id=https%3A%2F%2Fc.example%2Fcb&scope=openid")!
        XCTAssertThrowsError(try AuthorizationRequest(url: url))
    }

    func testRejectsMissingClientID() {
        let url = URL(string: "openid://?response_type=id_token&scope=openid&nonce=n1")!
        XCTAssertThrowsError(try AuthorizationRequest(url: url))
    }

    func testRejectsMismatchedRedirectURI() {
        let url = URL(string: "openid://?response_type=id_token&client_id=https%3A%2F%2Fc.example%2Fcb&redirect_uri=https%3A%2F%2Fevil.example%2Fcb&scope=openid&nonce=n1")!
        XCTAssertThrowsError(try AuthorizationRequest(url: url))
    }

    private func request(registration: String?) throws -> AuthorizationRequest {
        var url = "openid://?response_type=id_token&client_id=https%3A%2F%2Fc.example%2Fcb&scope=openid&nonce=n1"
        if let registration {
            url += "&registration=" + registration.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
        }
        return try AuthorizationRequest(url: URL(string: url)!)
    }

    /// Section 7.5: RS256 is the default, and what an RP gets that registers
    /// nothing — or registers metadata without naming an algorithm.
    func testWithoutARegisteredAlgorithmTheResponseIsRS256() throws {
        XCTAssertEqual(try request(registration: nil).idTokenSigningAlgorithm, .rs256)
        XCTAssertEqual(try request(registration: #"{"client_name":"x"}"#).idTokenSigningAlgorithm, .rs256)
        XCTAssertEqual(try request(registration: #"{"id_token_signed_response_alg":"RS256"}"#).idTokenSigningAlgorithm, .rs256)
    }

    func testRegisteringES256AsksForES256() throws {
        XCTAssertEqual(try request(registration: #"{"id_token_signed_response_alg":"ES256"}"#).idTokenSigningAlgorithm, .es256)
    }

    /// Answering an algorithm the RP did not ask for would hand it a token it
    /// said it cannot verify, so the request is refused instead.
    func testAnyOtherAlgorithmMakesTheRequestInvalid() {
        for registration in [#"{"id_token_signed_response_alg":"HS256"}"#, #"{"id_token_signed_response_alg":"none"}"#, #"{"id_token_signed_response_alg":256}"#] {
            XCTAssertThrowsError(try request(registration: registration), registration) { error in
                guard case .invalidRequest = error as? SIOPError else {
                    return XCTFail("invalid_request になっていない: \(error)")
                }
            }
        }
    }

    func testARegistrationThatIsNotAJSONObjectMakesTheRequestInvalid() {
        for registration in ["not json", #"["ES256"]"#, #""ES256""#, ""] {
            XCTAssertThrowsError(try request(registration: registration), registration) { error in
                XCTAssertEqual(error as? SIOPError, .invalidRequest("registration must be a JSON object"))
            }
        }
    }
}

final class KeyAndDERTests: XCTestCase {
    func testJWKRoundTripThroughDER() throws {
        let provider = try SecKeyProvider.generate()
        let jwk = try provider.publicJWK()
        guard case let .rsa(_, e) = jwk else { return XCTFail("RSA の JWK になっていない") }
        XCTAssertEqual(e, "AQAB")
        XCTAssertEqual(provider.algorithm, .rs256)

        let message = Data("hello".utf8)
        let signature = try provider.sign(message)
        var error: Unmanaged<CFError>?
        XCTAssertTrue(SecKeyVerifySignature(
            try jwk.secKey(), .rsaSignatureMessagePKCS1v15SHA256,
            message as CFData, signature as CFData, &error
        ))
    }

    /// The JWK of a P-256 key is its uncompressed point split in two, and
    /// turning it back into a key must give the same key.
    func testECJWKRoundTripsThroughThePoint() throws {
        let provider = try SecKeyProvider.generate(.es256)
        XCTAssertEqual(provider.algorithm, .es256)
        let jwk = try provider.publicJWK()
        guard case let .ec(x, y) = jwk else { return XCTFail("EC の JWK になっていない") }
        XCTAssertEqual(Base64URL.decode(x)?.count, 32)
        XCTAssertEqual(Base64URL.decode(y)?.count, 32)
        XCTAssertEqual(
            SecKeyCopyExternalRepresentation(try jwk.secKey(), nil) as Data?,
            SecKeyCopyExternalRepresentation(provider.publicKey, nil) as Data?
        )
    }

    /// RFC 7518 Section 3.4: an ES256 signature is r ‖ s, 64 bytes, not the
    /// DER the Security framework produces. Checked with CryptoKit, which
    /// takes the raw form directly, rather than with the code under test.
    func testAnES256SignatureIsSixtyFourBytesOfRAndS() throws {
        let provider = try SecKeyProvider.generate(.es256)
        let message = Data("hello".utf8)
        let signature = try provider.sign(message)
        XCTAssertEqual(signature.count, 64)

        let external = try XCTUnwrap(SecKeyCopyExternalRepresentation(provider.publicKey, nil) as Data?)
        let publicKey = try P256.Signing.PublicKey(x963Representation: external)
        XCTAssertTrue(publicKey.isValidSignature(try P256.Signing.ECDSASignature(rawRepresentation: signature), for: message))
    }
}

final class PairwiseSubjectTests: XCTestCase {
    private let store = EphemeralKeyStore()

    private func request(clientID: String) throws -> AuthorizationRequest {
        let encoded = clientID.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
        return try AuthorizationRequest(
            url: URL(string: "openid://?response_type=id_token&scope=openid&nonce=n1&client_id=\(encoded)")!
        )
    }

    /// The advertised subject type is pairwise, so two RPs must not be handed
    /// the same identifier — otherwise they can discover they share a user.
    func testDifferentRPsGetDifferentSubjects() throws {
        let first = try store.subject(for: "https://one.example/cb")
        let second = try store.subject(for: "https://two.example/cb")
        XCTAssertNotEqual(first, second)
    }

    /// ...while the same RP must recognise the user on the way back.
    func testTheSameRPGetsTheSameSubjectEveryTime() throws {
        let first = try store.subject(for: "https://one.example/cb")
        let again = try store.subject(for: "https://one.example/cb")
        XCTAssertEqual(first, again)
    }

    func testTheTokenCarriesTheSubjectForItsOwnRP() throws {
        let op = SelfIssuedOP(keyStore: store)
        for clientID in ["https://one.example/cb", "https://two.example/cb"] {
            let response = try op.respond(to: try request(clientID: clientID))
            let payload = try SelfIssuedIDTokenValidator.validate(
                idToken: response.idToken,
                expectedAudience: clientID,
                expectedNonce: "n1"
            )
            XCTAssertEqual(payload["sub"] as? String, try op.subject(for: clientID))
        }
    }

    /// The Keychain tag has to be derived from the client_id, or the keys would
    /// collide and the subjects with them.
    func testKeychainTagsDifferPerRP() {
        let one = KeychainKeyStore.tag(prefix: "test", clientID: "https://one.example/cb")
        let two = KeychainKeyStore.tag(prefix: "test", clientID: "https://two.example/cb")
        XCTAssertNotEqual(one, two)
        XCTAssertEqual(one, KeychainKeyStore.tag(prefix: "test", clientID: "https://one.example/cb"))
        XCTAssertTrue(one.hasPrefix("test."))
    }
}

final class SelfIssuedOPTests: XCTestCase {
    private static let keyStore = EphemeralKeyStore()

    private var requestURL: URL {
        URL(string: "openid://?response_type=id_token&client_id=https%3A%2F%2Fclient.example.org%2Fcb&scope=openid%20profile&state=af0ifjsldkj&nonce=n-0S6_WzA2Mj")!
    }

    func testIssuesValidatableIDToken() throws {
        let op = SelfIssuedOP(keyStore: Self.keyStore)
        let response = try op.handle(url: requestURL)

        XCTAssertEqual(response.state, "af0ifjsldkj")
        XCTAssertTrue(response.redirectURL.absoluteString.hasPrefix("https://client.example.org/cb#id_token="))
        XCTAssertTrue(response.redirectURL.absoluteString.hasSuffix("&state=af0ifjsldkj"))

        let payload = try SelfIssuedIDTokenValidator.validate(
            idToken: response.idToken,
            expectedAudience: "https://client.example.org/cb",
            expectedNonce: "n-0S6_WzA2Mj"
        )
        XCTAssertEqual(payload["iss"] as? String, "https://self-issued.me")
        XCTAssertEqual(payload["aud"] as? String, "https://client.example.org/cb")
    }

    func testSubEqualsSubJWKThumbprint() throws {
        let op = SelfIssuedOP(keyStore: Self.keyStore)
        let response = try op.handle(url: requestURL)
        let (_, payload, _, _) = try JWS.decode(response.idToken)
        let subJWK = try XCTUnwrap(payload["sub_jwk"] as? [String: Any])
        let jwk = try XCTUnwrap(PublicJWK(jsonObject: subJWK))
        XCTAssertEqual(payload["sub"] as? String, jwk.thumbprint())
        XCTAssertEqual(jwk.thumbprint(), try Self.keyStore.subject(for: "https://client.example.org/cb"))
    }

    func testTamperedPayloadFailsSignatureCheck() throws {
        let op = SelfIssuedOP(keyStore: Self.keyStore)
        let response = try op.handle(url: requestURL)

        var parts = response.idToken.components(separatedBy: ".")
        let payloadData = try XCTUnwrap(Base64URL.decode(parts[1]))
        var payload = try XCTUnwrap(JSONSerialization.jsonObject(with: payloadData) as? [String: Any])
        payload["aud"] = "https://attacker.example/cb"
        parts[1] = Base64URL.encode(try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]))
        let tampered = parts.joined(separator: ".")

        XCTAssertThrowsError(try SelfIssuedIDTokenValidator.validate(
            idToken: tampered,
            expectedAudience: "https://attacker.example/cb"
        )) { error in
            XCTAssertEqual(error as? SIOPError, .invalidToken("signature verification failed"))
        }
    }

    func testExpiredTokenFailsValidation() throws {
        let op = SelfIssuedOP(keyStore: Self.keyStore)
        let response = try op.handle(url: requestURL, now: Date(timeIntervalSinceNow: -3600))
        XCTAssertThrowsError(try SelfIssuedIDTokenValidator.validate(
            idToken: response.idToken,
            expectedAudience: "https://client.example.org/cb"
        )) { error in
            XCTAssertEqual(error as? SIOPError, .invalidToken("token expired"))
        }
    }
}

/// Claims beyond Section 7.4's, which Section 7.4 allows and an applied
/// example adds (docs/decisions/0018).
final class AdditionalClaimsTests: XCTestCase {
    private let clientID = "https://client.example.org/cb"

    private func request() throws -> AuthorizationRequest {
        try AuthorizationRequest(url: URL(string: "openid://?response_type=id_token&client_id=https%3A%2F%2Fclient.example.org%2Fcb&scope=openid&nonce=n1")!)
    }

    func testAnAdditionalClaimIsSignedIntoTheToken() throws {
        let key = try SecKeyProvider.generate(.rs256)
        let extra: [String: Any] = ["https://example.org/claims/x": ["fmt": "test", "n": 1]]
        let response = try SelfIssuedOP.respond(to: try request(), signingWith: key, additionalClaims: extra)

        let payload = try SelfIssuedIDTokenValidator.validate(
            idToken: response.idToken, expectedAudience: clientID, expectedNonce: "n1"
        )
        let claim = try XCTUnwrap(payload["https://example.org/claims/x"] as? [String: Any])
        XCTAssertEqual(claim["fmt"] as? String, "test")
        XCTAssertEqual(claim["n"] as? Int, 1)
        XCTAssertEqual(payload["sub"] as? String, try key.publicJWK().thumbprint())
    }

    func testWithoutAdditionalClaimsTheTokenHasOnlyItsOwn() throws {
        let key = try SecKeyProvider.generate(.rs256)
        let token = try SelfIssuedIDToken.issue(for: try request(), key: key)
        let (_, payload, _, _) = try JWS.decode(token)
        XCTAssertEqual(Set(payload.keys), SelfIssuedIDToken.reservedClaims)
    }

    func testNoClaimTheTokenSetsItselfCanBeReplaced() throws {
        let key = try SecKeyProvider.generate(.rs256)
        for name in ["iss", "sub", "sub_jwk", "aud", "nonce", "iat", "exp"] {
            XCTAssertThrowsError(
                try SelfIssuedIDToken.issue(for: try request(), key: key, additionalClaims: [name: "x"]),
                name
            ) { error in
                XCTAssertEqual(error as? SIOPError, .reservedClaim(name))
            }
        }
    }

    func testARefusedClaimRefusesTheWholeResponse() throws {
        let key = try SecKeyProvider.generate(.rs256)
        XCTAssertThrowsError(try SelfIssuedOP.respond(
            to: try request(), signingWith: key, additionalClaims: ["ok": 1, "sub": "someone-else"]
        )) { error in
            XCTAssertEqual(error as? SIOPError, .reservedClaim("sub"))
        }
    }
}

/// ES256, for an RP that registers it (docs/decisions/0017).
final class ES256Tests: XCTestCase {
    private let clientID = "https://client.example.org/cb"

    private func request(algorithm: String? = "ES256") throws -> AuthorizationRequest {
        var url = "openid://?response_type=id_token&client_id=https%3A%2F%2Fclient.example.org%2Fcb&scope=openid&nonce=n1"
        if let algorithm {
            url += "&registration=%7B%22id_token_signed_response_alg%22%3A%22\(algorithm)%22%7D"
        }
        return try AuthorizationRequest(url: URL(string: url)!)
    }

    func testAnES256TokenIsIssuedAndValidates() throws {
        let op = SelfIssuedOP(keyStore: EphemeralKeyStore())
        let response = try op.respond(to: try request())

        let (header, payload, signature, _) = try JWS.decode(response.idToken)
        XCTAssertEqual(header["alg"] as? String, "ES256")
        XCTAssertEqual(signature.count, 64)
        let subJWK = try XCTUnwrap(payload["sub_jwk"] as? [String: String])
        XCTAssertEqual(Set(subJWK.keys), ["crv", "kty", "x", "y"])
        XCTAssertEqual(subJWK["crv"], "P-256")
        XCTAssertEqual(subJWK["kty"], "EC")

        let validated = try SelfIssuedIDTokenValidator.validate(
            idToken: response.idToken,
            expectedAudience: clientID,
            expectedNonce: "n1",
            expectedAlgorithm: .es256
        )
        XCTAssertEqual(validated["sub"] as? String, try op.subject(for: clientID, algorithm: .es256))
    }

    /// The signature is checked with CryptoKit straight from sub_jwk, not with
    /// the validator, so that a validator wrong in the same way as the signer
    /// cannot pass it.
    func testAnES256TokenVerifiesWithAnIndependentVerifier() throws {
        let response = try SelfIssuedOP(keyStore: EphemeralKeyStore()).respond(to: try request())
        let (_, payload, signature, signingInput) = try JWS.decode(response.idToken)
        let subJWK = try XCTUnwrap(payload["sub_jwk"] as? [String: String])
        let point = Data([0x04])
            + (try XCTUnwrap(Base64URL.decode(try XCTUnwrap(subJWK["x"]))))
            + (try XCTUnwrap(Base64URL.decode(try XCTUnwrap(subJWK["y"]))))
        let key = try P256.Signing.PublicKey(x963Representation: point)
        XCTAssertTrue(key.isValidSignature(try P256.Signing.ECDSASignature(rawRepresentation: signature), for: signingInput))
    }

    /// The RP verifies the algorithm it registered. A token in the other one
    /// is refused, whichever way round.
    func testAValidatorRefusesTheAlgorithmItDidNotRegister() throws {
        let store = EphemeralKeyStore()
        let es256 = try SelfIssuedOP(keyStore: store).respond(to: try request()).idToken
        let rs256 = try SelfIssuedOP(keyStore: store).respond(to: try request(algorithm: nil)).idToken

        XCTAssertThrowsError(try SelfIssuedIDTokenValidator.validate(idToken: es256, expectedAudience: clientID)) { error in
            XCTAssertEqual(error as? SIOPError, .invalidToken("alg must be RS256"))
        }
        XCTAssertThrowsError(try SelfIssuedIDTokenValidator.validate(idToken: rs256, expectedAudience: clientID, expectedAlgorithm: .es256)) { error in
            XCTAssertEqual(error as? SIOPError, .invalidToken("alg must be ES256"))
        }
    }

    /// A header that claims ES256 over an RSA sub_jwk is not taken on its word.
    func testAnES256HeaderOverAnRSAKeyIsRefused() throws {
        let rs256 = try SelfIssuedOP(keyStore: EphemeralKeyStore()).respond(to: try request(algorithm: nil)).idToken
        var parts = rs256.components(separatedBy: ".")
        parts[0] = Base64URL.encode(Data(#"{"alg":"ES256","typ":"JWT"}"#.utf8))
        XCTAssertThrowsError(try SelfIssuedIDTokenValidator.validate(
            idToken: parts.joined(separator: "."), expectedAudience: clientID, expectedAlgorithm: .es256
        )) { error in
            XCTAssertEqual(error as? SIOPError, .invalidToken("sub_jwk missing or not an EC P-256 key"))
        }
    }

    func testATamperedES256TokenFailsTheSignatureCheck() throws {
        let token = try SelfIssuedOP(keyStore: EphemeralKeyStore()).respond(to: try request()).idToken
        var parts = token.components(separatedBy: ".")
        var signature = try XCTUnwrap(Base64URL.decode(parts[2]))
        signature[10] ^= 0x01
        parts[2] = Base64URL.encode(signature)
        XCTAssertThrowsError(try SelfIssuedIDTokenValidator.validate(
            idToken: parts.joined(separator: "."), expectedAudience: clientID, expectedAlgorithm: .es256
        )) { error in
            XCTAssertEqual(error as? SIOPError, .invalidToken("signature verification failed"))
        }
    }

    /// A DER signature where r ‖ s belongs is not accepted, even though it
    /// would verify once converted.
    func testADERSignatureIsRefused() throws {
        let token = try SelfIssuedOP(keyStore: EphemeralKeyStore()).respond(to: try request()).idToken
        var parts = token.components(separatedBy: ".")
        parts[2] = Base64URL.encode(try ECDSASignature.der(fromRaw: try XCTUnwrap(Base64URL.decode(parts[2]))))
        XCTAssertThrowsError(try SelfIssuedIDTokenValidator.validate(
            idToken: parts.joined(separator: "."), expectedAudience: clientID, expectedAlgorithm: .es256
        )) { error in
            XCTAssertEqual(error as? SIOPError, .invalidToken("ES256 signature must be 64 bytes"))
        }
    }

    /// A key signs one algorithm. Issuing with the wrong one is refused
    /// before anything is signed.
    func testAKeyIsNeverUsedForAnotherAlgorithm() throws {
        let rsa = try SecKeyProvider.generate(.rs256)
        XCTAssertThrowsError(try SelfIssuedOP.respond(to: try request(), signingWith: rsa)) { error in
            XCTAssertEqual(error as? SIOPError, .algorithmMismatch(requested: .es256, key: .rs256))
        }
        let ec = try SecKeyProvider.generate(.es256)
        XCTAssertThrowsError(try SelfIssuedOP.respond(to: try request(algorithm: nil), signingWith: ec)) { error in
            XCTAssertEqual(error as? SIOPError, .algorithmMismatch(requested: .rs256, key: .es256))
        }
    }

    /// RS256 and ES256 keys for one RP are different keys, and so different
    /// subjects.
    func testTheTwoAlgorithmsPresentDifferentSubjects() throws {
        let store = EphemeralKeyStore()
        XCTAssertNotEqual(try store.subject(for: clientID, algorithm: .rs256), try store.subject(for: clientID, algorithm: .es256))
        XCTAssertEqual(try store.subject(for: clientID, algorithm: .es256), try store.subject(for: clientID, algorithm: .es256))
    }

    /// Keys made before ES256 keep their tag, so the key-per-RP keys are
    /// still found.
    func testTheRS256KeyPerRPTagIsUnchanged() {
        let rs256 = KeychainKeyStore.tag(prefix: "test", clientID: clientID, algorithm: .rs256)
        XCTAssertEqual(rs256, KeychainKeyStore.tag(prefix: "test", clientID: clientID))
        XCTAssertNotEqual(rs256, KeychainKeyStore.tag(prefix: "test", clientID: clientID, algorithm: .es256))
    }
}

final class ErrorResponseTests: XCTestCase {
    private var request: AuthorizationRequest {
        get throws {
            try AuthorizationRequest(url: URL(string: "openid://?response_type=id_token&client_id=https%3A%2F%2Fclient.example.org%2Fcb&scope=openid&state=a%20b&nonce=n1")!)
        }
    }

    func testDeniedRequestBuildsErrorRedirect() throws {
        let response = try AuthenticationErrorResponse(request: try request)
        XCTAssertEqual(
            response.redirectURL.absoluteString,
            "https://client.example.org/cb#error=access_denied&state=a%20b"
        )
    }

    func testErrorDescriptionIsEncoded() throws {
        let response = try AuthenticationErrorResponse(
            error: "invalid_request",
            errorDescription: "nonce is required",
            request: try request
        )
        XCTAssertEqual(
            response.redirectURL.absoluteString,
            "https://client.example.org/cb#error=invalid_request&error_description=nonce%20is%20required&state=a%20b"
        )
    }
}

final class MetadataTests: XCTestCase {
    /// Advertising a capability that is not implemented sends RPs down a path
    /// that always fails, so the two are held together here.
    func testAdvertisesOnlyWhatIsImplemented() {
        let configuration = SelfIssuedMetadata.configuration

        XCTAssertEqual(configuration["issuer"] as? String, SelfIssuedIDToken.issuer)
        XCTAssertEqual(configuration["authorization_endpoint"] as? String, "openid:")
        XCTAssertEqual(configuration["response_types_supported"] as? [String], ["id_token"])
        XCTAssertEqual(configuration["id_token_signing_alg_values_supported"] as? [String], ["RS256", "ES256"])

        // request / request_uri are not handled. request_uri_parameter_supported
        // defaults to true when omitted, so it has to be present and false.
        XCTAssertNil(configuration["request_object_signing_alg_values_supported"])
        XCTAssertEqual(configuration["request_parameter_supported"] as? Bool, false)
        XCTAssertEqual(configuration["request_uri_parameter_supported"] as? Bool, false)
    }
}

final class IdentityStoreTests: XCTestCase {
    private let one = "https://one.example/cb"
    private let two = "https://two.example/cb"

    /// Counts key generations, so that "creates no key" is asserted rather
    /// than assumed.
    private final class CountingKeys: SIOPIdentityKeys {
        let base = InMemoryIdentityKeys()
        private(set) var created = 0

        func key(tag: String) throws -> SIOPKeyProvider? { try base.key(tag: tag) }
        func createKey(tag: String, algorithm: SigningAlgorithm) throws -> SIOPKeyProvider {
            created += 1
            return try base.createKey(tag: tag, algorithm: algorithm)
        }
        func removeKey(tag: String) throws { try base.removeKey(tag: tag) }
    }

    /// An identity answers one RP. Offering it to another would let the two
    /// discover they share a user.
    func testAnRPIsOfferedOnlyItsOwnIdentities() throws {
        let store = SIOPIdentityStore.ephemeral()
        let mine = try store.createIdentity(for: one, algorithm: .rs256, label: "a")
        _ = try store.createIdentity(for: two, algorithm: .rs256, label: "b")
        XCTAssertEqual(try store.identities(for: one).map(\.id), [mine.id])
    }

    func testSeveralIdentitiesForOneRPPresentDifferentSubjects() throws {
        let store = SIOPIdentityStore.ephemeral()
        let personal = try store.createIdentity(for: one, algorithm: .rs256, label: "personal")
        let testing = try store.createIdentity(for: one, algorithm: .rs256, label: "testing")
        XCTAssertNotEqual(
            try store.publicJWK(of: personal).thumbprint(),
            try store.publicJWK(of: testing).thumbprint()
        )
    }

    func testRelabellingChangesTheNamesAndNotTheSubject() throws {
        let store = SIOPIdentityStore.ephemeral()
        let identity = try store.createIdentity(for: one, algorithm: .rs256, label: "before", note: "")
        let subject = try store.publicJWK(of: identity).thumbprint()

        let renamed = try store.relabel(identity, label: "after", note: "note")

        XCTAssertEqual(renamed.label, "after")
        XCTAssertEqual(renamed.note, "note")
        XCTAssertEqual(try store.publicJWK(of: renamed).thumbprint(), subject)
    }

    func testDeletingRemovesTheKeyAsWellAsTheRecord() throws {
        let store = SIOPIdentityStore.ephemeral()
        let identity = try store.createIdentity(for: one, algorithm: .rs256)
        try store.delete(identity)

        XCTAssertTrue(try store.identities(for: one).isEmpty)
        XCTAssertThrowsError(try store.keyProvider(for: identity))
    }

    /// Looking up an RP's identities happens as soon as a request arrives,
    /// before anyone has agreed to anything. It must not cost a key.
    func testLookingUpIdentitiesCreatesNoKey() throws {
        let keys = CountingKeys()
        let store = SIOPIdentityStore(records: InMemoryIdentityRecords(), keys: keys, tagPrefix: "test", adoptsPerRPKeys: true)
        XCTAssertTrue(try store.identities(for: one).isEmpty)
        XCTAssertEqual(keys.created, 0)
    }

    func testTheIdentityUsedLastIsOfferedFirst() throws {
        var clock = Date(timeIntervalSince1970: 0)
        let store = SIOPIdentityStore(records: InMemoryIdentityRecords(), keys: InMemoryIdentityKeys(), tagPrefix: "test", now: { clock })
        let first = try store.createIdentity(for: one, algorithm: .rs256, label: "first")
        clock += 1
        let second = try store.createIdentity(for: one, algorithm: .rs256, label: "second")
        XCTAssertEqual(try store.identities(for: one).map(\.id), [first.id, second.id], "未使用なら古い順")

        clock += 1
        try store.markUsed(second)
        XCTAssertEqual(try store.identities(for: one).map(\.id), [second.id, first.id])

        clock += 1
        try store.markUsed(first)
        XCTAssertEqual(try store.identities(for: one).map(\.id), [first.id, second.id])
    }

    /// A device that ran the key-per-RP version holds a key for each RP it
    /// answered, and those RPs know the subject that key produces. Taking the
    /// key over keeps the user recognisable to them.
    func testAKeyPerRPKeyIsTakenOverWithTheSubjectTheRPAlreadyKnows() throws {
        let keys = CountingKeys()
        let legacy = try keys.base.createKey(tag: KeychainKeyStore.tag(prefix: "test", clientID: one), algorithm: .rs256)
        let store = SIOPIdentityStore(records: InMemoryIdentityRecords(), keys: keys, tagPrefix: "test", adoptsPerRPKeys: true)

        let adopted = try store.identities(for: one)
        XCTAssertEqual(adopted.count, 1)
        XCTAssertEqual(try store.publicJWK(of: adopted[0]).thumbprint(), try legacy.publicJWK().thumbprint())
        XCTAssertNotNil(adopted[0].lastUsedAt, "応答済みの識別子として扱っていない")
        XCTAssertEqual(adopted[0].algorithm, .rs256, "鍵ごと RP 版の鍵は RSA")

        XCTAssertEqual(try store.identities(for: one).count, 1, "引き継ぎを繰り返している")
        XCTAssertTrue(try store.identities(for: two).isEmpty, "別の RP に引き継いでいる")
        XCTAssertEqual(keys.created, 0)
    }

    /// A record that does not decode has to stop the lookup, not vanish from
    /// it: a vanished identity makes its RP look new.
    func testARecordThatDoesNotDecodeIsAnErrorNotAnOmission() throws {
        let identity = try SIOPIdentityStore.ephemeral().createIdentity(for: one, algorithm: .rs256, label: "kept")
        let good = try JSONEncoder().encode(identity)
        XCTAssertEqual(try KeychainIdentityRecords.decode([good]).map(\.id), [identity.id])

        XCTAssertThrowsError(try KeychainIdentityRecords.decode([good, Data("{not a record".utf8)])) { error in
            XCTAssertEqual(error as? SIOPError, .unreadableRecord)
        }
    }

    /// Records written before identities had an algorithm carry none. They
    /// must still decode — a record that does not stops every request — and
    /// as RS256, since every key then was RSA.
    func testARecordWrittenBeforeAlgorithmsDecodesAsRS256() throws {
        let old = Data(#"""
        {"id":"A1","clientID":"https:\/\/one.example\/cb","label":"old","note":"","createdAt":700000000,"lastUsedAt":700000100,"keyTag":"test.A1"}
        """#.utf8)
        let decoded = try KeychainIdentityRecords.decode([old])
        XCTAssertEqual(decoded.map(\.id), ["A1"])
        XCTAssertEqual(decoded.first?.algorithm, .rs256)
        XCTAssertEqual(decoded.first?.clientID, one)
    }

    func testTheAlgorithmSurvivesTheRecord() throws {
        let identity = try SIOPIdentityStore.ephemeral().createIdentity(for: one, algorithm: .es256)
        let decoded = try KeychainIdentityRecords.decode([try JSONEncoder().encode(identity)])
        XCTAssertEqual(decoded.first?.algorithm, .es256)
    }

    /// An identity's key is of the type its algorithm signs with.
    func testAnES256IdentityHoldsAP256Key() throws {
        let store = SIOPIdentityStore.ephemeral()
        let identity = try store.createIdentity(for: one, algorithm: .es256)
        XCTAssertEqual(identity.algorithm, .es256)
        XCTAssertEqual(try store.keyProvider(for: identity).algorithm, .es256)
        guard case .ec = try store.publicJWK(of: identity) else {
            return XCTFail("P-256 の鍵になっていない")
        }
    }

    /// Only an identity of the RP that signs the algorithm the request
    /// registered may answer it. The others are still the RP's, and still
    /// listed.
    func testOnlyAnIdentityOfTheRegisteredAlgorithmMayAnswer() throws {
        let store = SIOPIdentityStore.ephemeral()
        let rsa = try store.createIdentity(for: one, algorithm: .rs256)
        let ec = try store.createIdentity(for: one, algorithm: .es256)
        let elsewhere = try store.createIdentity(for: two, algorithm: .es256)
        let es256Request = try AuthorizationRequest(
            url: URL(string: "openid://?response_type=id_token&scope=openid&nonce=n1&client_id=https%3A%2F%2Fone.example%2Fcb&registration=%7B%22id_token_signed_response_alg%22%3A%22ES256%22%7D")!
        )
        let rs256Request = try AuthorizationRequest(
            url: URL(string: "openid://?response_type=id_token&scope=openid&nonce=n1&client_id=https%3A%2F%2Fone.example%2Fcb")!
        )

        XCTAssertEqual(Set(try store.identities(for: one).map(\.id)), [rsa.id, ec.id])
        XCTAssertEqual(try store.identities(for: one).filter { $0.canAnswer(es256Request) }.map(\.id), [ec.id])
        XCTAssertEqual(try store.identities(for: one).filter { $0.canAnswer(rs256Request) }.map(\.id), [rsa.id])
        XCTAssertFalse(elsewhere.canAnswer(es256Request), "別の RP の識別子が答えられることになっている")
    }

    func testATokenSignedAsAnIdentityCarriesItsSubject() throws {
        let store = SIOPIdentityStore.ephemeral()
        let identity = try store.createIdentity(for: one, algorithm: .rs256)
        let request = try AuthorizationRequest(
            url: URL(string: "openid://?response_type=id_token&scope=openid&nonce=n1&client_id=https%3A%2F%2Fone.example%2Fcb")!
        )

        let response = try SelfIssuedOP.respond(to: request, signingWith: try store.keyProvider(for: identity))

        let payload = try SelfIssuedIDTokenValidator.validate(idToken: response.idToken, expectedAudience: one, expectedNonce: "n1")
        XCTAssertEqual(payload["sub"] as? String, try store.publicJWK(of: identity).thumbprint())
    }

    /// The consent screen shows what arrived, so the parsed request has to
    /// keep it — in order, and including what the parser does not use.
    func testTheRequestKeepsEveryParameterAsItArrived() throws {
        let request = try AuthorizationRequest(
            url: URL(string: "openid://?response_type=id_token&client_id=https%3A%2F%2Fone.example%2Fcb&scope=openid%20profile&nonce=n1&extra=kept")!
        )
        XCTAssertEqual(request.receivedParameters.map(\.name), ["response_type", "client_id", "scope", "nonce", "extra"])
        XCTAssertEqual(request.receivedParameters.first { $0.name == "scope" }?.value, "openid profile")
    }
}
