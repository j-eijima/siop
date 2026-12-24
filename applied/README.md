# Applied examples

**English** | [日本語](README.ja.md)

Examples built on the pure example implementation that add a platform's own guarantees. None of
this is part of any OpenID specification, and conformance never depends on it
([0016](../docs/decisions/0016-pure-and-applied-examples.md)).

## Differences from Core Section 7

| | Core Section 7 | Pure example | Attested SIOP |
|---|---|---|---|
| Request | to `openid:` | the same | the same |
| Signing algorithm | RS256 by default, ES256 allowed | ES256 only when the request's `registration` asks for it ([0017](../docs/decisions/0017-es256-on-request.md)) | the same |
| ID Token | the Section 7.4 claims | the same | one more claim, the attestation below |
| RP checks | Section 7.5 | the same | Section 7.5, then the app, the identity, the response and the device |
| RP keeps | nothing | nothing | a list of the SIOP apps it accepts, and Google's revocation list |
| An RP that ignores the extra claim | — | — | verifies the token as a pure self-issued ID Token |

Choices the pure example makes within Section 7: `redirect_uri` must equal `client_id`; the Request
Object is not supported and the metadata says so ([0005](../docs/decisions/0005-no-request-object.md));
an identity is a key for one RP ([0011](../docs/decisions/0011-identities-per-rp.md)); the test RP
verifies in the browser ([0006](../docs/decisions/0006-rp-verifies-in-the-browser.md)). How this
compares with SIOPv2 and OpenID4VP is in the [top-level README](../README.md#how-this-relates-to-siopv2-and-openid4vp).

## Where each part lives

| Directory | What it is |
|---|---|
| [ios/](ios/) | The RP as an App Clip, the SIOP app with App Attest, and a probe for what a device offers |
| [android/](android/) | The SIOP app with Key Attestation, built from the pure app's sources |
| [rp/](rp/) | The RP-side verifier for both kinds of attestation |

The sequence of an authentication is drawn in [ios/auth-sequence.png](ios/auth-sequence.png).

## What has been checked where

Examples here are only as good as what has been run. This is the current state.

| Part | Simulator or emulator | Real device |
|---|---|---|
| iOS Attested SIOP (App Attest) | Unit tests; App Attest itself does not exist there | **Checked** on an iPad Pro 11-inch, iOS 26.7.3: a real attestation and assertion pass every check of the verifier ([fixture](rp/test/fixtures/apple-appattest-device.json)) |
| Android Attested SIOP (Key Attestation) | **Checked** on an API 36 emulator; its chain ends at a Google test root, as expected | Not yet: no chain to a Google attestation root has been taken |
| The RP as an App Clip | Builds | Not yet: whether a response reaches it, and whether the fragment survives |
| The verifier | Every check, with both real fixtures above | — |

Apple's credential certificate in the device fixture is valid for three days. The iOS app renews its
App Attest key a day before the kept attestation expires, so an identity in daily use is re-attested
about every two days. Apple may throttle attestation, so this rate is worth watching at scale.

## Attested SIOP: attestation of the app that answered

`openid:` can be opened by any app that registers it. Instead of making the OS route the request,
the SIOP app proves in its response which app it is, and the RP rejects a response from an app it
does not accept ([0018](../docs/decisions/0018-request-leg-covered-by-attestation.md)). The ID Token
is otherwise a pure self-issued ID Token; an RP that ignores the claim below verifies it as one.

### The claim

One extra claim in the ID Token, signed with it:

```
"https://github.com/j-eijima/siop/claims/attestation": { "fmt": "…", … }
```

The name is a URI so that it cannot collide with a registered claim (RFC 7519 Section 4.2).

#### `fmt: "apple-appattest"` (iOS)

App Attest cannot attest the Secure Enclave key the token is signed with, so it attests a key of its
own, one per identity (so per RP, never shared between RPs), and asserts over each response.

| Member | Value |
|---|---|
| `key_id` | The App Attest key identifier, base64 as `DCAppAttestService` returns it |
| `attestation` | base64url of the attestation object, kept from when the key was attested and sent with every response, so the RP needs no state to verify it. Before its certificates expire the SIOP app makes and attests a new App Attest key ([0019](../docs/decisions/0019-attestation-made-per-response.md)) |
| `assertion` | base64url of the assertion made for this response |

Client data hashes, where `H` is SHA-256 and `‖` is concatenation of the 32-byte digests:

- attestation: `H( H("siop-attestation") ‖ H(aud) ‖ H(sub) )` — binds the key to this identity at
  this RP
- assertion: `H( H("siop-assertion") ‖ H(aud) ‖ H(sub) ‖ H(nonce) )` — binds it to this response

`aud`, `sub` and `nonce` are the UTF-8 strings in the ID Token.

#### `fmt: "android-key"` (Android)

For each response the SIOP app generates a fresh key in the Android Keystore with an attestation
challenge, sends that key's certificate chain and discards the key. The identity's signing key is
not attested; a chain made once would expire, and a new signing key would be a new `sub`
([0019](../docs/decisions/0019-attestation-made-per-response.md)).

| Member | Value |
|---|---|
| `x5c` | Array of base64 (not base64url) DER certificates, leaf first, as `KeyStore.getCertificateChain` returns them |

The attestation challenge is the same hash as the iOS assertion's client data:
`H( H("siop-assertion") ‖ H(aud) ‖ H(sub) ‖ H(nonce) )`.

### What the RP checks

For both formats the ID Token first passes every Section 7.5 check. Then:

| | apple-appattest | android-key |
|---|---|---|
| Chain | to Apple's App Attest root, valid at the time of the response | to a Google attestation root, valid at the time of the response; no certificate on Google's revocation list, and the RP must supply that list — without it the check fails |
| Which app | `rpIdHash` = SHA-256 of an accepted `TEAMID.bundle.id` | `attestationApplicationId` names an accepted package and signing-certificate digest |
| Bound to the identity | attestation client data hash as above; `key_id` = SHA-256 of the leaf public key | the challenge covers `sub` |
| Bound to the response | assertion signature over `authenticatorData ‖ assertion client data hash`, with the attested key | the challenge covers `aud` and `nonce` |
| Device | `aaguid` is `appattest` (production) or `appattestdevelop` (development, accepted only when configured) | `verifiedBootState` VERIFIED; attestation security level TEE or StrongBox |

The list of accepted apps is the RP's own configuration.
