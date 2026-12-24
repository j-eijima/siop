# Attestation verifier for the RP

**English** | [日本語](README.ja.md)

Checks the attestation claim of the applied example ([../README.md](../README.md), "Attestation of
the app that answered"): which app answered, and that its answer is bound to this identity and this
response. `attestation-verify.js` is a pure ES module in the style of the test RP's
[siop-verify.js](../../rp/public/siop-verify.js): no DOM, no network, no dependencies, WebCrypto
only, so it runs in the browser and under Node. It is not wired into the test RP.

## Using it

The payload must belong to an ID Token that has already passed every Section 7.5 check. The module
relies on that token's `aud`, `sub`, `nonce` and `sub_jwk` and does not check its signature again.
The signature proves control of the identity key; the attestation challenge binds `aud`, `sub` and `nonce`.

```js
import { verifyAttestationClaim, verifyWithAttestation } from "./attestation-verify.js";

const result = await verifyAttestationClaim(payload, {
  apple: { appIds: ["TEAMID.jp.example.siop"], allowDevelopment: false },
  android: {
    apps: [{ packageName: "jp.example.siop", signingCertSha256: ["a1b2…"] }],
    revokedSerials: new Set(Object.keys(status.entries)),
  },
  // now: seconds since the epoch; roots: { apple: [pem], android: [pem] }
});
// { ok, fmt, checks: [{ id, ok, expected, actual }, …] }

// Or Section 7.5 first, then the claim (the claim is null when the token fails):
await verifyWithAttestation(idToken, { audience, nonce, alg: "ES256" }, options);
```

Nothing is fetched. `revokedSerials` holds the keys of Google's status list
(`https://android.googleapis.com/attestation/status`), which the caller fetches and caches as its
`Cache-Control` header allows. They are matched as Google writes them: lowercase hex with leading
zeros stripped. Missing, undefined or null `revokedSerials` fails with `noStatusList`; an explicitly
empty array or Set means the list was fetched and contains no revocations. Like `siop-verify.js`, results are notes, not sentences, so a page can put them
into words next to the Section 7.5 checklist.

An App Clip attests with the full app's App ID, so that is the ID to list.

## What is checked

| id | apple-appattest | android-key |
|---|---|---|
| `format` | attestation object is CBOR with `fmt` `apple-appattest`; assertion decodes | `x5c` decodes; the KeyDescription nearest the root is in the leaf |
| `chain` | each certificate is signed by the next and names it as issuer | the same |
| `root` | ends at Apple's App Attestation root | ends at a Google hardware attestation root, compared by public key |
| `validity` | every certificate valid at `now` | every certificate valid at `now`, including the leaf |
| `revocation` | — (Apple publishes no list) | list supplied and no serial in `revokedSerials` |
| `app` | `rpIdHash` = SHA-256 of an accepted App ID | `attestationApplicationId` names an accepted package and signing-certificate digest |
| `identity` | nonce extension = SHA-256(`authData` ‖ attestation client data hash) | `attestationChallenge` = the per-response contract hash of `aud`, `sub`, `nonce` |
| `key` | `key_id` = `credentialId` = SHA-256 of the leaf's P-256 point; counter 0 | — (throwaway key) |
| `device` | `aaguid` `appattest`, or `appattestdevelop` when allowed | security level TEE or StrongBox; `verifiedBootState` Verified and `deviceLocked`, read from `hardwareEnforced` |
| `response` | assertion signed by the attested key; its `rpIdHash` is the accepted App ID; counter > 0 | covered by `identity` challenge |

The App Attest steps follow Apple's
[Validating apps that connect to your server](https://developer.apple.com/documentation/devicecheck/validating-apps-that-connect-to-your-server).
The assertion signature is ECDSA with SHA-256, taking `nonce` = SHA-256(`authenticatorData` ‖
assertion client data hash) as the message. The RP keeps no state, so it cannot compare the counter
with the previous assertion. The nonce inside the client data stops replays instead.

Key Attestation follows Google's
[Verify hardware-backed key pairs with key attestation](https://developer.android.com/privacy-and-security/security-key-attestation)
and the [schema](https://source.android.com/docs/security/features/keystore/attestation#schema)
for attestation versions 1 to 500. Under ADR 0019 the app attests a fresh throwaway key per response.
Every certificate, including the leaf, intermediate and root, must be valid at response time.
No factory-chain or leaf validity exception is applied. The challenge is
`H( H("siop-assertion") ‖ H(aud) ‖ H(sub) ‖ H(nonce) )`; the leaf need not match `sub_jwk`.

The production roots are embedded, fetched on 2026-12-24 from
[Apple](https://www.apple.com/certificateauthority/Apple_App_Attestation_Root_CA.pem) and from
[Google's list](https://developer.android.com/privacy-and-security/security-key-attestation#root_certificate):
the RSA, EC P-384 and ML-DSA-87 roots, and the three earlier RSA root certificates. WebCrypto in
browsers has no ML-DSA yet, so a chain under that root can be verified only where the runtime
supports it (Node does). It signs chains for post-quantum keys only, and the keys here are P-256
or RSA.

## Tests

```
node --test
```

The tests need no packages (written against Node 26). Each check has a passing case and a failing case,
built in the tests from a test root, intermediate and leaf made with WebCrypto. The client data
hashes are pinned to the shared test vector of the contract. When
`test/fixtures/android-key-emulator.json` exists with the per-response export marker, a real emulator chain is also checked: it has to
pass Section 7.5, parse and chain, match the per-response contract challenge, and then fail
exactly `root` and `device`. The emulator's chain ends at a Google test root, and its attestation
runs in software on an unverified, unlocked boot. Without the file or with the old identity-key fixture, that suite skips with a clear reason.
Tests also cover missing versus empty revocation lists and mismatched `aud`, `sub`, and `nonce`.
