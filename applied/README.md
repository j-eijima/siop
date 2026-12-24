# Applied examples

**English** | [日本語](README.ja.md)

Examples built on the pure example implementation that add a platform's own guarantees. None of
this is part of any OpenID specification, and conformance never depends on it
([0016](../docs/decisions/0016-pure-and-applied-examples.md)).

## Where each part lives

| Directory | What it is |
|---|---|
| [ios/](ios/) | The RP as an App Clip, the SIOP app with App Attest, and a probe for what a device offers |
| [android/](android/) | The SIOP app with Key Attestation, built from the pure app's sources |
| [rp/](rp/) | The RP-side verifier for both kinds of attestation |

The sequence of an authentication is drawn in [ios/auth-sequence.png](ios/auth-sequence.png).

## Attestation of the app that answered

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
| `attestation` | base64url of the attestation object, made once when the key was made and sent with every response, so the RP needs no state to verify it |
| `assertion` | base64url of the assertion made for this response |

Client data hashes, where `H` is SHA-256 and `‖` is concatenation of the 32-byte digests:

- attestation: `H( H("siop-attestation") ‖ H(aud) ‖ H(sub) )` — binds the key to this identity at
  this RP
- assertion: `H( H("siop-assertion") ‖ H(aud) ‖ H(sub) ‖ H(nonce) )` — binds it to this response

`aud`, `sub` and `nonce` are the UTF-8 strings in the ID Token.

#### `fmt: "android-key"` (Android)

Key Attestation attests the identity's signing key itself, so the claim is the key's certificate
chain and nothing is made per response: the ID Token's own signature covers `nonce`.

| Member | Value |
|---|---|
| `x5c` | Array of base64 (not base64url) DER certificates, leaf first, as `KeyStore.getCertificateChain` returns them |

The attestation challenge set when the key is generated is `H( H("siop-attestation") ‖ H(aud) )`;
the key does not exist yet, so `sub` cannot be in it, and the leaf's public key is `sub_jwk`.

### What the RP checks

For both formats the ID Token first passes every Section 7.5 check. Then:

| | apple-appattest | android-key |
|---|---|---|
| Chain | to Apple's App Attest root | to a Google attestation root; no certificate on Google's revocation list |
| Which app | `rpIdHash` = SHA-256 of an accepted `TEAMID.bundle.id` | `attestationApplicationId` names an accepted package and signing-certificate digest |
| Bound to the identity | attestation client data hash as above; `key_id` = SHA-256 of the leaf public key | leaf public key = `sub_jwk` |
| Bound to the response | assertion signature over `authenticatorData ‖ assertion client data hash`, with the attested key | the ID Token signature |
| Device | `aaguid` is `appattest` (production) or `appattestdevelop` (development, accepted only when configured) | `verifiedBootState` VERIFIED; attestation security level TEE or StrongBox |

The list of accepted apps is the RP's own configuration.
