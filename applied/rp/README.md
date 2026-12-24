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
For `android-key`, that signature is what binds the answer to the response.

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
zeros stripped. Like `siop-verify.js`, results are notes, not sentences, so a page can put them
into words next to the Section 7.5 checklist.

An App Clip attests with the full app's App ID, so that is the ID to list.

## What is checked

| id | apple-appattest | android-key |
|---|---|---|
| `format` | attestation object is CBOR with `fmt` `apple-appattest`; assertion decodes | `x5c` decodes; the KeyDescription nearest the root is in the leaf |
| `chain` | each certificate is signed by the next and names it as issuer | the same |
| `root` | ends at Apple's App Attestation root | ends at a Google hardware attestation root, compared by public key |
| `validity` | every certificate valid at `now` | see below |
| `revocation` | — (Apple publishes no list) | no serial in `revokedSerials` |
| `app` | `rpIdHash` = SHA-256 of an accepted App ID | `attestationApplicationId` names an accepted package and signing-certificate digest |
| `identity` | nonce extension = SHA-256(`authData` ‖ attestation client data hash) | `attestationChallenge` = the contract value for `aud` |
| `key` | `key_id` = `credentialId` = SHA-256 of the leaf's P-256 point; counter 0 | leaf public key = `sub_jwk` |
| `device` | `aaguid` `appattest`, or `appattestdevelop` when allowed | security level TEE or StrongBox; `verifiedBootState` Verified and `deviceLocked`, read from `hardwareEnforced` |
| `response` | assertion signed by the attested key; its `rpIdHash` is the accepted App ID; counter > 0 | — (the ID Token's own signature) |

The App Attest steps follow Apple's
[Validating apps that connect to your server](https://developer.apple.com/documentation/devicecheck/validating-apps-that-connect-to-your-server).
The assertion signature is ECDSA with SHA-256, taking `nonce` = SHA-256(`authenticatorData` ‖
assertion client data hash) as the message. The RP keeps no state, so it cannot compare the counter
with the previous assertion. The nonce inside the client data stops replays instead.

Key Attestation follows Google's
[Verify hardware-backed key pairs with key attestation](https://developer.android.com/privacy-and-security/security-key-attestation)
and the [schema](https://source.android.com/docs/security/features/keystore/attestation#schema)
for attestation versions 1 to 500. Google says factory-provisioned keys stay trustworthy
"regardless of certificate validity period", while Remote Key Provisioning certificates must still
be checked. So a chain on the root with subject `SERIALNUMBER=f92009e853b6b045` that carries no
provisioning information extension (1.3.6.1.4.1.11129.2.1.30) has no dates checked. Every other
chain has its dates checked for every certificate but the leaf. The leaf's dates come from the
device's keystore, and no CA vouches for them.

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
`test/fixtures/android-key-emulator.json` exists, a real emulator chain is also checked: it has to
pass Section 7.5, parse and chain, match the contract's challenge and `sub_jwk`, and then fail
exactly `root` and `device`. The emulator's chain ends at a Google test root, and its attestation
runs in software on an unverified, unlocked boot. Without the file, that suite is skipped.
