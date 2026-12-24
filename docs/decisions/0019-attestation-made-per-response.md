# 0019 — Attestation is made for each response, so its expiry never retires an identity

## Context

[0018](0018-request-leg-covered-by-attestation.md) had Android attest the identity's signing key
once, when the identity is created, and send that chain with every response. iOS kept an App Attest
attestation from the first response and sent it again each time.

Attestation certificates expire. Google's Remote Key Provisioning issues short-lived intermediates
on purpose, so that a compromised one ages out instead of needing revocation, and Google asks that
their validity be checked. An Android chain made at creation therefore stops verifying after a
while, and the identity cannot be re-attested: the attestation is made when the key is generated,
and a new key is a new `sub`. The only way back would be a new identity. iOS has the same expiry,
but there the App Attest key is not the signing key, so it can be replaced without touching `sub`.

Judging an old chain's validity at the time the key was created would keep the identity usable, but
it relies on exactly the long-lived trust that short-lived intermediates exist to remove.

The review gate also found that the verifier treated a missing revocation list as an empty one, so
a caller that could not fetch it passed the check.

## Decision

1. **Android attests a fresh key for each response.** The SIOP app generates a key in the Android
   Keystore with an attestation challenge over `aud`, `sub` and `nonce`, sends that key's chain, and
   discards the key. The identity's signing key is not attested and does not change.
2. **iOS replaces its App Attest key before the attestation expires.** The kept attestation is sent
   only while its certificates are valid; otherwise a new App Attest key is made and attested. The
   assertion is still made for each response.
3. **Both platforms bind the attestation to `aud`, `sub` and `nonce` in the same way.** The
   contract in `applied/README.md` gives the hashes.
4. **No revocation list, no pass.** The RP must hand the verifier the list it fetched. If it has
   none, the revocation check fails.

This supersedes the Android binding in 0018's Decision: the chain no longer attests `sub_jwk`.

## Consequences

Every certificate the RP checks is checked at the time of the response, and no identity is lost to
an expiry. An identity created before this change keeps working, since its signing key was never
what the RP relied on for the attestation.

Each Android response costs one key generation in the Keystore, slower with StrongBox. The key is
used only for its attestation.

The trust model is the same on both platforms: a genuine SIOP app names the `sub` it is answering
as, and the RP believes it because it accepts the app. What proves the answer comes from that `sub`
is still the ID Token's own signature.
